import Foundation
import SwiftCIKit
import Testing

/// A repin renders `THIRD_PARTY_LICENSES.md` again from the lock it resolved, so the member's next quality check does not find
/// the file drifted (2026-12-03: three members red after the overnight repins).
struct FamilyRepinLicensesTests {
    private static let mit = """
        MIT License

        Copyright (c) 2026 g-cqd

        Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated
        documentation files (the "Software"), to deal in the Software without restriction, including without limitation
        the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to
        permit persons to whom the Software is furnished to do so, subject to the following conditions:

        The above copyright notice and this permission notice shall be included in all copies or substantial portions of
        the Software.

        THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO
        THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
        AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF
        CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS
        IN THE SOFTWARE.

        """

    /// A member's tree pinning X at `revision`, with X checked out (its license file `license`, if any).
    private func tree(revision: String, license: String?, disclosure: String?) throws -> URL {
        let tree = FileManager.default.temporaryDirectory.appendingPathComponent(
            "swift-ci-licenses-\(UUID().uuidString)"
        )
        let checkout = tree.appendingPathComponent(".build/checkouts/X")
        try FileManager.default.createDirectory(at: checkout, withIntermediateDirectories: true)
        try """
        // swift-tools-version: 6.0
        import PackageDescription
        let package = Package(name: "A", dependencies: [.package(url: "https://github.com/g-cqd/X.git", revision: "\(revision)")])

        """
        .write(to: tree.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        try """
        {
          "originHash" : "0",
          "pins" : [
            {
              "identity" : "x",
              "kind" : "remoteSourceControl",
              "location" : "https://github.com/g-cqd/X.git",
              "state" : { "revision" : "\(revision)" }
            }
          ],
          "version" : 3
        }

        """
        .write(to: tree.appendingPathComponent("Package.resolved"), atomically: true, encoding: .utf8)
        if let license {
            try license.write(to: checkout.appendingPathComponent("LICENSE"), atomically: true, encoding: .utf8)
        }
        if let disclosure {
            try disclosure.write(
                to: tree.appendingPathComponent(Licenses.path),
                atomically: true,
                encoding: .utf8
            )
        }
        return tree
    }

    @Test func `a member's disclosure follows the revision its lock now names`() throws {
        let old = String(repeating: "a", count: 40)
        let new = String(repeating: "b", count: 40)
        let tree = try tree(revision: new, license: Self.mit, disclosure: "stale, at \(old.prefix(12))\n")
        defer { try? FileManager.default.removeItem(at: tree) }
        #expect(try FamilyRepin.refreshLicenses(in: tree) == .written)
        let text = try String(contentsOf: tree.appendingPathComponent(Licenses.path), encoding: .utf8)
        #expect(text.contains("`\(new.prefix(12))`") && !text.contains(String(old.prefix(12))))
        #expect(text.contains("| `x` |") && text.contains("MIT"))
        let (entries, rendered) = try Licenses.disclosure(root: tree, overrides: [:])
        #expect(Licenses.drift(root: tree, rendered: rendered, entries: entries) == nil)
    }

    @Test func `a member without the file is left without it`() throws {
        let tree = try tree(revision: String(repeating: "c", count: 40), license: Self.mit, disclosure: nil)
        defer { try? FileManager.default.removeItem(at: tree) }
        #expect(try FamilyRepin.refreshLicenses(in: tree) == .absent)
        #expect(!FileManager.default.fileExists(atPath: tree.appendingPathComponent(Licenses.path).path))
    }

    @Test func `a license that cannot be read leaves the file as it was, and names the package`() throws {
        let tree = try tree(revision: String(repeating: "d", count: 40), license: "all mine\n", disclosure: "kept\n")
        defer { try? FileManager.default.removeItem(at: tree) }
        #expect(try FamilyRepin.refreshLicenses(in: tree) == .unreadable(["x"]))
        #expect(try String(contentsOf: tree.appendingPathComponent(Licenses.path), encoding: .utf8) == "kept\n")
    }
}
