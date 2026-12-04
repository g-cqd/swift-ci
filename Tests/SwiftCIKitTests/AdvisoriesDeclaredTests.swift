import Foundation
import Testing

@testable import SwiftCIKit

struct AdvisoriesDeclaredTests {
    static let manifest = """
        // swift-tools-version: 6.1
        import PackageDescription
        let deps: [Package.Dependency] = [
            .package(url: "https://github.com/swiftlang/swift-syntax.git", "603.0.0" ..< "605.0.0"),
            .package(url: "https://github.com/apple/swift-crypto.git", "4.0.0" ..< "6.0.0"),
            .package(
                url: "https://github.com/apple/swift-nio.git",
                from: "2.100.0"
            ),
            .package(url: "https://github.com/a/minor.git", .upToNextMinor(from: "1.2.3")),
            .package(url: "https://github.com/a/major.git", .upToNextMajor(from: "1.2.3")),
            .package(url: "https://github.com/a/exact.git", exact: "1.0.2"),
            .package(url: "https://github.com/a/closed.git", "1.0.0" ... "1.4.0"),
            .package(url: "https://github.com/a/branch.git", branch: "main"),
            .package(url: "https://github.com/a/rev.git", revision: "abc"),
            .package(path: "../Local"),
        ]
        """

    @Test func `every literal requirement form, with its line; branch, revision and path skipped`() {
        let found = Advisories.declarations(manifest: Self.manifest, file: "Package.swift")
        let summary = found.map { "\($0.line) \($0.lower) \($0.upper ?? "-") \($0.upperIncluded)" }
        #expect(
            summary == [
                "4 603.0.0 605.0.0 false", "5 4.0.0 6.0.0 false", "6 2.100.0 3.0.0 false", "10 1.2.3 1.3.0 false",
                "11 1.2.3 2.0.0 false", "12 1.0.2 1.0.2 true", "13 1.0.0 1.4.0 true"
            ]
        )
        #expect(found[1].location == "https://github.com/apple/swift-crypto.git")
    }

    @Test func `a range admitting an affected version is found at its lowest such version`() throws {
        let crypto = Advisories.Declaration(
            location: "https://github.com/apple/swift-crypto.git",
            file: "Package.swift",
            line: 5,
            lower: "4.0.0",
            upper: "6.0.0",
            upperIncluded: false
        )
        #expect(Advisories.lowestAdmitted(crypto, affected: "<=5.1.1") == "4.0.0")
        // The overlap starts at the advisory's own lower bound when that is above the declared one.
        var raised = crypto
        raised.lower = "3.0.0"
        #expect(Advisories.lowestAdmitted(raised, affected: ">= 4.0.0, <= 5.1.1") == "4.0.0")
        #expect(Advisories.lowestAdmitted(raised, affected: "4.1.0 - 4.3.0") == "4.1.0")
        // Raised past the fix: nothing admitted.
        raised.lower = "5.2.0"
        #expect(Advisories.lowestAdmitted(raised, affected: "<=5.1.1") == nil)
        // An affected range wholly above the declared one.
        var low = crypto
        low.upper = "4.0.0"
        low.lower = "3.0.0"
        #expect(Advisories.lowestAdmitted(low, affected: ">= 4.0.0, <= 5.1.1") == nil)
        var exact = crypto
        exact.lower = "5.1.1"
        exact.upper = "5.1.1"
        exact.upperIncluded = true
        #expect(Advisories.lowestAdmitted(exact, affected: "<=5.1.1") == "5.1.1")
    }

    @Test func `manifests are checked against the table, each repository asked once`() throws {
        let sandbox = try Sandbox(["Package.swift": Self.manifest, "Benchmarks/Package.swift": Self.manifest])
        let table = AdvisoriesTests.Table()
        let source = CachedAdvisories(table)
        let findings = try Advisories.checkDeclared(
            top: sandbox.root,
            manifests: ["Package.swift", "Benchmarks/Package.swift"],
            source: source
        )
        #expect(
            findings.map(\.advisory.id)
                == Array(repeating: ["GHSA-c24m-vphm-p22w", "GHSA-rch3-xxjq-365j", "GHSA-9m44-rr2w-ppp7"], count: 2)
                .flatMap { $0 }
        )
        #expect(
            findings.first?.description
                .hasPrefix("Package.swift:5: https://github.com/apple/swift-crypto.git admits 4.0.0") == true
        )
        #expect(table.calls.repositories.filter { $0 == "apple/swift-crypto" }.count == 1)
    }
}
