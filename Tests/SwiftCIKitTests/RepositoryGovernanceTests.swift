import Foundation
import Testing

@testable import SwiftCIKit

@Suite
struct RepositoryGovernanceTests {
    @Test func `adrProblems catches duplicate numbers, missing successor, and accepts valid ADRs`() {
        let valid: [(name: String, text: String)] = [
            ("0001-first.md", "---\nstatus: superseded\nsuperseded-by: ADR-0002\n---\n"),
            ("0002-second.md", "---\nstatus: accepted\nsupersedes: ADR-0001\n---\n")
        ]
        #expect(RepositoryGovernance.adrProblems(in: valid).isEmpty)

        let broken: [(name: String, text: String)] = [
            ("bad.md", "---\nstatus: accepted\n---\n"),
            ("0001-a.md", "---\nstatus: superseded\n---\n"),
            ("0001-b.md", "---\nstatus: accepted\n---\n")
        ]
        let problems = RepositoryGovernance.adrProblems(in: broken)
        #expect(problems.count >= 3)
    }

    @Test func `recursionFindings detects direct and mutual recursion and ignores clean code`() {
        let clean = [("Clean.swift", "func a() { b() }\nfunc b() { }\n")]
        #expect(RepositoryGovernance.recursionFindings(swift: clean).isEmpty)

        let direct = [("Direct.swift", "func f(_ x: Int) { f(x - 1) }\n")]
        #expect(!RepositoryGovernance.recursionFindings(swift: direct).isEmpty)

        let mutual = [("Mutual.swift", "func a() { b() }\nfunc b() { a() }\n")]
        #expect(!RepositoryGovernance.recursionFindings(swift: mutual).isEmpty)
    }

    @Test func `bannedSwiftRegexFindings catches Regex literals and types while ignoring comments`() {
        let clean = [("Clean.swift", "// Regex(\"\") is forbidden\nlet ok = \"/abc/\"\n")]
        #expect(RepositoryGovernance.bannedSwiftRegexFindings(in: clean).isEmpty)

        let bad = [("Bad.swift", "let r = try Regex(\"foo\")\nlet s = \"hi\".firstMatch(of: r)\n")]
        #expect(!RepositoryGovernance.bannedSwiftRegexFindings(in: bad).isEmpty)
    }
}

@Suite
struct HygieneStepPlanningTests {
    @Test func `HygieneConfig round-trips JSON and plans a hygiene quality step`() throws {
        let json = #"{"adr":true,"noRecursion":true,"noSwiftRegex":true,"sourceStructure":false,"repoHygiene":true}"#
        let decoded = try JSONDecoder().decode(HygieneConfig.self, from: Data(json.utf8))
        #expect(decoded.adr == true)
        #expect(decoded.noRecursion == true)
        #expect(decoded.noSwiftRegex == true)
        #expect(decoded.sourceStructure == false)
        #expect(decoded.repoHygiene == true)
        #expect(decoded.hasAnyCheck)
    }

    @Test func `Configuration.load accepts quality.hygiene without unknown-key rejection`() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "swift-ci-hygiene-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appending(path: ".ci"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data(#"{"quality":{"hygiene":{"adr":true,"noRecursion":true}}}"#.utf8)
            .write(to: dir.appending(path: ".ci/action.json"))
        let loaded = try Configuration.load(root: dir)
        #expect(loaded.quality.hygiene == HygieneConfig(adr: true, noRecursion: true))
    }
}

@Suite
struct FamilyNestedManifestTests {
    @Test func `Family.isManifest matches nested Package.swift while ignoring Tests and Fixtures`() {
        #expect(Family.isManifest("Package.swift"))
        #expect(Family.isManifest("Packages/AtelierCore/Package.swift"))
        #expect(Family.isManifest("Apps/GitDiffViewer/Package.swift"))
        #expect(!Family.isManifest("Tests/Fixtures/Package.swift"))
    }
}
