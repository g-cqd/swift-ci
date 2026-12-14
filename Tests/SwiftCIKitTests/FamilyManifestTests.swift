import Foundation
import SwiftCIKit
import Testing

/// The family's pins read and rewritten as text (`swift-ci family`): only the revisions change.
struct FamilyManifestTests {
    static let old = String(repeating: "a", count: 40)
    static let new = String(repeating: "b", count: 40)
    static let manifest = """
        let package = Package(
            dependencies: [
                .package(url: "https://github.com/g-cqd/AemiJSON.git", revision: "\(old)"),
                // a comment
                .package(
                    url: "https://github.com/Aemi-Studio/aemi",
                    revision: "\(old)"
                ),
                .package(url: "https://github.com/apple/swift-collections.git", "1.7.1" ..< "1.8.0"),
                .package(url: "https://github.com/g-cqd/HTTP.git", branch: "main"),
            ]
        )
        """

    @Test func thePatternsCompile() { #expect(FamilyManifest.expressionsCompile) }

    @Test func pinsAreTheFamilysRevisionEdgesOnly() {
        let pins = FamilyManifest.pins(in: Self.manifest)
        #expect(pins.map(\.package) == ["aemijson", "aemi"])
        #expect(pins.map(\.owner) == ["g-cqd", "Aemi-Studio"])
        #expect(pins.allSatisfy { $0.revision == Self.old })
    }

    @Test func aRewriteChangesOnlyTheRevisionsAsked() {
        let rewritten = FamilyManifest.rewriting(Self.manifest, to: ["aemijson": Self.new])
        #expect(
            rewritten
                == Self.manifest.replacingOccurrences(
                    of: "AemiJSON.git\", revision: \"\(Self.old)",
                    with: "AemiJSON.git\", revision: \"\(Self.new)"
                )
        )
        #expect(FamilyManifest.pins(in: rewritten).map(\.revision) == [Self.new, Self.old])
        #expect(FamilyManifest.rewriting(Self.manifest, to: [:]) == Self.manifest)
    }

    @Test func aWorkflowsSwiftCICommitAndItsCommentMove() {
        let workflow =
            "    uses: g-cqd/swift-ci/.github/workflows/swift-ci.yml@\(Self.old) # swift-ci aaaaaaa\n      - uses: g-cqd/swift-ci@\(Self.old)\n"
        #expect(FamilyManifest.swiftCIRevisions(in: workflow) == [Self.old, Self.old])
        let rewritten = FamilyManifest.rewritingSwiftCI(workflow, to: Self.new)
        #expect(
            rewritten
                == "    uses: g-cqd/swift-ci/.github/workflows/swift-ci.yml@\(Self.new) # swift-ci bbbbbbb\n      - uses: g-cqd/swift-ci@\(Self.new)\n"
        )
    }

    /// Resolved through mirrors to the local clones, a pin is recorded as `localSourceControl`, which SwiftPM rejects once the
    /// mirrors are gone; its location is still the URL, so it is put back as `remoteSourceControl`. A real local path stays.
    @Test func aPinResolvedThroughAMirrorIsRecordedAsRemoteAgain() {
        let resolved = """
            {
              "pins" : [
                {
                  "identity" : "aemi",
                  "kind" : "localSourceControl",
                  "location" : "https://github.com/Aemi-Studio/aemi.git",
                  "state" : { "revision" : "0bae2edb1a89bd3d931fb3122c2184cc5c368834" }
                },
                {
                  "identity" : "vendored",
                  "kind" : "localSourceControl",
                  "location" : "/Users/x/vendored",
                  "state" : { "revision" : "1111111111111111111111111111111111111111" }
                }
              ]
            }
            """
        let fixed = FamilyManifest.remoteKinds(in: resolved)
        let remote =
            "\"kind\" : \"remoteSourceControl\",\n      \"location\" : \"https://github.com/Aemi-Studio/aemi.git\""
        let local = "\"kind\" : \"localSourceControl\",\n      \"location\" : \"/Users/x/vendored\""
        #expect(resolved.contains(local) && !resolved.contains(remote))
        #expect(fixed.contains(remote) && fixed.contains(local))
        #expect(fixed.count == resolved.count + 1, "only the one kind changes")
    }

    @Test func versionPinsAreReadAndRewritten() {
        let versioned = """
            .package(url: "https://github.com/g-cqd/Aemi.git", from: "0.1.0"),
            .package(url: "https://github.com/g-cqd/AemiJSON.git", exact: "0.2.0"),
            .package(url: "https://github.com/g-cqd/AemiHTTP.git", revision: "\(Self.old)"),
            """
        let pins = FamilyManifest.pins(in: versioned)
        #expect(pins.map(\.package) == ["aemi", "aemijson", "aemihttp"])
        #expect(pins.map(\.kind) == [.from, .exact, .revision])
        #expect(pins.map(\.revision) == ["0.1.0", "0.2.0", Self.old])

        let migrated = FamilyManifest.rewritingVersions(
            versioned,
            to: ["aemi": "0.1.1", "aemihttp": "0.1.0"],
            kind: .from
        )
        #expect(migrated.contains(#"Aemi.git", from: "0.1.1""#))
        #expect(migrated.contains(#"AemiJSON.git", exact: "0.2.0""#))
        #expect(migrated.contains(#"AemiHTTP.git", from: "0.1.0""#))

        // Type-safety guard: a 40-char SHA never corrupts a `from:`/`exact:` pin,
        // and a SemVer string rewrites `from:`/`exact:` without touching `revision:` pins.
        let safe = FamilyManifest.rewriting(
            versioned,
            to: ["aemi": Self.new, "aemijson": "0.2.5", "aemihttp": Self.new]
        )
        #expect(safe.contains(#"Aemi.git", from: "0.1.0""#))
        #expect(safe.contains(#"AemiJSON.git", exact: "0.2.5""#))
        #expect(safe.contains(#"AemiHTTP.git", revision: "\#(Self.new)""#))

        let helper = """
            familyDependency("Aemi", from: "0.1.7"),
            familyDependency("AemiHTML", exact: "0.1.3"),
            """
        let helperPins = FamilyManifest.pins(in: helper)
        #expect(helperPins.map(\.package) == ["aemi", "aemihtml"])
        #expect(helperPins.map(\.kind) == [.from, .exact])
        let rewrittenHelper = FamilyManifest.rewriting(helper, to: ["aemi": "0.1.8", "aemihtml": "0.1.4"])
        #expect(rewrittenHelper.contains(#"familyDependency("Aemi", from: "0.1.8")"#))
        #expect(rewrittenHelper.contains(#"familyDependency("AemiHTML", exact: "0.1.4")"#))
    }
}
