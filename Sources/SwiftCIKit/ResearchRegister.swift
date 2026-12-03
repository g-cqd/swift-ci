public import Foundation

/// Checks a repository's research register (`swift-ci research`): every paper its code and documentation cite has an
/// entry, and every entry shows what became of the paper with evidence that exists.
///
/// The register is Markdown. An entry is a `### ` heading naming the source (its authors, its year, its title) and the
/// `- field: value` lines under it:
///
/// - `status`: `applied`, `rejected` (tried or measured, and not kept), `not-applicable`, or `open` (not done yet: a
///   gap, listed by every run and refused by `--strict`).
/// - `recommends`: what the source proposes for this code.
/// - `applied`: where it is implemented.
/// - `test`: the test that checks the implementation against an oracle.
/// - `challenge`: what tries to break it: an adversarial or differential test, a broken variant shown to fail, an
///   alternative compared.
/// - `benchmark`: the benchmark that measures it, or `n/a: <why>` when the source is not about speed or memory.
/// - `leveraged`: the production code that relies on it.
/// - `reason`: why it was rejected, or does not apply.
///
/// Evidence is a reference: a code span naming a file, `` `Tests/X/YTests.swift` ``, optionally followed by a quoted
/// text the file must contain, `` `Tests/X/YTests.swift` "matches brute force" ``. `` `repo:path` `` names a file of
/// another repository of the family, checked when the family's checkouts are given (`--family DIR`).
///
/// An `applied` entry needs a reference in each of `applied`, `test`, `challenge`, `benchmark` (or its `n/a`) and
/// `leveraged`; a `rejected` one needs a `reason` and the measurement or test that decided it (`benchmark`,
/// `challenge` or `test`); a `not-applicable` or `open` one needs a `reason`. Every reference must resolve.
public enum ResearchRegister {
    public enum Status: String, CaseIterable, Sendable {
        case applied
        case rejected
        case notApplicable = "not-applicable"
        case open
    }

    /// One `### ` entry and its fields, with the line each starts on.
    public struct Entry: Sendable, Equatable {
        public var heading: String
        public var line: Int
        public var fields: [String: Field]

        public struct Field: Sendable, Equatable {
            public var value: String
            public var line: Int
        }
    }

    /// A file an entry points at: in this repository (`repository == nil`) or in another of the family.
    public struct Reference: Sendable, Equatable, Hashable {
        public var repository: String?
        public var path: String
        public var text: String?
    }

    /// A year cited in the code or the documentation, with the capitalised words before it (authors, title, venue).
    public struct Citation: Sendable, Equatable, Hashable {
        public var file: String
        public var line: Int
        public var year: String
        public var words: [String]
    }

    public static let fields: Set<String> = [
        "status", "recommends", "applied", "test", "challenge", "benchmark", "leveraged", "reason", "where"
    ]

    // MARK: Parsing

    /// The entries of a register: each `### ` heading and the `- field: value` lines up to the next heading.
    public static func parse(_ text: String) -> [Entry] {
        var entries: [Entry] = []
        var fenced = false
        for (offset, raw) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let line = String(raw)
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                fenced.toggle()
                continue
            }
            guard !fenced else { continue }
            if line.hasPrefix("### ") {
                let heading = String(line.dropFirst(4)).trimmingCharacters(in: .whitespaces)
                entries.append(Entry(heading: heading, line: offset + 1, fields: [:]))
            } else if line.hasPrefix("## ") || line.hasPrefix("# ") {
                // A higher heading ends the entry before it; its own text is not an entry's.
                entries.append(Entry(heading: "", line: offset + 1, fields: [:]))
            } else if let match = line.firstMatch(of: /^- ([a-z-]+):\s*(.*)$/), !entries.isEmpty,
                !entries[entries.count - 1].heading.isEmpty
            {
                let key = String(match.output.1)
                let value = String(match.output.2).trimmingCharacters(in: .whitespaces)
                entries[entries.count - 1].fields[key] = Entry.Field(value: value, line: offset + 1)
            }
        }
        return entries.filter { !$0.heading.isEmpty }
    }

    /// The references in a field: code spans that name a file (a path with a `/` or a file extension), each with the
    /// quoted text after it, if any.
    public static func references(in value: String) -> [Reference] {
        var found: [Reference] = []
        let pattern = /`([a-z0-9-]+:)?([A-Za-z0-9_.+\/-]+)`(?:\s*"([^"]+)")?/
        for match in value.matches(of: pattern) {
            let path = String(match.output.2)
            guard path.contains("/") || path.firstMatch(of: /\.[a-z]{1,6}$/) != nil else { continue }
            let repository = match.output.1.map { String($0.dropLast()) }
            found.append(Reference(repository: repository, path: path, text: match.output.3.map(String.init)))
        }
        return found
    }

    // MARK: Citations

    /// A number followed by one of these is a quantity, not a year.
    static let quantities = words(
        "files file tests test lines line nodes edges mutants ms mb kb bytes types functions symbols vectors states runs loc"
    )

    /// A year right after one of these is a date, not a citation (`seconds since 1970`).
    static let dateWords = words("since until before after circa")

    /// The cited years of a file: in a Swift file its comments only, elsewhere its text outside code fences, and in
    /// both outside code spans. A year counts as cited when a capitalised word comes before it on its line.
    public static func citations(in text: String, file: String) -> [Citation] {
        let swift = file.hasSuffix(".swift")
        var found: [Citation] = []
        var fenced = false
        for (offset, raw) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            var line = Substring(raw)
            if swift {
                guard let comment = line.range(of: "//") else { continue }
                line = line[comment.upperBound...]
            } else {
                if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    fenced = !fenced
                    continue
                }
                if fenced { continue }
            }
            line = Substring(Self.withoutCodeSpans(line))
            for match in line.matches(of: /(19[5-9][0-9]|20[0-2][0-9])/) {
                // Not part of a longer number, a version, a date or a path: `2001` but not `v2001`, `2019-04`, `1.2001`.
                if match.range.lowerBound > line.startIndex {
                    let before = line[line.index(before: match.range.lowerBound)]
                    if before.isLetter || before.isNumber || "./:-_".contains(before) { continue }
                }
                let rest = line[match.range.upperBound...]
                if let next = rest.first, next.isNumber || next.isLetter { continue }
                if rest.count >= 2, "-./:".contains(rest.first!), rest.dropFirst().first!.isNumber { continue }
                let after = rest.drop { $0 == " " }
                let next = after.prefix { $0.isLetter }.lowercased()
                if quantities.contains(next) { continue }
                let previous = line[..<match.range.lowerBound].split(separator: " ").last.map { $0.lowercased() }
                if let previous, dateWords.contains(previous) { continue }
                let start =
                    line.index(match.range.lowerBound, offsetBy: -90, limitedBy: line.startIndex) ?? line.startIndex
                let window = line[start ..< match.range.lowerBound]
                let words = window.matches(of: /[A-Z][a-zà-ÿ'’]+(?:[-–][A-Z][a-zà-ÿ'’]+)*/).map { String($0.output) }
                guard !words.isEmpty else { continue }
                found.append(Citation(file: file, line: offset + 1, year: String(match.output.1), words: words))
            }
        }
        return found
    }

    /// The line with each code span (between backticks) blanked: `2001` there is code, not a citation.
    static func withoutCodeSpans(_ line: Substring) -> String {
        var out = ""
        var inSpan = false
        for character in line {
            if character == "`" {
                inSpan.toggle()
                out.append(" ")
            } else {
                out.append(inSpan ? " " : character)
            }
        }
        return out
    }

    /// Words too common in titles to tell two papers apart.
    static let stopWords = words(
        "the and for with from see via algorithm algorithms efficient efficiently fast faster using this that per acm "
            + "ieee proc proceedings conference journal"
    )

    private static func words(_ list: String) -> Set<String> {
        Set(list.split(separator: " ").map(String.init))
    }

    static func terms(_ text: String) -> Set<String> {
        Set(
            text.lowercased().split { !($0.isLetter || $0 == "'" || $0 == "’") }.map(String.init)
                .filter { $0.count >= 3 && !stopWords.contains($0) }
        )
    }

    /// Whether an entry is the source of a citation: its heading has the year and a word cited before it.
    public static func covers(_ entry: Entry, _ citation: Citation) -> Bool {
        guard entry.heading.contains(citation.year) else { return false }
        let heading = terms(entry.heading)
        return citation.words.contains { !terms($0).isDisjoint(with: heading) }
    }

    // MARK: Checking

    public enum Resolution: Sendable, Equatable {
        case found
        case missing(String)
        /// In another repository of the family, and the family was not given.
        case unchecked
    }

    public struct Report: Sendable, Equatable {
        public var problems: [String] = []
        public var counts: [Status: Int] = [:]
        public var resolved = 0
        public var unchecked = 0
        public var waived: [String] = []
        /// The `open` entries: heading and reason.
        public var open: [String] = []
    }

    /// The problems of a register: entries missing what their status needs, references that do not resolve, and
    /// citations no entry covers.
    public static func check(
        register: String,
        name: String,
        citations: [Citation],
        strict: Bool = false,
        resolve: (Reference) -> Resolution
    ) -> Report {
        var report = Report()
        let entries = parse(register)
        for entry in entries {
            let at = "\(name):\(entry.line)"
            for key in entry.fields.keys where !fields.contains(key) {
                report.problems.append("\(at): \(entry.heading): unknown field '\(key)'")
            }
            guard let raw = entry.fields["status"]?.value, let status = Status(rawValue: raw) else {
                report.problems.append(
                    "\(at): \(entry.heading): status must be one of \(Status.allCases.map(\.rawValue).joined(separator: ", "))"
                )
                continue
            }
            report.counts[status, default: 0] += 1
            func evidence(_ key: String) -> [Reference] { references(in: entry.fields[key]?.value ?? "") }
            func text(_ key: String) -> String { entry.fields[key]?.value ?? "" }
            switch status {
                case .applied:
                    for key in ["applied", "test", "challenge", "leveraged"] where evidence(key).isEmpty {
                        report.problems.append("\(at): \(entry.heading): applied, but '\(key)' names no file")
                    }
                    let benchmark = text("benchmark")
                    if benchmark.hasPrefix("n/a:"), benchmark.count > 8 {
                        report.waived.append("\(entry.heading): \(benchmark)")
                    } else if evidence("benchmark").isEmpty {
                        report.problems.append(
                            "\(at): \(entry.heading): applied, but 'benchmark' names no file (or 'n/a: <why>')"
                        )
                    }
                case .rejected:
                    if text("reason").isEmpty {
                        report.problems.append("\(at): \(entry.heading): rejected without a 'reason'")
                    }
                    if ["benchmark", "challenge", "test"].allSatisfy({ evidence($0).isEmpty }) {
                        report.problems.append(
                            "\(at): \(entry.heading): rejected, but no 'benchmark', 'challenge' or 'test' shows why"
                        )
                    }
                case .notApplicable, .open:
                    if text("reason").isEmpty {
                        report.problems.append("\(at): \(entry.heading): \(status.rawValue) without a 'reason'")
                    }
                    if status == .open { report.open.append("\(entry.heading): \(text("reason"))") }
            }
            for (key, field) in entry.fields.sorted(by: { $0.value.line < $1.value.line }) where key != "status" {
                for reference in references(in: field.value) {
                    switch resolve(reference) {
                        case .found: report.resolved += 1
                        case .unchecked: report.unchecked += 1
                        case .missing(let why):
                            report.problems.append("\(name):\(field.line): \(entry.heading): \(key): \(why)")
                    }
                }
            }
        }
        if strict {
            report.problems += report.open.map { "\(name): open (--strict): \($0)" }
        }
        for citation in citations where !entries.contains(where: { covers($0, citation) }) {
            let cited = citation.words.suffix(3).joined(separator: " ")
            report.problems.append(
                "\(citation.file):\(citation.line): cites \(cited) \(citation.year), which no entry of \(name) covers"
            )
        }
        return report
    }

    /// Resolves a reference against the repository at `root` and, for `repo:path`, the family at `family`.
    public static func resolver(root: URL, family: URL?) -> (Reference) -> Resolution {
        { reference in
            let base: URL
            if let repository = reference.repository {
                guard let family else { return .unchecked }
                base = family.appendingPathComponent(repository)
            } else {
                base = root
            }
            let url = base.appendingPathComponent(reference.path)
            let shown = (reference.repository.map { "\($0):" } ?? "") + reference.path
            guard FileManager.default.fileExists(atPath: url.path) else { return .missing("\(shown) does not exist") }
            guard let text = reference.text else { return .found }
            guard let contents = try? String(contentsOf: url, encoding: .utf8) else {
                return .missing("\(shown) is not a text file to look for \"\(text)\" in")
            }
            return contents.contains(text) ? .found : .missing("\(shown) does not contain \"\(text)\"")
        }
    }

    /// The files whose citations need an entry: Swift sources' comments, the documentation, proofs and models.
    public static let citingRoots = ["Sources", "docs", "Docs", "proofs", "Proofs", "Benchmarks", "README.md"]

    public static func citingFiles(root: URL, register: String) -> [String] {
        var found: Set<String> = []
        let fileManager = FileManager.default
        let skipped: Set<String> = [".build", ".lake", "Fixtures", "release-notes", ".swiftpm", "checkouts"]
        for top in citingRoots {
            let url = root.appendingPathComponent(top)
            guard fileManager.fileExists(atPath: url.path) else { continue }
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true {
                found.insert(top)
                continue
            }
            guard let walker = fileManager.enumerator(at: url, includingPropertiesForKeys: nil) else { continue }
            for case let file as URL in walker {
                if skipped.contains(file.lastPathComponent) {
                    walker.skipDescendants()
                    continue
                }
                guard ["swift", "md", "lean", "tla"].contains(file.pathExtension) else { continue }
                let relative = String(file.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count + 1))
                found.insert(relative)
            }
        }
        // `docs` and `Docs` are one directory on a case-insensitive disk: each file once.
        var seen: Set<String> = []
        return found.sorted()
            .filter { path in
                path.lowercased() != register.lowercased() && !path.hasSuffix("CHANGELOG.md")
                    && seen.insert(path.lowercased()).inserted
            }
    }
}
