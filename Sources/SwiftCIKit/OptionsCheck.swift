public import Foundation
internal import ProjectKit

/// Checks that a command-line tool's documentation and its `--help` name the same options (`swift-ci options`).
///
/// Every option a command's help lists must be mentioned somewhere in the documentation; every option the
/// documentation gives the tool must exist. An option counts as given to the tool when it is written on a code line or
/// in a code span that starts with the tool's name (`arcleak analyze --strict`), or heading a table row of a file named
/// `options.md`. Options of other programs quoted elsewhere (`swift build --scratch-path`) are not the tool's.
public enum OptionsCheck {
    /// The options and subcommands of one help page (swift-argument-parser's layout: `OPTIONS:` and `SUBCOMMANDS:`).
    public static func parse(help: String) -> (options: Set<String>, subcommands: [String]) {
        var options: Set<String> = []
        var subcommands: [String] = []
        var section = ""
        for raw in help.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            if let first = line.first, !first.isWhitespace {
                section = line.hasSuffix(":") ? line : ""
                continue
            }
            let trimmed = line.drop { $0 == " " }
            if section.hasSuffix("SUBCOMMANDS:") {
                // An entry starts two spaces in; its description's continuation lines are indented further.
                guard line.hasPrefix("  "), !line.hasPrefix("   "), let name = trimmed.split(separator: " ").first,
                    name.allSatisfy({ $0.isLowercase || $0.isNumber || $0 == "-" })
                else { continue }
                subcommands.append(String(name))
            } else if trimmed.hasPrefix("-") {
                // `-s, --long <value>`, `--flag/--no-flag`: the names before the description.
                let head = trimmed.range(of: "  ").map { trimmed[..<$0.lowerBound] } ?? trimmed
                for name in longOptions(in: String(head)) { options.insert(name) }
            }
        }
        return (
            options.subtracting(["--help", "--version", "--experimental-help", "--generate-completion-script"]),
            subcommands
        )
    }

    /// Every option of `tool` and its subcommands, by running `help`.
    public static func options(of binary: String, run: (([String]) throws -> String)) throws -> Set<String> {
        var all: Set<String> = []
        var queue: [[String]] = [[]]
        var seen: Set<[String]> = []
        while let path = queue.popLast() {
            guard seen.insert(path).inserted, path.count <= 3 else { continue }
            let page = try run(path.isEmpty ? ["--help"] : ["help"] + path)
            let parsed = parse(help: page)
            all.formUnion(parsed.options)
            for subcommand in parsed.subcommands where subcommand != "help" { queue.append(path + [subcommand]) }
        }
        return all
    }

    /// The options the documentation mentions (`mentioned`), and the ones it gives `tool` (`given`).
    public static func documented(_ files: [(name: String, text: String)], tool: String) -> (
        mentioned: Set<String>, given: Set<String>
    ) {
        var mentioned: Set<String> = []
        var given: Set<String> = []
        for file in files {
            let whole = file.name.hasSuffix("options.md")
            var fenced = false
            for raw in file.text.split(separator: "\n", omittingEmptySubsequences: false) {
                let line = String(raw)
                if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    fenced.toggle()
                    continue
                }
                mentioned.formUnion(longOptions(in: line))
                // In options.md, an option heading a table row is the tool's (`| `--strict` | …`).
                if whole, let row = line.firstMatch(of: /^\|\s*`(--[a-z][a-z0-9-]*)/) {
                    given.insert(String(row.output.1))
                }
                let code: [Substring] =
                    fenced
                    ? [Substring(line)]
                    : line.split(separator: "`", omittingEmptySubsequences: false)
                        .enumerated().filter { $0.offset % 2 == 1 }.map(\.element)
                for span in code {
                    let words = span.split(separator: " ").drop { $0 == "$" || $0.hasSuffix("=") }
                    guard let first = words.first, first == tool || first.hasSuffix("/" + tool) else { continue }
                    given.formUnion(longOptions(in: String(span)))
                }
            }
        }
        return (mentioned, given)
    }

    /// The `--long-option` names in `text`: `--` not preceded by a letter, digit or dash, then a lowercase name.
    static func longOptions(in text: String) -> Set<String> {
        var found: Set<String> = []
        for match in text.matches(of: /([^A-Za-z0-9-]|^)(--[a-z][a-z0-9-]*)/) { found.insert(String(match.output.2)) }
        return found
    }

    /// Checks that `binary`'s `--help` options match the Markdown documentation at `paths` under `root`.
    public static func verify(binary: String, paths: [String], in root: URL) throws {
        let tool = URL(fileURLWithPath: binary).lastPathComponent
        let help = try options(of: binary) { try Shell.output([binary] + $0, directory: root, quiet: true) }
        var files: [(name: String, text: String)] = []
        for path in paths {
            let url = root.appendingPathComponent(path)
            guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey]) else { continue }
            if values.isDirectory == true {
                for md in SourceWalker.files(in: url, extensions: ["md"]) {
                    let fileURL = url.appendingPathComponent(md)
                    files.append((fileURL.lastPathComponent, try String(contentsOf: fileURL, encoding: .utf8)))
                }
            } else {
                files.append((url.lastPathComponent, try String(contentsOf: url, encoding: .utf8)))
            }
        }
        let docs = documented(files, tool: tool)
        let found = problems(help: help, mentioned: docs.mentioned, given: docs.given)
        for option in found.undocumented { print("\(tool): \(option) is in --help but not in the documentation") }
        for option in found.unknown { print("\(tool): \(option) is documented but not in --help") }
        guard found.undocumented.isEmpty && found.unknown.isEmpty else {
            throw SwiftCIError("options: the documentation and --help of \(tool) differ")
        }
        print("options: the \(help.count) options of \(tool) are documented, and only those")
    }

    /// The problems: options the help lists and the documentation never mentions, and options the documentation gives
    /// the tool that its help does not list.
    public static func problems(help: Set<String>, mentioned: Set<String>, given: Set<String>) -> (
        undocumented: [String], unknown: [String]
    ) {
        (help.subtracting(mentioned).sorted(), given.subtracting(help).subtracting(["--help", "--version"]).sorted())
    }
}
