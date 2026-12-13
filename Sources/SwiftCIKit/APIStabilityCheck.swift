public import Foundation
internal import ProjectKit

/// Native public-API breaking-change check replacing `.ci/api-stability.sh` (`swift package diagnose-api-breaking-changes`).
public struct APIStabilityConfig: Codable, Sendable, Equatable {
    /// Explicit base git ref; when nil, resolves `pull_request.base.sha` from `GITHUB_EVENT_PATH`.
    public var baseRef: String?

    public init(baseRef: String? = nil) {
        self.baseRef = baseRef
    }

    /// Resolves the PR base SHA from `GITHUB_EVENT_PATH` when `baseRef` is not explicitly configured.
    public static func baseSHAFromGitHubEvent(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        guard let path = environment["GITHUB_EVENT_PATH"],
            let data = try? Data(contentsOf: URL(filePath: path)),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let pr = json["pull_request"] as? [String: Any],
            let base = pr["base"] as? [String: Any],
            let sha = base["sha"] as? String,
            !sha.isEmpty
        else { return nil }
        return sha
    }

    public func run(in root: URL) throws {
        guard let base = baseRef ?? Self.baseSHAFromGitHubEvent() else {
            print("api-stability: no pull_request base SHA available; skipping")
            return
        }
        _ = try? SubprocessRunner.run(
            "git",
            arguments: ["fetch", "--no-tags", "--unshallow", "origin"],
            workingDirectory: root
        )
        let haveBase = try SubprocessRunner.run(
            "git",
            arguments: ["cat-file", "-e", "\(base)^{commit}"],
            workingDirectory: root
        )
        if !haveBase.succeeded {
            _ = try? SubprocessRunner.run(
                "git",
                arguments: ["fetch", "--no-tags", "origin", base],
                workingDirectory: root
            )
        }
        let check = try SubprocessRunner.run(
            "swift",
            arguments: ["package", "diagnose-api-breaking-changes", base],
            workingDirectory: root
        )
        if !check.stdoutString.isEmpty { print(check.stdoutString) }
        if !check.stderrString.isEmpty { FileHandle.standardError.write(check.stderr) }
        guard check.succeeded else {
            throw SwiftCIError("api-stability: breaking public API change detected against \(base)")
        }
    }
}
