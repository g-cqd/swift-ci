import Foundation
import ProjectKit
import SwiftCIKit

let usage = """
    swift-ci: plan, run and check a Swift package's or Xcode project's CI, the same way in CI and on a developer's machine.

      swift-ci init [--ref REF]                write .ci/action.json and the workflow calling swift-ci at REF
      swift-ci bootstrap                       write .ci/swift-ci, which runs the swift-ci commit CI pins
      swift-ci baseline                        accept the analyzers' current findings (.ci/baselines/<tool>.json)
      swift-ci detect                          what the project is, as swift-ci reads it
      swift-ci validate                        check .ci/action.json and the tool lock
      swift-ci options <binary> <docs>...      every option a tool's --help lists is documented, and every option the
                                               docs give the tool exists
      swift-ci licenses [--write]              THIRD_PARTY_LICENSES.md: every resolved package, its pin and the license
                                               its license file states (the quality check fails when the file differs)
      swift-ci dependabot [--write]            the repository's .github/dependabot.yml, from its manifests and
                                               workflows (the quality check fails when the file differs)
      swift-ci run advisories                  every pinned version of every Package.resolved against the published
                                               advisories (its repository's and GitHub's database)
      swift-ci plan [--event E --ref R --base SHA] [--github-output FILE]
                                               the jobs of an event (JSON; GitHub outputs in Actions). E is a GitHub
                                               event name or a trigger: push, pull-request, merge-queue, nightly, tag,
                                               dispatch. In GitHub Actions all three come from the run.
      swift-ci steps <check>                   the steps of a check, without running them
      swift-ci run <check> [--tag T] [--dry-run]
                                               run a check (or a command of .ci/action.json)
      swift-ci local [<check>...] [--dry-run]  quality (with the local-only tools) and this machine's debug tests
      swift-ci publish --assets DIR --tag T --repository OWNER/NAME [--dry-run]
      swift-ci cache prune --prefix P --keep KEY [--stale-days N] [--ref R] [--repository OWNER/NAME]
                                               delete the caches of the branch whose key starts with P and that KEY
                                               replaces (same name and manifests, an older commit, or unread for N
                                               days, 7 by default); needs GITHUB_TOKEN with actions: write, and only
                                               warns without it
      swift-ci release-note NOTE ASSETS        lint a release note against the .sha256 files in ASSETS, print it filled
      swift-ci runtime-sbom --assets DIR --output FILE [--name N] [--release V]
                                               a CycloneDX SBOM of the runtime libraries the Linux archives in DIR
                                               bundle (ICU under its own version), for the release artifact scan
      swift-ci research [--register FILE] [--family DIR] [--strict]
                                               the research register (docs/research.md): every paper the sources, docs
                                               and proofs cite has an entry, and every entry the evidence its status
                                               needs (applied: the code, a test, a challenge, a benchmark and a caller),
                                               in files that exist and contain what the entry quotes; repo:path
                                               references resolve against the family checkouts in DIR; --strict fails
                                               on open entries too
      swift-ci version
      swift-ci family graph                    the family under --root (the umbrella): its repositories by pin level
      swift-ci family clean                    remove what a repin without --push left (worktrees, family-repin branches)
      swift-ci family repin REPO[@REV]... [--all] [--heads] [--push] [--jobs N] [--mode fast|build|quality] [--cache-path DIR]
                                               repin what a change to REPO forces, level by level (in parallel per
                                               level up to --jobs), each in a worktree beside its checkout; --mode
                                               fast rewrites & resolves locks only (delegating tests to CI), build
                                               (default) compiles incrementally, quality runs the full gate; --push
                                               pushes each level and the umbrella, else commits stay on family-repin

    Options: --root DIR (default: the current directory), --config FILE (default: .ci/action.json).
    """

let version = "0.1.19"

struct Arguments {
    var positional: [String] = []
    var options: [String: String] = [:]
    var flags: Set<String> = []

    init(_ arguments: [String]) throws {
        var index = 0
        let valued: Set<String> = [
            "--root", "--config", "--event", "--ref", "--base", "--github-output", "--tag", "--assets", "--repository",
            "--prefix", "--keep", "--stale-days", "--jobs", "--mode", "--cache-path", "--register", "--family",
            "--output", "--name", "--release", "--dir"
        ]
        while index < arguments.count {
            let argument = arguments[index]
            if valued.contains(argument) {
                guard index + 1 < arguments.count else { throw SwiftCIError("\(argument) needs a value") }
                options[argument] = arguments[index + 1]
                index += 2
            } else if argument.hasPrefix("--") {
                guard
                    "--dry-run --help --push --heads --all --write --strict --adr --no-recursion --no-swift-regex --source-structure --repo-hygiene --fix --next"
                        .split(separator: " ").contains(Substring(argument))
                else {
                    throw SwiftCIError("unknown option \(argument)")
                }
                flags.insert(argument)
                index += 1
            } else {
                positional.append(argument)
                index += 1
            }
        }
    }

    func require(_ option: String) throws -> String {
        guard let value = options[option], !value.isEmpty else { throw SwiftCIError("\(option) is required") }
        return value
    }
}

func json(_ value: some Encodable) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    return String(decoding: try encoder.encode(value), as: UTF8.self)
}

func compact(_ value: some Encodable) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return String(decoding: try encoder.encode(value), as: UTF8.self)
}

/// Appends to a file, creating it.
func append(_ text: String, to path: String) throws {
    if !FileManager.default.fileExists(atPath: path) { _ = FileManager.default.createFile(atPath: path, contents: nil) }
    let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
    defer { try? handle.close() }
    try handle.seekToEnd()
    try handle.write(contentsOf: Data(text.utf8))
}

func main() throws {
    var all = Array(CommandLine.arguments.dropFirst())
    guard let command = all.first, command != "--help", command != "help" else { return print(usage) }
    all.removeFirst()
    let arguments = try Arguments(all)
    // Help never runs anything: a subcommand's --help prints the usage and stops.
    if arguments.flags.contains("--help") { return print(usage) }
    let current = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    let root = URL(fileURLWithPath: arguments.options["--root"] ?? ".", isDirectory: true, relativeTo: current)
        .standardizedFileURL
    let configFile = arguments.options["--config"] ?? CIFolder.configuration
    let dryRun = arguments.flags.contains("--dry-run")

    func context() throws -> (Configuration, Project, ToolLock) {
        let configuration = try Configuration.load(root: root, file: configFile)
        let project = try Project.detect(root: root, configuration: configuration)
        return (configuration, project, try ToolLock.load(root: root, configuration: configuration))
    }
    func fileExists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path)
    }

    switch command {
        case "version", "--version":
            print(version)
        case "family":
            try runFamily(arguments, root: root)
        case "cache":
            try runCache(arguments)
        case "init":
            let configuration = try Configuration.load(root: root, file: configFile)
            let project = try Project.detect(root: root, configuration: configuration, requireSchemes: false)
            var schemes = configuration.project.schemes
            if project.isXcode, schemes.isEmpty, let xcode = project.xcode {
                let flag = project.kind == .xcodeWorkspace ? "-workspace" : "-project"
                let list = try Shell.output(["xcodebuild", "-list", "-json", flag, xcode], directory: root, quiet: true)
                schemes = try Scaffold.schemes(fromXcodebuildList: Data(list.utf8))
            }
            let files = try Scaffold.files(
                project: project,
                schemes: schemes,
                ref: arguments.options["--ref"] ?? "main",
                repository: root.lastPathComponent
            )
            let (written, kept) = try Scaffold.write(files, root: root)
            for path in written { print("wrote \(path)") }
            for path in kept { print("kept \(path) (it exists)") }
            if project.isXcode { print("\(CIFolder.configuration): keep only the schemes CI should build and test") }
        case "baseline":
            let (configuration, project, lock) = try context()
            let folder = root.appendingPathComponent(CIFolder.path + "/baselines")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var executor = Executor(root: root, dryRun: dryRun)
            try executor.run(
                try StepPlanner(configuration: configuration, project: project, lock: lock, root: root.path).baselines()
            )
            print("wrote \(configuration.quality.analyzers.map(CIFolder.baseline(of:)).joined(separator: ", "))")
        case "detect":
            print(try json(try context().1))
        case "hygiene":
            let checkRecursion = arguments.flags.contains("--no-recursion")
            let checkRegex = arguments.flags.contains("--no-swift-regex")
            let checkStructure = arguments.flags.contains("--source-structure")
            let checkHygiene = arguments.flags.contains("--repo-hygiene")
            let checkADR =
                arguments.flags.contains("--adr")
                || (!checkRecursion && !checkRegex && !checkStructure && !checkHygiene)
            let config = HygieneConfig(
                adr: checkADR,
                noRecursion: checkRecursion,
                noSwiftRegex: checkRegex,
                sourceStructure: checkStructure,
                repoHygiene: checkHygiene
            )
            let problems = config.evaluate(in: root)
            for problem in problems { print(problem) }
            exit(problems.isEmpty ? 0 : 1)
        case "research":
            try runResearch(arguments, root: root, current: current)
        case "validate":
            let (configuration, project, lock) = try context()
            _ = try Planner(configuration: configuration, project: project)
                .plan(event: Event(trigger: .dispatch, ref: ""), changedFiles: nil)
            try lock.validate()
            try Scaffold.checkBootstrap(root: root)
            try Scaffold.checkSchedule(root: root, repository: root.lastPathComponent)
            print("ok: \(configFile) and the tool lock are valid (\(project.kind.rawValue))")
        case "dependabot":
            let configuration = try Configuration.load(root: root, file: configFile)
            let top = Dependabot.topLevel(of: root)
            guard
                let contents = configuration.dependabot.contents(
                    files: Dependabot.files(top: top),
                    read: Dependabot.reader(top: top)
                )
            else {
                return print("dependabot: no package manifest or workflow to update")
            }
            guard arguments.flags.contains("--write") else { return print(contents, terminator: "") }
            let url = top.appendingPathComponent(Dependabot.path)
            if (try? String(contentsOf: url, encoding: .utf8)) == contents {
                return print("unchanged \(Dependabot.path)")
            }
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try contents.write(to: url, atomically: true, encoding: .utf8)
            print("wrote \(Dependabot.path)")
        case "options":
            // swift-ci options <binary> <file or directory>...: the help and the documentation name the same options.
            let positional = arguments.positional
            guard positional.count >= 2 else { throw SwiftCIError("usage: swift-ci options <binary> <docs>...") }
            let binary = positional[0]
            let tool = URL(fileURLWithPath: binary).lastPathComponent
            let help = try OptionsCheck.options(of: binary) { try Shell.output([binary] + $0, quiet: true) }
            var files: [(name: String, text: String)] = []
            for path in positional.dropFirst() {
                let url = root.appendingPathComponent(path)
                let paths =
                    path.hasSuffix(".md")
                    ? [url]
                    : ((try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? [])
                        .filter { $0.pathExtension == "md" }
                for file in paths.sorted(by: { $0.path < $1.path }) {
                    files.append((file.lastPathComponent, try String(contentsOf: file, encoding: .utf8)))
                }
            }
            let docs = OptionsCheck.documented(files, tool: tool)
            let found = OptionsCheck.problems(help: help, mentioned: docs.mentioned, given: docs.given)
            for option in found.undocumented { print("\(tool): \(option) is in --help but not in the documentation") }
            for option in found.unknown { print("\(tool): \(option) is documented but not in --help") }
            guard found.undocumented.isEmpty && found.unknown.isEmpty else {
                throw SwiftCIError("options: the documentation and --help of \(tool) differ")
            }
            print("options: the \(help.count) options of \(tool) are documented, and only those")
        case "licenses":
            let configuration = try Configuration.load(root: root, file: configFile)
            let (entries, rendered) = try Licenses.disclosure(root: root, overrides: configuration.licenses.overrides)
            guard arguments.flags.contains("--write") else { return print(rendered, terminator: "") }
            try rendered.write(to: root.appendingPathComponent(Licenses.path), atomically: true, encoding: .utf8)
            let unknown = entries.filter { $0.license == "NOASSERTION" }.map(\.identity)
            print(
                "wrote \(Licenses.path)"
                    + (unknown.isEmpty ? "" : "; no license read for \(unknown.joined(separator: ", "))")
            )
        case "bootstrap":
            try Scaffold.writeBootstrap(root: root)
            print("wrote \(Scaffold.bootstrapPath)")
        case "plan":
            let (configuration, project, _) = try context()
            // CI refuses a local bootstrap that would run a different swift-ci than this one.
            try Scaffold.checkBootstrap(root: root)
            // In GitHub Actions the event, the ref and the base come from the run; elsewhere they are given.
            let github = GitHubContext.current
            guard let name = arguments.options["--event"] ?? github.eventName,
                let ref = arguments.options["--ref"] ?? github.ref
            else { throw SwiftCIError("plan needs --event and --ref (outside GitHub Actions)") }
            let event = try Event.named(name, ref: ref)
            let base = arguments.options["--base"] ?? github.base
            let changed =
                [.push, .pullRequest, .mergeQueue].contains(event.trigger)
                ? Git.changedFiles(root: root, base: base) : nil
            let hours = event.trigger == .nightly ? Git.hoursSinceLastCommit(root: root) : nil
            let plan = try Planner(configuration: configuration, project: project)
                .plan(event: event, changedFiles: changed, hoursSinceLastCommit: hours)
            print(try json(plan))
            // What the change does to the analysis itself (report only): changed check configuration, and
            // suppressions added or removed.
            var drift = CoverageDrift.Report()
            if changed != nil, let base,
                let diff = try? Shell.output(
                    ["git", "diff", "--unified=0", "--no-color", "--no-renames", "--relative", base, "HEAD"],
                    directory: root,
                    quiet: true
                )
            {
                drift = CoverageDrift.report(diff: diff)
                for line in CoverageDrift.lines(drift, inActions: github.eventName != nil) { print(line) }
            }
            if let path = arguments.options["--github-output"] ?? ProcessInfo.processInfo.environment["GITHUB_OUTPUT"] {
                let lines = [
                    "linux=\(try compact(plan.linux))", "macos=\(try compact(plan.macOS))",
                    "has-linux=\(!plan.linux.isEmpty)", "has-macos=\(!plan.macOS.isEmpty)",
                    "publish=\(plan.publish)", "skipped=\(plan.skipped ?? "")", "advisories=\(plan.advisories)",
                    "artifacts=\(plan.artifacts)"
                ]
                try append(lines.joined(separator: "\n") + "\n", to: path)
            }
            if let summary = ProcessInfo.processInfo.environment["GITHUB_STEP_SUMMARY"] {
                var text = "### swift-ci plan (\(plan.trigger.rawValue))\n\n"
                if let skipped = plan.skipped { text += "Nothing to check: \(skipped).\n" }
                for job in plan.linux + plan.macOS { text += "- \(job.title)\n" }
                if plan.publish { text += "- publish the release\n" }
                if plan.advisories { text += "- \(CheckID.title(for: CheckID.advisories))\n" }
                if plan.artifacts { text += "- \(CheckID.title(for: CheckID.artifacts))\n" }
                if !drift.isEmpty {
                    let added = drift.suppressions.filter(\.added).count
                    text +=
                        "\n**Coverage:** \(drift.configuration.count) check configuration file(s) changed"
                        + ", \(added) suppression(s) added, \(drift.suppressions.count - added) removed"
                        + " (report only; see the plan's warnings).\n"
                }
                try append(text, to: summary)
            }
        case "steps", "run":
            guard let id = arguments.positional.first else { throw SwiftCIError("\(command) needs a check id") }
            let (configuration, project, lock) = try context()
            let planner = StepPlanner(configuration: configuration, project: project, lock: lock, root: root.path)
            let files = id == CheckID.quality ? try Git.swiftFiles(root: root) : []
            let steps = try planner.steps(for: id, swiftFiles: files, fileExists: fileExists)
            var executor = Executor(
                root: root,
                tag: arguments.options["--tag"] ?? GitHubContext.current.tag,
                dryRun: dryRun || command == "steps"
            )
            // In Actions, a build restored from the cache sees unchanged sources with the times they were built with
            // (`SourceTimes`), so only what changed compiles again; the times are kept for the next run's cache.
            let keepsTimes =
                command == "run" && !dryRun && ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true"
            if keepsTimes { print("swift-ci: \(SourceTimes.restore(root: root)) sources kept their built times") }
            defer { if keepsTimes { SourceTimes.save(root: root) } }
            try executor.run(steps, keepGoing: id == CheckID.quality)
        case "local":
            let (configuration, project, lock) = try context()
            if arguments.flags.contains("--fix") {
                let files = try Git.swiftFiles(root: root)
                if project.formatters.contains(.swiftFormat) {
                    let targetFiles = configuration.quality.swiftFormatFiles(from: files, for: project)
                    if !targetFiles.isEmpty {
                        let args = ["format", "format", "--in-place", "--configuration", ".swift-format"] + targetFiles
                        if dryRun {
                            print(ShellCommand("swift-format --in-place", ["swift"] + args))
                        } else {
                            let res = try SubprocessRunner.run("swift", arguments: args, workingDirectory: root)
                            if !res.succeeded {
                                throw SwiftCIError("swift-format --in-place failed: \(res.stderrString)")
                            }
                        }
                    }
                }
            }
            let planner = StepPlanner(configuration: configuration, project: project, lock: lock, root: root.path)
            _ = try Planner(configuration: configuration, project: project)
                .plan(
                    event: Event(trigger: .dispatch, ref: ""),
                    changedFiles: nil
                )
            let ids = CheckID.local(
                arguments.positional.isEmpty ? configuration.localChecks : arguments.positional,
                commands: configuration.commands
            )
            var executor = Executor(root: root, dryRun: dryRun)
            for id in ids {
                let files = id == CheckID.quality ? try Git.swiftFiles(root: root) : []
                try executor.run(
                    try planner.steps(for: id, swiftFiles: files, fileExists: fileExists, local: true),
                    keepGoing: id == CheckID.quality
                )
            }
        case "lint-target":
            // Sandbox-safe entry point invoked by SwiftCILintBuildPlugin over a single target's Swift files.
            let configuration = try Configuration.load(root: root, file: configFile)
            let basePath =
                root.standardizedFileURL.path.hasSuffix("/")
                ? root.standardizedFileURL.path : root.standardizedFileURL.path + "/"
            let explicit = arguments.positional.map { raw -> String in
                let std = URL(filePath: raw).standardizedFileURL.path
                return std.hasPrefix(basePath) ? String(std.dropFirst(basePath.count)) : raw
            }
            if let rules = configuration.quality.rules, !rules.isEmpty {
                let diags = rules.evaluate(in: root, explicitFiles: explicit)
                for d in diags {
                    FileHandle.standardError.write(Data((d.description + "\n").utf8))
                }
                if !diags.isEmpty { throw SwiftCIError("lint-target: \(diags.count) finding(s)") }
            }
            if let stamp = arguments.options["--output"] {
                try Data("ok\n".utf8).write(to: URL(filePath: stamp))
            }
        case "sync-swiftlint":
            // Projects quality.rules (.forbid regexes) into a SwiftLint custom_rules YAML snippet for editors.
            let configuration = try Configuration.load(root: root, file: configFile)
            let yaml = SourceRuleEngine.renderSwiftLintCustomRulesYAML(configuration.quality.rules?.allRules ?? [])
            if let out = arguments.options["--output"] {
                try Data(yaml.utf8).write(to: URL(filePath: out))
            } else {
                print(yaml, terminator: "")
            }
        case "records":
            // Checks configured record-numbering directories or prints the next 4-digit number (`--next --dir docs/adr`).
            if arguments.flags.contains("--next") {
                let dir = arguments.options["--dir"] ?? "docs/adr"
                print(RecordNumbering.nextFourDigitNumber(in: root, directory: dir))
            } else {
                let configuration = try Configuration.load(root: root, file: configFile)
                let rules = configuration.quality.ratchets?.records ?? []
                let diags = RecordNumbering.check(in: root, rules: rules)
                for d in diags { print(d.description) }
                if !diags.isEmpty { throw SwiftCIError("records: \(diags.count) problem(s)") }
            }
        case "publish":
            let configuration = try Configuration.load(root: root, file: configFile)
            let publisher = Publisher(
                root: root,
                assets: URL(fileURLWithPath: try arguments.require("--assets"), relativeTo: current)
                    .standardizedFileURL,
                tag: try arguments.options["--tag"] ?? GitHubContext.current.tag ?? arguments.require("--tag"),
                configuration: configuration,
                dryRun: dryRun
            )
            try publisher.publish(repository: try arguments.require("--repository"))
        case "runtime-sbom":
            // The runtime libraries the Linux archives in --assets bundle, as a CycloneDX SBOM (``RuntimeInventory``):
            // what the artifact scan matches against vulnerability databases, ICU by its own version.
            let assets = URL(fileURLWithPath: try arguments.require("--assets"), relativeTo: current)
                .standardizedFileURL
            let inventories = try RuntimeInventory.read(assets: assets)
            let data = try SBOM.generate(
                name: arguments.options["--name"] ?? root.lastPathComponent,
                version: arguments.options["--release"] ?? "release",
                packageResolved: assets.appendingPathComponent("no-Package.resolved"),
                runtime: inventories
            )
            try data.write(to: URL(fileURLWithPath: try arguments.require("--output"), relativeTo: current))
            let icu = inventories.flatMap(\.libraries).compactMap(\.icu)
            print(
                "runtime-sbom: \(inventories.count) archive(s), \(inventories.map(\.libraries.count).reduce(0, +))"
                    + " librar(ies)\(icu.isEmpty ? "" : ", ICU \(Set(icu).sorted().joined(separator: ", "))")"
            )
        case "release-note":
            guard arguments.positional.count == 2 else { throw SwiftCIError("release-note needs NOTE and ASSETS") }
            let configuration = try? Configuration.load(root: root, file: configFile)
            let style = configuration?.release?.noteStyle ?? .structured
            let text = try String(contentsOfFile: arguments.positional[0], encoding: .utf8)
            switch ReleaseNote.fill(
                text,
                assets: try ReleaseNote.assets(in: URL(fileURLWithPath: arguments.positional[1])),
                style: style
            ) {
                case .success(let filled): print(filled, terminator: "")
                case .failure(let problems):
                    for message in problems.messages {
                        FileHandle.standardError.write(
                            Data("release note \(arguments.positional[0]): \(message)\n".utf8)
                        )
                    }
                    exit(1)
            }
        default:
            throw SwiftCIError("unknown command '\(command)'\n\n\(usage)")
    }
}

do {
    try main()
} catch {
    FileHandle.standardError.write(Data("swift-ci: \(error)\n".utf8))
    exit(2)
}

/// `swift-ci family graph` and `swift-ci family repin` (the family's repins, the owner's option A and E, 2026-11-12).
func runFamily(_ arguments: Arguments, root: URL) throws {
    guard let sub = arguments.positional.first else { throw SwiftCIError("family needs graph or repin") }
    switch sub {
        case "graph":
            let family = try Family.load(root: root)
            for (index, level) in family.levels().enumerated() {
                print("level \(index): \(level.map(\.name).joined(separator: ", "))")
            }
        case "repin":
            let config = FamilyConfig.load(root: root)
            let jobs: Int = try {
                if let raw = arguments.options["--jobs"] {
                    guard let n = Int(raw), n >= 1 else {
                        throw SwiftCIError("--jobs must be a positive integer, not '\(raw)'")
                    }
                    return n
                }
                return max(1, config?.defaultJobs ?? min(4, ProcessInfo.processInfo.activeProcessorCount / 2))
            }()
            let mode: FamilyRepin.Mode = try {
                let raw = arguments.options["--mode"] ?? config?.defaultMode ?? FamilyRepin.Mode.build.rawValue
                guard let parsed = FamilyRepin.Mode(rawValue: raw) else {
                    throw SwiftCIError("--mode must be fast, build, or quality, not '\(raw)'")
                }
                return parsed
            }()
            let repoDirs = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
                .compactMap { name -> URL? in
                    let dir = root.appendingPathComponent(name)
                    return FileManager.default.fileExists(atPath: dir.appendingPathComponent(".git").path) ? dir : nil
                }
            // Fetch all repositories in parallel (cuts 30-repo serial fetch from ~25s to ~2s).
            _ = try? FamilyRepin.runParallel(items: repoDirs, limit: max(jobs, 8)) { dir in
                _ = try? Shell.run(["git", "fetch", "-q", "origin"], directory: dir)
            }
            let family = try Family.load(root: root)
            var bumps: [String: String] = [:]
            // --all: every member at its origin/main; --heads: every member at its local main.
            let every =
                arguments.flags.contains("--heads") ? "main" : arguments.flags.contains("--all") ? "origin/main" : nil
            for member in family.members where every != nil {
                bumps[member.package] =
                    try Shell.output(["git", "rev-parse", every ?? ""], directory: member.path, quiet: true)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            for target in arguments.positional.dropFirst() {
                let parts = target.split(separator: "@", maxSplits: 1).map(String.init)
                guard let member = family.member(parts[0]) else {
                    throw SwiftCIError("no member \(parts[0]) in \(root.path)")
                }
                let revision = try Shell.output(
                    ["git", "rev-parse", parts.count > 1 ? parts[1] : "origin/main"],
                    directory: member.path,
                    quiet: true
                )
                bumps[member.package] = revision.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard !bumps.isEmpty else { throw SwiftCIError("family repin needs a REPO, --all or --heads") }
            var repin = FamilyRepin(family: family)
            repin.push = arguments.flags.contains("--push")
            repin.jobs = jobs
            repin.mode = mode
            if let cacheDir = arguments.options["--cache-path"] {
                repin.cachePath = URL(fileURLWithPath: cacheDir)
            }
            let changes = try repin.run(bumps: bumps)
            for change in changes { print("\(change.member) \(change.revision.prefix(7))") }
            if changes.isEmpty { print("nothing to repin: every pin already names those revisions") }
        case "clean":
            let cleaned = FamilyRepin.clean(try Family.load(root: root))
            print(cleaned.isEmpty ? "nothing to clean" : "cleaned: \(cleaned.joined(separator: ", "))")
        default:
            throw SwiftCIError("family has graph, repin and clean, not \(sub)")
    }
}

/// `swift-ci cache prune`: the caches a newer one replaced (``CachePrune``). Never fails a job for want of permission.
func runCache(_ arguments: Arguments) throws {
    guard arguments.positional.first == "prune" else {
        throw SwiftCIError("usage: swift-ci cache prune ...")
    }
    let environment = ProcessInfo.processInfo.environment
    let prefix = try arguments.require("--prefix")
    let keep = try arguments.require("--keep")
    let staleDays = try arguments.options["--stale-days"]
        .map { text -> Int in
            guard let days = Int(text), days >= 0 else {
                throw SwiftCIError("--stale-days: a number of days, not '\(text)'")
            }
            return days
        }
    guard let repository = arguments.options["--repository"] ?? environment["GITHUB_REPOSITORY"],
        let ref = arguments.options["--ref"] ?? environment["GITHUB_REF"],
        let token = environment["GITHUB_TOKEN"] ?? environment["GH_TOKEN"], !token.isEmpty
    else {
        print("::warning::cache prune: no repository, ref or token (GITHUB_TOKEN): nothing pruned")
        return
    }
    do {
        let deleted = try CachePrune(repository: repository, token: token)
            .prune(prefix: prefix, keep: keep, ref: ref, staleDays: staleDays ?? 7)
        let megabytes = deleted.reduce(0) { $0 + $1.bytes } / 1_048_576
        print("cache prune: deleted \(deleted.count) cache(s) (\(megabytes) MB) that \(keep) replaces")
    } catch let denied as CachePrune.Denied {
        print("::warning::cache prune: \(denied)")
    }
}

/// `swift-ci research`: the register's problems, then what it counted; fails when there are problems.
func runResearch(_ arguments: Arguments, root: URL, current: URL) throws {
    let name = arguments.options["--register"] ?? "docs/research.md"
    let file = URL(fileURLWithPath: name, relativeTo: root)
    guard let register = try? String(contentsOf: file, encoding: .utf8) else {
        throw SwiftCIError("research: no register at \(file.path)")
    }
    let family = arguments.options["--family"].map { URL(fileURLWithPath: $0, isDirectory: true, relativeTo: current) }
    var citations: [ResearchRegister.Citation] = []
    for path in ResearchRegister.citingFiles(root: root, register: name) {
        guard let text = try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) else { continue }
        citations += ResearchRegister.citations(in: text, file: path)
    }
    let report = ResearchRegister.check(
        register: register,
        name: name,
        citations: citations,
        strict: arguments.flags.contains("--strict"),
        resolve: ResearchRegister.resolver(root: root, family: family)
    )
    for problem in report.problems { print("error: \(problem)") }
    for entry in report.open { print("open: \(entry)") }
    for waiver in report.waived { print("no benchmark: \(waiver)") }
    let counts = ResearchRegister.Status.allCases.map { "\(report.counts[$0, default: 0]) \($0.rawValue)" }
    print(
        "\(name): \(counts.joined(separator: ", ")); \(report.resolved) references resolved, "
            + "\(report.unchecked) left to the family (--family), \(citations.count) citations, "
            + "\(report.problems.count) problems"
    )
    if !report.problems.isEmpty { throw SwiftCIError("research: \(report.problems.count) problems") }
}
