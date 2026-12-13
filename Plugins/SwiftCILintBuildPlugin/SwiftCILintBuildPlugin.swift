import Foundation
import PackagePlugin

/// Sandbox-safe SwiftPM `BuildToolPlugin` that runs `swift-ci lint-target` over a target's Swift sources
/// using `.ci/action.json`'s declarative `quality.rules` (backed by `ProjectKit.SourceRules`).
@main
struct SwiftCILintBuildPlugin: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) async throws -> [Command] {
        guard let sourceTarget = target as? SourceModuleTarget else { return [] }
        let swiftFiles = sourceTarget.sourceFiles(withSuffix: "swift").map(\.url)
        guard !swiftFiles.isEmpty else { return [] }
        let tool = try context.tool(named: "swift-ci")
        let configURL = context.package.directoryURL.appending(path: ".ci/action.json")
        guard FileManager.default.fileExists(atPath: configURL.path) else { return [] }
        let stamp = context.pluginWorkDirectoryURL.appending(path: "\(target.name).lint.stamp")
        var args = [
            "lint-target",
            "--root", context.package.directoryURL.path,
            "--config", configURL.path,
            "--output", stamp.path
        ]
        args += swiftFiles.map(\.path)
        return [
            .buildCommand(
                displayName: "swift-ci source rules (\(target.name))",
                executable: tool.url,
                arguments: args,
                inputFiles: [configURL] + swiftFiles,
                outputFiles: [stamp]
            )
        ]
    }
}
