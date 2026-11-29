public import Foundation

/// The dependency disclosure: every package `Package.resolved` pins, its pinned version and revision, whether the
/// manifest names it, and its license as its own license file states it. `THIRD_PARTY_LICENSES.md` is rendered from it
/// (`swift-ci licenses --write`), the quality check fails when that file differs, and the release SBOM carries the
/// same licenses.
///
/// A license is read from the package's checkout (`LICENSE`, `LICENSE.txt`, `LICENSE.md`, `COPYING`), never assumed: a
/// text no rule recognizes is `NOASSERTION`, which the check refuses until someone states it under
/// `licenses.overrides` in `.ci/action.json`.
public enum Licenses {
    public static let path = "THIRD_PARTY_LICENSES.md"

    public struct Entry: Sendable, Equatable {
        public var identity: String
        public var location: String
        public var version: String?
        public var revision: String?
        /// Named in `Package.swift` (`.package(url:…)`), not only needed by another package.
        public var direct: Bool
        /// An SPDX expression, or `NOASSERTION`.
        public var license: String
    }

    /// The SPDX expression a license text states, or nil. Ordered from the most specific text to the least.
    public static func spdx(of text: String) -> String? {
        let t = text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let apache = t.contains("apache license") && t.contains("version 2.0")
        if apache && t.contains("runtime library exception") { return "Apache-2.0 WITH Swift-exception" }
        if t.contains("openldap public license") {
            return apache ? "Apache-2.0 AND OLDAP-2.8" : "OLDAP-2.8"
        }
        if apache { return "Apache-2.0" }
        if t.contains("permission is hereby granted, free of charge") { return "MIT" }
        if t.contains("redistribution and use in source and binary forms") {
            return t.contains("neither the name") || t.contains("may not be used to endorse")
                ? "BSD-3-Clause" : "BSD-2-Clause"
        }
        if t.contains("mozilla public license version 2.0") { return "MPL-2.0" }
        if t.contains("permission to use, copy, modify, and/or distribute this software for any purpose") {
            return "ISC"
        }
        if t.contains("this is free and unencumbered software released into the public domain") { return "Unlicense" }
        return nil
    }

    /// The license files SwiftPM packages ship, in the order they are read.
    static let licenseFiles = ["LICENSE", "LICENSE.txt", "LICENSE.md", "LICENCE", "COPYING", "LICENSE-APACHE"]

    /// The directory SwiftPM checks a pin out to: the last component of its URL, without `.git`.
    static func checkoutName(_ location: String) -> String {
        let last = location.split(separator: "/").last.map(String.init) ?? location
        return last.hasSuffix(".git") ? String(last.dropLast(4)) : last
    }

    /// The resolved packages' disclosure and its text: `root`'s packages resolved first when they are not checked out.
    public static func disclosure(root: URL, overrides: [String: String]) throws -> (entries: [Entry], rendered: String)
    {
        if !checkedOut(root: root) { try Shell.run(["swift", "package", "resolve"], directory: root) }
        let entries = try inventory(root: root, overrides: overrides)
        return (entries, render(entries, package: packageName(root: root)))
    }

    /// The inventory of the package at `root`, its checkouts under `checkouts` (`.build/checkouts` by default).
    /// `overrides` (identity → SPDX) state a license the file does not make readable.
    public static func inventory(
        root: URL,
        checkouts: URL? = nil,
        overrides: [String: String] = [:]
    ) throws -> [Entry] {
        let resolvedURL = root.appendingPathComponent("Package.resolved")
        guard let data = try? Data(contentsOf: resolvedURL) else { return [] }
        let resolved = try JSONDecoder().decode(SBOM.ResolvedV2.self, from: data)
        let manifest = (try? String(contentsOf: root.appendingPathComponent("Package.swift"), encoding: .utf8)) ?? ""
        let named = Set(
            manifest.matches(of: /\.package\(\s*url:\s*"([^"]+)"/)
                .map { checkoutName(String($0.output.1)).lowercased() }
        )
        let base = checkouts ?? root.appendingPathComponent(".build/checkouts")
        return resolved.pins.sorted { $0.identity < $1.identity }
            .map { pin in
                let directory = base.appendingPathComponent(checkoutName(pin.location))
                var license = overrides[pin.identity]
                if license == nil {
                    for file in licenseFiles {
                        guard
                            let text = try? String(contentsOf: directory.appendingPathComponent(file), encoding: .utf8)
                        else { continue }
                        license = spdx(of: text)
                        break
                    }
                }
                return Entry(
                    identity: pin.identity,
                    location: pin.location,
                    version: pin.state.version,
                    revision: pin.state.revision,
                    direct: named.contains(checkoutName(pin.location).lowercased()),
                    license: license ?? "NOASSERTION"
                )
            }
    }

    /// The package's name in `Package.swift` (`Package(name: "…"`), else the directory's.
    public static func packageName(root: URL) -> String {
        let manifest = (try? String(contentsOf: root.appendingPathComponent("Package.swift"), encoding: .utf8)) ?? ""
        return manifest.firstMatch(of: /Package\(\s*name:\s*"([^"]+)"/).map { String($0.output.1) }
            ?? root.lastPathComponent
    }

    /// Whether every pin has a checkout to read: false until `swift package resolve` ran.
    public static func checkedOut(root: URL, checkouts: URL? = nil) -> Bool {
        guard let data = try? Data(contentsOf: root.appendingPathComponent("Package.resolved")),
            let resolved = try? JSONDecoder().decode(SBOM.ResolvedV2.self, from: data)
        else { return true }
        let base = checkouts ?? root.appendingPathComponent(".build/checkouts")
        return resolved.pins.allSatisfy {
            FileManager.default.fileExists(atPath: base.appendingPathComponent(checkoutName($0.location)).path)
        }
    }

    /// `THIRD_PARTY_LICENSES.md` for `entries`.
    public static func render(_ entries: [Entry], package: String) -> String {
        guard !entries.isEmpty else {
            return """
                # Third-party licenses

                <!-- Generated by `swift-ci licenses --write` from Package.resolved. The quality check fails when this
                file differs. Do not edit by hand. -->

                `\(package)` depends on no other package: its release archives contain only its own code and the Swift
                runtime.

                """
        }
        var text = """
            # Third-party licenses

            <!-- Generated by `swift-ci licenses --write` from Package.resolved and each package's license file. The
            quality check fails when this file differs. Do not edit by hand. -->

            Every package `\(package)` resolves, pinned by `Package.resolved`, with the license its own license file
            states. "Direct" packages are named in `Package.swift`; the others are needed by them. Release archives
            carry the same list as a CycloneDX SBOM (`*.sbom.cdx.json`).

            | Package | Version | Revision | Direct | License | Source |
            | --- | --- | --- | --- | --- | --- |

            """
        for entry in entries {
            let revision = entry.revision.map { "`\($0.prefix(12))`" } ?? "—"
            text +=
                "| `\(entry.identity)` | \(entry.version ?? "—") | \(revision) | \(entry.direct ? "yes" : "no") "
                + "| \(entry.license) | <\(entry.location)> |\n"
        }
        let unknown = entries.filter { $0.license == "NOASSERTION" }
        if !unknown.isEmpty {
            text += "\nNo license could be read for: \(unknown.map { "`\($0.identity)`" }.joined(separator: ", ")).\n"
        }
        return text
    }

    /// Why the committed file is not what the inventory renders, or nil when it is.
    public static func drift(root: URL, rendered: String, entries: [Entry]) -> String? {
        if let unknown = entries.first(where: { $0.license == "NOASSERTION" }) {
            return
                "no license could be read for \(unknown.identity): state it under licenses.overrides in .ci/action.json"
        }
        let current = try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
        guard current == rendered else {
            return "\(path) is not what Package.resolved and the license files give: run `swift-ci licenses --write`"
        }
        return nil
    }
}

/// `licenses` in `.ci/action.json`: whether quality checks `THIRD_PARTY_LICENSES.md` (``Licenses``), and the licenses
/// to state where a package's license file is not readable.
public struct LicenseDisclosure: Codable, Sendable, Equatable {
    public var enabled = false
    /// Package identity → SPDX expression, for a package whose license file no rule recognizes.
    public var overrides: [String: String] = [:]

    public init(enabled: Bool = false, overrides: [String: String] = [:]) {
        self.enabled = enabled
        self.overrides = overrides
    }
}
