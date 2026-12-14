/// The family's pins in a manifest or a workflow (`swift-ci family`): the g-cqd and Aemi-Studio packages a `Package.swift` requires
/// by exact revision or semantic version (`from:` / `exact:`), and the swift-ci commit a workflow uses. Read and rewritten as text,
/// so a repin changes only the requirement values.
public enum FamilyManifest {
    /// How a `Package.swift` pins a family dependency.
    public enum PinKind: String, Equatable, Sendable {
        case revision
        case from
        case exact
    }

    /// One package a manifest pins: its repository's name as written, the owner, the requirement kind, and its value.
    public struct Pin: Equatable, Sendable {
        public let owner: String
        public let repository: String
        public let revision: String
        public let kind: PinKind

        /// The repository's name in the case SwiftPM compares identities in.
        public var package: String { repository.lowercased() }

        public init(owner: String, repository: String, revision: String, kind: PinKind = .revision) {
            self.owner = owner
            self.repository = repository
            self.revision = revision
            self.kind = kind
        }
    }

    // Typed Swift 6 Regex literals (computed so no global mutable state under StrictConcurrency, zero NSRegularExpression/ICU).
    private static var edge: Regex<(Substring, Substring, Substring, Substring?, Substring, Substring)> {
        /\.package\(\s*url:\s*"https:\/\/github\.com\/(g-cqd|Aemi-Studio)\/([^\/"]+?)(\.git)?"\s*,\s*(revision|from|exact):\s*"([0-9a-f]{40}|\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?)"/
    }
    private static var helperEdge: Regex<(Substring, Substring, Substring, Substring)> {
        /familyDependency\(\s*"([^\/"]+)"\s*,\s*(from|exact):\s*"(\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?)"/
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

    /// Whether the patterns compiled (always true for compile-time Swift 6 Regex literals).
    public static var expressionsCompile: Bool { true }

    /// The family packages `text`, a `Package.swift`, requires by revision or version (`from:` / `exact:`), in order.
    public static func pins(in text: String) -> [Pin] {
        var result: [Pin] = []
        for match in text.matches(of: edge) {
            let (_, owner, repo, _, rawKind, value) = match.output
            let kind = PinKind(rawValue: String(rawKind)) ?? .revision
            result.append(Pin(owner: String(owner), repository: String(repo), revision: String(value), kind: kind))
        }
        for match in text.matches(of: helperEdge) {
            let (_, repo, rawKind, value) = match.output
            let kind = PinKind(rawValue: String(rawKind)) ?? .from
            result.append(Pin(owner: "g-cqd", repository: String(repo), revision: String(value), kind: kind))
        }
        return result
    }

    /// Whether `value` is a 40-character lowercase hexadecimal Git commit SHA.
    public static func isCommitSHA(_ value: String) -> Bool {
        value.count == 40
            && value.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }
    }

    /// `text` with each pin of a package in `revisions` (by ``Pin/package``) moved to its new value; nothing else changes.
    ///
    /// Type-safe across pin kinds: a 40-char commit SHA only rewrites `revision:` pins, and a SemVer string only rewrites
    /// `from:` / `exact:` pins. Use ``rewritingVersions(_:to:kind:)`` to convert `revision:` pins into SemVer requirements.
    public static func rewriting(_ text: String, to revisions: [String: String]) -> String {
        rewritePins(in: text, lookup: revisions) { full, rawKind, oldValue, nextValue in
            let kind = PinKind(rawValue: String(rawKind)) ?? .revision
            let nextIsSHA = isCommitSHA(nextValue)
            guard (kind == .revision && nextIsSHA) || (kind != .revision && !nextIsSHA) else {
                return String(full)
            }
            return String(full[..<oldValue.startIndex]) + nextValue + String(full[oldValue.endIndex...])
        }
    }

    /// `text` with each pin of a package in `versions` (by ``Pin/package``) rewritten to `kind` (`from:` or `exact:`)
    /// at its SemVer string; nothing else changes.
    public static func rewritingVersions(
        _ text: String,
        to versions: [String: String],
        kind: PinKind = .from
    ) -> String {
        rewritePins(in: text, lookup: versions) { full, oldKind, oldValue, version in
            String(full[..<oldKind.startIndex]) + kind.rawValue
                + String(full[oldKind.endIndex ..< oldValue.startIndex]) + version
                + String(full[oldValue.endIndex...])
        }
    }

    private static func rewritePins(
        in text: String,
        lookup: [String: String],
        transform: (Substring, Substring, Substring, String) -> String
    ) -> String {
        let primary = text.replacing(edge) { match in
            let (full, _, repo, _, oldKind, oldValue) = match.output
            guard let nextValue = lookup[String(repo).lowercased()] else { return String(full) }
            return transform(full, oldKind, oldValue, nextValue)
        }
        return primary.replacing(helperEdge) { match in
            let (full, repo, oldKind, oldValue) = match.output
            guard let nextValue = lookup[String(repo).lowercased()] else { return String(full) }
            return transform(full, oldKind, oldValue, nextValue)
        }
    }

    /// The siblings `text`, a `Package.swift`, requires by path (`.package(path: "../X")`), as written, in order.
    public static func siblings(in text: String) -> [String] {
        text.matches(of: sibling).map { String($0.output.1) }
    }

    /// The swift-ci commits `text`, a workflow, uses.
    public static func swiftCIRevisions(in text: String) -> [String] {
        text.matches(of: workflowUse).map { String($0.output.2) }
    }

    /// `text`, a `Package.resolved` resolved through mirrors to local clones, with each pin whose location is a URL recorded as
    /// `remoteSourceControl` again: SwiftPM writes `localSourceControl` for a mirrored pin and rejects that once the mirrors are gone.
    public static func remoteKinds(in text: String) -> String {
        text.replacing(mirrored) { match in
            "\(match.output.1)remoteSourceControl\(match.output.2)"
        }
    }

    /// `text`, a workflow, using swift-ci at `revision`, with the short commit a comment after it names updated too.
    public static func rewritingSwiftCI(_ text: String, to revision: String) -> String {
        text.replacing(workflowUse) { match in
            let (_, prefix, _, comment, _) = match.output
            guard let comment else { return "\(prefix)\(revision)" }
            return "\(prefix)\(revision)\(comment)\(revision.prefix(7))"
        }
    }
}
