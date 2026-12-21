import Foundation

enum ProviderAPI: String, Codable, Sendable, CaseIterable {
    case openAICompletions = "openai-completions"
    case openAIResponses = "openai-responses"
    case anthropicMessages = "anthropic-messages"

    var shortLabel: String {
        switch self {
        case .openAICompletions: "chat"
        case .openAIResponses: "responses"
        case .anthropicMessages: "anthropic"
        }
    }

    var displayTitle: String {
        switch self {
        case .openAICompletions: "OpenAI Chat Completions (most providers)"
        case .openAIResponses: "OpenAI Responses"
        case .anthropicMessages: "Anthropic Messages (Claude)"
        }
    }
}

struct ProviderConfig: Codable, Sendable, Equatable {
    var id: String
    var name: String
    var baseUrl: String
    var apiKey: String
    var models: [String]
    var api: ProviderAPI?

    var effectiveAPI: ProviderAPI { api ?? .openAICompletions }
}

struct ActionConfig: Codable, Sendable, Equatable {
    var id: String
    var name: String
    var prompt: String
    var modelKey: String?
}

struct HistoryEntry: Codable, Sendable, Equatable {
    var id: String
    var timestamp: Double
    var actionName: String
    var providerName: String
    var modelId: String
    var input: String
    var output: String
    var thinking: String?
    var inputTokens: Int?
    var outputTokens: Int?
    var durationMs: Int
    var errorMessage: String?
}

struct ProviderModelCombo: Sendable, Equatable {
    let provider: ProviderConfig
    let modelId: String
    var key: String { "\(provider.id)/\(modelId)" }
}

struct RunResult: Sendable {
    var text: String
    var thinking: String?
    var inputTokens: Int?
    var outputTokens: Int?
    var durationMs: Int
    var errorMessage: String?
}

func makeUID() -> String {
    let ts = String(Int64(Date().timeIntervalSince1970 * 1000), radix: 36)
    let rand = String(UInt32.random(in: 0x100000...0xFFFFFF), radix: 36)
    return "\(ts)-\(rand)"
}

func fillPrompt(_ prompt: String, text: String) -> String {
    if prompt.contains("{{text}}") {
        return prompt.replacingOccurrences(of: "{{text}}", with: text)
    }
    return "\(prompt)\n\n\(text)"
}
