import Foundation

struct ClipLLMStore: Sendable {
    struct State: Codable, Sendable {
        var providers: [ProviderConfig] = []
        var actions: [ActionConfig] = []
        var defaultModelKey: String?
        var selectedModelKey: String?
        var history: [HistoryEntry] = []
    }

    static let historyLimit = 100
    let fileURL: URL

    init(dataFolder: URL) {
        fileURL = dataFolder.appending(path: "state.json")
    }

    func load() -> State {
        guard let data = try? Data(contentsOf: fileURL),
            let state = try? JSONDecoder().decode(State.self, from: data)
        else { return State() }
        return state
    }

    func save(_ state: State) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(state) else { return }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }

    func update(_ body: (inout State) -> Void) -> State {
        var state = load()
        body(&state)
        save(state)
        return state
    }

    func listCombos(in state: State) -> [ProviderModelCombo] {
        state.providers.flatMap { provider in
            provider.models.map { ProviderModelCombo(provider: provider, modelId: $0) }
        }
    }

    func resolveModel(for action: ActionConfig, selectedKey: String?, in state: State) -> ProviderModelCombo? {
        let combos = listCombos(in: state)
        guard !combos.isEmpty else { return nil }
        if let selectedKey, !selectedKey.isEmpty, let picked = combos.first(where: { $0.key == selectedKey }) {
            return picked
        }
        let wanted = action.modelKey ?? state.defaultModelKey
        if let wanted, let found = combos.first(where: { $0.key == wanted }) {
            return found
        }
        return combos.first
    }

    func appendHistory(_ entry: HistoryEntry) {
        _ = update { state in
            state.history.insert(entry, at: 0)
            if state.history.count > Self.historyLimit {
                state.history = Array(state.history.prefix(Self.historyLimit))
            }
        }
    }
}
