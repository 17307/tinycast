import Foundation

enum MarkdownHelper {
    static func unwrapFullCodeFence(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("```"), trimmed.hasSuffix("```") else { return trimmed }
        guard let firstNewline = trimmed.firstIndex(of: "\n") else { return trimmed }
        let header = trimmed[trimmed.index(trimmed.startIndex, offsetBy: 3)..<firstNewline]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_+#.-"))
        guard header.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return trimmed }
        let bodyStart = trimmed.index(after: firstNewline)
        let bodyEnd = trimmed.index(trimmed.endIndex, offsetBy: -3)
        guard bodyStart <= bodyEnd else { return trimmed }
        let inner = String(trimmed[bodyStart..<bodyEnd])
        guard !inner.contains("```") else { return trimmed }
        return inner.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func thinkingBox(_ thinking: String, streaming: Bool) -> String {
        let cursor = streaming ? " ▍" : ""
        return "---\n\n**Thinking**\n\n```text\n\(thinking)\(cursor)\n```"
    }

    static func resultMarkdown(
        _ raw: String, streaming: Bool = false, error: String? = nil, thinking: String? = nil
    ) -> String {
        if let error {
            return "> ⚠️ \(error)\n\n*The request failed — check Base URL / API Key / Model ID, then re-run.*"
        }
        let body = unwrapFullCodeFence(raw)
        let cleanThinking = thinking?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasThinking = cleanThinking?.isEmpty == false

        if body.isEmpty && streaming {
            return hasThinking ? thinkingBox(cleanThinking!, streaming: true) : "▍"
        }

        var sections: [String] = []
        if !body.isEmpty {
            sections.append(streaming ? "\(body) ▍" : body)
        } else if !hasThinking {
            sections.append("*No output*")
        }
        if hasThinking {
            sections.append(thinkingBox(cleanThinking!, streaming: streaming))
        }
        return sections.joined(separator: "\n\n")
    }
}
