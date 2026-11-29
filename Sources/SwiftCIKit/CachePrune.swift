public import Foundation

#if canImport(FoundationNetworking)
    public import FoundationNetworking
#endif

/// Removes the caches a newer one replaced.
///
/// A cache key ends in the commit that saved it (`<name>-<hash of the manifests>-<sha>`), so a key never matches twice:
/// each push to the default branch saves a new entry, and the one before it is only ever restored as a fallback, once.
/// Left alone, a repository fills its 10 GB with copies of the same build and GitHub evicts the least recently used,
/// which may be the entry another job needs. After saving a key, this deletes the entries of its *family* (the same name
/// and manifests, an older commit) and those no job has read for ``staleDays`` days (a name or a toolchain nobody runs
/// any more); an entry of another family that was read lately stays, since a repository may hold several packages that
/// share a cache name.
///
/// It lists and deletes through GitHub's REST API, which needs a token with `actions: write`. Without it the listing is
/// refused and nothing is deleted: that is ``Denied``, a warning for the caller, never a failed job.
public struct CachePrune: Sendable {
    public struct Entry: Equatable, Sendable {
        public var id: Int
        public var key: String
        public var ref: String
        public var lastAccessed: Date
        public var bytes: Int

        public init(id: Int, key: String, ref: String, lastAccessed: Date, bytes: Int = 0) {
            self.id = id
            self.key = key
            self.ref = ref
            self.lastAccessed = lastAccessed
            self.bytes = bytes
        }
    }

    /// GitHub refused to list or delete caches: the token lacks `actions: write`.
    public struct Denied: Error, CustomStringConvertible {
        public var description: String
    }

    public var repository: String
    public var token: String
    var send: @Sendable (URLRequest) throws -> (status: Int, data: Data)

    public init(repository: String, token: String) {
        self.repository = repository
        self.token = token
        send = HTTP.send
    }

    init(
        repository: String,
        token: String,
        send: @escaping @Sendable (URLRequest) throws -> (status: Int, data: Data)
    ) {
        self.repository = repository
        self.token = token
        self.send = send
    }

    /// `key` without what makes it unique within its name: the trailing 40-digit commit of a cache's key, or the
    /// 16-digit hash of swift-ci's own source in the key of the CLI's cache.
    public static func family(of key: String) -> String {
        for length in [40, 16] {
            let suffix = key.suffix(length + 1)
            if suffix.count == length + 1, suffix.first == "-", suffix.dropFirst().allSatisfy(\.isHexDigit) {
                return String(key.dropLast(length + 1))
            }
        }
        return key
    }

    /// The entries `keep` replaces: on `ref`, named by `prefix`, not `keep` itself, and either of its family or not read
    /// for `staleDays` days.
    public static func superseded(
        by keep: String,
        among entries: [Entry],
        prefix: String,
        ref: String,
        staleDays: Int,
        now: Date
    ) -> [Entry] {
        let family = family(of: keep)
        let cutoff = now.addingTimeInterval(-Double(staleDays) * 86_400)
        return entries.filter {
            $0.ref == ref && $0.key.hasPrefix(prefix) && $0.key != keep
                && (Self.family(of: $0.key) == family || $0.lastAccessed < cutoff)
        }
    }

    /// Deletes what `keep` replaces; returns the entries deleted.
    @discardableResult
    public func prune(
        prefix: String,
        keep: String,
        ref: String,
        staleDays: Int = 7,
        now: Date = Date()
    ) throws -> [Entry] {
        let doomed = Self.superseded(
            by: keep,
            among: try list(prefix: prefix, ref: ref),
            prefix: prefix,
            ref: ref,
            staleDays: staleDays,
            now: now
        )
        for entry in doomed {
            let (status, _) = try request("DELETE", "actions/caches/\(entry.id)")
            // A cache another job deleted meanwhile (404) is as gone as one deleted here.
            guard status == 204 || status == 404 else { throw Self.refusal(status, "delete \(entry.key)") }
        }
        return doomed
    }

    func list(prefix: String, ref: String) throws -> [Entry] {
        var entries: [Entry] = []
        var page = 1
        while true {
            let query = "per_page=100&page=\(page)&key=\(Self.escaped(prefix))&ref=\(Self.escaped(ref))"
            let (status, data) = try request("GET", "actions/caches?\(query)")
            guard status == 200 else { throw Self.refusal(status, "list caches") }
            guard
                let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                let caches = object["actions_caches"] as? [[String: Any]]
            else { throw SwiftCIError("cache prune: GitHub's list of caches is not what it documents") }
            entries += caches.compactMap(Self.entry)
            if caches.count < 100 { return entries }
            page += 1
        }
    }

    private func request(_ method: String, _ path: String) throws -> (status: Int, data: Data) {
        guard let url = URL(string: "https://api.github.com/repos/\(repository)/\(path)") else {
            throw SwiftCIError("cache prune: not a repository: \(repository)")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("swift-ci", forHTTPHeaderField: "User-Agent")
        return try send(request)
    }

    private static func refusal(_ status: Int, _ action: String) -> any Error {
        status == 401 || status == 403 || status == 404
            ? Denied(description: "GitHub refused to \(action) (HTTP \(status)): the token needs actions: write")
            : SwiftCIError("cache prune: could not \(action): HTTP \(status)")
    }

    private static func escaped(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-._~"))) ?? value
    }

    private static func entry(_ object: [String: Any]) -> Entry? {
        guard let id = object["id"] as? Int, let key = object["key"] as? String, let ref = object["ref"] as? String,
            let accessed = (object["last_accessed_at"] as? String).flatMap(date)
        else { return nil }
        return Entry(id: id, key: key, ref: ref, lastAccessed: accessed, bytes: object["size_in_bytes"] as? Int ?? 0)
    }

    /// GitHub writes `2026-11-29T17:17:35.000000000Z`, or without the fraction.
    static func date(_ text: String) -> Date? {
        let plain = ISO8601DateFormatter()
        if let date = plain.date(from: text) { return date }
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: text) { return date }
        // Nine fractional digits are more than the formatter reads.
        guard let dot = text.firstIndex(of: "."), let end = text.lastIndex(of: "Z"), dot < end else { return nil }
        return plain.date(from: String(text[..<dot]) + "Z")
    }
}
