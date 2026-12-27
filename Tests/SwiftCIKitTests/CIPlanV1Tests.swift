import Foundation
import SwiftCIKit
import Testing

struct CIPlanV1Tests {
    @Test func `ci-plan/v1 projects quality into Wave 0 gating Wave 1 Linux and macOS jobs`() throws {
        let plan = try Planner(configuration: try configuration("{}"), project: package)
            .plan(
                event: Event(trigger: .pullRequest, ref: "refs/pull/1/merge"),
                changedFiles: ["Sources/A/a.swift"]
            )
        let v1 = CIPlanV1(plan: plan)
        #expect(v1.schema == "ci-plan/v1")
        #expect(v1.toolchain == "swift")
        #expect(v1.waves.count == 2)
        #expect(v1.waves[0].wave == 0)
        #expect(v1.waves[0].failFast)
        #expect(v1.waves[0].jobs == [CheckID.quality])
        #expect(v1.waves[1].wave == 1)
        #expect(!v1.waves[1].failFast)
        #expect(v1.waves[1].jobs.contains(CheckID.macOSDebug))

        let quality = try #require(v1.jobs.first { $0.id == CheckID.quality })
        #expect(quality.wave == 0)
        #expect(quality.needs.isEmpty)
        #expect(quality.os == "linux")
        #expect(quality.affected)
        #expect(quality.strict)
        #expect(quality.command == "swift-ci run quality")

        let macOS = try #require(v1.jobs.first { $0.id == CheckID.macOSDebug })
        #expect(macOS.wave == 1)
        #expect(macOS.needs == [CheckID.quality])
        #expect(macOS.os == "macos")
        #expect(macOS.arch == "arm64")

        // Verify JSON wire keys match schemas/ci-plan-v1.schema.json exactly.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(v1)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["schema"] as? String == "ci-plan/v1")
        #expect(object["toolchain"] as? String == "swift")
        let jobs = try #require(object["jobs"] as? [[String: Any]])
        let required: Set<String> = [
            "id", "wave", "runner", "needs", "command", "cache_key",
            "affected", "os", "arch", "cadence", "strict", "artifacts"
        ]
        for job in jobs {
            #expect(required.isSubset(of: Set(job.keys)))
        }
    }

    @Test func `ci-plan/v1 produces empty waves and jobs when plan is skipped`() throws {
        let plan = try Planner(configuration: try configuration("{}"), project: package)
            .plan(
                event: Event(trigger: .pullRequest, ref: "refs/pull/2/merge"),
                changedFiles: ["README.md"]
            )
        let v1 = CIPlanV1(plan: plan)
        #expect(v1.schema == "ci-plan/v1")
        #expect(v1.waves.isEmpty)
        #expect(v1.jobs.isEmpty)
    }
}
