/// The family's pins in a manifest or a workflow (`swift-ci family`): the g-cqd and Aemi-Studio packages a `Package.swift` requires
/// by exact revision, and the swift-ci commit a workflow uses. Read and rewritten as text, so a repin changes only the revisions.
public enum FamilyManifest {
    /// One package a manifest pins: its repository's name as written, the owner, and the revision.
    public struct Pin: Equatable, Sendable {
        public let owner: String
        public let repository: String
        public let revision: String
        /// The repository's name in the case SwiftPM compares identities in.
        public var package: String { repository.lowercased() }
    }

    // Typed Swift 6 Regex literals (computed so no global mutable state under StrictConcurrency, zero NSRegularExpression/ICU).
    private static var edge: Regex<(Substring, Substring, Substring, Substring?, Substring)> {
        /\.package\(\s*url:\s*"https:\/\/github\.com\/(g-cqd|Aemi-Studio)\/([^\/"]+?)(\.git)?"\s*,\s*revision:\s*"([0-9a-f]{40})"/
    }
    private static var sibling: Regex<(Substring, Substring)> {
        /\.package\(\s*path:\s*"\.\.\/([^\/"]+)\/?"/
    }
    private static var mirrored: Regex<(Substring, Substring, Substring)> {
        /("kind"\s*:\s*")localSourceControl("\s*,\s*"location"\s*:\s*"(?:https?:\/\/|ssh:\/\/|git@))/
    }
    private static var workflowUse: Regex<(Substring, Substring, Substring, Substring?, Substring?)> {
        /(g-cqd\/swift-ci(?:\/[^@\s"']*)?@)([0-9a-f]{40})(?:(\s*#\s*swift-ci\s+)([0-9a-f]{7,40}))?/
    }

    /// The family packages `text`, a `Package.swift`, requires by exact revision, in order.
    public static func pins(in text: String) -> [Pin] {
        text.matches(of: edge)
            .map { match in
                Pin(owner: String(match.output.1), repository: String(match.output.2), revision: String(match.output.4))
            }
    }

    /// The siblings `text`, a `Package.swift`, requires by path (`.package(path: "../X")`), as written, in order.
    public static func siblings(in text: String) -> [String] {
        text.matches(of: sibling).map { String($0.output.1) }
    }

    /// `text` with each pin of a package in `revisions` (by ``Pin/package``) moved to its new revision; nothing else changes.
    public static func rewriting(_ text: String, to revisions: [String: String]) -> String {
        var changes: [(Range<String.Index>, String)] = []
        for match in text.matches(of: edge) {
            if let revision = revisions[String(match.output.2).lowercased()] {
                changes.append((match.output.4.startIndex ..< match.output.4.endIndex, revision))
            }
        }
        return apply(changes, to: text)
    }

    /// `text`, a `Package.resolved` resolved through mirrors to local clones, with each pin whose location is a URL recorded as
    /// `remoteSourceControl` again: SwiftPM writes `localSourceControl` for a mirrored pin and rejects that once the mirrors are gone.
    public static func remoteKinds(in text: String) -> String {
        text.replacing(mirrored) { match in
            "\(match.output.1)remoteSourceControl\(match.output.2)"
        }
    }

    /// The swift-ci commits `text`, a workflow, uses.
    public static func swiftCIRevisions(in text: String) -> [String] {
        text.matches(of: workflowUse).map { String($0.output.2) }
    }

    /// `text`, a workflow, using swift-ci at `revision`, with the short commit a comment after it names updated too.
    public static func rewritingSwiftCI(_ text: String, to revision: String) -> String {
        var changes: [(Range<String.Index>, String)] = []
        for match in text.matches(of: workflowUse) {
            changes.append((match.output.2.startIndex ..< match.output.2.endIndex, revision))
            if let commentSha = match.output.4 {
                changes.append((commentSha.startIndex ..< commentSha.endIndex, String(revision.prefix(7))))
            }
        }
        return apply(changes, to: text)
    }

    /// Whether the patterns compiled (always true for compile-time Swift 6 Regex literals).
    public static var expressionsCompile: Bool { true }

    private static func apply(_ changes: [(Range<String.Index>, String)], to text: String) -> String {
        var result = text
        for (range, replacement) in changes.sorted(by: { $0.0.lowerBound > $1.0.lowerBound }) {
            result.replaceSubrange(range, with: replacement)
        }
        return result
    }
}
