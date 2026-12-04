public import Foundation

/// `THREAT_MODEL.md`: what a project takes as input, how far it trusts each input, the limit it holds each untrusted
/// one to, and the tests that feed it hostile input. Checked in quality, report only for now: findings are warnings.
///
/// Design-level weaknesses (no whole-job resource limit, paths not confined to the checkout, configuration a pull
/// request controls, an unauthenticated cache) are not found by scanners; a stated model, kept true by tests that
/// exercise each limit, is what makes them reviewable. The file holds a table under `## Inputs`:
///
/// ```
/// ## Inputs
///
/// | Input | Source | Trust | Limit | Tests |
/// |---|---|---|---|---|
/// | Swift sources of the checkout | pull request | untrusted | 8 MiB per file, 50 000 files | `oversized file is skipped` |
/// ```
///
/// Every row whose trust is not `trusted` needs a limit (not `none`) and at least one test, named in backticks as
/// it appears in `Tests/` (a function name, a raw identifier, or a `@Test("…")` display name). A `## Trust
/// boundaries` section is expected too.
public struct ThreatModelCheck: Codable, Sendable, Equatable {
    public var enabled = true
    public var path = "THREAT_MODEL.md"

    public init(enabled: Bool = true, path: String = "THREAT_MODEL.md") {
        self.enabled = enabled
        self.path = path
    }
}

public enum ThreatModel {
    /// One row of the inputs table.
    public struct Input: Sendable, Equatable {
        public var name: String
        public var trust: String
        public var limit: String
        public var tests: [String]
        public var line: Int

        public var isTrusted: Bool {
            let value = trust.lowercased()
            return value.contains("trusted") && !value.contains("untrusted") && !value.contains("partly")
        }
    }

    /// A problem with the model, at a line of the file (0: the file as a whole).
    public struct Finding: Sendable, Equatable, CustomStringConvertible {
        public var line: Int
        public var message: String
        public var description: String { line > 0 ? "line \(line): \(message)" : message }
    }

    /// The rows of the table under `## Inputs`, columns found by their headers (Input, Trust, Limit, Tests).
    public static func inputs(markdown: String) -> [Input]? {
        let lines = markdown.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard let heading = lines.firstIndex(where: { isHeading($0, named: "inputs") }) else { return nil }
        var index = heading + 1
        while index < lines.count, !lines[index].trimmingCharacters(in: .whitespaces).hasPrefix("|") {
            if lines[index].hasPrefix("#") { return [] }
            index += 1
        }
        guard index + 1 < lines.count else { return [] }
        let header = cells(lines[index]).map { $0.lowercased() }
        func column(_ names: String...) -> Int? { header.firstIndex { cell in names.contains { cell.hasPrefix($0) } } }
        guard let name = column("input"), let trust = column("trust"), let limit = column("limit"),
            let tests = column("test")
        else { return [] }
        var inputs: [Input] = []
        index += 2  // the header and its |---| row
        while index < lines.count, lines[index].trimmingCharacters(in: .whitespaces).hasPrefix("|") {
            let row = cells(lines[index])
            if row.count > max(name, trust, limit, tests) {
                inputs.append(
                    Input(
                        name: row[name],
                        trust: row[trust],
                        limit: row[limit],
                        tests: backticked(row[tests]),
                        line: index + 1
                    )
                )
            }
            index += 1
        }
        return inputs
    }

    /// What is wrong with `markdown` given the test sources' text; empty when the model holds.
    public static func check(markdown: String, testSources: String) -> [Finding] {
        guard let inputs = inputs(markdown: markdown) else {
            return [Finding(line: 0, message: "no `## Inputs` section")]
        }
        var findings: [Finding] = []
        if inputs.isEmpty {
            findings.append(
                Finding(line: 0, message: "`## Inputs` has no table with Input, Trust, Limit and Tests columns")
            )
        }
        let lines = markdown.split(separator: "\n", omittingEmptySubsequences: false)
        if !lines.contains(where: { isHeading(String($0), named: "trust boundaries") }) {
            findings.append(Finding(line: 0, message: "no `## Trust boundaries` section"))
        }
        for input in inputs where !input.isTrusted {
            let limit = input.limit.lowercased().trimmingCharacters(in: .whitespaces)
            if ["", "-", "—", "none", "n/a", "tbd", "todo"].contains(limit) {
                findings.append(Finding(line: input.line, message: "untrusted input '\(input.name)' states no limit"))
            }
            if input.tests.isEmpty {
                findings.append(
                    Finding(line: input.line, message: "untrusted input '\(input.name)' names no hostile-input test")
                )
            }
            for test in input.tests where !testSources.contains(test) {
                findings.append(
                    Finding(line: input.line, message: "test `\(test)` of '\(input.name)' is not in the tests")
                )
            }
        }
        return findings
    }

    /// The model at `path` against the Swift files under `Tests/`; a missing file is one finding.
    public static func check(root: URL, path: String) -> [Finding] {
        let url = root.appendingPathComponent(path)
        guard let markdown = try? String(contentsOf: url, encoding: .utf8) else {
            return [
                Finding(
                    line: 0,
                    message: "no \(path): state the inputs, their trust, their limits and the tests that hold them"
                )
            ]
        }
        var sources = ""
        let tests = root.appendingPathComponent("Tests")
        if let walk = FileManager.default.enumerator(at: tests, includingPropertiesForKeys: nil) {
            for case let file as URL in walk where file.pathExtension == "swift" {
                sources += (try? String(contentsOf: file, encoding: .utf8)) ?? ""
                sources += "\n"
            }
        }
        return check(markdown: markdown, testSources: sources)
    }

    static func isHeading(_ line: String, named name: String) -> Bool {
        guard line.hasPrefix("## ") else { return false }
        return line.dropFirst(3).trimmingCharacters(in: .whitespaces).lowercased() == name
    }

    /// The cells of a table row, trimmed, without the outer pipes.
    static func cells(_ row: String) -> [String] {
        var text = row.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("|") { text.removeFirst() }
        if text.hasSuffix("|") { text.removeLast() }
        return text.split(separator: "|", omittingEmptySubsequences: false)
            .map {
                $0.trimmingCharacters(in: .whitespaces)
            }
    }

    /// The backticked spans of a cell.
    static func backticked(_ cell: String) -> [String] {
        cell.split(separator: "`", omittingEmptySubsequences: false).enumerated()
            .compactMap { index, part in index % 2 == 1 && !part.isEmpty ? String(part) : nil }
    }
}
