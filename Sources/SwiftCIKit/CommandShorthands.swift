public import Foundation
internal import ProjectKit

/// Shared helper to resolve SwiftPM's debug bin directory and build executable products.
enum SwiftPMProduct {
    static func binPath(context: String, in root: URL) throws -> String {
        let binPathArgs = Array(LinuxCxxHeaders.arguments(["swift", "build", "--show-bin-path"]).dropFirst())
        let binPathRes = try SubprocessRunner.run("swift", arguments: binPathArgs, workingDirectory: root)
        guard binPathRes.succeeded else {
            throw SwiftCIError("\(context): --show-bin-path failed: \(binPathRes.stderrString)")
        }
        return binPathRes.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func buildBinary(named product: String, context: String, in root: URL) throws -> String {
        guard !product.isEmpty else { throw SwiftCIError("\(context): product must not be empty") }
        let buildArgs = Array(LinuxCxxHeaders.arguments(["swift", "build", "--product", product]).dropFirst())
        let build = try SubprocessRunner.run("swift", arguments: buildArgs, workingDirectory: root)
        guard build.succeeded else {
            throw SwiftCIError("\(context): failed to build '\(product)': \(build.stderrString)")
        }
        return "\(try binPath(context: context, in: root))/\(product)"
    }
}

/// Builds a SwiftPM executable product and checks that its `--help` options match the documentation
/// (``OptionsCheck``). Replaces the boilerplate `swift build --product X && .ci/swift-ci options ...` shell
/// command duplicated across analyzer repositories.
public struct DocOptionsConfig: Codable, Sendable, Equatable {
    /// SwiftPM executable product name (for example `"arcleak"`, `"deadwood"`, `"dolly"`, `"fcheck"`, `"litmus"`).
    public var product: String = ""
    /// Documentation files or directories to scan (default: `["README.md", "docs"]`).
    public var paths: [String] = ["README.md", "docs"]

    public init(product: String = "", paths: [String] = ["README.md", "docs"]) {
        self.product = product
        self.paths = paths
    }

    public func run(in root: URL) throws {
        try OptionsCheck.verify(
            binary: SwiftPMProduct.buildBinary(named: product, context: "docOptions", in: root),
            paths: paths,
            in: root
        )
    }
}

/// Builds a SwiftPM executable product and runs it against the repository itself (for example `arcleak analyze
/// Sources --strict --no-cache`). Replaces `swift run X ...` self-analysis shell commands across analyzer repos.
// @dl:disable near-clone -- sibling single-product shorthand alongside DocOptionsConfig
public struct SelfAnalysisConfig: Codable, Sendable, Equatable {
    /// SwiftPM executable product name.
    public var product: String = ""
    /// Arguments passed to the built binary (for example `["analyze", "Sources", "--strict", "--no-cache"]`).
    public var arguments: [String] = ["analyze", "Sources", "--strict", "--no-cache"]

    public init(product: String = "", arguments: [String] = ["analyze", "Sources", "--strict", "--no-cache"]) {
        self.product = product
        self.arguments = arguments
    }

    public func run(in root: URL) throws {
        try Shell.run(
            [SwiftPMProduct.buildBinary(named: product, context: "selfAnalysis", in: root)] + arguments,
            directory: root
        )
    }
}
