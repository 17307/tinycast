import Foundation

nonisolated struct ExtensionDeveloperLog: Codable, Equatable, Sendable {
    let commandTitle: String
    let output: String
}
