import Foundation
import SwiftCIKit
import Testing

@Suite("Orchestration · CrossCompile, CoverageFloor, Sanitizers & Shorthands")
struct OrchestrationFeaturesTests {
    private let package = Project(kind: .package, xcode: nil, linux: true, formatters: [], corpus: ["Sources"])

    @Test("SwiftPM cross-compile platforms plan on primary Swift toolchain and emit crossCompile step")
    func swiftPMCrossCompile() throws {
        let json = """
            {
              "platforms": [
                { "name": "iOS", "sdk": "iphoneos", "triple": "arm64-apple-ios18.0", "target": "AemiJSON" },
                { "name": "watchOS (arm64_32)", "sdk": "watchos", "triple": "arm64_32-apple-watchos11.0", "target": "AemiJSON" }
              ]
            }
            """
        let config = try Configuration.decode(Data(json.utf8))
        let planner = Planner(configuration: config, project: package)
        let plan = try planner.plan(event: Event(trigger: .nightly, ref: "refs/heads/main"), changedFiles: nil)
        let platformJob = try #require(plan.macOS.first { $0.id == CheckID.platforms })
        #expect(platformJob.swift == "6.4.1")
        #expect(platformJob.installSwift == true)

        let steps = try StepPlanner(configuration: config, project: package, lock: .builtIn)
            .steps(for: CheckID.platforms)
        #expect(steps.count == 1)
        guard case .crossCompile(let platforms, _) = steps.first else {
            Issue.record("expected .crossCompile step")
            return
        }
        #expect(platforms.count == 2)
        #expect(platforms[0].resolvedSDK == "iphoneos")
        #expect(platforms[1].resolvedTriple == "arm64_32-apple-watchos11.0")
    }

    @Test("Xcode platforms keep Xcode toolchain and require project.schemes")
    func xcodePlatformsUnchanged() throws {
        let json = """
            {
              "project": { "schemes": ["AemiFX"] },
              "platforms": [{ "name": "iOS", "destination": "generic/platform=iOS Simulator" }]
            }
            """
        let config = try Configuration.decode(Data(json.utf8))
        let planner = Planner(configuration: config, project: package)
        let plan = try planner.plan(event: Event(trigger: .nightly, ref: "refs/heads/main"), changedFiles: nil)
        let platformJob = try #require(plan.macOS.first { $0.id == CheckID.platforms })
        #expect(platformJob.swift == "xcode")
        #expect(platformJob.installSwift == false)
    }

    @Test("CoverageFloor parses llvm-cov JSON, evaluates overall & per-module floors, and attaches to macos-debug")
    func coverageFloorParsingAndWiring() throws {
        let llvmCov = """
            {
              "data": [{
                "totals": { "lines": { "covered": 88, "count": 100, "percent": 88.0 } },
                "files": [
                  { "filename": "/repo/Sources/Core/HTTPCore/Parser.swift", "summary": { "lines": { "covered": 90, "count": 100 } } },
                  { "filename": "/repo/Sources/AemiProtobufCore/Wire.swift", "summary": { "lines": { "covered": 70, "count": 100 } } }
                ]
              }]
            }
            """
        let summary = try CoverageFloor.parse(exportJSON: Data(llvmCov.utf8))
        #expect(summary.overallPercent == 88.0)
        #expect(summary.modulePercents["HTTPCore"] == 90.0)
        #expect(summary.modulePercents["AemiProtobufCore"] == 70.0)

        let passing = CoverageFloor(minimum: 85.0, modules: ["HTTPCore": 85.0, "AemiProtobufCore": 65.0])
        #expect(passing.violations(for: summary).isEmpty)

        let failing = CoverageFloor(minimum: 90.0, modules: ["AemiProtobufCore": 80.0, "Missing": 50.0])
        let violations = failing.violations(for: summary)
        #expect(violations.count == 3)

        let configJSON = """
            { "coverage": { "minimum": 85, "modules": { "HTTPCore": 80 } } }
            """
        let config = try Configuration.decode(Data(configJSON.utf8))
        let steps = try StepPlanner(configuration: config, project: package, lock: .builtIn)
            .steps(for: CheckID.macOSDebug)
        guard case .coverageFloor(let floor) = steps.last else {
            Issue.record("expected .coverageFloor at end of macos-debug")
            return
        }
        #expect(floor.minimum == 85)
        #expect(floor.modules["HTTPCore"] == 80)
    }

    @Test("undefinedBehaviorSanitizer and disableXCTest wire cleanly into address sanitizer steps")
    func ubsanAndDisableXCTest() throws {
        let json = """
            { "swift": { "undefinedBehaviorSanitizer": true, "disableXCTest": true } }
            """
        let config = try Configuration.decode(Data(json.utf8))
        let planner = StepPlanner(configuration: config, project: package, lock: .builtIn)
        let linuxSteps = try planner.steps(for: CheckID.linuxAddress)
        let descriptions = linuxSteps.compactMap { step -> String? in
            if case .run(let cmd) = step { return cmd.description }
            return nil
        }
        #expect(descriptions.contains { $0.contains("--sanitize=address --sanitize=undefined") })
        #expect(descriptions.contains { $0.contains("--disable-xctest") })
    }

    @Test("docOptions and selfAnalysis shorthands decode, validate, and plan steps")
    func docOptionsAndSelfAnalysis() throws {
        let json = """
            {
              "commands": [
                {
                  "id": "doc-options",
                  "os": "linux",
                  "docOptions": { "product": "arcleak", "paths": ["README.md", "docs"] }
                },
                {
                  "id": "self-analysis",
                  "after": "linux-debug",
                  "selfAnalysis": { "product": "arcleak", "arguments": ["analyze", "Sources", "--strict", "--no-cache"] }
                }
              ]
            }
            """
        let config = try Configuration.decode(Data(json.utf8))
        _ = try Planner(configuration: config, project: package)
            .plan(
                event: Event(trigger: .push, ref: "refs/heads/main"),
                changedFiles: nil
            )

        let stepPlanner = StepPlanner(configuration: config, project: package, lock: .builtIn)
        let docSteps = try stepPlanner.steps(for: "doc-options")
        guard case .docOptions(_, let docConfig) = docSteps.first else {
            Issue.record("expected .docOptions")
            return
        }
        #expect(docConfig.product == "arcleak")

        let debugSteps = try stepPlanner.steps(for: CheckID.linuxDebug)
        guard case .selfAnalysis(_, let selfConfig) = debugSteps.last else {
            Issue.record("expected .selfAnalysis after linux-debug")
            return
        }
        #expect(selfConfig.product == "arcleak")
    }
}
