import Foundation
import Testing

@testable import SwiftCIKit

struct LicensesTests {
    @Test func `a license is named from its text, the most specific rule first`() {
        let apache = "Apache License\n Version 2.0, January 2004\n"
        #expect(Licenses.spdx(of: apache) == "Apache-2.0")
        #expect(
            Licenses.spdx(of: apache + "## Runtime Library Exception to the Apache 2.0 License")
                == "Apache-2.0 WITH Swift-exception"
        )
        #expect(Licenses.spdx(of: "The OpenLDAP Public License\n  Version 2.8") == "OLDAP-2.8")
        #expect(
            Licenses.spdx(of: "MIT License\n\nPermission is hereby granted, free of charge, to any person") == "MIT"
        )
        #expect(
            Licenses.spdx(of: "Redistribution and use in source and binary forms … Neither the name of the copyright")
                == "BSD-3-Clause"
        )
        #expect(
            Licenses.spdx(of: "Redistribution and use in source and binary forms, with or without") == "BSD-2-Clause"
        )
        #expect(Licenses.spdx(of: "All rights reserved. Do not copy.") == nil)
    }

    /// A package with one direct and one transitive dependency, one licensed, one whose file says nothing known.
    func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("licenses-\(UUID().uuidString)")
        let files = [
            "Package.swift": """
            let package = Package(
                name: "Tool",
                dependencies: [.package(url: "https://github.com/apple/swift-argument-parser.git", exact: "1.8.2")]
            )
            """,
            "Package.resolved": """
            {"pins": [
              {"identity": "swift-argument-parser", "kind": "remoteSourceControl",
               "location": "https://github.com/apple/swift-argument-parser.git",
               "state": {"revision": "6a52f3251125aaaaaaaa", "version": "1.8.2"}},
              {"identity": "odd", "kind": "remoteSourceControl", "location": "https://example.com/x/Odd",
               "state": {"revision": "0123456789abcdef"}}
            ], "version": 2}
            """,
            ".build/checkouts/swift-argument-parser/LICENSE.txt":
                "Apache License Version 2.0\nRuntime Library Exception",
            ".build/checkouts/Odd/COPYING": "Proprietary."
        ]
        for (path, text) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        return root
    }

    @Test func `the inventory reads each pin's license from its checkout, and marks the direct ones`() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(Licenses.checkedOut(root: root))
        #expect(Licenses.packageName(root: root) == "Tool")
        let entries = try Licenses.inventory(root: root)
        #expect(entries.map(\.identity) == ["odd", "swift-argument-parser"])
        #expect(entries.map(\.license) == ["NOASSERTION", "Apache-2.0 WITH Swift-exception"])
        #expect(entries.map(\.direct) == [false, true])
        // An unreadable license fails the check until it is stated.
        let rendered = Licenses.render(entries, package: "Tool")
        try rendered.write(to: root.appendingPathComponent(Licenses.path), atomically: true, encoding: .utf8)
        #expect(Licenses.drift(root: root, rendered: rendered, entries: entries)?.contains("odd") == true)
        let stated = try Licenses.inventory(root: root, overrides: ["odd": "MIT"])
        let fixed = Licenses.render(stated, package: "Tool")
        #expect(Licenses.drift(root: root, rendered: fixed, entries: stated)?.contains("licenses --write") == true)
        try fixed.write(to: root.appendingPathComponent(Licenses.path), atomically: true, encoding: .utf8)
        #expect(Licenses.drift(root: root, rendered: fixed, entries: stated) == nil)
        #expect(
            fixed.contains(
                "| `swift-argument-parser` | 1.8.2 | `6a52f3251125` | yes | Apache-2.0 WITH Swift-exception |"
            )
        )
    }

    @Test func `the SBOM carries the licenses it is given`() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let data = try SBOM.generate(
            name: "Tool",
            version: "1.0.0",
            packageResolved: root.appendingPathComponent("Package.resolved"),
            licenses: ["swift-argument-parser": "Apache-2.0 WITH Swift-exception"]
        )
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains(#""expression" : "Apache-2.0 WITH Swift-exception""#))
        #expect(text.components(separatedBy: "\"expression\"").count == 2)
    }

    @Test func `licenses is a quality step when enabled, with free override keys`() throws {
        let configuration = try Configuration.decode(
            Data(#"{"licenses": {"enabled": true, "overrides": {"swift-lmdb": "OLDAP-2.8"}}}"#.utf8)
        )
        #expect(configuration.licenses == LicenseDisclosure(enabled: true, overrides: ["swift-lmdb": "OLDAP-2.8"]))
        #expect(throws: SwiftCIError.self) { try Configuration.decode(Data(#"{"licenses": {"enable": true}}"#.utf8)) }
    }
}
