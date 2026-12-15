public import Foundation
internal import ProjectKit

/// Native determinism gate (AnalyzerKit ADR-0034) replacing `Scripts/determinism.sh` across all analyzer repos.
/// Builds `executable`, runs it twice with identical arguments plus once with a deterministically shuffled Swift
/// file list, and requires byte-identical stdout across all three runs.
public struct DeterminismConfig: Codable, Sendable, Equatable {
    /// SwiftPM executable product name (for example `"fcheck"`, `"deadwood"`, `"dolly"`, `"arcleak"`).
    public var executable: String
    /// Arguments passed before the target paths (for example `["check", "--format", "json", "--no-cache", "--relative-to", "."]`).
    public var arguments: [String] = ["check", "--format", "json", "--no-cache", "--relative-to", "."]
    /// Source directories to scan (default: `["Sources"]`).
    public var paths: [String] = ["Sources"]
    /// Exit codes accepted as valid diagnostic runs (default: `[0, 1]`).
    public var allowedExitCodes: [Int32] = [0, 1]
    /// Seed for deterministic Fisher-Yates file-order shuffling.
    public var seed: UInt64 = 42

    public init(
        executable: String = "",
        arguments: [String] = ["check", "--format", "json", "--no-cache", "--relative-to", "."],
        paths: [String] = ["Sources"],
        allowedExitCodes: [Int32] = [0, 1],
        seed: UInt64 = 42
    ) {
        self.executable = executable
        self.arguments = arguments
        self.paths = paths
        self.allowedExitCodes = allowedExitCodes
        self.seed = seed
    }

    /// Runs the determinism gate in `root`.
    public func run(in root: URL) throws {
        let buildArgs = Array(LinuxCxxHeaders.arguments(["swift", "build", "--product", executable]).dropFirst())
        let build = try SubprocessRunner.run(
            "swift",
            arguments: buildArgs,
            workingDirectory: root
        )
        guard build.succeeded else {
            throw SwiftCIError("determinism: failed to build '\(executable)': \(build.stderrString)")
        }
        let binPathArgs = Array(LinuxCxxHeaders.arguments(["swift", "build", "--show-bin-path"]).dropFirst())
        let binPathRes = try SubprocessRunner.run(
            "swift",
            arguments: binPathArgs,
            workingDirectory: root
        )
        guard binPathRes.succeeded else {
            throw SwiftCIError("determinism: --show-bin-path failed: \(binPathRes.stderrString)")
        }
        let binDir = binPathRes.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        let binary = "\(binDir)/\(executable)"

        func invoke(_ targetArgs: [String]) throws -> Data {
            let res = try SubprocessRunner.run(binary, arguments: arguments + targetArgs, workingDirectory: root)
            guard allowedExitCodes.contains(res.exitCode) else {
                throw SwiftCIError("determinism: \(executable) exited \(res.exitCode): \(res.stderrString)")
            }
            return res.stdout
        }

        let run1 = try invoke(paths)
        let run2 = try invoke(paths)
        guard run1 == run2 else {
            throw SwiftCIError("determinism: \(executable) output differed between two consecutive runs")
        }

        let files = SourceWalker.files(in: root, include: paths.map { "\($0)/**" }, extensions: ["swift"])
        if files.count > 1 {
            let shuffled = Self.deterministicShuffle(files, seed: seed)
            let run3 = try invoke(shuffled)
            guard run1 == run3 else {
                throw SwiftCIError("determinism: \(executable) output differed when input file order was shuffled")
            }
        }
        print("determinism: \(executable) is byte-identical across repeated and shuffled runs (\(files.count) files)")
    }

    /// Deterministic SplitMix64 Fisher-Yates shuffle (zero Python/GNU `shuf` dependency).
    public static func deterministicShuffle(_ items: [String], seed: UInt64) -> [String] {
        var array = items
        var state = seed
        for i in stride(from: array.count - 1, through: 1, by: -1) {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            let rand = z ^ (z >> 31)
            let j = Int(rand % UInt64(i + 1))
            array.swapAt(i, j)
        }
        return array
    }
}
