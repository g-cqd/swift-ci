public import Foundation
internal import ProjectKit

/// SwiftPM cross-compilation against Apple platform SDKs (for packages whose `swift-tools-version` is newer than
/// the Swift embedded in Xcode, or that need specific target triples like 32-bit `watchOS` `arm64_32`/`armv7k`).
///
/// Replaces per-repo `.ci/cross-compile.sh` scripts across the family. Each entry resolves its SDK via `xcrun` and
/// runs `swift build --sdk <sdk> --triple <triple> [--target <target>] --scratch-path .build/cross-<triple>`,
/// trying every platform before reporting failures so one run shows the complete compatibility matrix.
public enum CrossCompile {
    /// Runs SwiftPM SDK cross-compilation for every SwiftPM-configured platform in `platforms`.
    public static func run(
        platforms: [Configuration.Platform],
        environment: [String: String] = [:],
        in root: URL,
        inActions: Bool = ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true"
    ) throws {
        var failed: [String] = []
        for platform in platforms where platform.isSwiftPM {
            guard let sdk = platform.resolvedSDK, let triple = platform.resolvedTriple else {
                throw SwiftCIError("platforms[\(platform.name)]: SwiftPM cross-compile requires sdk and triple")
            }
            if inActions {
                print("::group::Compatibility · \(platform.name)")
            } else {
                print("==> Compatibility · \(platform.name)")
            }
            fflush(nil)
            defer {
                if inActions { print("::endgroup::") }
                fflush(nil)
            }
            let sdkResult = try SubprocessRunner.run(
                "xcrun",
                arguments: ["--sdk", sdk, "--show-sdk-path"],
                workingDirectory: root
            )
            guard sdkResult.succeeded else {
                print("xcrun --sdk \(sdk) --show-sdk-path failed: \(sdkResult.stderrString)")
                failed.append(platform.name)
                continue
            }
            let sdkPath = sdkResult.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            var args = [
                "build",
                "--sdk", sdkPath,
                "--triple", triple,
                "--scratch-path", ".build/cross-\(triple)"
            ]
            if let target = platform.target, !target.isEmpty {
                args += ["--target", target]
            }
            do {
                try Shell.run(["swift"] + args, environment: environment, directory: root)
            } catch {
                failed.append(platform.name)
            }
        }
        if !failed.isEmpty {
            let message = "does not compile for: \(failed.joined(separator: ", "))"
            if inActions { print("::error::\(message)") }
            throw SwiftCIError("cross-compile: \(message)")
        }
    }
}
