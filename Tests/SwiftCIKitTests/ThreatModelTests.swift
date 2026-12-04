import Foundation
import Testing

@testable import SwiftCIKit

struct ThreatModelTests {
    static let model = """
        # Threat model

        ## Inputs

        Everything the tool reads.

        | Input | Source | Trust | Limit | Tests |
        |---|---|---|---|---|
        | Swift sources | pull request | untrusted | 8 MiB per file | `oversized file is skipped`, `deep nesting` |
        | Configuration | pull request | partly trusted | none | |
        | The toolchain | runner image | trusted | — | |
        | Cache | previous run | untrusted | 64 MiB | `a tampered cache is rejected` |

        ## Trust boundaries

        The checkout is untrusted; the runner is not.
        """

    static let tests = """
        @Test func `oversized file is skipped`() {}
        @Test("deep nesting") func nesting() {}
        """

    @Test func `the inputs table, columns found by their headers`() throws {
        let inputs = try #require(ThreatModel.inputs(markdown: Self.model))
        #expect(inputs.map(\.name) == ["Swift sources", "Configuration", "The toolchain", "Cache"])
        #expect(inputs[0].tests == ["oversized file is skipped", "deep nesting"] && inputs[0].line == 9)
        #expect(inputs.map(\.isTrusted) == [false, false, true, false])
    }

    @Test func `untrusted inputs need a limit and tests that exist; trusted ones need neither`() {
        let findings = ThreatModel.check(markdown: Self.model, testSources: Self.tests).map(\.description)
        #expect(
            findings == [
                "line 10: untrusted input 'Configuration' states no limit",
                "line 10: untrusted input 'Configuration' names no hostile-input test",
                "line 12: test `a tampered cache is rejected` of 'Cache' is not in the tests"
            ]
        )
    }

    @Test func `a missing section, table or file is a finding`() throws {
        #expect(
            ThreatModel.check(markdown: "# Threat model\n", testSources: "").map(\.description) == [
                "no `## Inputs` section"
            ]
        )
        #expect(
            ThreatModel.check(markdown: "## Inputs\n\nNone yet.\n\n## Other\n", testSources: "").map(\.description) == [
                "`## Inputs` has no table with Input, Trust, Limit and Tests columns",
                "no `## Trust boundaries` section"
            ]
        )
        let sandbox = try Sandbox([:])
        #expect(
            ThreatModel.check(root: sandbox.root, path: "THREAT_MODEL.md").first?.message
                .hasPrefix("no THREAT_MODEL.md") == true
        )
        let complete = try Sandbox([
            "THREAT_MODEL.md": Self.model.replacingOccurrences(of: "| none | |", with: "| 1 MiB | `deep nesting` |")
                .replacingOccurrences(of: "`a tampered cache is rejected`", with: "`oversized file is skipped`"),
            "Tests/T/T.swift": Self.tests
        ])
        #expect(ThreatModel.check(root: complete.root, path: "THREAT_MODEL.md").isEmpty)
    }
}
