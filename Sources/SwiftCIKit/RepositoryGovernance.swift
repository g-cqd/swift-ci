public import Foundation

/// Centralized repository governance gates (ADR front-matter layout, non-recursive source check, banned Swift `Regex`
/// check) replacing copy-pasted per-repo test helpers (`DocumentationLayout`, `RecursionScan`, `NoSwiftRegexTests`).
public enum RepositoryGovernance {
    /// Checks ADR Markdown files (`NNNN-title.md` with `status: accepted | superseded` and symmetric `supersedes`).
    public static func adrProblems(in records: [(name: String, text: String)]) -> [String] {
        var problems: [String] = []
        var byNumber: [String: [String: String]] = [:]
        for record in records {
            guard let number = adrNumber(of: record.name) else {
                problems.append("\(record.name): name does not start with a four-digit number and a dash")
                continue
            }
            if byNumber[number] != nil {
                problems.append("\(record.name): number \(number) is used by two records")
            }
            byNumber[number] = frontMatter(of: record.text)
        }
        for record in records {
            guard let number = adrNumber(of: record.name) else { continue }
            let fields = frontMatter(of: record.text)
            switch fields["status"] {
                case "accepted":
                    continue
                case "superseded":
                    guard let successor = fields["superseded-by"] else {
                        problems.append("\(record.name): superseded, but names no successor")
                        continue
                    }
                    let successorNumber = String(successor.drop(while: { !$0.isNumber }))
                    guard let successorFields = byNumber[successorNumber] else {
                        problems.append("\(record.name): superseded by \(successor), which does not exist")
                        continue
                    }
                    if !successorFields["supersedes", default: ""].contains("ADR-\(number)") {
                        problems.append(
                            "\(record.name): superseded by \(successor), which does not name it in `supersedes:`"
                        )
                    }
                case let other?:
                    problems.append("\(record.name): unexpected status '\(other)'")
                case nil:
                    problems.append("\(record.name): missing `status:` in front matter")
            }
        }
        return problems
    }

    /// Loads `docs/adr/*.md` (excluding `README.md`) under `repositoryRoot` and runs ``adrProblems(in:)``.
    public static func checkADRs(in repositoryRoot: URL) -> [String] {
        let dir = repositoryRoot.appending(path: "docs/adr")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        let records: [(name: String, text: String)] =
            names
            .filter { $0.hasSuffix(".md") && $0 != "README.md" }
            .sorted()
            .compactMap { name in
                guard let text = try? String(contentsOf: dir.appending(path: name), encoding: .utf8) else {
                    return nil
                }
                return (name, text)
            }
        return adrProblems(in: records)
    }

    /// Heuristic scan for direct or mutual recursion in Swift sources (delegates to ``RecursionScan``).
    public static func recursionFindings(swift: [(name: String, text: String)]) -> [String] {
        RecursionScan.findings(swift: swift, go: [])
    }

    /// Flags `Regex(` / `import _StringProcessing` in Swift production sources (outside comments and strings).
    public static func bannedSwiftRegexFindings(in files: [(name: String, text: String)]) -> [String] {
        var problems: [String] = []
        for file in files {
            let stripped = stripCommentsAndStrings(file.text)
            for (index, line) in stripped.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
            where line.contains("Regex(") || line.contains("Regex<") || line.contains("import _StringProcessing") {
                problems.append("\(file.name):\(index + 1): uses Swift Regex instead of AemiRegex")
            }
        }
        return problems
    }

    // MARK: - Private helpers

    private static func adrNumber(of filename: String) -> String? {
        let prefix = filename.prefix(5)
        guard prefix.count == 5, prefix.last == "-", prefix.dropLast().allSatisfy(\.isNumber) else { return nil }
        return String(prefix.dropLast())
    }

    private static func frontMatter(of text: String) -> [String: String] {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else { return [:] }
        var fields: [String: String] = [:]
        for line in lines.dropFirst() {
            if line.trimmingCharacters(in: .whitespaces) == "---" { break }
            if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces)
                let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                fields[key] = val
            }
        }
        return fields
    }

    private static func stripCommentsAndStrings(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "/", i + 1 < chars.count, chars[i + 1] == "/" {
                while i < chars.count && chars[i] != "\n" { i += 1 }
                continue
            }
            if c == "/", i + 1 < chars.count, chars[i + 1] == "*" {
                i += 2
                var depth = 1
                while i + 1 < chars.count && depth > 0 {
                    if chars[i] == "/", chars[i + 1] == "*" {
                        depth += 1
                        i += 2
                    } else if chars[i] == "*", chars[i + 1] == "/" {
                        depth -= 1
                        i += 2
                    } else {
                        if chars[i] == "\n" { out.append("\n") }
                        i += 1
                    }
                }
                continue
            }
            if c == "\"" {
                out.append(" ")
                i += 1
                while i < chars.count {
                    if chars[i] == "\\" {
                        i += 2
                        continue
                    }
                    if chars[i] == "\"" {
                        i += 1
                        break
                    }
                    if chars[i] == "\n" { out.append("\n") }
                    i += 1
                }
                continue
            }
            out.append(c)
            i += 1
        }
        return out
    }
}

/// Declarative repository-governance gates configured under `quality.hygiene` in `.ci/action.json`.
public struct HygieneConfig: Codable, Sendable, Equatable {
    public var adr: Bool = false
    public var noRecursion: Bool = false
    public var noSwiftRegex: Bool = false
    public var sourceStructure: Bool = false
    public var repoHygiene: Bool = false

    public init(
        adr: Bool = false,
        noRecursion: Bool = false,
        noSwiftRegex: Bool = false,
        sourceStructure: Bool = false,
        repoHygiene: Bool = false
    ) {
        self.adr = adr
        self.noRecursion = noRecursion
        self.noSwiftRegex = noSwiftRegex
        self.sourceStructure = sourceStructure
        self.repoHygiene = repoHygiene
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        adr = try c.decodeIfPresent(Bool.self, forKey: .adr) ?? false
        noRecursion = try c.decodeIfPresent(Bool.self, forKey: .noRecursion) ?? false
        noSwiftRegex = try c.decodeIfPresent(Bool.self, forKey: .noSwiftRegex) ?? false
        sourceStructure = try c.decodeIfPresent(Bool.self, forKey: .sourceStructure) ?? false
        repoHygiene = try c.decodeIfPresent(Bool.self, forKey: .repoHygiene) ?? false
    }

    public var hasAnyCheck: Bool {
        adr || noRecursion || noSwiftRegex || sourceStructure || repoHygiene
    }

    public func evaluate(in root: URL) -> [String] {
        var problems: [String] = []
        if adr { problems += RepositoryGovernance.checkADRs(in: root) }
        if repoHygiene {
            let paths = RepositoryHygiene.trackedPaths(in: root)
            problems += RepositoryHygiene.problems(
                paths: paths,
                size: {
                    try? FileManager.default.attributesOfItem(atPath: root.appending(path: $0).path)[.size] as? Int
                },
                text: { try? String(contentsOf: root.appending(path: $0), encoding: .utf8) }
            )
        }
        if noRecursion || noSwiftRegex || sourceStructure {
            let sourcesDir = root.appending(path: "Sources")
            var swiftFiles: [(name: String, text: String)] = []
            if let e = FileManager.default.enumerator(atPath: sourcesDir.path) {
                for case let rel as String in e where rel.hasSuffix(".swift") {
                    let full = sourcesDir.appending(path: rel)
                    if let text = try? String(contentsOf: full, encoding: .utf8) {
                        swiftFiles.append(("Sources/\(rel)", text))
                    }
                }
            }
            if noRecursion { problems += RepositoryGovernance.recursionFindings(swift: swiftFiles) }
            if noSwiftRegex { problems += RepositoryGovernance.bannedSwiftRegexFindings(in: swiftFiles) }
            if sourceStructure {
                problems += SourceStructure.problems(
                    in: swiftFiles.map { (URL(fileURLWithPath: $0.name).lastPathComponent, $0.text) }
                )
            }
        }
        return problems
    }
}
