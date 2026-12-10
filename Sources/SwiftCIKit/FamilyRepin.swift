public import Foundation

/// A repin of the family (`swift-ci family repin`, the owner's option A, 2026-11-12): the packages a change forces a pin commit in,
/// level by level. Each level's independent repositories run in parallel (`jobs`), each in a worktree off its `origin/main` beside
/// the person's checkout, which is never touched while it has work of its own: its manifests' pins rewritten, its tracked
/// `Package.resolved` files resolved again against the family's local clones (a mirrors file the run removes), its gate run
/// according to ``Mode``, and a commit made. With `push`, each level's commits are pushed to `origin/main` in parallel before the
/// next level starts, and the umbrella's submodules follow; without, the commits stay on a local `family-repin` branch of each
/// repository, which is option E: the family built at the new revisions before anything is pinned.
public struct FamilyRepin: @unchecked Sendable {
    /// How thoroughly each repinned repository is verified before committing.
    public enum Mode: String, Sendable, CaseIterable {
        /// Rewrite manifests + resolve tracked `Package.resolved` only (relies on each repo's CI for compilation/tests).
        /// Cuts a full-family repin from ~30 minutes to under a minute.
        case fast
        /// Rewrite manifests + resolve locks + incremental `swift build` using `.family-repin-cache` (default).
        case build
        /// Full `swift build` + `.ci/swift-ci run quality` gate on every repinned member.
        case quality
    }

    /// What a repin did to one member.
    public struct Change: Sendable, Equatable {
        public let member: String
        public let revision: String
        public let moved: [String: String]
    }

    public let family: Family
    public var push = false
    /// Verification mode (`fast`, `build`, or `quality`).
    public var mode: Mode = .build
    /// Maximum repositories processed concurrently within each topological level (defaults to 1 unless raised via `--jobs`
    /// or `family.json`, keeping non-Sendable test closures safe by default).
    public var jobs: Int = 1
    /// Optional shared SPM cache directory (`--cache-path`) passed to `swift package resolve` & `swift build`.
    public var cachePath: URL?
    /// Runs a member's gate in its worktree, with the environment given; the default builds it and runs its swift-ci quality.
    public var gate: (URL, Family.Member, [String: String]) throws -> Void = FamilyRepin.defaultGate
    public var log: (String) -> Void = { print($0) }
    /// The branch the commits are made on; with `push` it is deleted once pushed.
    public static let branch = "family-repin"

    public init(family: Family) { self.family = family }

    /// Where `name`'s worktree goes: `.family-repin/name`, where a manifest's `.package(path: "../X")` reaches X's worktree.
    static func worktree(_ name: String, in family: Family) -> URL {
        family.root.appendingPathComponent(".family-repin").appendingPathComponent(name)
    }

    /// Returns the highest plain SemVer tag (`vX.Y.Z` or `X.Y.Z`, stripped of leading `v`) in `directory`, or `nil`.
    public static func latestSemVerTag(in directory: URL) -> String? {
        guard
            let raw = try? Shell.output(
                ["git", "tag", "--sort=-v:refname"],
                directory: directory,
                quiet: true
            )
        else { return nil }
        for line in raw.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let bare = trimmed.hasPrefix("v") ? String(trimmed.dropFirst()) : trimmed
            let parts = bare.split(separator: ".", omittingEmptySubsequences: false)
            if parts.count == 3,
                parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) })
            {
                return bare
            }
        }
        return nil
    }

    /// Repins every member whose pins `bumps` (package to revision or SemVer) and the commits of this run make stale, level by level
    /// (parallelizing independent members inside each level up to `jobs`); returns what it changed in deterministic order.
    public mutating func run(bumps: [String: String]) throws -> [Change] {
        var revisions = Dictionary(uniqueKeysWithValues: bumps.map { ($0.key.lowercased(), $0.value) })
        var versions: [String: String] = [:]
        for (pkg, value) in revisions {
            if !FamilyManifest.isCommitSHA(value) {
                versions[pkg] = value
            } else if let member = family.member(pkg), let tag = Self.latestSemVerTag(in: member.path) {
                versions[pkg] = tag
            }
        }
        if push { try requirePushed(revisions) }
        var changes: [Change] = []

        for level in family.levels() {
            let work: [(member: Family.Member, moved: [String: String])] = level.compactMap { member in
                let moved = member.pins.reduce(into: [String: String]()) { acc, pin in
                    if pin.kind == .revision {
                        if let rev = revisions[pin.package], FamilyManifest.isCommitSHA(rev), rev != pin.revision {
                            acc[pin.package] = rev
                        }
                    } else if let ver = versions[pin.package], ver != pin.revision {
                        acc[pin.package] = ver
                    }
                }
                return moved.isEmpty ? nil : (member, moved)
            }
            guard !work.isEmpty else { continue }

            // Prepare swift-ci source tree once per level if needed (avoids concurrent worktree creation on swift-ci).
            let sharedSwiftCISource: String? =
                if mode != .fast, revisions["swift-ci"] != nil, let swiftCI = family.member("swift-ci") {
                    try sourceTree(of: swiftCI, at: revisions["swift-ci"] ?? "").path
                } else {
                    nil
                }

            let levelRevisions = revisions
            let snapshot = self
            let concurrency = max(1, min(jobs, work.count))

            let levelResults: [(member: Family.Member, moved: [String: String], revision: String)]
            if concurrency == 1 {
                levelResults = try work.map { item in
                    let rev = try snapshot.repin(
                        item.member,
                        moving: item.moved,
                        all: levelRevisions,
                        swiftCISource: sharedSwiftCISource
                    )
                    return (item.member, item.moved, rev)
                }
            } else {
                levelResults = try Self.runParallel(items: work, limit: concurrency) { item in
                    let rev = try snapshot.repin(
                        item.member,
                        moving: item.moved,
                        all: levelRevisions,
                        swiftCISource: sharedSwiftCISource
                    )
                    return (item.member, item.moved, rev)
                }
            }

            for item in levelResults {
                revisions[item.member.package] = item.revision
                changes.append(Change(member: item.member.name, revision: item.revision, moved: item.moved))
            }
        }
        if push {
            if !changes.isEmpty { try updateUmbrella(bumps: bumps, changes: changes) }
            _ = Self.clean(family)
        }
        return changes
    }

    /// Runs `body` over `items` across up to `limit` bounded worker threads, preserving input order and propagating
    /// the first thrown error.
    public static func runParallel<Item: Sendable, Result: Sendable>(
        items: [Item],
        limit: Int,
        body: @escaping @Sendable (Item) throws -> Result
    ) throws -> [Result] {
        guard !items.isEmpty else { return [] }
        let state = LockedBox<(cursor: Int, slots: [Swift.Result<Result, any Error>?])>(
            (0, Array(repeating: nil, count: items.count))
        )
        let workerCount = max(1, min(limit, items.count))
        let group = DispatchGroup()
        let queue = DispatchQueue(label: "swift-ci.family-repin", attributes: .concurrent)

        for _ in 0 ..< workerCount {
            group.enter()
            queue.async {
                defer { group.leave() }
                while true {
                    let index: Int? = state.withLock { box in
                        guard box.cursor < items.count else { return nil }
                        let current = box.cursor
                        box.cursor += 1
                        return current
                    }
                    guard let index else { break }
                    let outcome = Swift.Result { try body(items[index]) }
                    state.withLock { $0.slots[index] = outcome }
                }
            }
        }
        group.wait()

        var output: [Result] = []
        output.reserveCapacity(items.count)
        let completed = state.withLock { $0.slots }
        for slot in completed {
            guard let slot else { throw SwiftCIError("family repin worker terminated without result") }
            output.append(try slot.get())
        }
        return output
    }

    private final class LockedBox<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Value
        init(_ value: Value) { self.value = value }
        func withLock<R>(_ body: (inout Value) -> R) -> R {
            lock.lock()
            defer { lock.unlock() }
            return body(&value)
        }
    }

    /// A pushed run pins only what the remote has.
    private func requirePushed(_ revisions: [String: String]) throws {
        for (package, revision) in revisions where FamilyManifest.isCommitSHA(revision) {
            guard let member = family.member(package) else {
                throw SwiftCIError("no member \(package) in \(family.root.path)")
            }
            let pushed = try? Shell.output(
                ["git", "merge-base", "--is-ancestor", revision, "origin/main"],
                directory: member.path,
                quiet: true
            )
            guard pushed != nil else {
                throw SwiftCIError(
                    "\(member.name) \(revision.prefix(7)) is not on origin/main: push it first, or repin without --push"
                )
            }
        }
    }

    /// One member repinned in a worktree: its new revision.
    private func repin(
        _ member: Family.Member,
        moving moved: [String: String],
        all revisions: [String: String],
        swiftCISource: String?
    ) throws -> String {
        let summary = moved.sorted { $0.key < $1.key }
            .map {
                let label = FamilyManifest.isCommitSHA($0.value) ? String($0.value.prefix(7)) : $0.value
                return "\(family.member($0.key)?.name ?? $0.key) \(label)"
            }
        log("\(member.name): \(summary.joined(separator: ", "))")
        let tree = Self.worktree(member.name, in: family)
        try Shell.run(["git", "fetch", "-q", "origin"], directory: member.path)
        try freshWorktree(tree, of: member, ["-B", Self.branch, tree.path, "origin/main"])
        try checkOutSiblings(of: member, at: revisions)
        try rewrite(tree, member: member, moved: moved)
        let mirrors = try writeMirrors(in: tree, member: member)
        try resolveLocks(tree, member: member)
        var environment: [String: String] = [:]
        switch mode {
            case .fast:
                environment[Self.modeVariable] = Mode.fast.rawValue
                environment[Self.qualityVariable] = "0"
            case .build:
                environment[Self.modeVariable] = Mode.build.rawValue
                environment[Self.qualityVariable] = Self.runsQuality(swiftCIMoved: moved["swift-ci"] != nil) ? "1" : "0"
            case .quality:
                environment[Self.modeVariable] = Mode.quality.rawValue
                environment[Self.qualityVariable] = "1"
        }
        if let cachePath { environment[Self.cachePathVariable] = cachePath.path }
        if let swiftCISource { environment["SWIFT_CI_SOURCE"] = swiftCISource }
        do {
            if mode != .fast {
                try gate(tree, member, environment)
            }
        } catch {
            restoreMirrors(mirrors)
            throw SwiftCIError("\(member.name)'s gate failed in \(tree.path), left for a look: \(error)")
        }
        restoreMirrors(mirrors)
        try recordPinsAsRemote(tree, member: member)
        if case .unreadable(let packages) = try Self.refreshLicenses(in: tree) {
            log(
                "\(member.name): \(Licenses.path) left as it was, no license read for \(packages.joined(separator: ", "))"
            )
        }
        try Shell.run(["git", "add", "-u"], directory: tree)
        // origin/main may already hold these pins (another run, or a push between reading the family and fetching
        // here): nothing to commit, and its head is the revision the dependents need.
        let staged = (try? Shell.run(["git", "diff", "--cached", "--quiet"], directory: tree)) == nil
        if staged {
            try Shell.run(
                ["git", "commit", "-q", "-m", "build: \(summary.joined(separator: ", ")) (swift-ci family repin)"],
                directory: tree
            )
        } else {
            log("\(member.name): origin/main already has these pins")
        }
        let revision = try Shell.output(["git", "rev-parse", "HEAD"], directory: tree)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if push, !staged {
            putAway(tree, of: member)
            try Shell.run(["git", "branch", "-D", "-q", Self.branch], directory: member.path)
            fastForward(member)
        } else if push {
            try Shell.run(["git", "push", "-q", "origin", "HEAD:main"], directory: tree)
            putAway(tree, of: member)
            try Shell.run(["git", "branch", "-D", "-q", Self.branch], directory: member.path)
            fastForward(member)
        }
        return revision
    }

    /// The member's manifests at their new pins, and its workflows at swift-ci's new commit when that moved.
    private func rewrite(_ tree: URL, member: Family.Member, moved: [String: String]) throws {
        for manifest in member.manifests {
            try rewrite(tree.appendingPathComponent(manifest)) { FamilyManifest.rewriting($0, to: moved) }
        }
        guard let swiftCI = moved["swift-ci"] else { return }
        let workflows = tree.appendingPathComponent(".github/workflows")
        for name in (try? FileManager.default.contentsOfDirectory(atPath: workflows.path)) ?? []
        where name.hasSuffix(".yml") || name.hasSuffix(".yaml") {
            try rewrite(workflows.appendingPathComponent(name)) { FamilyManifest.rewritingSwiftCI($0, to: swiftCI) }
        }
    }
}
