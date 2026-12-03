/// Opt-in LLVM Profile-Guided Optimization (PGO — Pettis & Hansen, PLDI 1990; LLVM IR PGO) command
/// builder for release Swift executables.
///
/// Generates a clean three-stage pipeline:
/// 1. Instrumented release build (`-Xswiftc -profile-generate -Xswiftc -profile-use=...` omitted,
///    linking `libclang_rt.profile` via `-Xswiftc -profile-generate`).
/// 2. Profile merge (`xcrun llvm-profdata merge -sparse <raw...> -o <merged.profdata>`).
/// 3. Optimized release build (`-Xswiftc -profile-use=<merged.profdata>`).
public enum PGOBuild {
    public struct Configuration: Sendable, Equatable {
        /// Swift executable product to build.
        public var product: String
        /// Directory receiving raw `.profraw` files and the merged `.profdata` file.
        public var profileDirectory: String
        /// Training command executed with `LLVM_PROFILE_FILE` pointing into `profileDirectory`.
        public var workloadCommand: [String]

        public init(product: String, profileDirectory: String = ".build/pgo", workloadCommand: [String]) {
            self.product = product
            self.profileDirectory = profileDirectory
            self.workloadCommand = workloadCommand
        }

        public var mergedProfilePath: String {
            "\(profileDirectory)/default.profdata"
        }
    }

    /// SwiftPM arguments for Stage 1 (instrumented release build emitting `.profraw`).
    public static func generateBuildArguments(for config: Configuration) -> [String] {
        [
            "swift", "build", "-c", "release",
            "--product", config.product,
            "-Xswiftc", "-profile-generate",
            "-Xcc", "-fprofile-instr-generate"
        ]
    }

    /// Environment variable binding raw LLVM profile output into `config.profileDirectory`.
    public static func trainingEnvironment(for config: Configuration) -> [String: String] {
        ["LLVM_PROFILE_FILE": "\(config.profileDirectory)/%p-%m.profraw"]
    }

    /// `llvm-profdata merge` arguments for Stage 2.
    public static func mergeArguments(rawProfiles: [String], into mergedPath: String) -> [String] {
        ["xcrun", "llvm-profdata", "merge", "-sparse"] + rawProfiles + ["-o", mergedPath]
    }

    /// SwiftPM arguments for Stage 3 (profile-guided optimized release build).
    public static func optimizedBuildArguments(for config: Configuration) -> [String] {
        [
            "swift", "build", "-c", "release",
            "--product", config.product,
            "-Xswiftc", "-profile-use=\(config.mergedProfilePath)",
            "-Xcc", "-fprofile-instr-use=\(config.mergedProfilePath)"
        ]
    }

    /// Produces the three-stage ``ShellCommand`` sequence (instrumented build, training run, merge,
    /// final PGO build) for a `swift-ci` release job.
    public static func commands(for config: Configuration, rawProfiles: [String]) -> [ShellCommand] {
        [
            ShellCommand("PGO · Build instrumented \(config.product)", generateBuildArguments(for: config)),
            ShellCommand(
                "PGO · Train \(config.product)",
                config.workloadCommand,
                environment: trainingEnvironment(for: config)
            ),
            ShellCommand(
                "PGO · Merge profile data",
                mergeArguments(rawProfiles: rawProfiles, into: config.mergedProfilePath)
            ),
            ShellCommand("PGO · Build optimized \(config.product)", optimizedBuildArguments(for: config))
        ]
    }
}
