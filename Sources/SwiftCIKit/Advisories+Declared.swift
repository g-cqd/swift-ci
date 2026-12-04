public import Foundation

/// The version ranges a `Package.swift` declares, against the same advisories as the pins (``Advisories``).
///
/// A lockfile pinned to a fixed version still lets a consumer, or a re-resolution here, pick an older one the manifest
/// allows: `"4.0.0" ..< "6.0.0"` admits swift-crypto 5.1.1 after 5.2.0 fixed it. The manifest is read as text, not
/// evaluated, so a requirement built at run time (a variable, a condition) is not seen; the literal forms SwiftPM
/// documents are: `from:`, `"a" ..< "b"`, `"a" ... "b"`, `exact:`, `.upToNextMajor(from:)`, `.upToNextMinor(from:)`.
/// Branch, revision and path requirements have no version, and are not compared.
extension Advisories {
    /// One remote dependency a manifest declares with a version range.
    public struct Declaration: Sendable, Equatable {
        public var location: String
        public var file: String
        public var line: Int
        /// The lowest version the requirement admits.
        public var lower: String
        /// The bound above it, and whether that bound is admitted (`...`, `exact:`).
        public var upper: String?
        public var upperIncluded: Bool
    }

    /// An advisory whose affected versions overlap a declared range.
    public struct RangeFinding: Sendable, Equatable, CustomStringConvertible {
        public var declaration: Declaration
        /// The lowest admitted version found affected.
        public var admitted: String
        public var id: String
        public var severity: String
        public var summary: String
        public var range: String
        public var patched: String?
        public var url: String

        public var description: String {
            let fix = patched.map { "; raise the lower bound to \($0)" } ?? "; no fixed version"
            return "\(declaration.file):\(declaration.line): \(declaration.location) admits \(admitted), affected by"
                + " \(id) \(severity) [\(range)]: \(summary)\(fix) \(url)"
        }
    }

    /// The version-ranged `.package(url:…)` declarations of a manifest's text.
    public static func declarations(manifest text: String, file: String) -> [Declaration] {
        var found: [Declaration] = []
        var searchStart = text.startIndex
        while let call = text.range(of: ".package(", range: searchStart ..< text.endIndex) {
            searchStart = call.upperBound
            guard let body = balanced(text, from: call.upperBound) else { break }
            let arguments = String(text[body])
            guard let location = firstString(after: "url:", in: arguments),
                let (lower, upper, included) = requirement(arguments)
            else { continue }
            let line = text[..<call.lowerBound].reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
            found.append(
                Declaration(
                    location: location,
                    file: file,
                    line: line,
                    lower: lower,
                    upper: upper,
                    upperIncluded: included
                )
            )
        }
        return found
    }

    /// Looks every declaration of the `manifests` (paths relative to `top`) up through `source`.
    public static func checkDeclared(
        top: URL,
        manifests: [String],
        source: some AdvisorySource
    ) throws -> [RangeFinding] {
        var findings: [RangeFinding] = []
        var cache: [String: [Advisory]] = [:]
        for file in manifests {
            guard let text = try? String(contentsOf: top.appendingPathComponent(file), encoding: .utf8) else {
                continue
            }
            for declaration in declarations(manifest: text, file: file) {
                guard let repository = gitHubRepository(declaration.location) else { continue }
                if cache[repository] == nil {
                    let identity = String(repository.split(separator: "/").last ?? "")
                    cache[repository] = try source.advisories(repository: repository, identity: identity)
                }
                for advisory in cache[repository] ?? [] {
                    for range in advisory.ranges {
                        guard let admitted = lowestAdmitted(declaration, affected: range.range) else { continue }
                        findings.append(
                            RangeFinding(
                                declaration: declaration,
                                admitted: admitted,
                                id: advisory.id,
                                severity: advisory.severity,
                                summary: advisory.summary,
                                range: range.range,
                                patched: range.patched,
                                url: advisory.url
                            )
                        )
                        break
                    }
                }
            }
        }
        return findings
    }

    /// The lowest version both the declaration admits and `affected` holds, among the declaration's lower bound and
    /// the lower bounds `affected` names (an overlap of two ranges starts at one of them); nil when they do not meet.
    static func lowestAdmitted(_ declaration: Declaration, affected: String) -> String? {
        var candidates = [declaration.lower]
        for part in affected.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if let dash = part.range(of: " - ") {
                candidates.append(String(part[..<dash.lowerBound]))
            } else if part.hasPrefix(">=") {
                candidates.append(String(part.dropFirst(2)))
            } else if part.hasPrefix("==") {
                candidates.append(String(part.dropFirst(2)))
            } else if part.hasPrefix("=") {
                candidates.append(String(part.dropFirst(1)))
            }
        }
        let admitted = candidates.compactMap { candidate -> (SemanticVersion, String)? in
            let text = candidate.trimmingCharacters(in: .whitespaces)
            guard let version = SemanticVersion(text), admits(declaration, version),
                contains(affected, text) == true
            else { return nil }
            return (version, text)
        }
        return admitted.min { $0.0 < $1.0 }?.1
    }

    static func admits(_ declaration: Declaration, _ version: SemanticVersion) -> Bool {
        guard let lower = SemanticVersion(declaration.lower), lower <= version else { return false }
        guard let text = declaration.upper else { return true }
        guard let upper = SemanticVersion(text) else { return false }
        return declaration.upperIncluded ? version <= upper : version < upper
    }

    /// `(lower, upper, upper included)` of a requirement's arguments, or nil for branch, revision and path.
    static func requirement(_ arguments: String) -> (String, String?, Bool)? {
        if let from = firstString(after: ".upToNextMinor(from:", in: arguments) {
            return (from, bump(from, minor: true), false)
        }
        let major = firstString(after: ".upToNextMajor(from:", in: arguments)
        if let from = major ?? firstString(after: "from:", in: arguments) {
            return (from, bump(from, minor: false), false)
        }
        if let exact = firstString(after: "exact:", in: arguments) ?? firstString(after: ".exact(", in: arguments) {
            return (exact, exact, true)
        }
        // "a" ..< "b" or "a" ... "b", after the url's string.
        let pattern = #""([^"]+)"\s*(\.\.<|\.\.\.)\s*"([^"]+)""#
        guard let regex = try? NSRegularExpression(pattern: pattern),
            let match = regex.firstMatch(in: arguments, range: NSRange(arguments.startIndex..., in: arguments)),
            let low = Range(match.range(at: 1), in: arguments),
            let kind = Range(match.range(at: 2), in: arguments),
            let high = Range(match.range(at: 3), in: arguments)
        else { return nil }
        return (String(arguments[low]), String(arguments[high]), arguments[kind] == "...")
    }

    /// The next major (or minor) version after `version`: `5.2.0` gives `6.0.0` (`5.3.0`).
    static func bump(_ version: String, minor: Bool) -> String? {
        guard let parsed = SemanticVersion(version), parsed.numbers.count >= 2 else { return nil }
        return minor ? "\(parsed.numbers[0]).\(parsed.numbers[1] + 1).0" : "\(parsed.numbers[0] + 1).0.0"
    }

    /// The first string literal after `marker` in `text`, when only spaces separate them.
    static func firstString(after marker: String, in text: String) -> String? {
        guard let found = text.range(of: marker) else { return nil }
        let rest = text[found.upperBound...].drop { $0 == " " || $0 == "\n" || $0 == "\t" }
        guard rest.first == "\"" else { return nil }
        let value = rest.dropFirst().prefix { $0 != "\"" }
        return value.isEmpty ? nil : String(value)
    }

    /// The text inside the parentheses opened just before `start`, skipping string literals; nil when unbalanced.
    static func balanced(_ text: String, from start: String.Index) -> Range<String.Index>? {
        var depth = 1
        var inString = false
        var index = start
        while index < text.endIndex {
            let character = text[index]
            if inString {
                if character == "\\" {
                    index = text.index(after: index)
                    guard index < text.endIndex else { return nil }
                } else if character == "\"" {
                    inString = false
                }
            } else if character == "\"" {
                inString = true
            } else if character == "(" {
                depth += 1
            } else if character == ")" {
                depth -= 1
                if depth == 0 { return start ..< index }
            }
            index = text.index(after: index)
        }
        return nil
    }
}

/// Another source's answers, each repository asked once (the pin and range checks look up the same packages).
public final class CachedAdvisories<Source: AdvisorySource>: AdvisorySource {
    let source: Source
    var answers: [String: [Advisory]] = [:]

    public init(_ source: Source) { self.source = source }

    public func advisories(repository: String, identity: String) throws -> [Advisory] {
        if let known = answers[repository] { return known }
        let fetched = try source.advisories(repository: repository, identity: identity)
        answers[repository] = fetched
        return fetched
    }
}
