import ExtensionProtocol
import ExtensionRuntime
import Foundation

private struct ActiveRun: Sendable {
    let title: String
    let actionName: String
    let provider: ProviderConfig
    let modelId: String
    let prompt: String
    let input: String
    let recordHistory: Bool
    var status: Status = .running
    var output: String = ""
    var thinking: String = ""
    var error: String?
    var meta: RunResult?

    enum Status: Sendable {
        case running, done, error
    }
}

private struct BrowseState: Sendable {
    let providerID: String
    var isLoading: Bool = true
    var modelIDs: [String] = []
    var error: String?
}

private actor ClipLLMSession {
    let host: ExtensionHost
    let store: ClipLLMStore
    let rootCommand: String

    private var currentScreen: String? = nil
    private var rawClipboardText: String = ""
    private var flattenedClipboardText: String = ""
    private var searchBarInput: String = ""
    private var inputModified: Bool = false
    private var initialClipboardSent: Bool = false
    private var selectedModelKey: String = ""

    private var activeRun: ActiveRun?
    private var activeTask: Task<Void, Never>?
    private var browseState: BrowseState?

    init(host: ExtensionHost, start: ExtensionWire.Start) {
        self.host = host
        self.store = ClipLLMStore(dataFolder: start.dataFolder)
        self.rootCommand = start.command
    }

    func start() async {
        let state = store.load()
        selectedModelKey = state.selectedModelKey ?? ""

        if rootCommand == "ai-clipboard" {
            let clip = await host.readClipboard() ?? ""
            rawClipboardText = clip
            flattenedClipboardText = clip.split(whereSeparator: \.isNewline).joined(separator: " ")
            searchBarInput = flattenedClipboardText
        }

        renderCurrentScreen(isInitial: true)

        for await message in host.messages {
            switch message {
            case .screen(let screen):
                cancelActiveTask()
                host.setScreenToken(screen.token)
                currentScreen = screen.id
                await enterScreen(screen.id)

            case .event(let event):
                await handleEvent(event)

            case .stop:
                cancelActiveTask()
                return

            default:
                break
            }
        }
    }

    private func cancelActiveTask() {
        activeTask?.cancel()
        activeTask = nil
    }

    private var effectiveScreen: String {
        currentScreen ?? rootCommand
    }

    private var effectiveClipboardInput: String {
        inputModified ? searchBarInput : rawClipboardText
    }

    private func enterScreen(_ screenID: String?) async {
        let target = screenID ?? rootCommand
        if target == "result", activeRun != nil {
            startStreamingRun()
            return
        }
        if target.hasPrefix("browse-models:") {
            let providerID = String(target.dropFirst("browse-models:".count))
            startBrowseModels(providerID: providerID)
            return
        }
        renderCurrentScreen(isInitial: false)
    }

    private func renderCurrentScreen(isInitial: Bool) {
        let target = effectiveScreen
        switch target {
        case "ai-clipboard":
            renderAIClipboard(isInitial: isInitial)
        case "manage-actions":
            renderManageActions()
        case "manage-models":
            renderManageModels()
        case "history", "history-list":
            renderHistoryList()
        case "result":
            renderResult()
        default:
            if target.hasPrefix("action-form:") {
                let id = String(target.dropFirst("action-form:".count))
                renderActionForm(actionID: id == "new" ? nil : id)
            } else if target.hasPrefix("provider-form:") {
                let id = String(target.dropFirst("provider-form:".count))
                renderProviderForm(providerID: id == "new" ? nil : id)
            } else if target.hasPrefix("browse-models:") {
                let id = String(target.dropFirst("browse-models:".count))
                renderBrowseModels(providerID: id)
            } else if target.hasPrefix("test-compose:") {
                let id = String(target.dropFirst("test-compose:".count))
                renderTestCompose(providerID: id)
            } else if target.hasPrefix("history-detail:") {
                let id = String(target.dropFirst("history-detail:".count))
                renderHistoryDetail(entryID: id)
            }
        }
    }

    // MARK: - AI Process Clipboard

    private func renderAIClipboard(isInitial: Bool) {
        let state = store.load()
        let combos = store.listCombos(in: state)

        if combos.isEmpty {
            let empty = ExtensionUI.EmptyState(
                kind: .noData,
                title: "No models configured",
                message: "Add an LLM provider first (Base URL, API Key, Model ID).",
                action: ExtensionUI.Action(id: "goto:manage-models", title: "Add Provider", image: .symbol("plus")),
                image: .symbol("info.circle"))
            host.render(.list(ExtensionUI.List(sections: [], emptyState: empty)))
            return
        }

        if state.actions.isEmpty {
            let empty = ExtensionUI.EmptyState(
                kind: .noData,
                title: "No actions configured",
                message: "Create a prompt action first, e.g. 'Translate to English'.",
                action: ExtensionUI.Action(id: "goto:action-form:new", title: "Add Action", image: .symbol("plus")),
                image: .symbol("info.circle"))
            host.render(.list(ExtensionUI.List(sections: [], emptyState: empty)))
            return
        }

        if !selectedModelKey.isEmpty, !combos.contains(where: { $0.key == selectedModelKey }) {
            selectedModelKey = ""
        }

        var groups: [ExtensionUI.Filter.Group] = [
            ExtensionUI.Filter.Group(options: [ExtensionUI.Filter.Option(id: "__default__", title: "Default")])
        ]
        for provider in state.providers where !provider.models.isEmpty {
            let opts = provider.models.map { model in
                ExtensionUI.Filter.Option(id: "\(provider.id)/\(model)", title: model, subtitle: provider.name)
            }
            groups.append(ExtensionUI.Filter.Group(title: provider.name, options: opts))
        }
        let filter = ExtensionUI.Filter(title: "Select Model", groups: groups)

        let items = state.actions.map { action -> ExtensionUI.List.Item in
            let subtitle = action.prompt.count > 60 ? String(action.prompt.prefix(60)) + "…" : action.prompt
            let resolved = store.resolveModel(for: action, selectedKey: selectedModelKey, in: state)
            var rowActions: [ExtensionUI.Action] = [
                ExtensionUI.Action(
                    id: "run:\(action.id)", title: "Run", image: .symbol("play.fill"),
                    shortcut: .init(key: "d", modifiers: [.command])),
                ExtensionUI.Action.submenu(
                    "Run with…", id: "run-with:\(action.id)", image: .symbol("globe"),
                    actions: combos.map { combo in
                        let mark = combo.key == selectedModelKey ? "✓ " : ""
                        return ExtensionUI.Action(
                            id: "run-combo:\(action.id)|\(combo.key)",
                            title: "\(mark)\(combo.provider.name) · \(combo.modelId)")
                    })
            ]
            if !selectedModelKey.isEmpty {
                rowActions.append(
                    ExtensionUI.Action(
                        id: "set-default-selected", title: "Set as Default Model", image: .symbol("star"),
                        shortcut: .init(key: "d", modifiers: [.command, .shift])))
            }
            rowActions.append(
                ExtensionUI.Action(
                    id: "goto:history-list", title: "History", image: .symbol("clock"),
                    shortcut: .init(key: "h", modifiers: [.command, .shift])))
            rowActions.append(
                ExtensionUI.Action.section(
                    "Configuration",
                    actions: [
                        ExtensionUI.Action(
                            id: "goto:manage-models", title: "Manage Models", image: .symbol("globe"),
                            shortcut: .init(key: "m", modifiers: [.command, .shift])),
                        ExtensionUI.Action(
                            id: "goto:manage-actions", title: "Manage Actions", image: .symbol("text.alignleft"),
                            shortcut: .init(key: "a", modifiers: [.command, .shift]))
                    ]))

            let accessories: [ExtensionUI.List.Accessory]? = resolved.map {
                [.text("\($0.provider.name) · \($0.modelId)")]
            }
            return ExtensionUI.List.Item(
                id: action.id,
                title: action.name,
                subtitle: subtitle,
                image: .symbol("text.bubble"),
                accessories: accessories,
                actions: rowActions)
        }

        let controls: ExtensionUI.CollectionControls?
        if isInitial && !initialClipboardSent {
            initialClipboardSent = true
            controls = ExtensionUI.CollectionControls(
                searchText: flattenedClipboardText.isEmpty ? nil : flattenedClipboardText,
                initialFilterID: selectedModelKey.isEmpty ? "__default__" : selectedModelKey)
        } else {
            controls = ExtensionUI.CollectionControls(
                initialFilterID: selectedModelKey.isEmpty ? "__default__" : selectedModelKey)
        }

        let previewLine = effectiveClipboardInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let header: String
        if previewLine.isEmpty {
            header = "Actions · (Clipboard empty — type input in search bar)"
        } else {
            let short = previewLine.count > 48 ? String(previewLine.prefix(48)) + "…" : previewLine
            header = "Input: \(short)"
        }

        let list = ExtensionUI.List(
            sections: [ExtensionUI.List.Section(title: header, items: items)],
            handlesSearch: true,
            searchPlaceholder: "Edit input text…",
            filter: filter,
            controls: controls)
        host.render(.list(list))
    }

    // MARK: - Result Detail (Streaming)

    private func startStreamingRun() {
        guard let run = activeRun else { return }
        cancelActiveTask()
        activeRun?.status = .running
        activeRun?.output = ""
        activeRun?.thinking = ""
        activeRun?.error = nil
        activeRun?.meta = nil
        renderResult()

        let expectedToken = host.screenToken
        activeTask = Task { [weak self] in
            let result = await AIClient.runPrompt(
                provider: run.provider, modelId: run.modelId, prompt: run.prompt
            ) { [weak self] text, thinking in
                await self?.updateStream(text: text, thinking: thinking, expectedToken: expectedToken)
            }
            await self?.finishStream(result: result, expectedToken: expectedToken)
        }
    }

    private func updateStream(text: String, thinking: String, expectedToken: UUID?) {
        guard host.screenToken == expectedToken, activeRun != nil else { return }
        activeRun?.output = text
        activeRun?.thinking = thinking
        renderResult()
    }

    private func finishStream(result: RunResult, expectedToken: UUID?) async {
        guard host.screenToken == expectedToken, var run = activeRun else { return }
        run.meta = result
        if !result.text.isEmpty { run.output = result.text }
        if let th = result.thinking, !th.isEmpty { run.thinking = th }

        if run.recordHistory {
            store.appendHistory(
                HistoryEntry(
                    id: makeUID(),
                    timestamp: Date().timeIntervalSince1970 * 1000,
                    actionName: run.actionName,
                    providerName: run.provider.name,
                    modelId: run.modelId,
                    input: run.input,
                    output: MarkdownHelper.unwrapFullCodeFence(run.output),
                    thinking: run.thinking.isEmpty ? nil : run.thinking,
                    inputTokens: result.inputTokens,
                    outputTokens: result.outputTokens,
                    durationMs: result.durationMs,
                    errorMessage: (result.errorMessage != nil && result.errorMessage != "aborted")
                        ? result.errorMessage : nil))
        }

        if let err = result.errorMessage, err != "aborted" {
            run.error = err
            run.status = .error
            activeRun = run
            renderResult()
            await host.showToast("Request failed: \(err)", style: .failure)
        } else {
            run.status = .done
            activeRun = run
            renderResult()
        }
    }

    private func renderResult() {
        guard let run = activeRun else { return }
        let markdown = MarkdownHelper.resultMarkdown(
            run.output,
            streaming: run.status == .running,
            error: run.status == .error ? run.error : nil,
            thinking: run.thinking.isEmpty ? run.meta?.thinking : run.thinking)

        var metadata: [ExtensionUI.Detail.Metadata] = [
            .text(label: "Action", value: run.actionName),
            .text(label: "Model", value: "\(run.provider.name) · \(run.modelId)")
        ]
        if let inp = run.meta?.inputTokens, let out = run.meta?.outputTokens {
            metadata.append(.tags(label: "Tokens", values: [.init("↑ \(inp)", color: .blue), .init("↓ \(out)", color: .green)]))
        } else {
            metadata.append(.text(label: "Tokens", value: "—"))
        }
        let durText = run.meta.map { String(format: "%.1fs", Double($0.durationMs) / 1000.0) } ?? "—"
        metadata.append(.text(label: "Duration", value: durText))
        metadata.append(.separator)
        let inputPreview = run.input.isEmpty ? "(empty)" : (run.input.count > 80 ? String(run.input.prefix(80)) + "…" : run.input)
        metadata.append(.text(label: "Input", value: inputPreview))

        var actions: [ExtensionUI.Action] = []
        if run.status == .running {
            actions.append(ExtensionUI.Action(id: "run:stop", title: "Stop", image: .symbol("xmark.circle")))
        } else {
            actions.append(
                ExtensionUI.Action(
                    id: "run:rerun", title: "Re-run", image: .symbol("arrow.counterclockwise"),
                    shortcut: .init(key: "r", modifiers: [.command])))
        }
        actions.append(
            ExtensionUI.Action(
                id: "run:copy", title: "Copy Result", image: .symbol("doc.on.doc"),
                shortcut: .init(key: "c", modifiers: [.command])))
        actions.append(
            ExtensionUI.Action(
                id: "run:paste", title: "Paste Result to Frontmost App", image: .symbol("doc.on.clipboard"),
                shortcut: .init(key: "v", modifiers: [.command, .shift])))
        actions.append(
            ExtensionUI.Action(
                id: "run:copy-input", title: "Copy Input", image: .symbol("doc.on.doc"),
                shortcut: .init(key: "c", modifiers: [.command, .shift])))

        host.render(
            .detail(
                ExtensionUI.Detail(
                    markdown: markdown,
                    isLoading: run.status == .running,
                    actions: actions,
                    metadata: metadata)))
    }

    // MARK: - Manage Actions

    private func renderManageActions() {
        let state = store.load()
        let actionItems = state.actions.map { action -> ExtensionUI.List.Item in
            let subtitle = action.prompt.count > 60 ? String(action.prompt.prefix(60)) + "…" : action.prompt
            return ExtensionUI.List.Item(
                id: action.id,
                title: action.name,
                subtitle: subtitle,
                image: .symbol("text.alignleft"),
                actions: [
                    ExtensionUI.Action(id: "goto:action-form:\(action.id)", title: "Edit Action", image: .symbol("pencil")),
                    ExtensionUI.Action(id: "goto:action-form:new", title: "Add Action", image: .symbol("plus")),
                    ExtensionUI.Action(
                        id: "delete-action:\(action.id)", title: "Delete Action", image: .symbol("trash"),
                        shortcut: .init(key: "x", modifiers: [.control]), role: .destructive)
                ])
        }

        let addRow = ExtensionUI.List.Item(
            id: "__add-action__",
            title: "Add Action",
            image: .symbol("plus.circle"),
            actions: [ExtensionUI.Action(id: "goto:action-form:new", title: "Add Action", image: .symbol("plus"))])

        var sections: [ExtensionUI.List.Section] = []
        if !actionItems.isEmpty {
            sections.append(ExtensionUI.List.Section(title: "\(actionItems.count) action(s)", items: actionItems))
        }
        sections.append(ExtensionUI.List.Section(items: [addRow]))

        host.render(.list(ExtensionUI.List(sections: sections, searchPlaceholder: "Search actions…")))
    }

    private func renderActionForm(actionID: String?) {
        let state = store.load()
        let existing = actionID.flatMap { id in state.actions.first(where: { $0.id == id }) }
        let combos = store.listCombos(in: state)

        var modelOptions: [ExtensionUI.Form.Option] = [ExtensionUI.Form.Option(value: "", title: "Default")]
        modelOptions.append(
            contentsOf: combos.map {
                ExtensionUI.Form.Option(value: $0.key, title: "\($0.provider.name) · \($0.modelId)")
            })

        let form = ExtensionUI.Form(
            fields: [
                ExtensionUI.Form.Field(
                    id: "name", title: "Name",
                    kind: .text(value: existing?.name ?? "", placeholder: "e.g. Translate to English")),
                ExtensionUI.Form.Field(
                    id: "prompt", title: "Prompt",
                    kind: .textArea(
                        value: existing?.prompt ?? "",
                        placeholder: "e.g. Translate the following text to English. Output only the translation.\n\n{{text}}"),
                    description: "Use {{text}} as placeholder for clipboard text. If omitted, the text is appended."),
                ExtensionUI.Form.Field(
                    id: "model", title: "Model",
                    kind: .dropdown(options: modelOptions, value: existing?.modelKey ?? ""),
                    description: "Leave as Default to use the global default model")
            ],
            actions: [
                ExtensionUI.Action(
                    id: "save-action:\(existing?.id ?? "new")",
                    title: existing == nil ? "Create Action" : "Save Action",
                    image: .symbol("checkmark"))
            ])
        host.render(.form(form))
    }

    // MARK: - Manage Models

    private func renderManageModels() {
        let state = store.load()
        let providerItems = state.providers.map { provider -> ExtensionUI.List.Item in
            let isDefault = provider.models.contains { state.defaultModelKey == "\(provider.id)/\($0)" }
            var actions: [ExtensionUI.Action] = [
                ExtensionUI.Action(id: "goto:provider-form:\(provider.id)", title: "Edit Provider", image: .symbol("pencil")),
                ExtensionUI.Action(
                    id: "goto:test-compose:\(provider.id)", title: "Send Test Message", image: .symbol("message"),
                    shortcut: .init(key: "t", modifiers: [.command])),
                ExtensionUI.Action(
                    id: "goto:browse-models:\(provider.id)", title: "Browse Available Models", image: .symbol("list.bullet"),
                    shortcut: .init(key: "b", modifiers: [.command]))
            ]
            if !provider.models.isEmpty {
                actions.append(
                    ExtensionUI.Action.submenu(
                        "Set Default Model", id: "default-model-menu:\(provider.id)", image: .symbol("star"),
                        actions: provider.models.map { m in
                            let key = "\(provider.id)/\(m)"
                            return ExtensionUI.Action(
                                id: "set-default:\(key)", title: m,
                                image: .symbol(state.defaultModelKey == key ? "checkmark" : "star"))
                        }))
            }
            actions.append(
                ExtensionUI.Action(
                    id: "delete-provider:\(provider.id)", title: "Delete Provider", image: .symbol("trash"),
                    shortcut: .init(key: "x", modifiers: [.control]), role: .destructive))

            return ExtensionUI.List.Item(
                id: provider.id,
                title: provider.name + (isDefault ? "  ★" : ""),
                subtitle: provider.models.isEmpty ? "(no models)" : provider.models.joined(separator: ", "),
                image: .symbol("globe"),
                accessories: [.tag(provider.effectiveAPI.shortLabel, color: .secondary), .text(provider.baseUrl)],
                actions: actions)
        }

        let addRow = ExtensionUI.List.Item(
            id: "__add-provider__",
            title: "Add Provider",
            image: .symbol("plus.circle"),
            actions: [ExtensionUI.Action(id: "goto:provider-form:new", title: "Add Provider", image: .symbol("plus"))])

        var sections: [ExtensionUI.List.Section] = []
        if !providerItems.isEmpty {
            sections.append(ExtensionUI.List.Section(title: "\(providerItems.count) provider(s)", items: providerItems))
        }
        sections.append(ExtensionUI.List.Section(items: [addRow]))

        host.render(.list(ExtensionUI.List(sections: sections, searchPlaceholder: "Search providers…")))
    }

    private func renderProviderForm(providerID: String?) {
        let state = store.load()
        let existing = providerID.flatMap { id in state.providers.first(where: { $0.id == id }) }
        let apiOptions = ProviderAPI.allCases.map {
            ExtensionUI.Form.Option(value: $0.rawValue, title: $0.displayTitle)
        }
        let keyPlaceholder = (existing?.apiKey.isEmpty == false)
            ? "Saved (leave blank to keep existing key)"
            : "sk-… (leave empty for local servers)"

        let form = ExtensionUI.Form(
            fields: [
                ExtensionUI.Form.Field(
                    id: "name", title: "Name",
                    kind: .text(value: existing?.name ?? "", placeholder: "e.g. OpenAI / DeepSeek / Ollama")),
                ExtensionUI.Form.Field(
                    id: "baseUrl", title: "Base URL",
                    kind: .text(value: existing?.baseUrl ?? "", placeholder: "https://api.openai.com/v1"),
                    description: "OpenAI-compatible or Anthropic endpoint URL"),
                ExtensionUI.Form.Field(
                    id: "api", title: "API Format",
                    kind: .dropdown(options: apiOptions, value: (existing?.effectiveAPI ?? .openAICompletions).rawValue),
                    description: "For Anthropic, Base URL without /v1 (the client appends /v1/messages)."),
                ExtensionUI.Form.Field(
                    id: "apiKey", title: "API Key",
                    kind: .secureText(placeholder: keyPlaceholder)),
                ExtensionUI.Form.Field(
                    id: "models", title: "Models",
                    kind: .textArea(
                        value: existing?.models.joined(separator: "\n") ?? "",
                        placeholder: "One model ID per line (or comma-separated), e.g.\ngpt-4o-mini\nclaude-sonnet-4-6"),
                    description: "You can also browse models from the endpoint after saving (⌘B).")
            ],
            actions: [
                ExtensionUI.Action(
                    id: "save-provider:\(existing?.id ?? "new")",
                    title: existing == nil ? "Create Provider" : "Save Provider",
                    image: .symbol("checkmark"))
            ])
        host.render(.form(form))
    }

    // MARK: - Browse Models

    private func startBrowseModels(providerID: String) {
        let state = store.load()
        guard let provider = state.providers.first(where: { $0.id == providerID }) else { return }
        browseState = BrowseState(providerID: providerID, isLoading: true)
        renderBrowseModels(providerID: providerID)

        let expectedToken = host.screenToken
        activeTask = Task { [weak self] in
            do {
                let ids = try await AIClient.fetchModelIds(provider: provider)
                await self?.finishBrowseModels(providerID: providerID, ids: ids, error: nil, expectedToken: expectedToken)
            } catch {
                await self?.finishBrowseModels(
                    providerID: providerID, ids: [], error: error.localizedDescription, expectedToken: expectedToken)
            }
        }
    }

    private func finishBrowseModels(providerID: String, ids: [String], error: String?, expectedToken: UUID?) {
        guard host.screenToken == expectedToken else { return }
        browseState = BrowseState(providerID: providerID, isLoading: false, modelIDs: ids, error: error)
        renderBrowseModels(providerID: providerID)
    }

    private func renderBrowseModels(providerID: String) {
        let state = store.load()
        let provider = state.providers.first(where: { $0.id == providerID })
        let currentModels = Set(provider?.models ?? [])
        let browse = browseState ?? BrowseState(providerID: providerID)

        if let error = browse.error {
            let empty = ExtensionUI.EmptyState(
                kind: .failure, title: "Failed to list models", message: error,
                image: .symbol("exclamationmark.triangle"))
            host.render(.list(ExtensionUI.List(sections: [], isLoading: false, emptyState: empty)))
            return
        }

        let items = browse.modelIDs.map { modelID -> ExtensionUI.List.Item in
            let added = currentModels.contains(modelID)
            return ExtensionUI.List.Item(
                id: modelID,
                title: modelID,
                image: .symbol(added ? "checkmark.circle.fill" : "cube"),
                accessories: added ? [.tag("Added", color: .green)] : nil,
                actions: [
                    ExtensionUI.Action(
                        id: "browse-toggle:\(providerID)|\(modelID)",
                        title: added ? "Remove Model" : "Add Model",
                        image: .symbol(added ? "minus.circle" : "plus.circle"))
                ])
        }

        let empty = (!browse.isLoading && items.isEmpty)
            ? ExtensionUI.EmptyState(
                kind: .noData, title: "No models returned",
                message: "The endpoint did not return any models.", image: .symbol("info.circle"))
            : nil
        let sectionTitle = provider.map { "Models · \($0.name)" } ?? "Models"
        host.render(
            .list(
                ExtensionUI.List(
                    sections: items.isEmpty ? [] : [ExtensionUI.List.Section(title: sectionTitle, items: items)],
                    isLoading: browse.isLoading,
                    searchPlaceholder: "Filter endpoint models…",
                    emptyState: empty)))
    }

    // MARK: - Test Model Compose

    private func renderTestCompose(providerID: String) {
        let state = store.load()
        guard let provider = state.providers.first(where: { $0.id == providerID }) else { return }
        let options = provider.models.map { ExtensionUI.Form.Option(value: $0, title: $0) }
        let form = ExtensionUI.Form(
            fields: [
                ExtensionUI.Form.Field(
                    id: "model", title: "Model",
                    kind: .dropdown(options: options, value: provider.models.first)),
                ExtensionUI.Form.Field(
                    id: "message", title: "Message",
                    kind: .textArea(value: "Say OK", placeholder: "Message to send"),
                    description: "Sent as a plain user message to verify endpoint, API key, and model.")
            ],
            actions: [
                ExtensionUI.Action(
                    id: "send-test:\(provider.id)", title: "Send Message", image: .symbol("paperplane.fill"))
            ])
        host.render(.form(form))
    }

    // MARK: - History

    private func renderHistoryList() {
        let state = store.load()
        if state.history.isEmpty {
            let empty = ExtensionUI.EmptyState(
                kind: .noData,
                title: "No history yet",
                message: "Run an action from 'AI Process Clipboard' and it will show up here.",
                image: .symbol("clock"))
            host.render(.list(ExtensionUI.List(sections: [], emptyState: empty)))
            return
        }

        var order: [String] = []
        var grouped: [String: [HistoryEntry]] = [:]
        for entry in state.history {
            let label = dayLabel(entry.timestamp)
            if grouped[label] == nil { order.append(label) }
            grouped[label, default: []].append(entry)
        }

        var sections = order.map { day -> ExtensionUI.List.Section in
            let entries = grouped[day] ?? []
            let items = entries.map { entry -> ExtensionUI.List.Item in
                let title = entry.errorMessage.map { "⚠️ \(firstLine($0))" } ?? firstLine(entry.output)
                return ExtensionUI.List.Item(
                    id: entry.id,
                    title: title,
                    subtitle: entry.actionName,
                    image: .symbol(entry.errorMessage == nil ? "text.bubble" : "exclamationmark.triangle"),
                    accessories: [
                        .text("\(entry.providerName) · \(entry.modelId)"),
                        .text(timeLabel(entry.timestamp))
                    ],
                    actions: [
                        ExtensionUI.Action(
                            id: "goto:history-detail:\(entry.id)", title: "View Details", image: .symbol("eye")),
                        ExtensionUI.Action(
                            id: "history-copy:\(entry.id)", title: "Copy Result", image: .symbol("doc.on.doc"),
                            shortcut: .init(key: "c", modifiers: [.command])),
                        ExtensionUI.Action(
                            id: "history-delete:\(entry.id)", title: "Delete Entry", image: .symbol("trash"),
                            shortcut: .init(key: "x", modifiers: [.control]), role: .destructive),
                        ExtensionUI.Action(
                            id: "history-clear", title: "Clear History", image: .symbol("trash"),
                            shortcut: .init(key: "x", modifiers: [.command, .shift]), role: .destructive)
                    ])
            }
            return ExtensionUI.List.Section(title: day, subtitle: "\(entries.count)", items: items)
        }

        sections.append(
            ExtensionUI.List.Section(items: [
                ExtensionUI.List.Item(
                    id: "__clear-history__",
                    title: "Clear History",
                    image: .symbol("trash"),
                    actions: [
                        ExtensionUI.Action(
                            id: "history-clear", title: "Clear History", image: .symbol("trash"), role: .destructive)
                    ])
            ]))

        host.render(.list(ExtensionUI.List(sections: sections, searchPlaceholder: "Search history…")))
    }

    private func renderHistoryDetail(entryID: String) {
        let state = store.load()
        guard let entry = state.history.first(where: { $0.id == entryID }) else {
            host.render(.detail(ExtensionUI.Detail(markdown: "*History entry no longer exists.*")))
            return
        }
        let markdown = entry.errorMessage != nil
            ? MarkdownHelper.resultMarkdown("", error: entry.errorMessage)
            : MarkdownHelper.resultMarkdown(entry.output, thinking: entry.thinking)

        var metadata: [ExtensionUI.Detail.Metadata] = [
            .text(label: "Action", value: entry.actionName),
            .text(label: "Model", value: "\(entry.providerName) · \(entry.modelId)")
        ]
        if let inp = entry.inputTokens, let out = entry.outputTokens {
            metadata.append(.tags(label: "Tokens", values: [.init("↑ \(inp)", color: .blue), .init("↓ \(out)", color: .green)]))
        }
        metadata.append(.text(label: "Duration", value: String(format: "%.1fs", Double(entry.durationMs) / 1000.0)))
        metadata.append(.text(label: "Date", value: fullDateLabel(entry.timestamp)))
        metadata.append(.separator)
        let inputPreview = entry.input.isEmpty ? "(empty)" : (entry.input.count > 120 ? String(entry.input.prefix(120)) + "…" : entry.input)
        metadata.append(.text(label: "Input", value: inputPreview))

        let detail = ExtensionUI.Detail(
            markdown: markdown,
            actions: [
                ExtensionUI.Action(
                    id: "history-copy:\(entry.id)", title: "Copy Result", image: .symbol("doc.on.doc"),
                    shortcut: .init(key: "c", modifiers: [.command])),
                ExtensionUI.Action(
                    id: "history-copy-input:\(entry.id)", title: "Copy Input", image: .symbol("doc.on.doc"),
                    shortcut: .init(key: "c", modifiers: [.command, .shift])),
                ExtensionUI.Action(
                    id: "history-delete-pop:\(entry.id)", title: "Delete Entry", image: .symbol("trash"),
                    role: .destructive)
            ],
            metadata: metadata)
        host.render(.detail(detail))
    }

    // MARK: - Event Handling

    private func handleEvent(_ event: ExtensionWire.Event) async {
        switch event.input {
        case .search(let text, let filterID):
            if effectiveScreen == "ai-clipboard" {
                var needsRender = false
                if text != searchBarInput {
                    searchBarInput = text
                    inputModified = (text != flattenedClipboardText)
                    needsRender = true
                }
                if let filterID {
                    let normalized = (filterID == "__default__") ? "" : filterID
                    if normalized != selectedModelKey {
                        selectedModelKey = normalized
                        _ = store.update { $0.selectedModelKey = normalized.isEmpty ? nil : normalized }
                        needsRender = true
                    }
                }
                if needsRender { renderAIClipboard(isInitial: false) }
            }

        case .action(let actionID):
            await handleAction(actionID)

        case .submit(let actionID, let values):
            await handleFormSubmit(actionID: actionID, values: values, submissionID: event.actionToken ?? UUID())

        default:
            break
        }
    }

    private func handleAction(_ actionID: String) async {
        if actionID.hasPrefix("goto:") {
            let screen = String(actionID.dropFirst("goto:".count))
            await host.navigate(screen: screen)
            return
        }

        if actionID.hasPrefix("run:") {
            let rest = String(actionID.dropFirst("run:".count))
            switch rest {
            case "stop":
                cancelActiveTask()
                activeRun?.status = .done
                renderResult()
            case "rerun":
                startStreamingRun()
            case "copy":
                if let run = activeRun {
                    await host.copy(MarkdownHelper.unwrapFullCodeFence(run.output))
                    await host.showToast("Copied")
                }
            case "paste":
                if let run = activeRun {
                    await host.paste(MarkdownHelper.unwrapFullCodeFence(run.output))
                }
            case "copy-input":
                if let run = activeRun {
                    await host.copy(run.input)
                    await host.showToast("Copied Input")
                }
            default:
                let state = store.load()
                guard let action = state.actions.first(where: { $0.id == rest }),
                    let combo = store.resolveModel(for: action, selectedKey: selectedModelKey, in: state)
                else { return }
                let input = effectiveClipboardInput
                activeRun = ActiveRun(
                    title: action.name,
                    actionName: action.name,
                    provider: combo.provider,
                    modelId: combo.modelId,
                    prompt: fillPrompt(action.prompt, text: input),
                    input: input,
                    recordHistory: true)
                await host.navigate(screen: "result")
            }
            return
        }

        if actionID.hasPrefix("run-combo:") {
            let payload = String(actionID.dropFirst("run-combo:".count))
            let parts = payload.split(separator: "|", maxSplits: 1)
            guard parts.count == 2 else { return }
            let actionKey = String(parts[0])
            let comboKey = String(parts[1])
            let state = store.load()
            guard let action = state.actions.first(where: { $0.id == actionKey }),
                let combo = store.listCombos(in: state).first(where: { $0.key == comboKey })
            else { return }
            let input = effectiveClipboardInput
            activeRun = ActiveRun(
                title: action.name,
                actionName: action.name,
                provider: combo.provider,
                modelId: combo.modelId,
                prompt: fillPrompt(action.prompt, text: input),
                input: input,
                recordHistory: true)
            await host.navigate(screen: "result")
            return
        }

        if actionID == "set-default-selected", !selectedModelKey.isEmpty {
            _ = store.update { $0.defaultModelKey = selectedModelKey }
            await host.showToast("Default model set")
            renderCurrentScreen(isInitial: false)
            return
        }

        if actionID.hasPrefix("set-default:") {
            let key = String(actionID.dropFirst("set-default:".count))
            _ = store.update { $0.defaultModelKey = key }
            await host.showToast("Default model updated")
            renderCurrentScreen(isInitial: false)
            return
        }

        if actionID.hasPrefix("delete-action:") {
            let id = String(actionID.dropFirst("delete-action:".count))
            _ = store.update { $0.actions.removeAll { $0.id == id } }
            await host.showToast("Action deleted")
            renderCurrentScreen(isInitial: false)
            return
        }

        if actionID.hasPrefix("delete-provider:") {
            let id = String(actionID.dropFirst("delete-provider:".count))
            _ = store.update { state in
                state.providers.removeAll { $0.id == id }
                if state.defaultModelKey?.hasPrefix("\(id)/") == true {
                    state.defaultModelKey = state.providers.first.flatMap { p in
                        p.models.first.map { "\(p.id)/\($0)" }
                    }
                }
            }
            await host.showToast("Provider deleted")
            renderCurrentScreen(isInitial: false)
            return
        }

        if actionID.hasPrefix("browse-toggle:") {
            let payload = String(actionID.dropFirst("browse-toggle:".count))
            let parts = payload.split(separator: "|", maxSplits: 1)
            guard parts.count == 2 else { return }
            let providerID = String(parts[0])
            let modelID = String(parts[1])
            var added = false
            _ = store.update { state in
                guard let idx = state.providers.firstIndex(where: { $0.id == providerID }) else { return }
                if let existingIdx = state.providers[idx].models.firstIndex(of: modelID) {
                    state.providers[idx].models.remove(at: existingIdx)
                    added = false
                } else {
                    state.providers[idx].models.append(modelID)
                    added = true
                }
            }
            await host.showToast(added ? "Added model \(modelID)" : "Removed model \(modelID)")
            renderBrowseModels(providerID: providerID)
            return
        }

        if actionID.hasPrefix("history-copy:") {
            let id = String(actionID.dropFirst("history-copy:".count))
            if let entry = store.load().history.first(where: { $0.id == id }) {
                await host.copy(entry.output)
                await host.showToast("Copied")
            }
            return
        }

        if actionID.hasPrefix("history-copy-input:") {
            let id = String(actionID.dropFirst("history-copy-input:".count))
            if let entry = store.load().history.first(where: { $0.id == id }) {
                await host.copy(entry.input)
                await host.showToast("Copied Input")
            }
            return
        }

        if actionID.hasPrefix("history-delete:") {
            let id = String(actionID.dropFirst("history-delete:".count))
            _ = store.update { $0.history.removeAll { $0.id == id } }
            renderCurrentScreen(isInitial: false)
            return
        }

        if actionID.hasPrefix("history-delete-pop:") {
            let id = String(actionID.dropFirst("history-delete-pop:".count))
            _ = store.update { $0.history.removeAll { $0.id == id } }
            await host.popScreen()
            return
        }

        if actionID == "history-clear" {
            let confirmed = await host.confirm(
                title: "Clear History",
                message: "Delete all history entries? This cannot be undone.",
                destructiveLabel: "Clear History")
            if confirmed {
                _ = store.update { $0.history = [] }
                await host.showToast("History cleared")
                renderCurrentScreen(isInitial: false)
            }
            return
        }
    }

    private func handleFormSubmit(
        actionID: String, values: [String: ExtensionUI.Form.Value], submissionID: UUID
    ) async {
        if actionID.hasPrefix("save-action:") {
            let existingID = String(actionID.dropFirst("save-action:".count))
            let name = (values["name"]?.textValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let prompt = values["prompt"]?.textValue ?? ""
            let modelKey = (values["model"]?.textValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

            var fieldErrors: [String: String] = [:]
            if name.isEmpty { fieldErrors["name"] = "Name is required." }
            if prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                fieldErrors["prompt"] = "Prompt is required."
            }
            guard fieldErrors.isEmpty else {
                host.formSubmission(
                    id: submissionID,
                    rejection: ExtensionUI.Form.Rejection(message: "Name and prompt are required.", fieldErrors: fieldErrors))
                return
            }

            let isNew = existingID == "new"
            let next = ActionConfig(
                id: isNew ? makeUID() : existingID,
                name: name,
                prompt: prompt,
                modelKey: modelKey.isEmpty ? nil : modelKey)
            _ = store.update { state in
                if let idx = state.actions.firstIndex(where: { $0.id == next.id }) {
                    state.actions[idx] = next
                } else {
                    state.actions.append(next)
                }
            }
            host.formSubmission(id: submissionID)
            await host.showToast(isNew ? "Action created" : "Action updated")
            await host.popScreen()
            return
        }

        if actionID.hasPrefix("save-provider:") {
            let existingID = String(actionID.dropFirst("save-provider:".count))
            let isNew = existingID == "new"
            let name = (values["name"]?.textValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let baseUrl = (values["baseUrl"]?.textValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let apiRaw = values["api"]?.textValue ?? ProviderAPI.openAICompletions.rawValue
            let api = ProviderAPI(rawValue: apiRaw) ?? .openAICompletions
            let enteredKey = (values["apiKey"]?.textValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let rawModels = values["models"]?.textValue ?? ""

            var seen = Set<String>()
            let models = rawModels
                .components(separatedBy: CharacterSet(charactersIn: "\n,"))
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && seen.insert($0).inserted }

            var fieldErrors: [String: String] = [:]
            if name.isEmpty { fieldErrors["name"] = "Name is required." }
            if baseUrl.isEmpty { fieldErrors["baseUrl"] = "Base URL is required." }
            if models.isEmpty { fieldErrors["models"] = "At least one model ID is required." }
            guard fieldErrors.isEmpty else {
                host.formSubmission(
                    id: submissionID,
                    rejection: ExtensionUI.Form.Rejection(
                        message: "Name, Base URL, and at least one Model ID are required.",
                        fieldErrors: fieldErrors))
                return
            }

            let state = store.load()
            let previousKey = state.providers.first(where: { $0.id == existingID })?.apiKey ?? ""
            let finalKey = (!isNew && enteredKey.isEmpty) ? previousKey : enteredKey
            let next = ProviderConfig(
                id: isNew ? makeUID() : existingID,
                name: name,
                baseUrl: baseUrl,
                apiKey: finalKey,
                models: models,
                api: api)

            _ = store.update { s in
                if let idx = s.providers.firstIndex(where: { $0.id == next.id }) {
                    s.providers[idx] = next
                } else {
                    s.providers.append(next)
                }
                if s.defaultModelKey == nil || s.defaultModelKey?.hasPrefix("\(next.id)/") == true {
                    if let firstModel = next.models.first {
                        s.defaultModelKey = "\(next.id)/\(firstModel)"
                    }
                }
            }
            host.formSubmission(id: submissionID)
            await host.showToast(isNew ? "Provider created" : "Provider updated")
            if isNew {
                await host.navigate(screen: "test-compose:\(next.id)", replacing: true)
            } else {
                await host.popScreen()
            }
            return
        }

        if actionID.hasPrefix("send-test:") {
            let providerID = String(actionID.dropFirst("send-test:".count))
            let state = store.load()
            guard let provider = state.providers.first(where: { $0.id == providerID }) else {
                host.formSubmission(id: submissionID, rejection: .init(message: "Provider not found."))
                return
            }
            let modelId = (values["model"]?.textValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let message = (values["message"]?.textValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !message.isEmpty else {
                host.formSubmission(
                    id: submissionID,
                    rejection: .init(message: "Message is empty.", fieldErrors: ["message": "Enter a test message."]))
                return
            }
            let resolvedModel = modelId.isEmpty ? (provider.models.first ?? "") : modelId
            host.formSubmission(id: submissionID)
            activeRun = ActiveRun(
                title: "Test · \(provider.name)",
                actionName: "Test Message",
                provider: provider,
                modelId: resolvedModel,
                prompt: message,
                input: message,
                recordHistory: false)
            await host.navigate(screen: "result")
            return
        }
    }

    // MARK: - Date Formatting

    private func dayLabel(_ tsMs: Double) -> String {
        let date = Date(timeIntervalSince1970: tsMs / 1000.0)
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "Today" }
        if cal.isDateInYesterday(date) { return "Yesterday" }
        let fmt = DateFormatter()
        fmt.dateStyle = .medium
        fmt.timeStyle = .none
        return fmt.string(from: date)
    }

    private func timeLabel(_ tsMs: Double) -> String {
        let date = Date(timeIntervalSince1970: tsMs / 1000.0)
        let fmt = DateFormatter()
        fmt.dateStyle = .none
        fmt.timeStyle = .short
        return fmt.string(from: date)
    }

    private func fullDateLabel(_ tsMs: Double) -> String {
        let date = Date(timeIntervalSince1970: tsMs / 1000.0)
        let fmt = DateFormatter()
        fmt.dateStyle = .medium
        fmt.timeStyle = .short
        return fmt.string(from: date)
    }

    private func firstLine(_ text: String) -> String {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        if line.isEmpty { return "(empty)" }
        return line.count > 60 ? String(line.prefix(60)) + "…" : line
    }
}

let host = ExtensionHost()
if let start = await host.waitForStart() {
    let session = ClipLLMSession(host: host, start: start)
    await session.start()
}
