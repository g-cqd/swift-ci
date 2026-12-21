public import Foundation
internal import ProjectKit

/// Configuration for `swift-ci hooks` (`pre-commit` and `pre-push` git hook orchestration).
///
/// Replaces per-repo `.project-hooks.yml` with a single declarative section in `.ci/action.json`, sharing the
/// exact formatters, analyzers, trust boundary, and check definitions that CI runs.
public struct HooksConfig: Codable, Sendable, Equatable {
    public struct CommitMessagePolicy: Codable, Sendable, Equatable {
        /// Regex matched against each commit title (for example Conventional Commits).
        public var pattern: String?
        /// Human-readable error printed when a commit title fails `pattern`.
        public var error: String?
        /// Base ref whose reachable commits are excluded from validation (default: `"origin/main"`).
        public var base: String = "origin/main"
        /// Git trailers to reject (for example `["Co-Authored-By"]`).
        public var rejectTrailers: [String] = []

        public init(
            pattern: String? = nil,
            error: String? = nil,
            base: String = "origin/main",
            rejectTrailers: [String] = []
        ) {
            self.pattern = pattern
            self.error = error
            self.base = base
            self.rejectTrailers = rejectTrailers
        }
    }

    public struct BranchNamePolicy: Codable, Sendable, Equatable {
        /// Regex matched against the short branch name (`refs/heads/` stripped).
        public var pattern: String = ""
        /// Human-readable error printed when the branch name fails `pattern`.
        public var error: String = "Branch name does not match required pattern"
        /// Exact branch names exempted from validation (default: `["main", "develop", "HEAD"]`).
        public var skip: [String] = ["main", "develop", "HEAD"]

        public init(
            pattern: String = "",
            error: String = "Branch name does not match required pattern",
            skip: [String] = ["main", "develop", "HEAD"]
        ) {
            self.pattern = pattern
            self.error = error
            self.skip = skip
        }
    }

    /// Checks to run on `pre-push` when the repository is trusted (default: `["quality"]`).
    /// Accepts any `swift-ci local` check id (`quality`, `debug`, `release`, or custom command id).
    public var prePush: [String] = ["quality"]
    /// Optional commit-message policy enforced on `pre-push`.
    public var commitMessage: CommitMessagePolicy?
    /// Optional branch-name policy enforced on `pre-push`.
    public var branchName: BranchNamePolicy?
    /// Skip `pre-push` checks when only documentation/workflow paths changed (default: `true`).
    public var skipOnDocsOnly: Bool = true
    /// Cache passing file lint results and tree-level push verdicts (default: `true`).
    public var cache: Bool = true

    public init(
        prePush: [String] = ["quality"],
        commitMessage: CommitMessagePolicy? = nil,
        branchName: BranchNamePolicy? = nil,
        skipOnDocsOnly: Bool = true,
        cache: Bool = true
    ) {
        self.prePush = prePush
        self.commitMessage = commitMessage
        self.branchName = branchName
        self.skipOnDocsOnly = skipOnDocsOnly
        self.cache = cache
    }

    /// Sample carrying every optional field for unknown-key schema verification.
    static var sample: HooksConfig {
        HooksConfig(
            prePush: ["quality"],
            commitMessage: CommitMessagePolicy(pattern: "", error: "", base: "", rejectTrailers: [""]),
            branchName: BranchNamePolicy(pattern: "", error: "", skip: [""]),
            skipOnDocsOnly: true,
            cache: true
        )
    }
}

/// Validates commit messages and branch names for `swift-ci hooks pre-push`.
public enum HookPolicies {
    public struct CommitFailure: Equatable, Sendable {
        public let sha: String
        public let title: String
        public let reason: String

        public init(sha: String, title: String, reason: String) {
            self.sha = sha
            self.title = title
            self.reason = reason
        }
    }

    public struct BranchFailure: Equatable, Sendable {
        public let branch: String
        public let reason: String

        public init(branch: String, reason: String) {
            self.branch = branch
            self.reason = reason
        }
    }

    public static func validateCommits(
        _ commits: [(sha: String, message: String)],
        policy: HooksConfig.CommitMessagePolicy
    ) -> [CommitFailure] {
        let regex: Regex<AnyRegexOutput>?
        if let pattern = policy.pattern, !pattern.isEmpty {
            do {
                regex = try Regex(pattern)
            } catch {
                return [
                    CommitFailure(
                        sha: "config",
                        title: ".ci/action.json",
                        reason: "Invalid hooks.commitMessage.pattern '\(pattern)': \(error)"
                    )
                ]
            }
        } else {
            regex = nil
        }

        var failures: [CommitFailure] = []
        for commit in commits {
            let lines = commit.message.split(whereSeparator: \.isNewline).map(String.init)
            let title = lines.first ?? commit.message
            if let regex, title.prefixMatch(of: regex) == nil {
                failures.append(
                    CommitFailure(
                        sha: commit.sha,
                        title: title,
                        reason: policy.error ?? "Commit title doesn't match pattern: \(policy.pattern ?? "")"
                    )
                )
            }
            for trailer in policy.rejectTrailers where lines.contains(where: { $0.hasPrefix("\(trailer):") }) {
                failures.append(
                    CommitFailure(sha: commit.sha, title: title, reason: "Remove the \(trailer) trailer.")
                )
            }
        }
        return failures
    }

    public static func validateBranch(
        ref: String,
        policy: HooksConfig.BranchNamePolicy
    ) -> BranchFailure? {
        guard !policy.pattern.isEmpty else { return nil }
        let short = ref.hasPrefix("refs/heads/") ? String(ref.dropFirst("refs/heads/".count)) : ref
        if policy.skip.contains(short) { return nil }
        let regex: Regex<AnyRegexOutput>
        do {
            regex = try Regex(policy.pattern)
        } catch {
            return BranchFailure(
                branch: "config",
                reason: "Invalid hooks.branchName.pattern '\(policy.pattern)': \(error)"
            )
        }
        return short.wholeMatch(of: regex) == nil ? BranchFailure(branch: short, reason: policy.error) : nil
    }
}

/// Trust boundary for running repository-controlled code during git hooks (`swift-ci.trusted` in git config).
///
/// Mirrors `project-hooks`'s security model: stored in local git config (never copied by `git clone`) or in a
/// user's global `includeIf` config, so an untrusted clone can never execute arbitrary build scripts or tests
/// just by committing or pushing.
public enum HookTrust {
    public static let configKey = "swift-ci.trusted"
    private static let legacyKey = "project-hooks.trusted"

    /// True when `swift-ci.trusted` (or legacy `project-hooks.trusted`) is `true` in git config for `root`.
    public static func isTrusted(in root: URL) -> Bool {
        for key in [configKey, legacyKey] {
            if let res = try? SubprocessRunner.run(
                "git",
                arguments: ["config", "--type=bool", "--get", key],
                workingDirectory: root
            ), res.succeeded {
                return res.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines) == "true"
            }
        }
        return false
    }

    /// Sets or revokes trust in the repository's local git configuration.
    public static func setTrusted(_ trusted: Bool, in root: URL) throws {
        let args =
            trusted
            ? ["config", "--local", "--type=bool", configKey, "true"]
            : ["config", "--local", "--unset-all", configKey]
        let res = try SubprocessRunner.run("git", arguments: args, workingDirectory: root)
        guard res.succeeded || (!trusted && res.exitCode == 5) else {
            throw SwiftCIError("trust: git config failed: \(res.stderrString)")
        }
    }
}
