import Foundation
import ProjectKit
import SwiftCIKit
import Testing

@Suite("ProjectKit Gates in swift-ci")
struct ProjectKitGatesTests {
    @Test(
        "action.json decodes quality.rules, quality.package, quality.ratchets, and determinism/apiStability/formal commands"
    )
    func decodesAllNewConfigurationBlocks() throws {
        let json = """
            {
              "quality": {
                "rules": {
                  "presets": ["no-gcd", "no-work-markers"],
                  "custom": [
                    {
                      "id": "rfc-citation",
                      "mode": "require-per-file",
                      "pattern": "RFC\\\\s*[0-9]|§",
                      "include": ["Sources/**/*Parser.swift"],
                      "stripComments": false,
                      "message": "parser must cite RFC"
                    }
                  ]
                },
                "package": {
                  "layers": { "allowed": { "Core": [], "App": ["Core"] } },
                  "pins": { "forbidBranches": true, "canonicalURLs": { "aemi": "https://github.com/g-cqd/Aemi.git" } },
                  "requiredSettings": ["swiftLanguageMode(.v6)"],
                  "forbiddenDependencies": ["swift-nio"],
                  "declaredImports": true
                },
                "ratchets": {
                  "records": [
                    { "directory": "docs/adr", "style": "four-digit", "checkADRFrontMatter": true }
                  ]
                }
              },
              "commands": [
                {
                  "id": "determinism",
                  "title": "Determinism",
                  "determinism": { "executable": "fcheck", "paths": ["Sources"] }
                },
                {
                  "id": "api-stability",
                  "title": "API Stability",
                  "apiStability": {}
                },
                {
                  "id": "formal",
                  "title": "Formal Verification",
                  "formal": {
                    "fcheckVerify": true,
                    "emitSMT2": "Proofs/smt",
                    "fcheckProofs": true,
                    "leanProjects": ["Proofs/Spec"]
                  }
                }
              ]
            }
            """
        let config = try configuration(json)
        #expect(config.quality.rules?.presets == [.noGCD, .noWorkMarkers])
        #expect(config.quality.rules?.custom.count == 1)
        #expect(config.quality.package?.declaredImports == true)
        #expect(config.quality.package?.forbiddenDependencies == ["swift-nio"])
        #expect(config.quality.ratchets?.records.count == 1)
        #expect(config.commands.count == 3)

        let project = Project(kind: .package, linux: true, formatters: [], corpus: ["Sources"])
        let planner = StepPlanner(configuration: config, project: project, lock: .builtIn)

        let qualitySteps = try planner.steps(for: CheckID.quality)
        #expect(qualitySteps.contains { if case .qualityRules = $0 { true } else { false } })
        #expect(qualitySteps.contains { if case .packageGate = $0 { true } else { false } })
        #expect(qualitySteps.contains { if case .ratchetGate = $0 { true } else { false } })

        let detSteps = try planner.steps(for: "determinism")
        #expect(detSteps.count == 1)
        if case .determinism(_, let det) = detSteps[0] {
            #expect(det.executable == "fcheck")
        } else {
            Issue.record("expected .determinism step")
        }

        let apiSteps = try planner.steps(for: "api-stability")
        #expect(apiSteps.count == 1)
        if case .apiStability = apiSteps[0] {} else { Issue.record("expected .apiStability step") }

        let formalSteps = try planner.steps(for: "formal")
        #expect(formalSteps.count == 4)  // install fcheck + verify + proofs + lean
    }

    @Test("DeterminismConfig.deterministicShuffle is reproducible and preserves all elements")
    func deterministicShuffle() {
        let items = (1 ... 12).map { "Sources/File\($0).swift" }
        let a = DeterminismConfig.deterministicShuffle(items, seed: 42)
        let b = DeterminismConfig.deterministicShuffle(items, seed: 42)
        #expect(a == b)
        #expect(a != items)
        #expect(a.sorted() == items.sorted())
    }
}
