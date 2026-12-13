public import Foundation
internal import ProjectKit

/// Unified formal verification gate in `.ci/action.json` (`commands[].formal`), replacing per-repo
/// `formal.sh`, `model.sh`, `tlc.sh`, `verify.py`, and hand-written `lean-proofs.yml` scripts.
public struct FormalConfig: Codable, Sendable, Equatable {
    /// Run `fcheck verify` with in-process zero-Z3 `aemiformal` solver.
    public var fcheckVerify = false
    /// Source directories passed to `fcheck verify` (default: `["Sources"]`).
    public var verifyPaths: [String] = ["Sources"]
    /// Optional SMT-LIB2 emission directory (`--emit-smt2`).
    public var emitSMT2: String?
    /// Optional generated Lean 4 project directory (`--emit-lean-project`).
    public var emitLeanProject: String?
    /// Optional generated Lean 4 module name (`--module-name`).
    public var moduleName: String?
    /// Enforce `--check-generated` on `fcheck verify`.
    public var checkGenerated = true

    /// Run `fcheck proofs` bidirectional citation & model verification.
    public var fcheckProofs = false
    /// Source paths passed to `fcheck proofs` (default: `["Sources"]`).
    public var proofPaths: [String] = ["Sources"]
    /// Optional explicit proof config path (`--config`).
    public var proofConfig: String?
    /// Pass `--verify-smt` to `fcheck proofs`.
    public var verifySMT = true
    /// Pass `--verify-tla` to `fcheck proofs`.
    public var verifyTLA = false

    /// Lean 4 Lake project directories to kernel-check with `lake build --wfail` and zero `sorry`/`admit`.
    public var leanProjects: [String] = []

    public init() {}

    static var sample: FormalConfig {
        var config = FormalConfig()
        config.fcheckVerify = true
        config.emitSMT2 = ""
        config.emitLeanProject = ""
        config.moduleName = ""
        config.fcheckProofs = true
        config.proofConfig = ""
        config.leanProjects = [""]
        return config
    }

    /// Arguments for `fcheck verify`.
    public var verifyArguments: [String] {
        var args = ["verify"] + verifyPaths + ["--solver", "aemiformal"]
        if let emitSMT2 { args += ["--emit-smt2", emitSMT2] }
        if let emitLeanProject { args += ["--emit-lean-project", emitLeanProject] }
        if let moduleName { args += ["--module-name", moduleName] }
        if checkGenerated { args.append("--check-generated") }
        return args
    }

    /// Arguments for `fcheck proofs`.
    public var proofsArguments: [String] {
        var args = ["proofs"] + proofPaths
        if let proofConfig { args += ["--config", proofConfig] }
        if verifySMT { args.append("--verify-smt") }
        if verifyTLA { args.append("--verify-tla") }
        args.append("--strict")
        return args
    }

    /// Runs `lake build --wfail` and rejects any `sorry`/`admit` in each configured Lean project.
    public func runLeanProjects(in root: URL) throws {
        for rel in leanProjects {
            let dir = root.appending(path: rel)
            let build = try SubprocessRunner.run("lake", arguments: ["build", "--wfail"], workingDirectory: dir)
            if !build.stdoutString.isEmpty { print(build.stdoutString) }
            guard build.succeeded else {
                throw SwiftCIError("formal: lake build --wfail failed in \(rel): \(build.stderrString)")
            }
            let leanFiles = SourceWalker.files(in: dir, extensions: ["lean"])
            for lf in leanFiles {
                let text = (try? String(contentsOf: dir.appending(path: lf), encoding: .utf8)) ?? ""
                let regex = try NSRegularExpression(pattern: #"\b(sorry|admit)\b"#)
                let range = NSRange(text.startIndex ..< text.endIndex, in: text)
                if regex.firstMatch(in: text, range: range) != nil {
                    throw SwiftCIError("formal: \(rel)/\(lf) contains sorry or admit")
                }
            }
        }
    }
}
