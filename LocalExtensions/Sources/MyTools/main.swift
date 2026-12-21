import ExtensionProtocol
import ExtensionRuntime
import Foundation

private struct GenShellPrefs: Codable {
    var shellType: String
}

private func loadSavedShellType(in folder: URL) -> String {
    let url = folder.appending(path: "gen-shell-prefs.json")
    guard let data = try? Data(contentsOf: url),
        let prefs = try? JSONDecoder().decode(GenShellPrefs.self, from: data),
        ShellTemplates.categories.contains(where: { $0.name == prefs.shellType }) || prefs.shellType == "All"
    else { return "Common" }
    return prefs.shellType
}

private func saveShellType(_ value: String, in folder: URL) {
    let url = folder.appending(path: "gen-shell-prefs.json")
    if let data = try? JSONEncoder().encode(GenShellPrefs(shellType: value)) {
        try? data.write(to: url, options: .atomic)
    }
}

private func parseAddress(_ raw: String?) -> (ip: String, port: String) {
    let address = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let parts = address.split(separator: ":", maxSplits: 1)
    guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else {
        return ("127.0.0.1", "55554")
    }
    return (String(parts[0]), String(parts[1]))
}

private func renderGenShell(ip: String, port: String, shellType: String, initialFilter: String?) -> (
    ui: ExtensionUI, commandMap: [String: String]
) {
    let commands = ShellTemplates.commands(for: shellType, ip: ip, port: port)
    var map: [String: String] = [:]
    var items: [ExtensionUI.List.Item] = []

    for (index, cmd) in commands.enumerated() {
        let itemID = "shell-\(index)"
        let copyID = "copy:\(itemID)"
        let pasteID = "paste:\(itemID)"
        map[copyID] = cmd
        map[pasteID] = cmd
        items.append(
            ExtensionUI.List.Item(
                id: itemID,
                title: cmd,
                image: .symbol("terminal"),
                actions: [
                    ExtensionUI.Action(id: copyID, title: "Copy Command", image: .symbol("doc.on.doc")),
                    ExtensionUI.Action(
                        id: pasteID, title: "Paste Command", image: .symbol("doc.on.clipboard"),
                        shortcut: .init(key: "v", modifiers: [.command, .shift]))
                ]))
    }

    var options = ShellTemplates.categories.map {
        ExtensionUI.Filter.Option(id: $0.name, title: $0.name)
    }
    options.append(ExtensionUI.Filter.Option(id: "All", title: "All"))

    let filter = ExtensionUI.Filter(
        title: "Shell Type",
        groups: [ExtensionUI.Filter.Group(title: "Shell Type", options: options)])

    let list = ExtensionUI.List(
        sections: [ExtensionUI.List.Section(title: "\(ip):\(port) · \(shellType)", items: items)],
        handlesSearch: false,
        searchPlaceholder: "Search your favorite commands",
        filter: filter,
        controls: initialFilter.map { ExtensionUI.CollectionControls(initialFilterID: $0) })

    return (.list(list), map)
}

private func runGenShell(host: ExtensionHost, start: ExtensionWire.Start) async {
    let (ip, port) = parseAddress(start.arguments?["address"])
    var shellType = loadSavedShellType(in: start.dataFolder)
    var rendered = renderGenShell(ip: ip, port: port, shellType: shellType, initialFilter: shellType)
    host.render(rendered.ui)

    for await message in host.messages {
        switch message {
        case .event(let event):
            switch event.input {
            case .search(_, let filterID):
                if let filterID, filterID != shellType {
                    shellType = filterID
                    saveShellType(shellType, in: start.dataFolder)
                    rendered = renderGenShell(ip: ip, port: port, shellType: shellType, initialFilter: nil)
                    host.render(rendered.ui)
                }
            case .action(let actionID):
                if actionID.hasPrefix("copy:"), let cmd = rendered.commandMap[actionID] {
                    await host.copy(cmd)
                    await host.showHUD("Copied")
                } else if actionID.hasPrefix("paste:"), let cmd = rendered.commandMap[actionID] {
                    await host.paste(cmd)
                }
            default:
                break
            }
        case .stop:
            return
        default:
            break
        }
    }
}

private func runHandleText(host: ExtensionHost, start: ExtensionWire.Start) async {
    let rawMode = start.arguments?["mode"]?.trimmingCharacters(in: .whitespacesAndNewlines)
    let mode = (rawMode?.isEmpty == false ? rawMode : nil) ?? "go"

    var text = await host.readClipboard() ?? ""
    switch mode {
    case "go":
        text = text.replacingOccurrences(of: "//", with: "")
        text = text.replacingOccurrences(of: "\n", with: "")
    default:
        break
    }
    text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    await host.copy(text)

    let markdown = text.isEmpty ? "*Clipboard was empty*" : "```text\n\(text)\n```"
    let detail = ExtensionUI.Detail(
        markdown: markdown,
        actions: [
            ExtensionUI.Action(id: "copy", title: "Copy Result", image: .symbol("doc.on.doc")),
            ExtensionUI.Action(
                id: "paste", title: "Paste Result", image: .symbol("doc.on.clipboard"),
                shortcut: .init(key: "v", modifiers: [.command, .shift]))
        ],
        metadata: [
            .text(label: "Mode", value: mode),
            .text(label: "Length", value: "\(text.count) chars"),
            .text(label: "Status", value: "Copied to Clipboard")
        ])
    host.render(.detail(detail))

    for await message in host.messages {
        switch message {
        case .event(let event):
            if case .action(let actionID) = event.input {
                if actionID == "copy" {
                    await host.copy(text)
                    await host.showHUD("Copied")
                } else if actionID == "paste" {
                    await host.paste(text)
                }
            }
        case .stop:
            return
        default:
            break
        }
    }
}

let host = ExtensionHost()
if let start = await host.waitForStart() {
    switch start.command {
    case "gen-shell":
        await runGenShell(host: host, start: start)
    case "handle-text":
        await runHandleText(host: host, start: start)
    default:
        host.finish(hud: "Unknown command: \(start.command)")
    }
}
