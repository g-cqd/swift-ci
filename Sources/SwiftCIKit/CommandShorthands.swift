public import Foundation
internal import ProjectKit

/// Builds a SwiftPM executable product and checks that its `--help` options match the documentation
/// (``OptionsCheck``). Replaces the boilerplate `swift build --product X && .ci/swift-ci options ...` shell
/// command duplicated across analyzer repositories.
public struct DocOptionsConfig: Codable, Sendable, Equatable {
    /// SwiftPM executable product name (for example `"arcleak"`, `"deadwood"`, `"dolly"`, `"fcheck"`, `"litmus"`).
    public var product: String
    /// Documentation files or directories to scan (default: `["README.md", "docs"]`).
    public var paths: [String] = ["README.md", "docs"]

    public init(product: String = "", paths: [String] = ["README.md", "docs"]) {
        self.product = product
        self.paths = paths
    }

    public func run(in root: URL) throws {
        guard !product.isEmpty else { throw SwiftCIError("docOptions: product must not be empty") }
        let buildArgs = Array(LinuxCxxHeaders.arguments(["swift", "build", "--product", product]).dropFirst())
        let build = try SubprocessRunner.run("swift", arguments: buildArgs, workingDirectory: root)
        guard build.succeeded else {
            throw SwiftCIError("docOptions: failed to build '\(product)': \(build.stderrString)")
        }
        let binPathArgs = Array(LinuxCxxHeaders.arguments(["swift", "build", "--show-bin-path"]).dropFirst())
        let binPathRes = try SubprocessRunner.run("swift", arguments: binPathArgs, workingDirectory: root)
        guard binPathRes.succeeded else {
            throw SwiftCIError("docOptions: --show-bin-path failed: \(binPathRes.stderrString)")
        }
        let binDir = binPathRes.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        let binary = "\(binDir)/\(product)"
        let helpOptions = try OptionsCheck.options(of: binary) { args in
            let res = try SubprocessRunner.run(binary, arguments: args, workingDirectory: root)
            guard res.succeeded else {
                throw SwiftCIError("docOptions: \(product) \(args.joined(separator: " ")) failed: \(res.stderrString)")
            }
            return res.stdoutString
        }
        var docFiles: [(name: String, text: String)] = []
        for rel in paths {
            let url = root.appendingPathComponent(rel)
            guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey]) else { continue }
            if values.isDirectory == true {
                for md in SourceWalker.files(in: url, extensions: ["md"]) {
                    let fileURL = url.appendingPathComponent(md)
                    if let text = try? String(contentsOf: fileURL, encoding: .utf8) {
                        docFiles.append((name: md, text: text))
                    }
                }
            } else if let text = try? String(contentsOf: url, encoding: .utf8) {
                docFiles.append((name: rel, text: text))
            }
        }
        let docs = OptionsCheck.documented(docFiles, tool: product)
        let issues = OptionsCheck.problems(help: helpOptions, mentioned: docs.mentioned, given: docs.given)
        for opt in issues.undocumented { print("undocumented option: \(opt)") }
        for opt in issues.unknown { print("unknown documented option: \(opt)") }
        if !issues.undocumented.isEmpty || !issues.unknown.isEmpty {
            throw SwiftCIError(
                "docOptions: \(issues.undocumented.count) undocumented, \(issues.unknown.count) unknown option(s)"
            )
        }
        print("docOptions: \(product) options match documentation (\(helpOptions.count) options)")
    }
}

/// Builds a SwiftPM executable product and runs it against the repository itself (for example `arcleak analyze
/// Sources --strict --no-cache`). Replaces `swift run X ...` self-analysis shell commands across analyzer repos.
public struct SelfAnalysisConfig: Codable, Sendable, Equatable {
    /// SwiftPM executable product name.
    public var product: String
    /// Arguments passed to the built binary (for example `["analyze", "Sources", "--strict", "--no-cache"]`).
    public var arguments: [String] = ["analyze", "Sources", "--strict", "--no-cache"]

    public init(product: String = "", arguments: [String] = ["analyze", "Sources", "--strict", "--no-cache"]) {
        self.product = product
        self.arguments = arguments
    }

    public func run(in root: URL) throws {
        guard !product.isEmpty else { throw SwiftCIError("selfAnalysis: product must not be empty") }
        let buildArgs = Array(LinuxCxxHeaders.arguments(["swift", "build", "--product", product]).dropFirst())
        let build = try SubprocessRunner.run("swift", arguments: buildArgs, workingDirectory: root)
        guard build.succeeded else {
            throw SwiftCIError("selfAnalysis: failed to build '\(product)': \(build.stderrString)")
        }
        let binPathArgs = Array(LinuxCxxHeaders.arguments(["swift", "build", "--show-bin-path"]).dropFirst())
        let binPathRes = try SubprocessRunner.run("swift", arguments: binPathArgs, workingDirectory: root)
        guard binPathRes.succeeded else {
            throw SwiftCIError("selfAnalysis: --show-bin-path failed: \(binPathRes.stderrString)")
        }
        let binDir = binPathRes.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        let binary = "\(binDir)/\(product)"
        try Shell.run([binary] + arguments, directory: root)
    }
}
