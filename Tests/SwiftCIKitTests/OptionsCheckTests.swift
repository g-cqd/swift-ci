import Testing

@testable import SwiftCIKit

struct OptionsCheckTests {
    static let help = """
        OVERVIEW: A tool.

        USAGE: tool <subcommand>

        OPTIONS:
          -f, --format <format>   Output format; see also --strict.
          --strict/--no-strict    Fail on warnings.
          --version               Show the version.
          -h, --help              Show help information.

        SUBCOMMANDS:
          analyze (default)       Analyze files.
          rules                   The rules, with a description
                                    that continues.

          See 'tool help <subcommand>' for detailed help.
        """

    @Test func `a help page gives its options' names and its subcommands, not what descriptions mention`() {
        let parsed = OptionsCheck.parse(help: Self.help)
        #expect(parsed.options == ["--format", "--strict", "--no-strict"])
        #expect(parsed.subcommands == ["analyze", "rules"])
    }

    @Test func `the documentation gives the tool what its code spans and options.md name`() {
        let docs = OptionsCheck.documented(
            [
                (
                    "guide.md",
                    "Run `tool analyze --format json`; `swift build --scratch-path x` is another tool's.\n```sh\ntool rules --verbose\n```\nProse --mentioned."
                ),
                ("options.md", "| `--listed` | a row |\nUse `git diff --name-only` first.")
            ],
            tool: "tool"
        )
        #expect(docs.given == ["--format", "--verbose", "--listed"])
        #expect(docs.mentioned == ["--format", "--scratch-path", "--verbose", "--mentioned", "--listed", "--name-only"])
        let problems = OptionsCheck.problems(
            help: ["--format", "--quiet"],
            mentioned: docs.mentioned,
            given: docs.given
        )
        #expect(problems.undocumented == ["--quiet"])
        #expect(problems.unknown == ["--listed", "--verbose"])
    }
}
