import Foundation
import Testing

@testable import SwiftCIKit

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

struct CachePruneTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let main = "refs/heads/main"
    static let manifest = String(repeating: "a", count: 64)
    static let otherManifest = String(repeating: "b", count: 64)

    static func key(_ commit: Character, name: String = "swift-ci-linux-linux-debug-6.4.1", hash: String = manifest)
        -> String
    { "\(name)-\(hash)-\(String(repeating: commit, count: 40))" }

    static func entry(
        _ id: Int,
        _ key: String,
        ref: String = main,
        idleDays: Double = 0
    ) -> CachePrune.Entry {
        .init(id: id, key: key, ref: ref, lastAccessed: now.addingTimeInterval(-idleDays * 86_400), bytes: 1)
    }

    static func superseded(by keep: String, _ entries: [CachePrune.Entry], staleDays: Int = 7) -> [Int] {
        CachePrune.superseded(
            by: keep,
            among: entries,
            prefix: "swift-ci-linux-linux-debug-6.4.1-",
            ref: main,
            staleDays: staleDays,
            now: now
        )
        .map(\.id)
    }

    @Test
    func `the family of a key drops the commit, or the hash of swift-ci's source`() {
        #expect(CachePrune.family(of: Self.key("c", name: "a")) == "a-\(Self.manifest)")
        #expect(CachePrune.family(of: "swift-ci-cli-Linux-X64-0123456789abcdef") == "swift-ci-cli-Linux-X64")
        #expect(CachePrune.family(of: "no-hash-here") == "no-hash-here")
    }

    @Test
    func `an older commit of the same name and manifests is replaced`() {
        let kept = Self.key("c")
        let older = [Self.entry(1, Self.key("d")), Self.entry(2, Self.key("e")), Self.entry(3, kept)]
        #expect(Self.superseded(by: kept, older) == [1, 2])
    }

    @Test
    func `an entry of other manifests that was read lately stays, so two packages can share a name`() {
        let kept = Self.key("c")
        let sibling = Self.entry(1, Self.key("d", hash: Self.otherManifest))
        #expect(Self.superseded(by: kept, [sibling]).isEmpty)
    }

    @Test
    func `an entry of other manifests that nobody read for a week goes`() {
        let kept = Self.key("c")
        let idle = Self.entry(1, Self.key("d", hash: Self.otherManifest), idleDays: 8)
        let lately = Self.entry(2, Self.key("e", hash: Self.otherManifest), idleDays: 6)
        #expect(Self.superseded(by: kept, [idle, lately]) == [1])
    }

    @Test
    func `another ref and another name are left alone`() {
        let kept = Self.key("c")
        let elsewhere = Self.entry(1, Self.key("d"), ref: "refs/pull/3/merge", idleDays: 30)
        let renamed = Self.entry(2, Self.key("d", name: "swift-ci-linux-linux-release-6.4.1"), idleDays: 30)
        #expect(Self.superseded(by: kept, [elsewhere, renamed]).isEmpty)
    }

    @Test
    func `the key kept is never deleted, however long unread`() {
        let kept = Self.key("c")
        #expect(Self.superseded(by: kept, [Self.entry(1, kept, idleDays: 90)]).isEmpty)
    }

    /// Records what the pruner asks GitHub and answers from a table.
    final class Server: @unchecked Sendable {
        var requests: [String] = []
        var listing: [[String: Any]]
        var listStatus = 200
        var deleteStatus = 204

        init(_ listing: [[String: Any]]) { self.listing = listing }

        func handle(_ request: URLRequest) throws -> (status: Int, data: Data) {
            let url = request.url!
            requests.append("\(request.httpMethod ?? "GET") \(url.path)\(url.query.map { "?\($0)" } ?? "")")
            if request.httpMethod == "DELETE" { return (deleteStatus, Data()) }
            let page =
                Int(
                    URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "page" }?
                        .value ?? "1"
                ) ?? 1
            let slice = Array(listing.dropFirst((page - 1) * 100).prefix(100))
            return (listStatus, try JSONSerialization.data(withJSONObject: ["actions_caches": slice]))
        }
    }

    static func json(_ id: Int, _ key: String, ref: String = main, accessed: String = "2026-11-29T17:17:35.000000000Z")
        -> [String: Any]
    { ["id": id, "key": key, "ref": ref, "last_accessed_at": accessed, "size_in_bytes": 5] }

    static func pruner(_ server: Server) -> CachePrune {
        CachePrune(repository: "g-cqd/ask", token: "t") { try server.handle($0) }
    }

    @Test
    func `pruning deletes the replaced entries through the API and nothing else`() throws {
        let server = Server([
            Self.json(10, Self.key("d")), Self.json(11, Self.key("c")), Self.json(12, Self.key("e"))
        ])
        let deleted = try Self.pruner(server)
            .prune(
                prefix: "swift-ci-linux-linux-debug-6.4.1-",
                keep: Self.key("c"),
                ref: Self.main,
                now: Date(timeIntervalSince1970: 1_796_000_000)
            )
        #expect(deleted.map(\.id) == [10, 12])
        #expect(
            server.requests.filter { $0.hasPrefix("DELETE") } == [
                "DELETE /repos/g-cqd/ask/actions/caches/10", "DELETE /repos/g-cqd/ask/actions/caches/12"
            ]
        )
        #expect(server.requests[0].contains("key=swift-ci-linux-linux-debug-6.4.1-"))
        #expect(server.requests[0].contains("ref=refs%2Fheads%2Fmain"))
    }

    @Test
    func `a listing of more than one page is read to its end`() throws {
        let entries = (1 ... 130)
            .map { Self.json($0, Self.key("d", hash: Self.otherManifest)) }
        let server = Server(entries)
        let deleted = try Self.pruner(server)
            .prune(
                prefix: "swift-ci-linux-linux-debug-6.4.1-",
                keep: Self.key("c"),
                ref: Self.main,
                staleDays: 0,
                now: Date(timeIntervalSince1970: 1_900_000_000)
            )
        #expect(deleted.count == 130)
    }

    @Test
    func `a token without actions write is a refusal to report, not a failure`() {
        let server = Server([])
        server.listStatus = 403
        #expect(throws: CachePrune.Denied.self) {
            try Self.pruner(server).prune(prefix: "p", keep: "k", ref: Self.main)
        }
    }

    @Test
    func `a cache deleted meanwhile is as gone as one deleted here`() throws {
        let server = Server([Self.json(1, Self.key("d"))])
        server.deleteStatus = 404
        let deleted = try Self.pruner(server)
            .prune(
                prefix: "swift-ci-linux-linux-debug-6.4.1-",
                keep: Self.key("c"),
                ref: Self.main,
                now: Date(timeIntervalSince1970: 1_796_000_000)
            )
        #expect(deleted.count == 1)
    }

    @Test
    func `GitHub's timestamps are read with and without a fraction`() {
        #expect(CachePrune.date("2026-11-29T17:17:35.000000000Z") != nil)
        #expect(CachePrune.date("2026-11-29T17:17:35Z") != nil)
        #expect(CachePrune.date("2026-11-29T17:17:35.123Z") != nil)
        #expect(CachePrune.date("yesterday") == nil)
    }
}
