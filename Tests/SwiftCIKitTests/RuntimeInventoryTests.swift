import Foundation
import Testing

@testable import SwiftCIKit

struct RuntimeInventoryTests {
    @Test func `the toolchain tag from swift --version; none from a development build`() {
        #expect(
            RuntimeInventory.toolchainTag(
                swiftVersion: "Swift version 6.4.2 (swift-6.4.2-RELEASE)\nTarget: x86_64-unknown-linux-gnu\n"
            ) == "swift-6.4.2-RELEASE"
        )
        #expect(RuntimeInventory.toolchainTag(swiftVersion: "Swift version 6.5-dev (LLVM abc, Swift def)") == nil)
    }

    @Test func `each library to the swiftlang repository it is built from`() {
        #expect(RuntimeInventory.project(of: "lib_FoundationICU.so") == "swift-foundation-icu")
        #expect(RuntimeInventory.project(of: "libFoundationEssentials.so") == "swift-foundation")
        #expect(RuntimeInventory.project(of: "libFoundation.so") == "swift-corelibs-foundation")
        #expect(RuntimeInventory.project(of: "libFoundationNetworking.so") == "swift-corelibs-foundation")
        #expect(RuntimeInventory.project(of: "libBlocksRuntime.so") == "swift-corelibs-libdispatch")
        #expect(RuntimeInventory.project(of: "libswiftCore.so") == "swift")
    }

    @Test func `ICU's version from its data package name and the version string beside it`() {
        func library(_ strings: [String]) -> [UInt8] {
            var bytes: [UInt8] = [0x7F, 0x45, 0x4C, 0x46, 0x02]
            for text in strings { bytes += Array(text.utf8) + [0, 0xFF] }
            return bytes
        }
        #expect(RuntimeInventory.icuVersion(library: library(["icudt76l", "x", "76.1", "icudt76l-brkitr"])) == "76.1")
        // Another number before it is not taken for the version; a major without a full version is the major.
        #expect(RuntimeInventory.icuVersion(library: library(["27.7.7", "icudt74l", "74.2.1"])) == "74.2.1")
        #expect(RuntimeInventory.icuVersion(library: library(["icudt77l"])) == "77")
        #expect(RuntimeInventory.icuVersion(library: library(["76.1"])) == nil)
    }

    @Test func `the SBOM lists bundled libraries once per toolchain, ICU with its CPE, and the dependency graph`()
        throws
    {
        let sandbox = try Sandbox([
            "Package.resolved": AdvisoriesTests.resolved([
                ("swift-crypto", "https://github.com/apple/swift-crypto.git", "5.2.0"),
                ("swift-asn1", "https://github.com/apple/swift-asn1.git", "1.7.4")
            ])
        ])
        let icu = RuntimeInventory.Library(
            file: "lib_FoundationICU.so",
            sha256: "aa",
            project: "swift-foundation-icu",
            icu: "76.1"
        )
        let core = RuntimeInventory.Library(file: "libswiftCore.so", sha256: "bb", project: "swift", icu: nil)
        let inventories = [
            RuntimeInventory(
                archive: "t-1.0.0-linux-x86_64.tar.gz",
                toolchain: "swift-6.4.2-RELEASE",
                libraries: [icu, core]
            ),
            RuntimeInventory(
                archive: "t-1.0.0-linux-aarch64.tar.gz",
                toolchain: "swift-6.4.2-RELEASE",
                libraries: [icu]
            )
        ]
        let tree = """
            {"identity": "tool", "dependencies": [
              {"identity": "swift-crypto", "dependencies": [{"identity": "swift-asn1", "dependencies": []}]}
            ]}
            """
        let graph = try JSONDecoder().decode(SBOM.DependencyNode.self, from: Data(tree.utf8)).edges()
        let data = try SBOM.generate(
            name: "tool",
            version: "1.0.0",
            packageResolved: sandbox.root.appendingPathComponent("Package.resolved"),
            licenses: ["swift-crypto": "Apache-2.0"],
            graph: graph,
            runtime: inventories
        )
        let document = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let components = try #require(document["components"] as? [[String: Any]])
        #expect(
            components.map { $0["name"] as? String } == [
                "swift-asn1", "swift-crypto", "lib_FoundationICU.so", "icu", "libswiftCore.so"
            ]
        )
        let icuComponent = try #require(components.first { $0["name"] as? String == "icu" })
        #expect(icuComponent["version"] as? String == "76.1")
        #expect(
            icuComponent["cpe"] as? String
                == "cpe:2.3:a:unicode:international_components_for_unicode:76.1:*:*:*:*:*:*:*"
        )
        #expect(components[2]["version"] as? String == "swift-6.4.2-RELEASE")
        #expect((components[2]["hashes"] as? [[String: String]])?.first?["content"] == "aa")
        let dependencies = try #require(document["dependencies"] as? [[String: Any]])
        let edges = Dictionary(
            uniqueKeysWithValues: dependencies.map { ($0["ref"] as? String ?? "", $0["dependsOn"] as? [String] ?? []) }
        )
        #expect(edges["pkg:swift/tool@1.0.0"] == ["pkg:swift/github.com/apple/swift-crypto@5.2.0"])
        #expect(
            edges["pkg:swift/github.com/apple/swift-crypto@5.2.0"] == ["pkg:swift/github.com/apple/swift-asn1@1.7.4"]
        )
        #expect(edges["pkg:swift/github.com/apple/swift-asn1@1.7.4"] == [])
        let metadata = try #require((document["metadata"] as? [String: Any])?["component"] as? [String: Any])
        #expect(metadata["bom-ref"] as? String == "pkg:swift/tool@1.0.0")
    }

    @Test func `the artifact scan runs nightly and on a manual run, skipped runs included, for projects that release`()
        throws
    {
        let releasing = Planner(
            configuration: try configuration(#"{"release": {"executables": ["tool"]}}"#),
            project: package
        )
        let main = "refs/heads/main"
        for trigger in Trigger.allCases {
            let expected = trigger == .nightly || trigger == .dispatch
            #expect(
                try releasing.plan(event: Event(trigger: trigger, ref: main), changedFiles: nil).artifacts == expected
            )
        }
        let idle = try releasing.plan(
            event: Event(trigger: .nightly, ref: main),
            changedFiles: nil,
            hoursSinceLastCommit: 500
        )
        #expect(idle.skipped != nil && idle.artifacts)
        let library = Planner(configuration: try configuration("{}"), project: package)
        #expect(try !library.plan(event: Event(trigger: .nightly, ref: main), changedFiles: nil).artifacts)
        let narrowed = Planner(
            configuration: try configuration(
                #"{"release": {"executables": ["tool"]}, "checks": {"artifacts": ["tag"]}}"#
            ),
            project: package
        )
        #expect(try narrowed.plan(event: Event(trigger: .tag, ref: "refs/tags/v1.0.0"), changedFiles: nil).artifacts)
        #expect(try !narrowed.plan(event: Event(trigger: .nightly, ref: main), changedFiles: nil).artifacts)
    }
}

struct PublisherForeignArchiveTests {
    @Test func `archives, digests and inventories of another version are foreign; this tag's and other files are not`()
        throws
    {
        let names = [
            "fcheck-0.7.3-linux-x86_64.tar.gz", "fcheck-0.7.3-linux-x86_64.tar.gz.sha256",
            "fcheck-0.7.3-linux-x86_64.tar.gz.runtime.json", "fcheck-0.7.3-macos-arm64.tar.gz",
            "fcheck-0.7.4-linux-x86_64.tar.gz", "fcheck-0.7.4-linux-x86_64.tar.gz.sha256",
            "fcheck-0.7.4-macos-arm64.tar.gz", "fcheck-0.7.4.sbom.cdx.json", "notes.md"
        ]
        #expect(
            try Publisher.foreignArchives(in: names, executables: ["fcheck"], version: "0.7.4") == [
                "fcheck-0.7.3-linux-x86_64.tar.gz", "fcheck-0.7.3-linux-x86_64.tar.gz.runtime.json",
                "fcheck-0.7.3-linux-x86_64.tar.gz.sha256", "fcheck-0.7.3-macos-arm64.tar.gz"
            ]
        )
        #expect(try Publisher.foreignArchives(in: names, executables: ["dolly"], version: "0.7.4").isEmpty)
    }
}
