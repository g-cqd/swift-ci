public import Foundation

/// Optional declarative manifest (`family.json`) at the root of `AemiFamily`: names canonical repositories,
/// mirrors, exclusions, and default repin settings so `swift-ci family` knows the exact topology without guessing.
public struct FamilyConfig: Codable, Sendable, Equatable {
    public struct Mirror: Codable, Sendable, Equatable {
        /// Canonical `owner/repo` (e.g. `g-cqd/Aemi`).
        public let canonical: String
        /// Read-only push mirror `owner/repo` (e.g. `Aemi-Studio/aemi`).
        public let target: String
        /// Optional breaking-change deadline (`YYYY-MM-DD`).
        public let deadline: String?
    }

    public struct RepoEntry: Codable, Sendable, Equatable {
        public let name: String
        public let owner: String
        public let path: String?
        public let tier: String?
    }

    public var name: String
    public var defaultMode: String?
    public var defaultJobs: Int?
    public var mirrors: [Mirror]?
    public var repositories: [RepoEntry]?

    public static let filename = "family.json"

    /// The `owner/repo` of every read-only mirror target, lowercased.
    public var mirrorTargets: Set<String> { Set((mirrors ?? []).map { $0.target.lowercased() }) }

    /// `owner/repo` of a git remote URL (`https://github.com/o/r(.git)`, `git@github.com:o/r(.git)`), lowercased.
    public static func repository(remote: String) -> String? {
        var text = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasSuffix(".git") { text.removeLast(4) }
        if text.hasSuffix("/") { text.removeLast() }
        let parts = text.split(whereSeparator: { $0 == "/" || $0 == ":" })
        guard parts.count >= 2 else { return nil }
        return "\(parts[parts.count - 2])/\(parts[parts.count - 1])".lowercased()
    }

    public static func load(root: URL) -> FamilyConfig? {
        let url = root.appendingPathComponent(filename)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(FamilyConfig.self, from: data)
    }
}
