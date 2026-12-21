/// The built-in checks. A configuration's `checks` overrides their cadence; `commands` add its own.
public enum CheckID {
    // The Linux and macOS checks are declared in parallel on purpose: one stable id per check and OS.
    // @dl:disable near-clone
    /// Formatters, linters and the g-cqd analyzers, on Linux: they read source and need no build.
    public static let quality = "quality"
    public static let linuxDebug = "linux-debug"
    public static let linuxRelease = "linux-release"
    public static let linuxAddress = "linux-address"
    public static let linuxThread = "linux-thread"
    /// The macOS tests, with coverage.
    public static let macOSDebug = "macos-debug"
    public static let macOSRelease = "macos-release"
    public static let macOSAddress = "macos-address"
    public static let macOSThread = "macos-thread"
    // @dl:enable near-clone
    /// A build and test with none of `swift.environment`: what a consumer of the package gets.
    public static let consumer = "consumer"
    /// Every `platforms` entry, one after the other on one runner.
    public static let platforms = "platforms"
    public static let documentation = "documentation"
    /// The release archives of `release.executables`, one per OS.
    public static let archiveLinux = "archive-linux"
    public static let archiveMacOS = "archive-macos"
    /// In `localChecks`: this machine's debug tests.
    public static let hostDebug = "debug"
    /// Published security advisories against the pinned dependencies (``Advisories``): a job of its own, on every trigger.
    public static let advisories = "advisories"
    /// The latest published release's Linux archives against vulnerability databases, the runtime libraries they
    /// bundle included (``RuntimeInventory``): a job of its own, nightly and on a manual run, for projects that release.
    public static let artifacts = "artifacts"

    /// `localChecks` for this machine: `debug` becomes its debug check, and a command attached to a check in the list
    /// is left out (it runs with that check already).
    public static func local(_ checks: [String], commands: [Configuration.Command] = []) -> [String] {
        #if os(macOS)
            let host = macOSDebug
        #else
            let host = linuxDebug
        #endif
        let ids = checks.map { $0 == hostDebug ? host : $0 }
        return ids.filter { id in
            guard let command = commands.first(where: { $0.id == id }) else { return true }
            let hosts = command.before + (command.after.map { [$0] } ?? [])
            return !hosts.contains(where: ids.contains)
        }
    }

    /// Stable CLI/configuration IDs are separate from the human-readable Actions vocabulary.
    public static func title(for id: String) -> String {
        switch id {
            case quality: "Quality · Format & Analyze"
            case linuxDebug, macOSDebug: "Tests · Debug"
            case linuxRelease, macOSRelease: "Tests · Release"
            case linuxAddress, macOSAddress: "Sanitizers · Address"
            case linuxThread, macOSThread: "Sanitizers · Thread"
            case consumer: "Compatibility · Consumer"
            case platforms: "Compatibility · Apple Platforms"
            case documentation: "Documentation · Build & Validate"
            case archiveLinux, archiveMacOS: "Packaging · Executables"
            case advisories: "Security · Advisories"
            case artifacts: "Security · Release Artifacts"
            default: id
        }
    }
}

/// A built-in check: where it runs, when by default, and for which projects.
struct Check: Sendable {
    let id: String
    let os: OS
    let cadence: Set<Trigger>
    let applies: @Sendable (Project, Configuration) -> Bool

    // One catalog row per check and OS, kept parallel so each OS's cadence reads side by side.
    // @dl:disable structural-clone
    static let catalog: [Check] = [
        Check(id: CheckID.quality, os: .linux, cadence: Trigger.everyChange) { _, _ in true },
        Check(id: CheckID.linuxDebug, os: .linux, cadence: Trigger.everyChange) { project, _ in project.linux },
        Check(id: CheckID.linuxRelease, os: .linux, cadence: Trigger.everyChange) { project, _ in project.linux },
        Check(id: CheckID.linuxAddress, os: .linux, cadence: Trigger.everyChange) { project, _ in project.linux },
        Check(id: CheckID.linuxThread, os: .linux, cadence: Trigger.heavy) { project, _ in project.linux },
        Check(id: CheckID.consumer, os: .linux, cadence: Trigger.everyChange) { project, configuration in
            project.linux && !configuration.swift.environment.isEmpty
        },
        Check(id: CheckID.macOSDebug, os: .macOS, cadence: Trigger.everyChange) { _, _ in true },
        Check(id: CheckID.macOSRelease, os: .macOS, cadence: Trigger.heavy) { _, _ in true },
        Check(id: CheckID.macOSAddress, os: .macOS, cadence: Trigger.heavy) { _, _ in true },
        Check(id: CheckID.macOSThread, os: .macOS, cadence: Trigger.heavy) { _, _ in true },
        Check(id: CheckID.platforms, os: .macOS, cadence: Trigger.heavy) { _, configuration in
            !configuration.platforms.isEmpty
        },
        Check(id: CheckID.documentation, os: .macOS, cadence: Trigger.heavy) { _, configuration in
            configuration.documentation != nil
        },
        Check(id: CheckID.archiveLinux, os: .linux, cadence: [.tag, .dispatch]) { project, configuration in
            project.linux && !(configuration.release?.executables.isEmpty ?? true)
        },
        Check(id: CheckID.archiveMacOS, os: .macOS, cadence: [.tag, .dispatch]) { _, configuration in
            !(configuration.release?.executables.isEmpty ?? true)
        }
    ]
    // @dl:enable structural-clone
}

/// One job of a plan: a check on one runner with one toolchain. The workflow turns each into a matrix entry and runs
/// `swift-ci run <id> --swift <swift>` in it.
public struct PlannedJob: Codable, Sendable, Equatable {
    public var id: String
    public var title: String
    public var os: OS
    /// Runner labels.
    public var runner: [String]
    /// The Linux image; empty on macOS.
    public var container: String
    /// The Swift version, or `xcode` for the selected Xcode's toolchain.
    public var swift: String
    /// macOS: install `swift` before the job (it is not the selected Xcode's).
    public var installSwift: Bool
    /// macOS: expose the installed swift.org toolchain via `TOOLCHAINS` for `xcrun` (e.g. mutation testing via litmus).
    public var forXcode: Bool = false
    /// macOS: the Xcode to select; empty keeps the runner's.
    public var xcode: String
    /// A failure is reported but does not fail the run.
    public var advisory: Bool
    /// The prefix of the job's SwiftPM cache key: one per check, OS and toolchain.
    public var cache: String
    /// The job leaves release archives in `.build/swift-ci/dist`, to upload.
    public var archives: Bool
}

/// What a run does, decided once by the `plan` job.
public struct Plan: Codable, Sendable, Equatable {
    public var trigger: Trigger
    public var linux: [PlannedJob]
    public var macOS: [PlannedJob]
    /// Publish a release (a tag of a project with executables).
    public var publish: Bool
    /// Why the run checks nothing, when it does not.
    public var skipped: String?
    /// Look the pinned dependencies up in the published advisories (``Advisories``). On every trigger by default, the
    /// skipped runs too: a scheduled run with no new commit is when a newly published advisory shows.
    public var advisories = false
    /// Scan the latest release's artifacts (``CheckID/artifacts``). Nightly and on a manual run by default, the
    /// skipped runs too: an advisory against a bundled library shows after the release, without a commit.
    public var artifacts = false

    /// The legs on an advisory toolchain, in either list. They run in the same matrix as the others (one job per OS,
    /// so a run without them has no skipped job to show) and continue on error: their failure is reported, the gate
    /// passes.
    public var advisory: [PlannedJob] { (linux + macOS).filter(\.advisory) }
}

/// Decides the jobs of a run from the configuration, the project and the event.
public struct Planner: Sendable {
    public var configuration: Configuration
    public var project: Project

    public init(configuration: Configuration, project: Project) {
        self.configuration = configuration
        self.project = project
    }

    /// The cadence of `check` after the configuration's override.
    ///
    /// When the project already runs on Linux, `macos-release`, `macos-address` and `macos-thread` duplicate the
    /// Linux release, ASan and TSan checks on scarce macOS runners, so their default cadence is empty unless a
    /// configuration explicitly opts them in via `checks`. Projects with `project.linux == false` keep `Trigger.heavy`.
    func cadence(of check: Check) -> Set<Trigger> {
        if let override = configuration.checks[check.id] {
            return Set(override)
        }
        if project.linux,
            check.id == CheckID.macOSRelease || check.id == CheckID.macOSAddress || check.id == CheckID.macOSThread
        {
            return []
        }
        return check.cadence
    }

    /// The plan for `event`.
    /// - Parameters:
    ///   - event: what started the run.
    ///   - changedFiles: the files the change touched; nil when unknown (never skipped then).
    ///   - hoursSinceLastCommit: for the nightly run, the age of the newest commit; nil when unknown.
    /// - Returns: the jobs per OS, whether to publish, or why nothing runs.
    /// - Throws: ``SwiftCIError`` for settings that name no check or clash.
    public func plan(event: Event, changedFiles: [String]?, hoursSinceLastCommit: Double? = nil) throws -> Plan {
        try validate()
        var plan = Plan(trigger: event.trigger, linux: [], macOS: [], publish: false, skipped: nil)
        plan.advisories = (configuration.checks[CheckID.advisories].map(Set.init) ?? Set(Trigger.allCases))
            .contains(event.trigger)
        plan.artifacts =
            !(configuration.release?.executables.isEmpty ?? true)
            && (configuration.checks[CheckID.artifacts].map(Set.init) ?? [.nightly, .dispatch]).contains(event.trigger)
        if [.push, .pullRequest, .mergeQueue].contains(event.trigger), let files = changedFiles, !files.isEmpty {
            let documentation = configuration.documentationOnlyPaths.map(Glob.init)
            if files.allSatisfy({ file in documentation.contains { $0.matches(file) } }) {
                // A command that names the files it checks still runs when they changed (a documentation check).
                let named = configuration.commands.filter {
                    $0.after == nil && $0.before.isEmpty && !$0.paths.isEmpty && $0.cadence.contains(event.trigger)
                        && Self.touches(files, $0.paths)
                }
                for command in named {
                    let planned = jobs(for: command.id, os: command.os)
                    if command.os == .linux { plan.linux += planned } else { plan.macOS += planned }
                }
                if named.isEmpty {
                    plan.skipped = "only documentation changed (\(files.count) file\(files.count == 1 ? "" : "s"))"
                }
                return plan
            }
        }
        if event.trigger == .nightly, let hours = hoursSinceLastCommit,
            let maximum = configuration.scheduledMaxCommitAgeHours, hours > maximum
        {
            plan.skipped = "no recent commit for the scheduled run (newest is \(Int(hours)) h old)"
            return plan
        }

        let checks = Check.catalog.filter {
            $0.applies(project, configuration) && cadence(of: $0).contains(event.trigger)
        }
        let changed = [.push, .pullRequest, .mergeQueue].contains(event.trigger) ? changedFiles : nil
        let commands = configuration.commands.filter {
            $0.after == nil && $0.before.isEmpty && $0.cadence.contains(event.trigger)
                && Self.touches(changed, $0.paths)
        }
        let checkEntries: [(String, OS)] = checks.map { check in
            let os: OS =
                if check.id == CheckID.documentation, project.linux, !project.isXcode {
                    .linux
                } else {
                    check.os
                }
            return (check.id, os)
        }
        for (id, os) in checkEntries + commands.map({ ($0.id, $0.os) }) {
            let planned = jobs(for: id, os: os)
            if os == .linux { plan.linux += planned } else { plan.macOS += planned }
        }
        plan.publish = event.trigger == .tag && !(configuration.release?.executables.isEmpty ?? true)
        return plan
    }

    /// Whether a change touched one of `paths`: always when there are none, or the change is not known.
    static func touches(_ changed: [String]?, _ paths: [String]) -> Bool {
        guard !paths.isEmpty, let changed else { return true }
        let globs = paths.map(Glob.init)
        return changed.contains { file in globs.contains { $0.matches(file) } }
    }

    /// The jobs of one check: one per Swift version when the check is in `swift.matrix`, else on the primary one.
    func jobs(for id: String, os: OS) -> [PlannedJob] {
        let swift = configuration.swift
        let primary = swift.versions[0]
        var versions = [(version: primary, advisory: false)]
        if swift.matrix.contains(id) {
            versions = swift.versions.map { ($0, false) } + swift.advisory.map { ($0, true) }
        }
        return versions.map { entry in
            let version: String
            var install = false
            switch os {
                case .linux:
                    version = entry.version
                case .macOS:
                    if swift.matrix.contains(id) {
                        version = entry.version
                        install = true
                    } else if id == CheckID.platforms {
                        if configuration.platforms.contains(where: \.isSwiftPM), let macOS = swift.macOSVersion {
                            // SwiftPM SDK cross-compilation uses the primary Swift toolchain (so newer
                            // swift-tools-version manifests resolve) paired with Xcode's Apple platform SDKs.
                            version = macOS
                            install = true
                        } else {
                            // xcodebuild for iOS, tvOS, watchOS and visionOS needs the selected Xcode's toolchain: a
                            // swift.org toolchain for macOS has no standard library for them.
                            version = "xcode"
                        }
                    } else if let macOS = swift.macOSVersion {
                        version = macOS
                        install = true
                    } else {
                        version = "xcode"
                    }
            }
            let suffix =
                " · \(os.rawValue == "linux" ? "Linux" : "macOS")"
                + (version == "xcode" ? " · Xcode toolchain" : " · Swift \(version)")
            let title = configuration.commands.first(where: { $0.id == id })?.title ?? CheckID.title(for: id)
            let advisory = entry.advisory ? " · Advisory" : ""
            return PlannedJob(
                id: id,
                title: title + suffix + advisory,
                os: os,
                runner: os == .linux ? configuration.runners.linux : configuration.runners.macOS,
                container: os == .linux ? swift.image(for: version) : "",
                swift: version,
                installSwift: install,
                forXcode: os == .macOS && install
                    && configuration.commands.contains(where: { $0.id == id && $0.mutation != nil }),
                xcode: os == .macOS ? (swift.xcode ?? "") : "",
                advisory: entry.advisory,
                cache: "swift-ci-\(os.rawValue)-\(id)-\(version)",
                archives: id == CheckID.archiveLinux || id == CheckID.archiveMacOS
                    || configuration.commands.contains(where: {
                        $0.archives && ($0.id == id || $0.after == id || $0.before.contains(id))
                    })
            )
        }
    }

    /// Settings that cannot work together.
    func validate() throws {
        let known = Set(Check.catalog.map(\.id))
        for id in configuration.checks.keys
        where !known.contains(id) && id != CheckID.advisories && id != CheckID.artifacts {
            throw SwiftCIError("checks.\(id): no such check (known: \(known.sorted().joined(separator: ", ")))")
        }
        for id in configuration.swift.matrix
        where !known.contains(id) && !configuration.commands.contains(where: { $0.id == id }) {
            throw SwiftCIError("swift.matrix: no check or command '\(id)'")
        }
        let ids = known.union(configuration.commands.map(\.id)).union([CheckID.advisories, CheckID.artifacts])
        for id in configuration.localChecks where id != CheckID.hostDebug && !ids.contains(id) {
            throw SwiftCIError("localChecks: no check or command '\(id)'")
        }
        var seen = known
        for command in configuration.commands where !seen.insert(command.id).inserted {
            throw SwiftCIError("commands: id '\(command.id)' is used twice or names a built-in check")
        }
        for command in configuration.commands {
            let actions = [
                !command.run.isEmpty, command.tla != nil, command.git != nil, command.mutation != nil,
                command.benchmark != nil, command.determinism != nil, command.apiStability != nil,
                command.formal != nil, command.docOptions != nil, command.selfAnalysis != nil
            ]
            .filter { $0 }.count
            guard actions == 1 else {
                throw SwiftCIError(
                    "commands.\(command.id): needs run, tla, git, mutation, benchmark, determinism, apiStability, formal, docOptions or selfAnalysis, exactly one of them"
                )
            }
            if let benchmark = command.benchmark {
                if let problem = benchmark.problem() {
                    throw SwiftCIError("commands.\(command.id).benchmark: \(problem)")
                }
                // Two release builds and their runs: a job of its own.
                guard command.after == nil, command.before.isEmpty else {
                    throw SwiftCIError(
                        "commands.\(command.id).benchmark: a job of its own, neither \"after\" nor \"before\""
                    )
                }
            }
            if !command.paths.isEmpty, command.after != nil || !command.before.isEmpty {
                throw SwiftCIError(
                    "commands.\(command.id).paths: only a command with a job of its own runs by the files changed"
                )
            }
            if let mutation = command.mutation {
                if let problem = mutation.problem() {
                    throw SwiftCIError("commands.\(command.id).mutation: \(problem)")
                }
                // litmus ships for macOS only: a mutation command is a macOS job of its own.
                guard command.os == .macOS, command.after == nil, command.before.isEmpty else {
                    throw SwiftCIError(
                        "commands.\(command.id).mutation: litmus runs on macOS only, in a job of its own: "
                            + "give the command \"os\": \"macOS\", and neither \"after\" nor \"before\""
                    )
                }
            }
            for (index, fixture) in (command.git ?? []).enumerated() {
                if let problem = fixture.problem() {
                    throw SwiftCIError("commands.\(command.id).git[\(index)]: \(problem)")
                }
            }
            if let fixtures = command.git {
                guard !fixtures.isEmpty else { throw SwiftCIError("commands.\(command.id).git: lists no repository") }
                let targets = fixtures.map(\.into)
                guard Set(targets).count == targets.count else {
                    throw SwiftCIError("commands.\(command.id).git: two repositories go into one directory")
                }
            }
            guard command.after == nil || command.before.isEmpty else {
                throw SwiftCIError("commands.\(command.id): before and after cannot be combined")
            }
            let hosts = command.before + (command.after.map { [$0] } ?? [])
            for host in hosts {
                let field = command.after == nil ? "before" : "after"
                guard seen.contains(host), host != command.id else {
                    throw SwiftCIError("commands.\(command.id).\(field): no check or command '\(host)'")
                }
                if configuration.commands.contains(where: { $0.id == host && ($0.after != nil || !$0.before.isEmpty) })
                {
                    throw SwiftCIError("commands.\(command.id).\(field): '\(host)' itself attaches to another check")
                }
            }
        }
    }
}
