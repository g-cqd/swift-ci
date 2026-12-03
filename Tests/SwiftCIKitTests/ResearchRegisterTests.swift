import Foundation
import Testing

@testable import SwiftCIKit

struct ResearchRegisterTests {
    static let register = """
        # Research register

        ## Graphs

        ### Cooper, Harvey & Kennedy 2001, A Simple, Fast Dominance Algorithm
        - status: applied
        - recommends: iterate the dominator intersection over reverse postorder
        - applied: `Sources/Dominators.swift`
        - test: `Tests/DominatorsTests.swift` "brute force"
        - challenge: `Tests/DominatorsTests.swift` "irreducible"
        - benchmark: n/a: built once per function, never on a hot path
        - leveraged: `arcleak:Sources/Rule.swift`

        ### Lengauer & Tarjan 1979, A Fast Algorithm for Finding Dominators in a Flowgraph
        - status: rejected
        - reason: slower than CHK below 30 000 nodes
        - benchmark: `Benchmarks/Dominators.swift`

        ### Andersen 1994, Program Analysis and Specialization for C
        - status: not-applicable
        - reason: Swift's reference semantics are resolved by the type checker
        """

    static func resolving(_ files: [String: String]) -> (ResearchRegister.Reference) -> ResearchRegister.Resolution {
        { reference in
            if reference.repository != nil { return .unchecked }
            guard let text = files[reference.path] else { return .missing("\(reference.path) does not exist") }
            guard let wanted = reference.text else { return .found }
            return text.contains(wanted) ? .found : .missing("\(reference.path) does not contain \"\(wanted)\"")
        }
    }

    static let files = [
        "Sources/Dominators.swift": "",
        "Tests/DominatorsTests.swift": "agrees with brute force; irreducible loops",
        "Benchmarks/Dominators.swift": ""
    ]

    @Test func `entries are the third-level headings with their fields, ended by a higher heading`() {
        let entries = ResearchRegister.parse(Self.register + "\n## Notes\n- status: applied\n")
        #expect(entries.map { String($0.heading.prefix(12)) } == ["Cooper, Harv", "Lengauer & T", "Andersen 199"])
        #expect(entries[0].fields["status"]?.value == "applied")
        #expect(entries[0].fields["leveraged"]?.line == 12)
        #expect(entries[2].fields.count == 2)
    }

    @Test func `references are code spans naming files, with the text they must contain`() {
        let found = ResearchRegister.references(
            in: "`Tests/A.swift` \"matches brute force\", `arcleak:Sources/B.swift`, `--strict`, `x`, `README.md`"
        )
        #expect(
            found == [
                .init(repository: nil, path: "Tests/A.swift", text: "matches brute force"),
                .init(repository: "arcleak", path: "Sources/B.swift", text: nil),
                .init(repository: nil, path: "README.md", text: nil)
            ]
        )
    }

    @Test func `a complete register passes, and counts what it resolved and left to the family`() {
        let citations = [
            ResearchRegister.Citation(file: "Sources/Dominators.swift", line: 3, year: "2001", words: ["Cooper"])
        ]
        let report = ResearchRegister.check(
            register: Self.register,
            name: "docs/research.md",
            citations: citations,
            resolve: Self.resolving(Self.files)
        )
        #expect(report.problems == [])
        #expect(report.counts == [.applied: 1, .rejected: 1, .notApplicable: 1])
        #expect(report.resolved == 4)
        #expect(report.unchecked == 1)
        #expect(report.waived.count == 1)
    }

    @Test func `each status needs its evidence, and every reference must resolve`() {
        let broken = """
            ### Kildall 1973, A Unified Approach to Global Program Optimization
            - status: applied
            - applied: `Sources/Dataflow.swift`
            - test: `Tests/DominatorsTests.swift` "never written"
            - benchmark: n/a

            ### Steensgaard 1996, Points-to Analysis in Almost Linear Time
            - status: rejected
            - reason: imprecise

            ### Bacon & Sweeney 1996, Fast Static Analysis of C++ Virtual Function Calls
            - status: deferred
            - colour: blue
            """
        let report = ResearchRegister.check(
            register: broken,
            name: "r.md",
            citations: [],
            resolve: Self.resolving(Self.files)
        )
        #expect(
            report.problems == [
                "r.md:1: Kildall 1973, A Unified Approach to Global Program Optimization: applied, but 'challenge' names no file",
                "r.md:1: Kildall 1973, A Unified Approach to Global Program Optimization: applied, but 'leveraged' names no file",
                "r.md:1: Kildall 1973, A Unified Approach to Global Program Optimization: applied, but 'benchmark' names no file (or 'n/a: <why>')",
                "r.md:3: Kildall 1973, A Unified Approach to Global Program Optimization: applied: Sources/Dataflow.swift does not exist",
                "r.md:4: Kildall 1973, A Unified Approach to Global Program Optimization: test: Tests/DominatorsTests.swift does not contain \"never written\"",
                "r.md:7: Steensgaard 1996, Points-to Analysis in Almost Linear Time: rejected, but no 'benchmark', 'challenge' or 'test' shows why",
                "r.md:11: Bacon & Sweeney 1996, Fast Static Analysis of C++ Virtual Function Calls: unknown field 'colour'",
                "r.md:11: Bacon & Sweeney 1996, Fast Static Analysis of C++ Virtual Function Calls: status must be one of applied, rejected, not-applicable, open"
            ]
        )
    }

    @Test func `an open entry needs a reason, is listed, and fails only under strict`() {
        let register = "### Andersen 1994, Program Analysis\n- status: open\n- reason: no alias pass yet\n"
        let lenient = ResearchRegister.check(register: register, name: "r.md", citations: [], resolve: { _ in .found })
        #expect(lenient.problems == [])
        #expect(lenient.open == ["Andersen 1994, Program Analysis: no alias pass yet"])
        let strict = ResearchRegister.check(
            register: register,
            name: "r.md",
            citations: [],
            strict: true,
            resolve: { _ in .found }
        )
        #expect(strict.problems == ["r.md: open (--strict): Andersen 1994, Program Analysis: no alias pass yet"])
        let bare = ResearchRegister.check(
            register: "### Andersen 1994\n- status: open\n",
            name: "r.md",
            citations: [],
            resolve: { _ in .found }
        )
        #expect(bare.problems == ["r.md:1: Andersen 1994: open without a 'reason'"])
    }

    @Test func `a citation in a comment or the documentation needs an entry with its year and a cited word`() {
        let swift = """
            /// Dominators by Cooper, Harvey & Kennedy (2001), not Lengauer–Tarjan.
            let limit = 2001  // 2001 nodes
            // Kept since 2019-04 for Bourdoncle (1993).
            // A run over 1500 files.
            /// Not a citation: `2001` in a code span. Seconds since 1970.
            """
        let citations = ResearchRegister.citations(in: swift, file: "Sources/D.swift")
        #expect(citations.map(\.year) == ["2001", "1993"])
        #expect(citations[0].words == ["Dominators", "Cooper", "Harvey", "Kennedy"])
        let markdown = "Run `swift test` in 2024.\n```\nKildall 1973\n```\nRefined by Kam & Ullman 1976.\n"
        #expect(ResearchRegister.citations(in: markdown, file: "docs/a.md").map(\.year) == ["2024", "1976"])

        let report = ResearchRegister.check(
            register: Self.register,
            name: "docs/research.md",
            citations: citations,
            resolve: Self.resolving(Self.files)
        )
        #expect(
            report.problems == [
                "Sources/D.swift:3: cites Kept Bourdoncle 1993, which no entry of docs/research.md covers"
            ]
        )
    }

    @Test func `the citing files are the sources, the documentation and the proofs, once each, without the register`()
        throws
    {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("research-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        for path in [
            "Sources/A/A.swift", "docs/research.md", "docs/guide.md", "proofs/P/Q.lean", "Sources/.build/x.swift",
            "Tests/T.swift", "README.md", "docs/CHANGELOG.md", "Sources/A/data.json"
        ] {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data().write(to: url)
        }
        #expect(
            ResearchRegister.citingFiles(root: root, register: "docs/research.md")
                == ["README.md", "Sources/A/A.swift", "docs/guide.md", "proofs/P/Q.lean"]
        )
    }

    @Test
    func
        `a reference resolves against the repository, a quoted text against the file, another repo's only with the family`()
        throws
    {
        let family = FileManager.default.temporaryDirectory.appendingPathComponent("family-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: family) }
        let root = family.appendingPathComponent("analyzerkit")
        let other = family.appendingPathComponent("arcleak/Sources")
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("Tests"),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try Data("matches brute force".utf8).write(to: root.appendingPathComponent("Tests/D.swift"))
        try Data().write(to: other.appendingPathComponent("Rule.swift"))

        let alone = ResearchRegister.resolver(root: root, family: nil)
        let together = ResearchRegister.resolver(root: root, family: family)
        #expect(alone(.init(repository: nil, path: "Tests/D.swift", text: "brute force")) == .found)
        #expect(
            alone(.init(repository: nil, path: "Tests/D.swift", text: "oracle"))
                == .missing("Tests/D.swift does not contain \"oracle\"")
        )
        #expect(alone(.init(repository: nil, path: "Tests/E.swift")) == .missing("Tests/E.swift does not exist"))
        #expect(alone(.init(repository: "arcleak", path: "Sources/Rule.swift")) == .unchecked)
        #expect(together(.init(repository: "arcleak", path: "Sources/Rule.swift")) == .found)
        #expect(
            together(.init(repository: "arcleak", path: "Sources/Gone.swift"))
                == .missing("arcleak:Sources/Gone.swift does not exist")
        )
    }
}
