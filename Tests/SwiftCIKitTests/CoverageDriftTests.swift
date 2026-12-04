import Testing

@testable import SwiftCIKit

struct CoverageDriftTests {
    static let diff = """
        diff --git a/.ci/action.json b/.ci/action.json
        index 1..2 100644
        --- a/.ci/action.json
        +++ b/.ci/action.json
        @@ -3 +3 @@
        -    "linuxRaceSuppressions": []
        +    "linuxRaceSuppressions": ["Mine"]
        diff --git a/Sources/A/a.swift b/Sources/A/a.swift
        --- a/Sources/A/a.swift
        +++ b/Sources/A/a.swift
        @@ -10,2 +10,3 @@ func f() {
        -    // @fc:accept lock-gap -- old reason
        -    let x = 1
        +    let x = 1 // nosemgrep: swift-read-whole-file-unbounded
        +    // @dl:disable near-clone -- generated
        +    let y = 2
        @@ -40,0 +42 @@
        +    // a comment that names no marker
        diff --git a/Sources/B/new.swift b/Sources/B/new.swift
        new file mode 100644
        --- /dev/null
        +++ b/Sources/B/new.swift
        @@ -0,0 +1,2 @@
        +// swiftlint:disable all
        +let z = 0
        diff --git a/Tools/.dolly.json b/Tools/.dolly.json
        deleted file mode 100644
        --- a/Tools/.dolly.json
        +++ /dev/null
        @@ -1 +0,0 @@
        -{}
        """

    @Test func `configuration files and suppressions, with their lines, added and removed`() {
        let report = CoverageDrift.report(diff: Self.diff)
        #expect(report.configuration == [".ci/action.json", "Tools/.dolly.json"])
        let summary = report.suppressions.map { "\($0.added ? "+" : "-") \($0.file):\($0.line) \($0.text)" }
        #expect(
            summary == [
                "- Sources/A/a.swift:10 // @fc:accept lock-gap -- old reason",
                "+ Sources/A/a.swift:10 let x = 1 // nosemgrep: swift-read-whole-file-unbounded",
                "+ Sources/A/a.swift:11 // @dl:disable near-clone -- generated",
                "+ Sources/B/new.swift:1 // swiftlint:disable all"
            ]
        )
        #expect(CoverageDrift.report(diff: "").isEmpty)
    }

    @Test func `warnings escape what a crafted path or comment could use to forge a command`() {
        let report = CoverageDrift.Report(
            configuration: [],
            suppressions: [.init(file: "a,b:c.swift", line: 3, text: "// @dl:accept x\n::error::forged %", added: true)]
        )
        #expect(
            CoverageDrift.lines(report, inActions: true) == [
                "::warning file=a%2Cb%3Ac.swift,line=3,title=Suppression::this change adds a suppression:"
                    + " // @dl:accept x%0A::error::forged %25"
            ]
        )
        #expect(
            CoverageDrift.lines(report, inActions: false) == [
                "[COVERAGE] a,b:c.swift:3: this change adds a suppression: // @dl:accept x\n::error::forged %"
            ]
        )
    }
}
