import Foundation
import SwiftCIKit
import Testing

@Suite("Documentation · apple-docs Extension Artifact")
struct AppleDocsExtensionStepTests {
    @Test func `decodes appleDocsExtension and plans sync + sha256 step alongside DocC`() throws {
        let json = """
            {
              "documentation": {
                "targets": ["DemoKit"],
                "appleDocsExtension": {
                  "id": "demo-kit",
                  "includeDependencies": true,
                  "includeInternal": false,
                  "mergeDocC": true
                }
              }
            }
            """
        let config = try Configuration.decode(Data(json.utf8))
        #expect(config.documentation?.appleDocsExtension?.id == "demo-kit")
        #expect(config.documentation?.appleDocsExtension?.includeDependencies == true)

        let project = Project(kind: .package, linux: true, formatters: [], corpus: ["Sources"])
        let steps = try StepPlanner(configuration: config, project: project, lock: .builtIn)
            .steps(for: CheckID.documentation)
        #expect(steps.count == 2)
        if case .shell(let title, let script) = steps[1] {
            #expect(title == "AppleDocs Extension (demo-kit-apple-docs.db)")
            #expect(
                script.contains(
                    "apple-docs ext sync . --id demo-kit --output .build/swift-ci/dist/demo-kit-apple-docs.db"
                )
            )
            #expect(script.contains("--include-deps"))
            #expect(script.contains("--docc-archive .build/swift-ci/docs"))
            #expect(script.contains("demo-kit-apple-docs.db.sha256"))
        } else {
            Issue.record("expected .shell step for appleDocsExtension")
        }
    }

    @Test func `supports build-free appleDocsExtension with empty DocC targets`() throws {
        let json = """
            {
              "documentation": {
                "targets": [],
                "appleDocsExtension": {
                  "includeInternal": true
                }
              }
            }
            """
        let config = try Configuration.decode(Data(json.utf8))
        let project = Project(kind: .package, linux: true, formatters: [], corpus: ["Sources"])
        let steps = try StepPlanner(configuration: config, project: project, lock: .builtIn)
            .steps(for: CheckID.documentation)
        #expect(steps.count == 1)
        if case .shell(_, let script) = steps[0] {
            #expect(script.contains("--id project"))
            #expect(script.contains("--include-internal"))
            #expect(!script.contains("--docc-archive"))
        } else {
            Issue.record("expected .shell step for build-free extension")
        }
    }

    @Test func `rejects unknown keys inside documentation.appleDocsExtension`() {
        let bad = #"{"documentation":{"targets":[],"appleDocsExtension":{"bogusFlag":true}}}"#
        #expect(throws: SwiftCIError.self) {
            _ = try Configuration.decode(Data(bad.utf8))
        }
    }
}
