public import Foundation

/// The family under one directory (`swift-ci family`): each subdirectory that is a git repository with a `Package.swift`, its
/// manifests and the family packages they pin, read at `origin/main`, the commit a repin starts from.
public struct Family: Sendable {
    /// One repository of the family.
    public struct Member: Sendable, Equatable {
        public let name: String
        public let path: URL
        /// The `Package.swift` files `origin/main` tracks, relative to the repository, a test fixture's left out.
        public let manifests: [String]
        /// What those manifests pin, by package.
        public let pins: [FamilyManifest.Pin]
        /// The repositories beside it that those manifests require by path, as written: `../X` is X's checkout.
        public let siblings: [String]
        /// The package identity SwiftPM compares.
        public var package: String { name.lowercased() }
        /// The packages it requires, by revision or as a sibling.
        public var requires: Set<String> {
            Set(pins.map(\.package) + siblings.map { $0.lowercased() }).subtracting([package])
        }
    }

    public let root: URL
    public let members: [Member]

    public init(root: URL, members: [Member]) {
        self.root = root
        self.members = members
    }

    /// The family under `root`, read with git at each repository's `origin/main`.
    public static func load(root: URL) throws -> Family {
        let names = try memberDirectoryNames(under: root)
        // A checkout of a mirror target is not a member: the mirror is overwritten from its canonical repository, so a
        // commit pushed there is lost (and a pin to it breaks once the mirror moves on).
        let mirrorTargets = FamilyConfig.load(root: root)?.mirrorTargets ?? []
        var members: [Member] = []
        for name in names where !name.hasPrefix(".") {
            let path = root.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: path.appendingPathComponent(".git").path),
                FileManager.default.fileExists(atPath: path.appendingPathComponent("Package.swift").path)
            else { continue }
            // A repository with no `origin/main` (kept local, never published) has nothing to repin from: not a member.
            guard
                let listed = try? Shell.output(
                    ["git", "ls-tree", "-r", "--name-only", "origin/main"],
                    directory: path,
                    quiet: true
                )
            else { continue }
            if !mirrorTargets.isEmpty,
                let remote = try? Shell.output(["git", "remote", "get-url", "origin"], directory: path, quiet: true),
                let repository = FamilyConfig.repository(remote: remote), mirrorTargets.contains(repository)
            {
                continue
            }
            let manifests = listed.split(separator: "\n").map(String.init).filter(isManifest)
            var pins: [FamilyManifest.Pin] = []
            var siblings: [String] = []
            for manifest in manifests {
                let text = try Shell.output(["git", "show", "origin/main:\(manifest)"], directory: path, quiet: true)
                pins += FamilyManifest.pins(in: text)
                if manifest == "Package.swift" { siblings += FamilyManifest.siblings(in: text) }
            }
            // The swift-ci commit a workflow uses is a pin too: a repin that brings the family up to date brings its tools up.
            for file in listed.split(separator: "\n").map(String.init) where isWorkflow(file) {
                let text = try Shell.output(["git", "show", "origin/main:\(file)"], directory: path, quiet: true)
                pins += FamilyManifest.swiftCIRevisions(in: text)
                    .map {
                        FamilyManifest.Pin(owner: "g-cqd", repository: "swift-ci", revision: $0)
                    }
            }
            members.append(Member(name: name, path: path, manifests: manifests, pins: pins, siblings: siblings))
        }
        return Family(root: root, members: members)
    }

    /// The subdirectory names that can be members: when `root` is an umbrella with `.gitmodules`, only the gitlinks
    /// tracked in its index (so leftover untracked clones of renamed repos do not collide with the tracked submodules);
    /// otherwise every non-hidden entry of `root`.
    static func memberDirectoryNames(under root: URL) throws -> [String] {
        if FileManager.default.fileExists(atPath: root.appendingPathComponent(".gitmodules").path),
            let tracked = trackedSubmodules(under: root)
        {
            return tracked.sorted()
        }
        return try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
    }

    /// The top-level submodule paths recorded as mode `160000` in the umbrella's index, or `nil` if `root` is not a
    /// git repository.
    static func trackedSubmodules(under root: URL) -> Set<String>? {
        guard let output = try? Shell.output(["git", "ls-files", "--stage"], directory: root, quiet: true) else {
            return nil
        }
        var paths: Set<String> = []
        for line in output.split(separator: "\n") where line.hasPrefix("160000 ") {
            guard let tab = line.firstIndex(of: "\t") else { continue }
            let path = String(line[line.index(after: tab)...])
            if !path.contains("/") { paths.insert(path) }
        }
        return paths
    }

    /// A workflow a repin rewrites: a YAML file directly under `.github/workflows`.
    static func isWorkflow(_ path: String) -> Bool {
        path.hasPrefix(".github/workflows/") && (path.hasSuffix(".yml") || path.hasSuffix(".yaml"))
    }

    /// A manifest a repin rewrites: `Package.swift` anywhere but in tests and fixtures.
    static func isManifest(_ path: String) -> Bool {
        let parts = path.split(separator: "/")
        return parts.last == "Package.swift" && !parts.contains { $0 == "Tests" || $0 == "Fixtures" }
    }

    /// The member named `package`, in any case.
    public func member(_ package: String) -> Member? { members.first { $0.package == package.lowercased() } }

    /// The members by level: each level's only require members of the levels above it.
    public func levels() -> [[Member]] {
        let known = Set(members.map(\.package))
        var placed: Set<String> = []
        var remaining = members
        var levels: [[Member]] = []
        while !remaining.isEmpty {
            let ready = remaining.filter { $0.requires.intersection(known).isSubset(of: placed) }
            // A cycle cannot be ordered: what is left goes last, as one level, rather than never.
            let level = ready.isEmpty ? remaining : ready
            levels.append(level)
            placed.formUnion(level.map(\.package))
            remaining.removeAll { member in level.contains(member) }
        }
        return levels
    }

    /// The members a change to `changed` forces a pin commit in, in the order they are repinned.
    public func dependents(of changed: Set<String>) -> [Member] {
        var moved = Set(changed.map { $0.lowercased() })
        var order: [Member] = []
        for member in levels().joined() where !moved.contains(member.package) {
            guard !member.requires.isDisjoint(with: moved) else { continue }
            order.append(member)
            moved.insert(member.package)
        }
        return order
    }
}
