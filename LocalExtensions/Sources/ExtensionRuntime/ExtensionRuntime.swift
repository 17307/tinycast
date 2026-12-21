import ExtensionProtocol
import Foundation
import os

/// Shared IPC transport for Tinycast native extensions over framed stdin/stdout.
public final class ExtensionHost: Sendable {
    private struct State: Sendable {
        var revision = 0
        var nextRequestID = 1
        var screenToken: UUID?
        var pendingStart: ExtensionWire.Start?
        var startFinished = false
        var startWaiter: CheckedContinuation<ExtensionWire.Start?, Never>?
        var pendingReplies: [Int: CheckedContinuation<Result<ExtensionWire.Value?, ExtensionWire.HostCallError>, Never>] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let writeLock = OSAllocatedUnfairLock()
    private let incomingStream: AsyncStream<ExtensionWire.ToExtension>

    public init() {
        let (stream, continuation) = AsyncStream.makeStream(of: ExtensionWire.ToExtension.self)
        incomingStream = stream
        let state = self.state
        let thread = Thread {
            let input = FileHandle.standardInput
            while true {
                do {
                    guard let message = try PipeFraming.read(
                        ExtensionWire.ToExtension.self, from: input,
                        maximum: ExtensionWire.maximumFrameBytes)
                    else { break }
                    switch message {
                    case .start(let start):
                        let waiter = state.withLock { s -> CheckedContinuation<ExtensionWire.Start?, Never>? in
                            if let w = s.startWaiter {
                                s.startWaiter = nil
                                return w
                            }
                            s.pendingStart = start
                            return nil
                        }
                        waiter?.resume(returning: start)
                    case .reply(let reply):
                        let waiter = state.withLock { $0.pendingReplies.removeValue(forKey: reply.id) }
                        waiter?.resume(returning: reply.result)
                    default:
                        continuation.yield(message)
                        if case .stop = message { break }
                    }
                } catch {
                    break
                }
            }
            let (startWaiter, leftovers) = state.withLock { s -> (CheckedContinuation<ExtensionWire.Start?, Never>?, [CheckedContinuation<Result<ExtensionWire.Value?, ExtensionWire.HostCallError>, Never>]) in
                s.startFinished = true
                let sw = s.startWaiter
                s.startWaiter = nil
                let values = Array(s.pendingReplies.values)
                s.pendingReplies.removeAll()
                return (sw, values)
            }
            startWaiter?.resume(returning: nil)
            for waiter in leftovers {
                waiter.resume(returning: .failure(.failure(message: "Connection closed")))
            }
            continuation.finish()
        }
        thread.name = "TinycastExtensionReader"
        thread.start()
    }

    public func waitForStart() async -> ExtensionWire.Start? {
        await withCheckedContinuation { continuation in
            let immediate = state.withLock { s -> (done: Bool, start: ExtensionWire.Start?) in
                if let start = s.pendingStart {
                    s.pendingStart = nil
                    return (true, start)
                }
                if s.startFinished {
                    return (true, nil)
                }
                s.startWaiter = continuation
                return (false, nil)
            }
            if immediate.done {
                continuation.resume(returning: immediate.start)
            }
        }
    }

    public var messages: AsyncStream<ExtensionWire.ToExtension> { incomingStream }

    public var screenToken: UUID? {
        state.withLock(\.screenToken)
    }

    public func setScreenToken(_ token: UUID?) {
        state.withLock { $0.screenToken = token }
    }

    public func send(_ message: ExtensionWire.ToMainApp) {
        writeLock.withLock {
            try? PipeFraming.write(
                message, to: FileHandle.standardOutput, maximum: ExtensionWire.maximumFrameBytes)
        }
    }

    public func render(_ ui: ExtensionUI, screenToken overrideToken: UUID?? = nil) {
        let (rev, token) = state.withLock { s -> (Int, UUID?) in
            s.revision += 1
            return (s.revision, overrideToken ?? s.screenToken)
        }
        send(.render(ExtensionWire.Render(revision: rev, ui: ui, screenToken: token)))
    }

    public func formSubmission(id: UUID, rejection: ExtensionUI.Form.Rejection? = nil) {
        let token = screenToken
        send(.formSubmission(ExtensionWire.FormSubmission(id: id, screenToken: token, rejection: rejection)))
    }

    public func actionFailure() {
        send(.actionFailure(screenToken: screenToken))
    }

    public func finish(hud: String? = nil) {
        send(.finish(ExtensionWire.Finish(hud: hud)))
    }

    public func call(
        _ hostCall: ExtensionWire.HostCall
    ) async -> Result<ExtensionWire.Value?, ExtensionWire.HostCallError> {
        await withCheckedContinuation { continuation in
            let id = state.withLock { s -> Int in
                let current = s.nextRequestID
                s.nextRequestID += 1
                s.pendingReplies[current] = continuation
                return current
            }
            send(.request(ExtensionWire.Request(id: id, call: hostCall)))
        }
    }

    public func readClipboard() async -> String? {
        if case .success(.text(let text)) = await call(.readClipboard) {
            return text
        }
        return nil
    }

    public func copy(_ text: String) async {
        _ = await call(.copy(text: text))
    }

    public func paste(_ text: String) async {
        _ = await call(.paste(text: text))
    }

    public func showHUD(_ text: String) async {
        _ = await call(.showHUD(text))
    }

    public func showToast(_ message: String, style: ExtensionWire.Toast.Style = .success) async {
        _ = await call(
            .showToast(
                id: UUID(), content: ExtensionWire.Toast(message: message, style: style),
                origin: screenToken))
    }

    public func confirm(title: String, message: String, destructiveLabel: String) async -> Bool {
        if case .success(.bool(let confirmed)) = await call(
            .confirm(title: title, message: message, destructiveLabel: destructiveLabel))
        {
            return confirmed
        }
        return false
    }

    @discardableResult
    public func navigate(screen: String, replacing: Bool = false) async -> Bool {
        if case .success(.bool(let ok)) = await call(
            .navigate(screen: screen, replacing: replacing, origin: screenToken))
        {
            return ok
        }
        return false
    }

    @discardableResult
    public func popScreen() async -> Bool {
        if case .success(.bool(let ok)) = await call(.popScreen(origin: screenToken)) {
            return ok
        }
        return false
    }

    public func launch(
        command: String, arguments: [String: String] = [:], context: String? = nil,
        inBackground: Bool = false
    ) async {
        _ = await call(
            .launch(
                command: command, arguments: arguments, context: context,
                inBackground: inBackground, origin: screenToken))
    }
}

public extension ExtensionUI.Form.Value {
    var textValue: String {
        switch self {
        case .text(let s): s
        case .bool(let b): b ? "true" : "false"
        case .texts(let arr): arr.joined(separator: "\n")
        }
    }

    var textsValue: [String] {
        switch self {
        case .texts(let arr): arr
        case .text(let s): s.isEmpty ? [] : [s]
        case .bool: []
        }
    }
}
