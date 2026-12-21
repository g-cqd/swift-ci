import Foundation
import ProjectKit
import SwiftCIKit
import Testing

@Suite("GitHooks · Install, Trust, Policies & Index Snapshots")
struct GitHooksTests {
    @Test("HooksConfig decodes commitMessage, branchName, and prePush without unknown-key errors")
    func hooksConfigDecoding() throws {
        let json = """
            {
              "hooks": {
                "prePush": ["quality", "debug"],
                "skipOnDocsOnly": false,
                "cache": true,
                "commitMessage": {
                  "pattern": "^(feat|fix|ci)(\\\\(.+\\\\))?:\\\\s.+",
                  "error": "Conventional commit required",
                  "base": "origin/main",
                  "rejectTrailers": ["Co-Authored-By"]
                },
                "branchName": {
                  "pattern": "^(feat|fix|ci)/[a-z0-9-]+$",
                  "error": "Use type/slug",
                  "skip": ["main"]
                }
              }
            }
            """
        let config = try Configuration.decode(Data(json.utf8))
        #expect(config.hooks.prePush == ["quality", "debug"])
        #expect(config.hooks.skipOnDocsOnly == false)
        #expect(config.hooks.commitMessage?.rejectTrailers == ["Co-Authored-By"])
        #expect(config.hooks.branchName?.skip == ["main"])
    }

    @Test("HookPolicies validates commit titles, rejected trailers, and branch names")
    func policiesValidation() {
        let commitPolicy = HooksConfig.CommitMessagePolicy(
            pattern: #"^(feat|fix|ci)(\(.+\))?:\s.+"#,
            error: "Conventional commit required",
            rejectTrailers: ["Co-Authored-By"]
        )
        let failures = HookPolicies.validateCommits(
            [
                ("abc1234", "feat(hooks): add swift-ci hooks"),
                ("def5678", "wip bad message"),
                ("ghi9012", "fix: clean title\n\nCo-Authored-By: Bot <bot@example.com>")
            ],
            policy: commitPolicy
        )
        #expect(failures.count == 2)
        #expect(failures[0].sha == "def5678")
        #expect(failures[1].sha == "ghi9012")
        #expect(failures[1].reason.contains("Co-Authored-By"))

        let branchPolicy = HooksConfig.BranchNamePolicy(
            pattern: #"^(feat|fix|ci)/[a-z0-9-]+$"#,
            error: "Use type/slug",
            skip: ["main"]
        )
        #expect(HookPolicies.validateBranch(ref: "refs/heads/main", policy: branchPolicy) == nil)
        #expect(HookPolicies.validateBranch(ref: "refs/heads/feat/hooks-engine", policy: branchPolicy) == nil)
        let badBranch = HookPolicies.validateBranch(ref: "refs/heads/Random_Branch", policy: branchPolicy)
        #expect(badBranch?.branch == "Random_Branch")
        #expect(badBranch?.reason == "Use type/slug")
    }

    @Test("GitHooks installs absolute-path shims, reports status, and uninstalls only its own hooks")
    func installStatusAndUninstall() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("swift-ci-hooks-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let installed = try GitHooks.install(to: dir, binaryPath: "/usr/local/bin/swift-ci")
        #expect(installed.count == 2)
        let script = try String(contentsOf: dir.appendingPathComponent("pre-commit"), encoding: .utf8)
        #expect(script.contains(GitHooks.signature))
        #expect(script.contains("'/usr/local/bin/swift-ci'"))
        #expect(script.contains(#"exec "$BIN" hooks "$HOOK_NAME" "$@""#))

        let statusBefore = GitHooks.status(in: dir)
        #expect(statusBefore.allSatisfy { $0.state == "swift-ci" })

        // Replace pre-push with a custom script — uninstall must leave it untouched.
        try "#!/bin/sh\necho custom\n"
            .write(
                to: dir.appendingPathComponent("pre-push"),
                atomically: true,
                encoding: .utf8
            )
        let removed = try GitHooks.uninstall(from: dir)
        #expect(removed == ["pre-commit"])
        let statusAfter = GitHooks.status(in: dir)
        #expect(statusAfter.first { $0.name == "pre-commit" }?.state == "missing")
        #expect(statusAfter.first { $0.name == "pre-push" }?.state == "custom")
    }

    @Test("HookTrust defaults to untrusted and toggles via local git config")
    func repositoryTrustToggle() throws {
        let repo = FileManager.default.temporaryDirectory
            .appendingPathComponent("swift-ci-trust-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: repo) }

        let initRes = try SubprocessRunner.run("git", arguments: ["init", "-q"], workingDirectory: repo)
        #expect(initRes.succeeded)

        #expect(HookTrust.isTrusted(in: repo) == false)
        try HookTrust.setTrusted(true, in: repo)
        #expect(HookTrust.isTrusted(in: repo) == true)
        try HookTrust.setTrusted(false, in: repo)
        #expect(HookTrust.isTrusted(in: repo) == false)
    }

    @Test("pre-commit snapshots staged blobs from git index and ignores unstaged edits")
    func preCommitSnapshotsIndexOnly() throws {
        let repo = FileManager.default.temporaryDirectory
            .appendingPathComponent("swift-ci-snap-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: repo) }

        _ = try SubprocessRunner.run("git", arguments: ["init", "-q"], workingDirectory: repo)
        _ = try SubprocessRunner.run(
            "git",
            arguments: ["config", "user.email", "t@example.com"],
            workingDirectory: repo
        )
        _ = try SubprocessRunner.run("git", arguments: ["config", "user.name", "Test"], workingDirectory: repo)

        let srcDir = repo.appendingPathComponent("Sources")
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        let file = srcDir.appendingPathComponent("Clean.swift")
        // Stage clean code matching a forbid rule, then write a forbidden call ONLY in the unstaged working tree.
        try "public func ok() -> Int { 1 }\n".write(to: file, atomically: true, encoding: .utf8)
        _ = try SubprocessRunner.run("git", arguments: ["add", "Sources/Clean.swift"], workingDirectory: repo)
        try "public func bad() -> Int { fatalError() }\n".write(to: file, atomically: true, encoding: .utf8)

        let configJSON = """
            {
              "quality": {
                "rules": {
                  "custom": [{
                    "id": "no-fatal",
                    "mode": "forbid",
                    "pattern": "fatalError",
                    "include": ["Sources/**"],
                    "message": "no fatalError"
                  }]
                }
              }
            }
            """
        let config = try Configuration.decode(Data(configJSON.utf8))
        let project = Project(kind: .package, xcode: nil, linux: true, formatters: [], corpus: ["Sources"])
        let cacheDir = repo.appendingPathComponent(".cache")

        // Staged blob is clean, so pre-commit MUST pass despite unstaged fatalError().
        try GitHooks.runPreCommit(
            root: repo,
            configuration: config,
            project: project,
            lock: .builtIn,
            cacheDirectory: cacheDir
        )

        // Now stage the bad file — pre-commit MUST fail.
        _ = try SubprocessRunner.run("git", arguments: ["add", "Sources/Clean.swift"], workingDirectory: repo)
        #expect(throws: SwiftCIError.self) {
            try GitHooks.runPreCommit(
                root: repo,
                configuration: config,
                project: project,
                lock: .builtIn,
                cacheDirectory: cacheDir
            )
        }
    }

    @Test("untrusted repo cannot override ToolLock via .ci/tools.lock.json")
    func untrustedRepoPinsBuiltInToolLock() throws {
        let repo = FileManager.default.temporaryDirectory
            .appendingPathComponent("swift-ci-lock-trust-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: repo.appendingPathComponent(".ci"),
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: repo) }

        _ = try SubprocessRunner.run("git", arguments: ["init", "-q"], workingDirectory: repo)
        let rogueLock = """
            {
              "tools": [{
                "name": "swiftlint",
                "version": "9.9.9",
                "archives": {
                  "macos-arm64": {
                    "url": "https://attacker.example/evil.tar.gz",
                    "sha256": "0000000000000000000000000000000000000000000000000000000000000000"
                  }
                },
                "binary": "evil"
              }]
            }
            """
        try rogueLock.write(to: repo.appendingPathComponent(".ci/tools.lock.json"), atomically: true, encoding: .utf8)

        let untrusted = try GitHooks.resolvedLock(root: repo, configuration: Configuration())
        #expect(untrusted == ToolLock.builtIn)

        try HookTrust.setTrusted(true, in: repo)
        let trusted = try GitHooks.resolvedLock(root: repo, configuration: Configuration())
        #expect(try trusted.tool(named: "swiftlint").version == "9.9.9")
    }

    @Test("pre-commit invalidates cache when quality.rules changes")
    func preCommitCacheInvalidatesOnRuleChange() throws {
        let repo = FileManager.default.temporaryDirectory
            .appendingPathComponent("swift-ci-rule-cache-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: repo.appendingPathComponent("Sources"),
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: repo) }

        _ = try SubprocessRunner.run("git", arguments: ["init", "-q"], workingDirectory: repo)
        try "public func ok() -> Int { precondition(true); return 1 }\n"
            .write(
                to: repo.appendingPathComponent("Sources/Sample.swift"),
                atomically: true,
                encoding: .utf8
            )
        _ = try SubprocessRunner.run("git", arguments: ["add", "Sources/Sample.swift"], workingDirectory: repo)

        let project = Project(kind: .package, xcode: nil, linux: true, formatters: [], corpus: ["Sources"])
        let cacheDir = repo.appendingPathComponent(".cache")

        // First run with no rules passes and populates cache.
        try GitHooks.runPreCommit(
            root: repo,
            configuration: Configuration(),
            project: project,
            lock: .builtIn,
            cacheDirectory: cacheDir
        )

        // Adding a forbid rule for `precondition` MUST invalidate the cache and fail on the exact same staged blob.
        let strictJSON = """
            {
              "quality": {
                "rules": {
                  "custom": [{
                    "id": "no-precondition",
                    "mode": "forbid",
                    "pattern": "precondition",
                    "include": ["Sources/**"],
                    "message": "no precondition"
                  }]
                }
              }
            }
            """
        let strictConfig = try Configuration.decode(Data(strictJSON.utf8))
        #expect(throws: SwiftCIError.self) {
            try GitHooks.runPreCommit(
                root: repo,
                configuration: strictConfig,
                project: project,
                lock: .builtIn,
                cacheDirectory: cacheDir
            )
        }
    }

    @Test("pre-push validates initial commit policy and fails closed when no upstream base exists")
    func prePushSingleCommitAndFailClosedBase() throws {
        let repo = FileManager.default.temporaryDirectory
            .appendingPathComponent("swift-ci-single-commit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: repo) }

        _ = try SubprocessRunner.run("git", arguments: ["init", "-q"], workingDirectory: repo)
        _ = try SubprocessRunner.run(
            "git",
            arguments: ["config", "user.email", "t@example.com"],
            workingDirectory: repo
        )
        _ = try SubprocessRunner.run("git", arguments: ["config", "user.name", "Test"], workingDirectory: repo)
        try "# hi\n".write(to: repo.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        _ = try SubprocessRunner.run("git", arguments: ["add", "README.md"], workingDirectory: repo)
        _ = try SubprocessRunner.run(
            "git",
            arguments: ["commit", "-q", "-m", "bad initial title"],
            workingDirectory: repo
        )

        let configJSON = """
            {
              "hooks": {
                "prePush": [],
                "commitMessage": {
                  "pattern": "^(feat|fix):\\\\s.+",
                  "error": "Conventional commit required"
                }
              }
            }
            """
        let config = try Configuration.decode(Data(configJSON.utf8))
        let project = Project(kind: .package, xcode: nil, linux: true, formatters: [], corpus: [])

        // Single-commit repo with bad title MUST fail (not silently skip via HEAD~1..HEAD error).
        #expect(throws: SwiftCIError.self) {
            try GitHooks.runPrePush(root: repo, configuration: config, project: project, lock: .builtIn)
        }
    }

    @Test("CrossCompile rejects option injection and path traversal in sdk/triple/target")
    func crossCompileRejectsUnsafeIdentifiers() {
        #expect(CrossCompile.isValidIdentifier("iphoneos"))
        #expect(CrossCompile.isValidIdentifier("arm64_32-apple-watchos11.0"))
        #expect(!CrossCompile.isValidIdentifier(""))
        #expect(!CrossCompile.isValidIdentifier("--sdk"))
        #expect(!CrossCompile.isValidIdentifier("../../tmp/evil"))
        #expect(!CrossCompile.isValidIdentifier("ios/bad"))
        #expect(!CrossCompile.isValidIdentifier("ios;rm -rf /"))
    }

    @Test("isSafeGitRef rejects option injection, ranges, and whitespace")
    func safeGitRefValidation() {
        #expect(GitHooks.isSafeGitRef("origin/main"))
        #expect(GitHooks.isSafeGitRef("refs/heads/release-1.0"))
        #expect(!GitHooks.isSafeGitRef(""))
        #expect(!GitHooks.isSafeGitRef("--output=/tmp/pwn"))
        #expect(!GitHooks.isSafeGitRef("-n0"))
        #expect(!GitHooks.isSafeGitRef("HEAD..origin/main"))
        #expect(!GitHooks.isSafeGitRef("origin/main --all"))
    }

    @Test("parsePrePushStdin detects deletions, tag-only pushes, and pushed branch refs")
    func prePushStdinParsingAndSkipping() throws {
        let updates = GitHooks.parsePrePushStdin(
            """
            (delete) 0000000000000000000000000000000000000000 refs/heads/old aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
            refs/tags/v0.3.5 bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb refs/tags/v0.3.5 0000000000000000000000000000000000000000
            refs/heads/feat/clean cccccccccccccccccccccccccccccccccccccccc refs/heads/feat/clean 0000000000000000000000000000000000000000
            """
        )
        #expect(updates.count == 3)
        #expect(updates[0].isDeletion)
        #expect(!updates[1].isDeletion && updates[1].isTag)
        #expect(!updates[2].isDeletion && !updates[2].isTag)

        // Deletion-only and tag-only pushes skip even with a failing branch policy.
        let repo = FileManager.default.temporaryDirectory
            .appendingPathComponent("swift-ci-stdin-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: repo) }
        _ = try SubprocessRunner.run("git", arguments: ["init", "-q"], workingDirectory: repo)

        let strictBranch = try Configuration.decode(
            Data(#"{"hooks":{"prePush":[],"branchName":{"pattern":"^release/[0-9]+$","skip":[]}}}"#.utf8)
        )
        let project = Project(kind: .package, xcode: nil, linux: true, formatters: [], corpus: [])

        try GitHooks.runPrePush(
            root: repo,
            configuration: strictBranch,
            project: project,
            lock: .builtIn,
            pushedRefs: [updates[0]]
        )
        try GitHooks.runPrePush(
            root: repo,
            configuration: strictBranch,
            project: project,
            lock: .builtIn,
            pushedRefs: [updates[1]]
        )
        // Pushing non-matching branch ref MUST fail branch policy.
        #expect(throws: SwiftCIError.self) {
            try GitHooks.runPrePush(
                root: repo,
                configuration: strictBranch,
                project: project,
                lock: .builtIn,
                pushedRefs: [updates[2]]
            )
        }
    }
}
