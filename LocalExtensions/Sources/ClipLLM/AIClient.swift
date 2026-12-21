import Foundation

enum AIClient {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 600
        return URLSession(configuration: config)
    }()

    private static func normalizedBaseURL(_ provider: ProviderConfig) -> String {
        var base = provider.baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        if provider.effectiveAPI == .anthropicMessages, base.hasSuffix("/v1") {
            base.removeLast(3)
        }
        return base
    }

    static func fetchModelIds(provider: ProviderConfig) async throws -> [String] {
        let base = normalizedBaseURL(provider)
        let isAnthropic = provider.effectiveAPI == .anthropicMessages
        let endpoint = isAnthropic ? "\(base)/v1/models" : "\(base)/models"
        guard let url = URL(string: endpoint) else {
            throw NSError(domain: "ClipLLM", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid Base URL"])
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        applyAuth(to: &request, provider: provider)

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let detail = extractErrorMessage(from: data) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            throw NSError(
                domain: "ClipLLM", code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "Failed to list models (\(http.statusCode) \(detail))"])
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let items = json["data"] as? [[String: Any]]
        else { return [] }
        return items.compactMap { $0["id"] as? String }.filter { !$0.isEmpty }.sorted()
    }

    static func runPrompt(
        provider: ProviderConfig,
        modelId: String,
        prompt: String,
        onUpdate: @escaping @Sendable (_ text: String, _ thinking: String) async -> Void
    ) async -> RunResult {
        let startedAt = Date()
        do {
            let request = try buildRequest(provider: provider, modelId: modelId, prompt: prompt)
            let (bytes, response) = try await session.bytes(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                var body = Data()
                for try await byte in bytes {
                    body.append(byte)
                    if body.count >= 16_384 { break }
                }
                let detail = extractErrorMessage(from: body)
                    ?? String(data: body, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
                return RunResult(
                    text: "", durationMs: elapsedMs(since: startedAt),
                    errorMessage: "HTTP \(http.statusCode): \(detail)")
            }

            let contentType = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
            var text = ""
            var thinking = ""
            var inputTokens: Int?
            var outputTokens: Int?
            var streamError: String?
            var lastEmit = ContinuousClock.now

            if contentType.contains("application/json") && !contentType.contains("event-stream") {
                var body = Data()
                for try await byte in bytes { body.append(byte) }
                parseNonStreamingJSON(
                    body, api: provider.effectiveAPI, text: &text, thinking: &thinking,
                    inputTokens: &inputTokens, outputTokens: &outputTokens, error: &streamError)
                await onUpdate(text, thinking)
            } else {
                var currentEvent: String?
                for try await rawLine in bytes.lines {
                    try Task.checkCancellation()
                    let line = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
                    if line.isEmpty {
                        currentEvent = nil
                        continue
                    }
                    if line.hasPrefix("event:") {
                        currentEvent = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                        continue
                    }
                    guard line.hasPrefix("data:") else { continue }
                    let payload = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                    if payload == "[DONE]" { break }
                    guard let data = payload.data(using: .utf8),
                        let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                    else { continue }

                    var changed = false
                    parseSSEObject(
                        obj, eventName: currentEvent, api: provider.effectiveAPI,
                        text: &text, thinking: &thinking,
                        inputTokens: &inputTokens, outputTokens: &outputTokens,
                        error: &streamError, changed: &changed)

                    if let streamError {
                        return RunResult(
                            text: text, thinking: thinking.isEmpty ? nil : thinking,
                            inputTokens: inputTokens, outputTokens: outputTokens,
                            durationMs: elapsedMs(since: startedAt), errorMessage: streamError)
                    }

                    if changed {
                        let now = ContinuousClock.now
                        if now - lastEmit >= .milliseconds(50) {
                            lastEmit = now
                            await onUpdate(text, thinking)
                        }
                    }
                }
            }

            return RunResult(
                text: text,
                thinking: thinking.isEmpty ? nil : thinking,
                inputTokens: inputTokens,
                outputTokens: outputTokens,
                durationMs: elapsedMs(since: startedAt),
                errorMessage: streamError)
        } catch is CancellationError {
            return RunResult(text: "", durationMs: elapsedMs(since: startedAt), errorMessage: "aborted")
        } catch let err as URLError where err.code == .cancelled {
            return RunResult(text: "", durationMs: elapsedMs(since: startedAt), errorMessage: "aborted")
        } catch {
            return RunResult(
                text: "", durationMs: elapsedMs(since: startedAt),
                errorMessage: error.localizedDescription)
        }
    }

    private static func buildRequest(
        provider: ProviderConfig, modelId: String, prompt: String
    ) throws -> URLRequest {
        let base = normalizedBaseURL(provider)
        let endpoint: String
        let body: [String: Any]

        switch provider.effectiveAPI {
        case .openAICompletions:
            endpoint = "\(base)/chat/completions"
            body = [
                "model": modelId,
                "messages": [["role": "user", "content": prompt]],
                "stream": true,
                "stream_options": ["include_usage": true]
            ]
        case .openAIResponses:
            endpoint = "\(base)/responses"
            body = [
                "model": modelId,
                "input": prompt,
                "stream": true
            ]
        case .anthropicMessages:
            endpoint = "\(base)/v1/messages"
            body = [
                "model": modelId,
                "max_tokens": 8192,
                "stream": true,
                "messages": [["role": "user", "content": prompt]]
            ]
        }

        guard let url = URL(string: endpoint) else {
            throw NSError(domain: "ClipLLM", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid Base URL"])
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        applyAuth(to: &request, provider: provider)
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    private static func applyAuth(to request: inout URLRequest, provider: ProviderConfig) {
        let key = provider.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        switch provider.effectiveAPI {
        case .anthropicMessages:
            if !key.isEmpty { request.setValue(key, forHTTPHeaderField: "x-api-key") }
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        case .openAICompletions, .openAIResponses:
            if !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        }
    }

    private static func parseSSEObject(
        _ obj: [String: Any], eventName: String?, api: ProviderAPI,
        text: inout String, thinking: inout String,
        inputTokens: inout Int?, outputTokens: inout Int?,
        error: inout String?, changed: inout Bool
    ) {
        if let err = obj["error"] as? [String: Any], let msg = err["message"] as? String {
            error = msg
            return
        }
        if let msg = obj["error"] as? String {
            error = msg
            return
        }

        switch api {
        case .openAICompletions:
            if let usage = obj["usage"] as? [String: Any] {
                if let p = usage["prompt_tokens"] as? Int { inputTokens = p }
                if let c = usage["completion_tokens"] as? Int { outputTokens = c }
            }
            if let choices = obj["choices"] as? [[String: Any]], let first = choices.first,
                let delta = first["delta"] as? [String: Any]
            {
                if let content = delta["content"] as? String, !content.isEmpty {
                    text += content
                    changed = true
                }
                if let r = (delta["reasoning_content"] as? String) ?? (delta["reasoning"] as? String), !r.isEmpty {
                    thinking += r
                    changed = true
                }
            }

        case .openAIResponses:
            let kind = (obj["type"] as? String) ?? eventName ?? ""
            switch kind {
            case "response.output_text.delta":
                if let delta = obj["delta"] as? String, !delta.isEmpty {
                    text += delta
                    changed = true
                }
            case "response.reasoning_summary_text.delta", "response.reasoning_text.delta":
                if let delta = obj["delta"] as? String, !delta.isEmpty {
                    thinking += delta
                    changed = true
                }
            case "response.completed":
                if let response = obj["response"] as? [String: Any],
                    let usage = response["usage"] as? [String: Any]
                {
                    if let i = usage["input_tokens"] as? Int { inputTokens = i }
                    if let o = usage["output_tokens"] as? Int { outputTokens = o }
                }
            case "response.failed":
                if let response = obj["response"] as? [String: Any],
                    let err = response["error"] as? [String: Any],
                    let msg = err["message"] as? String
                {
                    error = msg
                } else {
                    error = "Request failed"
                }
            default:
                break
            }

        case .anthropicMessages:
            let kind = (obj["type"] as? String) ?? eventName ?? ""
            switch kind {
            case "message_start":
                if let message = obj["message"] as? [String: Any],
                    let usage = message["usage"] as? [String: Any],
                    let i = usage["input_tokens"] as? Int
                {
                    inputTokens = i
                }
            case "content_block_delta":
                if let delta = obj["delta"] as? [String: Any] {
                    let deltaType = delta["type"] as? String
                    if deltaType == "text_delta", let t = delta["text"] as? String, !t.isEmpty {
                        text += t
                        changed = true
                    } else if deltaType == "thinking_delta", let th = delta["thinking"] as? String, !th.isEmpty {
                        thinking += th
                        changed = true
                    }
                }
            case "message_delta":
                if let usage = obj["usage"] as? [String: Any],
                    let o = usage["output_tokens"] as? Int
                {
                    outputTokens = o
                }
            default:
                break
            }
        }
    }

    private static func parseNonStreamingJSON(
        _ data: Data, api: ProviderAPI,
        text: inout String, thinking: inout String,
        inputTokens: inout Int?, outputTokens: inout Int?,
        error: inout String?
    ) {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            error = "Unexpected response format"
            return
        }
        if let msg = extractErrorMessage(from: data) {
            error = msg
            return
        }
        switch api {
        case .openAICompletions:
            if let choices = obj["choices"] as? [[String: Any]],
                let message = choices.first?["message"] as? [String: Any]
            {
                text = (message["content"] as? String) ?? ""
                thinking = (message["reasoning_content"] as? String) ?? ""
            }
            if let usage = obj["usage"] as? [String: Any] {
                inputTokens = usage["prompt_tokens"] as? Int
                outputTokens = usage["completion_tokens"] as? Int
            }
        case .openAIResponses:
            if let outputText = obj["output_text"] as? String {
                text = outputText
            } else if let outputs = obj["output"] as? [[String: Any]] {
                for item in outputs {
                    if let contents = item["content"] as? [[String: Any]] {
                        for block in contents where (block["type"] as? String) == "output_text" {
                            if let t = block["text"] as? String { text += t }
                        }
                    }
                }
            }
            if let usage = obj["usage"] as? [String: Any] {
                inputTokens = usage["input_tokens"] as? Int
                outputTokens = usage["output_tokens"] as? Int
            }
        case .anthropicMessages:
            if let contents = obj["content"] as? [[String: Any]] {
                for block in contents {
                    let kind = block["type"] as? String
                    if kind == "text", let t = block["text"] as? String { text += t }
                    if kind == "thinking", let th = block["thinking"] as? String { thinking += th }
                }
            }
            if let usage = obj["usage"] as? [String: Any] {
                inputTokens = usage["input_tokens"] as? Int
                outputTokens = usage["output_tokens"] as? Int
            }
        }
    }

    private static func extractErrorMessage(from data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let err = obj["error"] as? [String: Any], let msg = err["message"] as? String { return msg }
        if let msg = obj["error"] as? String { return msg }
        if let msg = obj["message"] as? String { return msg }
        return nil
    }

    private static func elapsedMs(since start: Date) -> Int {
        Int((Date().timeIntervalSince(start) * 1000).rounded())
    }
}
