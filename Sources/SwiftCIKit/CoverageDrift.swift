import Foundation

/// What a change does to the analysis itself, rather than to the code it analyses: the files that configure the
/// checks (`.ci/action.json`, baselines, suppression lists, analyzer and linter settings, workflows) and the
/// suppression comments it adds or removes in sources.
///
/// A pull request controls all of these, so a clean run after one proves less than it seems: it may have widened a
/// baseline, turned a check off or silenced a finding. The plan reports them (report only, as warnings and in the
/// summary) so a reviewer sees what coverage the change moved.
public enum CoverageDrift {
    /// A suppression comment a change added or removed.
    public struct Suppression: Sendable, Equatable {
        public var file: String
        /// Its line in the new file; for a removed one, the line in the old file.
        public var line: Int
        public var text: String
        public var added: Bool
    }

    public struct Report: Sendable, Equatable {
        /// Files that configure the analysis, changed by the diff.
        public var configuration: [String] = []
        public var suppressions: [Suppression] = []

        public init(configuration: [String] = [], suppressions: [Suppression] = []) {
            self.configuration = configuration
            self.suppressions = suppressions
        }

        public var isEmpty: Bool { configuration.isEmpty && suppressions.isEmpty }
    }

    /// The files that configure what the checks cover (a pattern without `/` matches in any directory).
    static let controlling = """
        .ci/** .github/workflows/** .github/codeql/** .semgrepignore .swiftlint.yml .swift-format .periphery.yml
        .dolly* .deadwood* .fcheck* .arcleak* .litmus* *suppressions*.txt
        """
        .split(whereSeparator: \.isWhitespace).map { Glob(String($0)) }

    /// Suppression comments: the family analyzers' (`@dl:` dolly, `@dw:` deadwood, `@fc:` fcheck, `@al:` arcleak,
    /// `@lm:` litmus, by short or full name) and the third-party ones the family uses.
    static let markers: [String] = {
        let tools = ["dl", "dw", "fc", "al", "lm", "dolly", "deadwood", "fcheck", "arcleak", "litmus"]
        let family = tools.flatMap { tool in ["accept", "disable", "ignore"].map { "@\(tool):\($0)" } }
        return family + [
            "swiftlint:disable", "swift-format-ignore", "nosemgrep", "periphery:ignore", "codeql[", "lgtm["
        ]
    }()

    /// The report of a `git diff --unified=0` between the base and the change.
    public static func report(diff: String) -> Report {
        var report = Report()
        var oldFile: String?
        var newFile: String?
        var oldLine = 0
        var newLine = 0
        var configured: Set<String> = []
        func controls(_ path: String?) -> Bool {
            guard let path else { return false }
            return controlling.contains { $0.matches(path) }
        }
        for raw in diff.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            if line.hasPrefix("--- ") {
                oldFile = path(line.dropFirst(4))
            } else if line.hasPrefix("+++ ") {
                newFile = path(line.dropFirst(4))
                for file in [oldFile, newFile].compactMap({ $0 })
                where controls(file) && configured.insert(file).inserted {
                    report.configuration.append(file)
                }
            } else if line.hasPrefix("@@ "), let (old, new) = hunkStarts(line) {
                oldLine = old
                newLine = new
            } else if line.hasPrefix("+") {
                if let file = newFile, let text = marker(in: line.dropFirst()) {
                    report.suppressions.append(Suppression(file: file, line: newLine, text: text, added: true))
                }
                newLine += 1
            } else if line.hasPrefix("-") {
                if let file = oldFile ?? newFile, let text = marker(in: line.dropFirst()) {
                    report.suppressions.append(Suppression(file: file, line: oldLine, text: text, added: false))
                }
                oldLine += 1
            }
        }
        return report
    }

    /// The suppression comment in `line`, trimmed, or nil.
    static func marker(in line: Substring) -> String? {
        guard markers.contains(where: { line.contains($0) }) else { return nil }
        return line.trimmingCharacters(in: .whitespaces)
    }

    /// The path of a `---`/`+++` line, without its `a/`/`b/` prefix; nil for `/dev/null`.
    static func path(_ text: Substring) -> String? {
        let value = text.split(separator: "\t").first.map(String.init) ?? String(text)
        if value == "/dev/null" { return nil }
        if value.hasPrefix("a/") || value.hasPrefix("b/") { return String(value.dropFirst(2)) }
        return value
    }

    /// The first old and new line numbers of a hunk header `@@ -12,3 +14,0 @@`.
    static func hunkStarts(_ header: String) -> (Int, Int)? {
        let words = header.split(separator: " ")
        guard words.count >= 3, words[1].hasPrefix("-"), words[2].hasPrefix("+") else { return nil }
        func start(_ word: Substring) -> Int? { Int(word.dropFirst().split(separator: ",").first ?? "") }
        guard let old = start(words[1]), let new = start(words[2]) else { return nil }
        return (old, new)
    }

    /// `value` made safe for a GitHub workflow command's message: `%`, CR and LF encoded, so a crafted path or
    /// comment cannot end the command and start another.
    public static func workflowMessage(_ value: String) -> String {
        value.replacingOccurrences(of: "%", with: "%25").replacingOccurrences(of: "\r", with: "%0D")
            .replacingOccurrences(of: "\n", with: "%0A")
    }

    /// `value` made safe for a workflow command's property (`file=`): the message's escapes, and `:` and `,`.
    public static func workflowProperty(_ value: String) -> String {
        workflowMessage(value).replacingOccurrences(of: ":", with: "%3A").replacingOccurrences(of: ",", with: "%2C")
    }

    /// The report's lines: GitHub warnings in Actions, plain text elsewhere.
    public static func lines(_ report: Report, inActions: Bool) -> [String] {
        var lines: [String] = []
        for file in report.configuration {
            let message = "\(file) configures the checks: this change may alter what they cover"
            lines.append(
                inActions
                    ? "::warning file=\(workflowProperty(file)),title=Coverage::\(workflowMessage(message))"
                    : "[COVERAGE] \(message)"
            )
        }
        for suppression in report.suppressions {
            let verb = suppression.added ? "adds" : "removes"
            let message = "this change \(verb) a suppression: \(suppression.text)"
            let location = "file=\(workflowProperty(suppression.file)),line=\(suppression.line)"
            lines.append(
                inActions
                    ? "::warning \(location),title=Suppression::\(workflowMessage(message))"
                    : "[COVERAGE] \(suppression.file):\(suppression.line): \(message)"
            )
        }
        return lines
    }
}
