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

    /// Heuristic scan for direct or mutual recursion in Swift sources (explicit DFS stack, no recursion).
    public static func recursionFindings(swift: [(name: String, text: String)]) -> [String] {
        var edges: [String: Set<String>] = [:]
        var files: [String: String] = [:]
        for source in swift {
            for def in swiftDefinitions(in: source.text, file: source.name) {
                edges[def.key, default: []].formUnion(def.calls)
                files[def.key] = def.file
            }
        }
        let known = Set(edges.keys)
        var reported: Set<String> = []
        var problems: [String] = []
        var finished: Set<String> = []
        for start in edges.keys.sorted() where !finished.contains(start) {
            var stack: [(node: String, pending: [String])] = [
                (start, (edges[start] ?? []).intersection(known).sorted())
            ]
            var path = [start]
            var onPath: Set<String> = [start]
            while var top = stack.popLast() {
                guard let next = top.pending.popLast() else {
                    finished.insert(top.node)
                    onPath.remove(top.node)
                    path.removeLast()
                    continue
                }
                stack.append(top)
                if onPath.contains(next) {
                    if let idx = path.firstIndex(of: next) {
                        let cycle = Array(path[idx...]) + [next]
                        let sig = cycle.joined(separator: " -> ")
                        if reported.insert(sig).inserted {
                            let file = files[next] ?? "?"
                            problems.append("\(file): recursion cycle \(sig)")
                        }
                    }
                } else if !finished.contains(next) {
                    onPath.insert(next)
                    path.append(next)
                    stack.append((next, (edges[next] ?? []).intersection(known).sorted()))
                }
            }
        }
        return problems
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

    private struct Definition {
        let key: String
        let file: String
        let calls: Set<String>
    }

    private static func swiftDefinitions(in text: String, file: String) -> [Definition] {
        let cleaned = stripCommentsAndStrings(text)
        let tokens = tokenize(cleaned)
        var defs: [Definition] = []
        var i = 0
        while i < tokens.count {
            guard tokens[i] == "func", i + 1 < tokens.count else {
                i += 1
                continue
            }
            let name = tokens[i + 1]
            var j = i + 2
            while j < tokens.count && tokens[j] != "{" { j += 1 }
            guard j < tokens.count else { break }
            var depth = 0
            let bodyStart = j + 1
            while j < tokens.count {
                if tokens[j] == "{" {
                    depth += 1
                } else if tokens[j] == "}" {
                    depth -= 1
                    if depth == 0 { break }
                }
                j += 1
            }
            let body = tokens[bodyStart ..< min(j, tokens.count)]
            var calls: Set<String> = []
            for k in body.indices {
                let next = body.index(after: k)
                guard next < body.endIndex, body[next] == "(" else { continue }
                let tok = body[k]
                guard let first = tok.first, first.isLetter || first == "_" else { continue }
                let prev = k > body.startIndex ? body[body.index(before: k)] : nil
                if prev == "." {
                    let prev2 =
                        k > body.index(after: body.startIndex)
                        ? body[body.index(k, offsetBy: -2)] : nil
                    if prev2 != "self" && prev2 != "Self" { continue }
                }
                calls.insert(tok)
            }
            defs.append(Definition(key: name, file: file, calls: calls))
            i = j + 1
        }
        return defs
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

    private static func tokenize(_ text: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        for ch in text {
            if ch.isLetter || ch.isNumber || ch == "_" {
                current.append(ch)
            } else {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
                if !ch.isWhitespace { tokens.append(String(ch)) }
            }
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }
}
