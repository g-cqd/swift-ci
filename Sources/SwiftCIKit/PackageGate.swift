public import Foundation
public import ProjectKit

/// Declarative package manifest, layering, dependency-pinning, and declared-import gates in `.ci/action.json`
/// (`quality.package`), backed by `ProjectKit.PackageGraph`.
public struct PackageGateConfig: Codable, Sendable, Equatable {
    /// Target-to-allowed-internal-targets DAG policy (replaces `check-layers.py`).
    public var layers: PackagePolicy.Layering?
    /// Dependency pinning & canonical URL policy (replaces `dependency-pinning.py` and `family-pins.sh`).
    public var pins: PackagePolicy.PinPolicy?
    /// Substrings required in `Package.swift` (replaces `check-manifest-settings.sh`).
    public var requiredSettings: [String] = []
    /// Disjunctive setting groups where at least one entry per group must appear in `Package.swift`.
    public var requireAnySetting: [[String]] = []
    /// Forbidden dependency substrings in `swift package show-dependencies --format flatlist` (e.g. `["swift-nio"]`).
    public var forbiddenDependencies: [String] = []
    /// Pure-Swift check that every `import` in every target is declared in `Package.swift` (replaces `dependency-audit.sh`).
    public var declaredImports = false
    /// Additional system/implicit modules whitelisted for `declaredImports`.
    public var importWhitelist: [String] = []
    /// Verify a throwaway consumer package can depend on this package without unsafe build flags.
    public var downstreamResolution = false

    public init(
        layers: PackagePolicy.Layering? = nil,
        pins: PackagePolicy.PinPolicy? = nil,
        requiredSettings: [String] = [],
        requireAnySetting: [[String]] = [],
        forbiddenDependencies: [String] = [],
        declaredImports: Bool = false,
        importWhitelist: [String] = [],
        downstreamResolution: Bool = false
    ) {
        self.layers = layers
        self.pins = pins
        self.requiredSettings = requiredSettings
        self.requireAnySetting = requireAnySetting
        self.forbiddenDependencies = forbiddenDependencies
        self.declaredImports = declaredImports
        self.importWhitelist = importWhitelist
        self.downstreamResolution = downstreamResolution
    }

    public var isEmpty: Bool {
        layers == nil && pins == nil && requiredSettings.isEmpty && requireAnySetting.isEmpty
            && forbiddenDependencies.isEmpty && !declaredImports && !downstreamResolution
    }

    /// Evaluates all enabled package gates against `root`.
    public func evaluate(in root: URL) throws -> [ProjectDiagnostic] {
        var diagnostics: [ProjectDiagnostic] = []
        let manifestURL = root.appending(path: "Package.swift")
        if !requiredSettings.isEmpty || !requireAnySetting.isEmpty {
            let text = (try? String(contentsOf: manifestURL, encoding: .utf8)) ?? ""
            diagnostics += PackagePolicy.evaluateRequiredSettings(
                manifestText: text,
                required: requiredSettings,
                requireAnyOf: requireAnySetting
            )
        }
        let needsDump = layers != nil || pins != nil || declaredImports
        if needsDump {
            let dump = try PackageDump.load(in: root)
            if let layers { diagnostics += layers.evaluate(against: dump) }
            if let pins { diagnostics += pins.evaluate(against: dump) }
            if declaredImports {
                diagnostics += PackagePolicy.auditDeclaredImports(
                    in: root,
                    dump: dump,
                    whitelist: Set(importWhitelist)
                )
            }
        }
        if !forbiddenDependencies.isEmpty {
            let result = try SubprocessRunner.run(
                "swift",
                arguments: ["package", "show-dependencies", "--format", "flatlist"],
                workingDirectory: root
            )
            diagnostics += PackagePolicy.evaluateForbiddenDependencies(
                flatDependencyOutput: result.stdoutString,
                forbidden: forbiddenDependencies
            )
        }
        if downstreamResolution {
            diagnostics += try checkDownstreamResolution(of: root)
        }
        return diagnostics
    }

    private func checkDownstreamResolution(of root: URL) throws -> [ProjectDiagnostic] {
        let scratch = FileManager.default.temporaryDirectory
            .appending(path: "swift-ci-downstream-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: scratch.appending(path: "Sources/Consumer"),
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: scratch) }

        let dump = try PackageDump.load(in: root)
        let manifest = """
            // swift-tools-version: 6.2
            import PackageDescription
            let package = Package(
                name: "DownstreamSmoke",
                platforms: [.macOS(.v15)],
                dependencies: [.package(path: "\(root.path)")],
                targets: [.target(name: "Consumer")]
            )
            """
        try manifest.write(to: scratch.appending(path: "Package.swift"), atomically: true, encoding: .utf8)
        try "public let smoke = 1\n"
            .write(
                to: scratch.appending(path: "Sources/Consumer/Smoke.swift"),
                atomically: true,
                encoding: .utf8
            )
        let res = try SubprocessRunner.run("swift", arguments: ["package", "resolve"], workingDirectory: scratch)
        guard res.succeeded else {
            return [
                ProjectDiagnostic(
                    ruleID: "downstream-resolution",
                    path: "Package.swift",
                    message:
                        "downstream resolution of '\(dump.name)' failed: \(res.stderrString.trimmingCharacters(in: .whitespacesAndNewlines))"
                )
            ]
        }
        return []
    }
}
