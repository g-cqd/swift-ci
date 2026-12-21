public import Foundation
internal import ProjectKit

/// Line-coverage floor enforced after `macos-debug` (`swift test --enable-code-coverage`).
///
/// Replaces per-repo `scripts/coverage-gate.sh` and `Scripts/coverage.sh` scripts. Exports the merged `llvm-cov`
/// summary across every `.xctest` bundle built under `.build` (so multi-target packages report true whole-package
/// and per-module line coverage) and checks both an optional overall `minimum` percentage and optional per-module
/// floors (`modules`).
public struct CoverageFloor: Codable, Sendable, Equatable {
    /// Minimum overall `Sources/` line coverage percentage (0–100). Nil skips the overall check.
    public var minimum: Double?
    /// Per-module minimum line coverage percentages (`Sources/<Module>/...` or `Sources/<Group>/<Module>/...`).
    public var modules: [String: Double] = [:]
    /// Regex passed to `llvm-cov -ignore-filename-regex`.
    public var ignore = "Tests/|[.]build/|Benchmarks/|Benchmarking/|checkouts/|/vendor/"

    public init(
        minimum: Double? = nil,
        modules: [String: Double] = [:],
        ignore: String = "Tests/|[.]build/|Benchmarks/|Benchmarking/|checkouts/|/vendor/"
    ) {
        self.minimum = minimum
        self.modules = modules
        self.ignore = ignore
    }

    public var isEmpty: Bool { minimum == nil && modules.isEmpty }

    /// Summary metrics extracted from `llvm-cov export -format=text -summary-only`.
    public struct Summary: Sendable, Equatable {
        public var overallPercent: Double
        public var modulePercents: [String: Double]
    }

    /// Parses `llvm-cov export -format=text -summary-only` JSON into overall and per-module percentages.
    public static func parse(exportJSON data: Data) throws -> Summary {
        guard
            let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let entries = root["data"] as? [[String: Any]],
            let first = entries.first,
            let totals = first["totals"] as? [String: Any],
            let lines = totals["lines"] as? [String: Any],
            let overall = lines["percent"] as? Double
        else {
            throw SwiftCIError("coverage: unexpected llvm-cov export JSON structure")
        }

        var moduleCounts: [String: (covered: Int, count: Int)] = [:]
        if let files = first["files"] as? [[String: Any]] {
            for file in files {
                guard
                    let filename = file["filename"] as? String,
                    let summary = file["summary"] as? [String: Any],
                    let fileLines = summary["lines"] as? [String: Any],
                    let covered = fileLines["covered"] as? Int,
                    let count = fileLines["count"] as? Int,
                    let module = moduleName(from: filename)
                else { continue }
                let existing = moduleCounts[module] ?? (0, 0)
                moduleCounts[module] = (existing.covered + covered, existing.count + count)
            }
        }
        var modulePercents: [String: Double] = [:]
        for (module, counts) in moduleCounts where counts.count > 0 {
            modulePercents[module] = (Double(counts.covered) / Double(counts.count)) * 100.0
        }
        return Summary(overallPercent: overall, modulePercents: modulePercents)
    }

    private static func percent(_ value: Double) -> String {
        let hundredths = Int((value * 100.0).rounded())
        let whole = hundredths / 100
        let frac = abs(hundredths % 100)
        return frac < 10 ? "\(whole).0\(frac)%" : "\(whole).\(frac)%"
    }

    /// Evaluates `summary` against this floor, returning failure messages (empty when all floors hold).
    public func violations(for summary: Summary) -> [String] {
        var failures: [String] = []
        if let minimum, summary.overallPercent < minimum {
            failures.append(
                "Sources line coverage \(Self.percent(summary.overallPercent)) is below the \(Self.percent(minimum)) floor"
            )
        }
        for module in modules.keys.sorted() {
            guard let floor = modules[module] else { continue }
            guard let actual = summary.modulePercents[module] else {
                failures.append("module '\(module)' has no coverage data (floor \(Self.percent(floor)))")
                continue
            }
            if actual < floor {
                failures.append(
                    "module '\(module)' line coverage \(Self.percent(actual)) is below the \(Self.percent(floor)) floor"
                )
            }
        }
        return failures
    }

    /// Runs `xcrun llvm-cov export` against the latest `.profdata` and `.xctest` bundles in `root/.build`.
    public func run(in root: URL, inActions: Bool = ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true")
        throws
    {
        guard !isEmpty else { return }
        let buildDir = root.appendingPathComponent(".build").resolvingSymlinksInPath()
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: buildDir, includingPropertiesForKeys: [.isDirectoryKey]) else {
            throw SwiftCIError("coverage: no .build directory found; run tests with --enable-code-coverage first")
        }
        var profdata: String?
        var binaries: [String] = []
        for case let url as URL in enumerator {
            let path = url.path
            let lower = path.lowercased()
            guard lower.contains("/debug/") else { continue }
            if url.lastPathComponent == "default.profdata", profdata == nil {
                profdata = path
            } else if url.pathExtension == "xctest" {
                let name = url.deletingPathExtension().lastPathComponent
                let bin = url.appendingPathComponent("Contents/MacOS/\(name)").path
                if fm.isExecutableFile(atPath: bin) {
                    binaries.append(bin)
                }
                enumerator.skipDescendants()
            }
        }
        guard let profdata else {
            throw SwiftCIError(
                "coverage: no default.profdata found under .build; run tests with --enable-code-coverage"
            )
        }
        guard let firstBinary = binaries.first else {
            throw SwiftCIError("coverage: no .xctest bundles found under .build")
        }
        var args = [
            "llvm-cov", "export", "-format=text", "-summary-only",
            "-instr-profile=\(profdata)",
            "-ignore-filename-regex=\(ignore)",
            firstBinary
        ]
        for extra in binaries.dropFirst() {
            args += ["-object", extra]
        }
        let result = try SubprocessRunner.run("xcrun", arguments: args, workingDirectory: root)
        guard result.succeeded else {
            throw SwiftCIError("coverage: xcrun llvm-cov export failed: \(result.stderrString)")
        }
        let summary = try Self.parse(exportJSON: result.stdout)
        print("Sources line coverage: \(Self.percent(summary.overallPercent))")
        for module in modules.keys.sorted() {
            if let pct = summary.modulePercents[module], let floor = modules[module] {
                print("  \(module): \(Self.percent(pct)) (floor \(Self.percent(floor)))")
            }
        }
        let failures = violations(for: summary)
        for failure in failures {
            print("\(inActions ? "::error::" : "[FAIL] ")\(failure)")
        }
        if !failures.isEmpty {
            throw SwiftCIError("coverage: \(failures.count) floor violation(s)")
        }
    }

    /// Extracts the module name from a `.../Sources/<Module>/...` path.
    static func moduleName(from filename: String) -> String? {
        let parts = filename.split(separator: "/").map(String.init)
        guard let idx = parts.lastIndex(of: "Sources"), idx + 1 < parts.count else { return nil }
        let candidate = parts[idx + 1]
        // Support nested Sources/<Category>/<Module>/<File>.swift when the second level isn't a Swift file.
        if idx + 3 < parts.count, ["Core", "Protocols", "Server", "Client", "Transport", "Testing"].contains(candidate)
        {
            return parts[idx + 2]
        }
        return candidate
    }
}
