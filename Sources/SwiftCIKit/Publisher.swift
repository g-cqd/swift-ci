public import Foundation

/// Publishes a tag: the archives both OS jobs made, an artifact bundle per executable, and the release note with its
/// Archives section filled. Refuses to publish without a macOS archive of each executable, or with an archive whose
/// `.sha256` does not match.
public struct Publisher {
    public var root: URL
    public var assets: URL
    public var tag: String
    public var configuration: Configuration
    public var dryRun: Bool

    public init(root: URL, assets: URL, tag: String, configuration: Configuration, dryRun: Bool = false) {
        self.root = root
        self.assets = assets
        self.tag = tag
        self.configuration = configuration
        self.dryRun = dryRun
    }

    public func publish(repository: String) throws {
        guard let release = configuration.release, !release.executables.isEmpty else {
            throw SwiftCIError("no release.executables to publish")
        }
        let files = FileManager.default
        // Only this tag's archives are published: one of another version (a stale build output) is refused, not
        // uploaded beside them, bundled, or inventoried into the SBOM.
        let tagVersion = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let foreign = try Self.foreignArchives(
            in: try files.contentsOfDirectory(atPath: assets.path),
            executables: release.executables,
            version: tagVersion
        )
        guard foreign.isEmpty else {
            throw SwiftCIError("archives of another version than \(tag): \(foreign.joined(separator: ", "))")
        }
        let names = try files.contentsOfDirectory(atPath: assets.path).sorted()
        for name in names where name.hasSuffix(".tar.gz") {
            let expected = try ReleaseNote.assets(in: assets).first { $0.name == name }?.digest
            let actual = try Shell.sha256(of: assets.appendingPathComponent(name))
            guard expected == actual else {
                throw SwiftCIError("\(name): SHA-256 \(actual) is not its .sha256's \(expected ?? "(none)")")
            }
        }
        for executable in release.executables {
            let archives = names.compactMap { name in
                ArtifactBundle.parse(archive: name, tool: executable).map { (name, $0) }
            }
            guard archives.contains(where: { $0.1.platform.hasPrefix("macos-") }) else {
                throw SwiftCIError(
                    "no macOS archive of \(executable): refusing to publish without the primary artifact"
                )
            }
            try bundle(executable, archives: archives)
        }

        let sbomVersion = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let primaryName = release.executables.first ?? root.lastPathComponent
        let sbomName = "\(primaryName)-\(sbomVersion).sbom.cdx.json"
        let sbomURL = assets.appendingPathComponent(sbomName)
        // The licenses of the disclosure (``Licenses``), read from the checkouts when there are any, with the
        // configuration's overrides as the disclosure applies them; and the dependency graph between them.
        var licenses: [String: String] = [:]
        var graph: [String: Set<String>]?
        if Licenses.checkedOut(root: root) || (try? Shell.run(["swift", "package", "resolve"], directory: root)) != nil
        {
            let overrides = configuration.licenses.overrides
            for entry in (try? Licenses.inventory(root: root, overrides: overrides)) ?? []
            where entry.license != "NOASSERTION" {
                licenses[entry.identity] = entry.license
            }
            if let json = try? Shell.output(
                ["swift", "package", "show-dependencies", "--format", "json"],
                directory: root,
                quiet: true
            ),
                let tree = try? JSONDecoder().decode(SBOM.DependencyNode.self, from: Data(json.utf8))
            {
                graph = tree.edges()
            }
        }
        // The runtime libraries each Linux archive bundles, as its archive job recorded them.
        let runtime = names.filter { $0.hasSuffix(".runtime.json") }
            .compactMap {
                try? JSONDecoder()
                    .decode(RuntimeInventory.self, from: Data(contentsOf: assets.appendingPathComponent($0)))
            }
        let sbomData = try SBOM.generate(
            name: primaryName,
            version: sbomVersion,
            packageResolved: root.appendingPathComponent("Package.resolved"),
            licenses: licenses,
            graph: graph,
            runtime: runtime
        )
        try sbomData.write(to: sbomURL, options: .atomic)
        let sbomDigest = try Shell.sha256(of: sbomURL)
        try "\(sbomDigest)  \(sbomName)\n"
            .write(to: assets.appendingPathComponent(sbomName + ".sha256"), atomically: true, encoding: .utf8)

        let notePath = release.notes.replacingOccurrences(of: "{tag}", with: tag)
        let noteURL = root.appendingPathComponent(notePath)
        guard files.fileExists(atPath: noteURL.path) else {
            throw SwiftCIError("no release note at \(notePath): write it with the fixed sections before tagging")
        }
        let filled: String
        switch ReleaseNote.fill(
            try String(contentsOf: noteURL, encoding: .utf8),
            assets: try ReleaseNote.assets(in: assets),
            style: release.noteStyle
        ) {
            case .success(let text): filled = text
            case .failure(let problems): throw SwiftCIError("release note \(notePath):\n\(problems)")
        }
        let filledURL = assets.appendingPathComponent("release-note.md")
        try filled.write(to: filledURL, atomically: true, encoding: .utf8)
        print(filled)

        let uploads = try files.contentsOfDirectory(atPath: assets.path).sorted()
            .filter {
                $0.hasSuffix(".tar.gz") || $0.hasSuffix(".zip") || $0.hasSuffix(".sha256")
                    || $0.hasSuffix(".sbom.cdx.json")
            }
            .map { assets.appendingPathComponent($0).path }
        let exists = (try? Shell.output(["gh", "release", "view", tag, "--repo", repository])) != nil
        var create = ["gh", "release", "create", tag, "--repo", repository, "--notes-file", filledURL.path]
        if tag.contains("-") { create.append("--prerelease") }
        let commands: [[String]] =
            exists
            ? [
                ["gh", "release", "upload", tag, "--repo", repository, "--clobber"] + uploads,
                ["gh", "release", "edit", tag, "--repo", repository, "--notes-file", filledURL.path]
            ]
            : [create + uploads]
        for command in commands {
            if dryRun { print(command.map(ShellCommand.quote).joined(separator: " ")) } else { try Shell.run(command) }
        }
    }

    /// The archives (and their `.sha256` and `.runtime.json`) among `names` of one of `executables` at another version
    /// than `version`.
    static func foreignArchives(in names: [String], executables: [String], version: String) throws -> [String] {
        names.filter { name in
            let archive = name.replacingOccurrences(of: ".sha256", with: "")
                .replacingOccurrences(of: ".runtime.json", with: "")
            return executables.contains { executable in
                guard let parsed = ArtifactBundle.parse(archive: archive, tool: executable) else { return false }
                return parsed.version != version
            }
        }
        .sorted()
    }

    /// `<executable>-<version>.artifactbundle.zip` and its `.sha256`, from the unpacked archives.
    func bundle(_ executable: String, archives: [(String, (version: String, platform: String))]) throws {
        let files = FileManager.default
        guard let version = archives.first?.1.version else { return }
        let bundle = assets.appendingPathComponent("\(executable).artifactbundle")
        try? files.removeItem(at: bundle)
        var variants: [ArtifactBundle.Variant] = []
        for (name, parsed) in archives {
            guard let triple = ArtifactBundle.triple(platform: parsed.platform) else { continue }
            try Shell.run(["tar", "-xzf", name], directory: assets)
            let stem = String(name.dropLast(".tar.gz".count))
            let bin = bundle.appendingPathComponent("\(stem)/bin")
            try files.createDirectory(at: bin, withIntermediateDirectories: true)
            for file in try files.contentsOfDirectory(atPath: assets.appendingPathComponent(stem).path)
            where ArtifactBundle.carries(file, executable: executable) {
                try files.copyItem(
                    at: assets.appendingPathComponent("\(stem)/\(file)"),
                    to: bin.appendingPathComponent(file)
                )
            }
            variants.append(.init(path: "\(stem)/bin/\(executable)", triple: triple))
        }
        try ArtifactBundle.info(tool: executable, version: version, variants: variants)
            .write(to: bundle.appendingPathComponent("info.json"))
        let zip = "\(executable)-\(version).artifactbundle.zip"
        try Shell.run(["zip", "-qr", zip, "\(executable).artifactbundle"], directory: assets)
        let digest = try Shell.sha256(of: assets.appendingPathComponent(zip))
        try "\(digest)  \(zip)\n"
            .write(to: assets.appendingPathComponent(zip + ".sha256"), atomically: true, encoding: .utf8)
    }
}
