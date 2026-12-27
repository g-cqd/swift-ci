# swift-ci

CI for Swift packages and Xcode projects: one reusable GitHub Actions workflow, configured by `.ci/action.json`,
whose every decision is made by a tested Swift CLI. The same CLI runs the same checks on a developer's machine.

```sh
swift run --package-path path/to/swift-ci swift-ci init --ref <swift-ci commit>   # in the project
```

writes `.ci/action.json` (empty for a package; an Xcode project's schemes from `xcodebuild -list`) and the workflow
below, and overwrites nothing.

```yaml
# .github/workflows/ci.yml
on:
  push: { branches: [main], tags: ["v*"] }
  pull_request:
  merge_group:
  schedule: [{ cron: "<minute> <hour> * * *" }]   # `init` derives it from the repository's name
  workflow_dispatch:
jobs:
  ci:
    uses: g-cqd/swift-ci/.github/workflows/swift-ci.yml@<commit>
    permissions: { contents: read, actions: write }   # actions: write lets a save prune the caches it replaces
    secrets: inherit
  publish:                                            # only a project that releases archives
    needs: ci
    if: ${{ needs.ci.outputs.publish == 'true' && needs.ci.result == 'success' }}
    uses: g-cqd/swift-ci/.github/workflows/publish.yml@<commit>
    permissions: { contents: write }
    secrets: inherit
```

The release is its own workflow so that a library that publishes nothing never holds `contents: write`.

Every repository used to schedule `17 3 * * *`, and the nightly runs that had something to check waited hours for the same
few macOS runners. `swift-ci init` now takes an hour from 01 to 05 UTC and a minute off the quarters from a hash of the
repository's name, and `swift-ci validate` refuses the shared time.

An empty `.ci/action.json` (or none) is a working configuration for a Swift package.

### As a step of any workflow

The repository is also an action (`action.yml`), for a workflow with its own layout. It builds the CLI from the
action's source (cached by its hash) and runs one command; in GitHub Actions, `plan`, `run` and `publish` read the
event, the ref, the base commit and the tag from the run. It needs a Swift toolchain on the runner.

```yaml
jobs:
  plan:
    runs-on: ubuntu-latest
    container: swift:6.4.1-noble
    outputs: { linux: "${{ steps.plan.outputs.linux }}" }
    steps:
      - uses: actions/checkout@v5
        with: { fetch-depth: 2 }
      - id: plan
        uses: g-cqd/swift-ci@<commit>
        with: { command: plan }          # outputs linux, macos (matrices), publish, skipped
  linux:
    needs: plan
    strategy: { matrix: { include: "${{ fromJSON(needs.plan.outputs.linux) }}" } }
    runs-on: ${{ matrix.runner }}
    container: ${{ matrix.container }}
    steps:
      - uses: actions/checkout@v5
      - uses: g-cqd/swift-ci@<commit>
        with: { arguments: "${{ matrix.id }}" }   # swift-ci run <check>
```

### Installing a Swift toolchain

`setup-swift` installs a Swift toolchain with swiftly on macOS or Linux. On macOS, `for-xcode: true` also makes it the
toolchain `xcodebuild` uses (`TOOLCHAINS`), for an Xcode project whose manifest needs a newer Swift than the runner's
Xcode: Xcode's tools the swift.org toolchain lacks (`ld`, `actool`, `tapi`, …) are linked into it, and the Metal
toolchain and Xcode's own follow it.

```yaml
      - uses: g-cqd/swift-ci/setup-swift@<commit>
        with: { swift-version: 6.4.2, for-xcode: true }
```

### From another CI

The CLI is the portable part: `--event` takes a trigger (`push`, `pull-request`, `merge-queue`, `nightly`, `tag`,
`dispatch`) as well as a GitHub event name, and `--format ci-plan-v1` emits the language-neutral `ci-plan/v1` DAG schema
consumed by `g-cqd/ci/.github/workflows/dag-ci.yml`.

```sh
swift run --package-path swift-ci swift-ci plan --event push --ref main --base "$PREVIOUS_COMMIT"
swift run --package-path swift-ci swift-ci plan --event push --ref main --format ci-plan-v1
swift run --package-path swift-ci swift-ci run linux-debug
```

## The `.ci` folder

| Path | |
| --- | --- |
| `.ci/action.json` | the configuration |
| `.ci/tools.lock.json` | replaces the built-in tool lock when present |
| `.ci/baselines/<tool>.json` | an analyzer's baseline (else the root `.<tool>-baseline.json` the tools write) |
| anything else | what `commands` run: scripts, fixtures |

`swift-ci baseline` writes each analyzer's current findings to `.ci/baselines/`, to adopt the gate on a codebase with
a backlog: from then on only a new finding fails.

`swift-ci dependabot --write` writes the repository's `.github/dependabot.yml`: a weekly, grouped update of every
package manifest (but fixtures) and of the actions of every workflow and composite action. The quality check fails when
the file differs from what it would write, so a manifest or an action added later is never left out. The `dependabot`
key changes what it writes; `"enabled": false` leaves a hand-written file alone.

`swift-ci licenses --write` writes `THIRD_PARTY_LICENSES.md`: every package `Package.resolved` pins, its version and
revision, whether `Package.swift` names it, and the license its own license file states (read from the checkout, never
assumed). With `"licenses": {"enabled": true}` the quality check fails when the file differs, or when a license cannot
be read: state that one under `licenses.overrides`. Release SBOMs carry the same licenses.

`swift-ci options <binary> <docs>...` runs a tool's `--help` and every subcommand's, and fails when an option it lists
is not mentioned in the documentation, or when the documentation gives the tool an option it does not have (on a code
line or in a code span starting with the tool's name, or heading a table row of an `options.md`). Run it as a command of its own with `paths`, so it also runs when only the documentation changed (other checks skip
then):
`{"id": "doc-options", "os": "linux", "paths": ["README.md", "docs/**", "Sources/**"], "run": "swift build --product tool && .ci/swift-ci options \"$(swift build --show-bin-path)/tool\" README.md docs"}`.

`swift-ci research [--register FILE] [--family DIR] [--strict]` checks a research register (`docs/research.md` by
default): every paper a Swift comment, a document or a proof cites (a year after capitalised words, outside code
blocks) has an entry, a `###` heading with that year and one of the cited words, and every entry the evidence its
`status` needs. `applied` names the code (`applied`), a test (`test`), a test that a planted bug fails (`challenge`), a
benchmark (`benchmark`, or `n/a: <why>`) and a production caller (`leveraged`); `rejected` gives a `reason` and the test
or benchmark that shows it; `not-applicable` and `open` give a `reason`, and `--strict` fails on `open`. Evidence is a
code span with a path, optionally followed by a quoted text the file must contain; `` `repo:path` `` names another
repository of the family, checked against the checkouts in `--family`. Run it as a command, like `doc-options`:
`{"id": "research", "os": "linux", "paths": ["docs/**", "Sources/**", "Tests/**", "Benchmarks/**"], "run": ".ci/swift-ci research"}`.

The `advisories` check (`swift-ci run advisories`, the **Security · Advisories** job) looks every pinned version of every
`Package.resolved` up in the published advisories of the dependency's own repository and in GitHub's advisory database,
and fails when one holds it. Both are needed: a maintainer's advisory reaches the database only once GitHub reviews it,
and Dependabot alerts only on the database. It runs on every trigger, the scheduled run included even with no new
commit, which is when a newly published advisory shows; `"checks": {"advisories": ["nightly"]}` narrows it like any
check. A pin by revision or branch cannot be compared and is listed. It needs no permission; the workflow's token only
raises GitHub's rate limit. The same check reads every tracked `Package.swift` and warns (report only) when a declared
range still admits an affected version (`"4.0.0" ..< "6.0.0"` after a fix in 5.2.0), with the bound to raise.

### Security reporting

These report only, as warnings and in the run's summary; none fails a run yet.

- **Release artifacts** (`artifacts`, the **Security · Release Artifacts** job, nightly and manual for projects with
  `release.executables`): the latest release's SBOM and an inventory of the runtime libraries its Linux archives
  bundle (`swift-ci runtime-sbom`, ICU under its own version and NVD's CPE) are matched by Grype. Release SBOMs list
  those libraries, the dependency graph and every disclosed license; archive jobs write `<archive>.runtime.json`.
- **Swift rules** in Code Scanning (`semgrep-family-rules`, on by default): `semgrep/swift-security.yml`, child
  processes that inherit the environment or wait without a deadline, unbounded whole-file reads, and interpolation
  into diagnostic or workflow-command lines. A safe finding takes `// nosemgrep: <rule>` with its reason.
- **Coverage drift** in the plan, on every change: the files that configure the checks, and the suppressions
  (`@dl:`, `@dw:`, `@fc:`, `@al:`, `@lm:`, `swiftlint:disable`, `nosemgrep`, …) the change adds or removes.
- **Threat model** in quality (`threatModel`, on by default): `THREAT_MODEL.md` has a `## Inputs` table (Input,
  Source, Trust, Limit, Tests) and a `## Trust boundaries` section; every input not `trusted` states a limit and
  names, in backticks, tests that exist under `Tests/` and feed it hostile input.

Paths inside the configuration are relative to the package's directory: the repository root, or `package-path` (see
[Several packages in one repository](#several-packages-in-one-repository)). Formatter configurations (`.swift-format`,
`.swiftlint.yml`, `.swiftformat`) stay there, where Xcode, editors and the tools find them.

## What runs when

`swift-ci plan` reads the configuration, the project and the event, and decides the jobs. Every other job runs one
`swift-ci run <check>`.

| Check | Runs on | Default cadence |
| --- | --- | --- |
| `quality`: formatters and linters by configuration file, the g-cqd analyzers | Linux | every change |
| `linux-debug`, `linux-release`, `linux-address` | Linux | every change |
| `consumer`: build and test without `swift.environment` (only when it is set) | Linux | every change |
| `macos-debug` (with coverage) | macOS | every change |
| `linux-thread` | | nightly, tag, manual |
| `macos-release`, `macos-address`, `macos-thread` | when `project.linux` is `false` (else opt-in via `checks`) | nightly, tag, manual |
| `platforms`: every `platforms` entry, on one runner | macOS | nightly, tag, manual |
| `documentation` | macOS | nightly, tag, manual |
| `archive-linux`, `archive-macos`, then the release | both | tag (archives also manual) |
| `commands`: the project's own | as configured | as configured |
| `advisories`: every pinned version against the published advisories (no build) | Linux | every trigger, skipped runs too |
| `artifacts`: the latest release's archives against vulnerability databases (report only) | Linux | nightly, manual, skipped runs too |

- **Every change** is a push, a pull request, a merge queue, a tag or a manual run. A change that touches only
  `documentationOnlyPaths` (docs, ADRs, release notes, Markdown) runs nothing, and the gate passes.
- **Nightly** runs only if a commit landed in the last 24 hours; `advisories` runs anyway, since a new advisory needs
  no new commit.
- A newer push cancels the run of the previous one on the same ref; a tag or the nightly run is never cancelled.
- **Build once.** Tests are built once and run with `--skip-build`. In release, `-Xswiftc -enable-testing` makes that
  build the one `swift test` needs: `swift build -c release` followed by `swift test -c release` compiles everything
  twice. Xcode projects use `build-for-testing` then `test-without-building`.
- **Linux first.** Linux runners are cheap and plentiful; macOS ones are counted per account and queue. So the version
  matrix and the sanitizers of every change run on Linux, and a change needs one macOS job.
- `gate` is the one check a branch rule requires: a skipped job passes, a failed or cancelled one does not.
  Advisory legs (`swift.advisory`, such as a nightly toolchain) run in the same OS matrix, named `· Advisory`, and
  continue on error: they report but never fail the run.

## Configuration

Every key is optional; an unknown key is an error naming its path, so a typo cannot silently turn a check off.

```jsonc
{
  "project": {
    "kind": "auto",                    // auto | package | xcode
    "xcode": "App.xcworkspace",        // when there are several
    "schemes": ["App"],                // Xcode: built and tested; a package: its platform builds
    "testPlan": "Unit",
    "destination": "platform=iOS Simulator,name=iPhone 17",
    "packages": ["Modules/Core"],      // an Xcode project's local packages, tested with swift test
    "linux": true                      // default: a package builds on Linux, an Xcode project does not
  },
  "swift": {
    "versions": ["6.4.1", "6.3.3"],    // the first is primary; the matrix checks run on each
    "matrix": ["linux-debug"],
    "advisory": ["nightly-main"],      // run by the matrix checks, never fail the run
    "macOS": "primary",                // primary | xcode (the selected Xcode's toolchain) | a version
    "xcode": "26.6",                   // the Xcode to select on macOS runners
    "environment": { "PKG_DEV": "1" }, // every build and test; adds the consumer check
    "parallel": true
  },
  "runners": { "macOS": ["macos-26"], "linux": ["ubuntu-latest"] },   // self-hosted labels work
  "checks": { "macos-release": ["push"], "linux-address": [] },       // cadence overrides; [] turns one off
  "platforms": [{ "name": "iOS" }, { "name": "watchOS", "destination": "generic/platform=watchOS" }],
  "quality": {
    "paths": ["Sources"],              // what the analyzers read (default: Sources and Tests)
    "analyzers": ["deadwood", "dolly", "arcleak"],   // also: arcleak-obligations, fcheck
    "formatters": "auto",              // auto: .swift-format, .swiftlint.yml, .swiftformat at the root
    "include": ["Package.swift", "Sources/**", "Tests/*/*.swift"],   // what swift-format checks (default: all)
    "exclude": ["**/Fixtures/**"],     // files swift-format skips
    "local": ["litmus"],               // opt-in, `swift-ci local` only (default: none)
    "lock": "tools/lock.json"          // a lock elsewhere than .ci/tools.lock.json
  },
  "release": {
    "executables": ["tool"],
    "notes": "release-notes/{tag}.md",
    "noteStyle": "structured",          // structured (fixed sections) | freeform (any markdown; appends ## Archives)
    "appleSigning": {                   // optional macOS Developer ID signing & Apple notarisation on tags
      "sign": true,
      "identifier": "tool",             // codesign --identifier (defaults to executable name)
      "hardenedRuntime": true,          // --options runtime (default true)
      "notarize": true,                 // xcrun notarytool submit --wait when notary secrets are set
      "requireOnTag": true              // fail tag builds if signing/notary secrets are missing (default true)
    }
  },
  "documentation": { "targets": ["Kit"], "warningsAsErrors": true },
  "commands": [
    { "id": "oracle", "run": "Scripts/oracle.sh", "os": "linux", "cadence": ["push", "tag"] },
    { "id": "self-analysis", "run": "swift run tool analyze Sources", "after": "linux-debug" },  // in that job, warm
    { "id": "full", "run": ".ci/full-bundle.sh", "after": "archive-macos", "archives": true },  // published too
    { "id": "models", "tla": { "models": "docs/formal" }, "after": "macos-debug" },  // TLA+ models, with TLC
    { "id": "mutation", "os": "macOS", "cadence": ["nightly", "dispatch"],             // litmus, pinned; new survivors fail
      "mutation": { "paths": ["Sources/Core/**"], "budget": 3600, "workspace": "in-place" } },  // builds keep swift.environment
    { "id": "benchmarks", "os": "macOS", "cadence": ["push", "nightly"], "paths": ["Sources/**"],  // only when they change
      "benchmark": { "package": "Benchmarks", "shared": [".build/fixtures"] } },      // vs the commit before, same runner
    { "id": "suites", "git": [{ "git": "https://github.com/o/suite", "commit": "<40 hex>", "into": ".build/fixtures/suite" }],
      "before": ["linux-debug", "macos-debug"] }                                      // a repository at a pinned commit
  ],
  "documentationOnlyPaths": ["docs/**", "development/**", "release-notes/**", "*.md", "LICENSE"],
  "dependabot": {                      // .github/dependabot.yml, written by `swift-ci dependabot --write`
    "enabled": true,                   // false leaves a hand-written file alone (no quality step)
    "exclude": ["**/Fixtures/**", ".build/**"],   // package manifests left out (globs on their paths)
    "day": "monday",                   // the weekday of the weekly, grouped updates
    "cooldownDays": 7                  // a release waits this long before it is proposed (0: at once)
  },
  "licenses": {                        // THIRD_PARTY_LICENSES.md, written by `swift-ci licenses --write`
    "enabled": true,                   // the quality check compares it (default: false)
    "overrides": { "swift-lmdb": "OLDAP-2.8" }   // SPDX for a package whose license file is not recognized
  },
  "threatModel": {                     // THREAT_MODEL.md, checked in quality (report only)
    "enabled": true,                   // default: true
    "path": "THREAT_MODEL.md"
  }
}
```

## Tools

Quality runs tools from their release archives, pinned in a lock: a version and, per platform, the archive's SHA-256.
A tool runs only if its archive has the pinned hash and the binary reports the pinned version, so a check cannot
change because a tool moved under it. The built-in lock pins arcleak, arcleak-obligations (`arcleak obligations`, from
arcleak's archive), deadwood, dolly and fcheck (the g-cqd analyzers; modeler became fcheck 0.5), litmus (local only),
SwiftLint and SwiftFormat; swift-format comes with the toolchain. Each analyzer runs with
`--strict --no-cache --relative-to .` and its committed baseline when there is one.

## Code scanning

`code-scanning.yml` is a second reusable workflow: static security analysis uploaded to the repository's code scanning
alerts (the Security tab, and the checks of a pull request). It is apart from `swift-ci.yml` because uploading needs
`security-events: write`, which the checks never get.

```yaml
  scan:
    name: Code Scanning
    uses: g-cqd/swift-ci/.github/workflows/code-scanning.yml@<commit>
    permissions:
      contents: read
      security-events: write
      actions: read
    # with: { codeql-languages: '["actions", "python"]', codeql-swift: true }
```

| Job | What it reads | Default |
| --- | --- | --- |
| Semgrep, Community Edition (`semgrep-configs`) | the registry's default, secrets and Swift rules: few for Swift, most for the workflows, scripts and configuration around it | on |
| CodeQL without a build (`codeql-languages`) | `actions` (the workflows); `python` for scripts | `["actions"]` |
| CodeQL for Swift (`codeql-swift`, `codeql-swift-build`) | the Swift a build compiles; CodeQL supports Swift 5.4 to 6.3, on macOS only | off |

Free for a public repository. A pull request from a fork has a read-only token and cannot upload, so the jobs skip it.

## On a developer's machine

```sh
swift run swift-ci local              # quality, with the local-only tools, then this machine's debug tests
swift run swift-ci steps macos-debug  # what a check would run
swift run swift-ci plan --event push --ref refs/heads/main --base HEAD~1
swift package --disable-sandbox swift-ci local   # from a package that depends on swift-ci
```

## Repinning a family of packages

Packages that require each other by exact revision form a family: a change at the bottom needs a pin commit in everything
above it, one dependency level at a time. `swift-ci family` does that from a directory holding the family's clones (an umbrella
repository with them as submodules, or plain clones side by side):

```sh
swift-ci family graph --root ~/family                 # the repositories, by pin level
swift-ci family repin AemiJSON --root ~/family        # repin what AemiJSON's origin/main forces, without pushing
swift-ci family repin AemiJSON --push --root ~/family # the same, each level pushed before the next, the umbrella after
swift-ci family repin --all --push --root ~/family    # every pin brought up to date with every member's origin/main
swift-ci family repin --heads --root ~/family         # the family built at every clone's local main, nothing pushed
swift-ci family clean --root ~/family                 # remove what a run without --push left
```

Each repository is changed in a worktree off its `origin/main` under `.family-repin/` (a sibling it requires by `.package(path: "../X")` is checked out beside it at the run's revision of X, and orders the graph like a pin): its manifests' pins
rewritten (and a workflow's swift-ci commit when swift-ci moves), its tracked `Package.resolved` files resolved again against the
local clones (through a mirrors file the run removes, so a commit not pushed yet is found; a submodule's checkout is mirrored at its git directory, since SwiftPM refuses a checkout whose `.git` is a file), then `swift build` and its
`.ci/swift-ci run quality`; a commit is made only when they pass. Without `--push` the commits stay on a `family-repin` branch of
each repository; with it, each is pushed to `origin/main`, a clean checkout on `main` is fast-forwarded (one with work of its own is
left as it is), and the umbrella's submodules follow. `--push` refuses a revision its origin lacks.

From a machine that is not the Mac (the owner's development VM, arm64 Linux), the same command works with these switches:

- The gate builds only what its host can build: a member whose `.ci/action.json` says `"project": {"linux": false}` is not built on Linux (its macOS CI builds it).
  The products of the others are kept between runs in `.family-repin-cache/<member>` beside the worktrees, so a repin recompiles what its new pins
  changed (`SWIFT_CI_FAMILY_CACHE=off` builds in the worktree, as before). On the VM, a repin of two stale members took 77 s with the cache, 276 s without
  (single runs).
- `SWIFT_CI_FAMILY_TOOLCHAIN_BIN=<a toolchain's usr/bin>` puts one installed toolchain first on the PATH for every member, whatever its `.swift-version`
- `SWIFT_CI_FAMILY_BUILD_JOBS=<n>` passes `-j n` to every gate's `swift build`, for a host whose memory cannot hold one compiler per core
  asks swiftly for.
- `SWIFT_CI_FAMILY_QUALITY=always|off|when-swift-ci-moves` (the default): a repin leaves sources as they are, so the quality step can differ only when the tools
  do, that is when swift-ci's own pin moves.
- A Package.resolved that names a revision no clone has (a rewritten history) is resolved again from its manifest.
- An arm64 Linux machine with Rosetta registered takes the Linux x86_64 tool archives (SwiftLint also needs x86_64 SourceKit, which an arm64 toolchain lacks:
  with Rosetta, `SWIFT_CI_FAMILY_QUALITY=off`, and the members' own CI runs quality).

## Design

- The workflow only wires; the CLI decides (`SwiftCIKit`, tested: configuration, detection, planning, steps, the tool
  lock and its installation, release notes, artifact bundles). No dependencies, so the CLI builds in seconds on any
  runner; every job runs the CLI of the commit the caller pinned (`job.workflow_sha`).
- Tags publish: the archives both OS jobs made, a SwiftPM `.artifactbundle` per executable, and the release note of
  the tag, linted (every fixed section present) and with its Archives section filled from the published checksums.

## Status

New; swift-ci's own CI runs on it. Covered: Swift packages and Xcode projects and workspaces (build, test, sanitizers, platforms, documentation),
quality, and releases of a package's executables. Not yet: archiving or shipping an app (App Store, TestFlight;
use `commands` with fastlane meanwhile), test-result reports (xcresult summaries, pull request comments).

### Preparing fixtures before checks

A command can prepare several checks on their own runners, before any build or
skip-build test step:

```json
{
  "commands": [{
    "id": "fixtures",
    "run": "swift package --allow-network-connections all --allow-writing-to-package-directory fetch-fixtures",
    "before": ["linux-debug", "linux-release", "linux-address", "consumer", "macos-debug"]
  }]
}
```

Like `after`, `before` attaches to the named jobs: it adds no standalone job and
inherits their cadence and runner. Hooks execute in configuration order. A
preparation failure stops a normal test job before its build. A command cannot
have both `before` and `after`, or attach to another attached command. Shell
commands do not inherit `swift.environment`; write any required variables in
`run` explicitly. See [.ci/ADOPTION.md](.ci/ADOPTION.md) for the family migration's
verification ledger and remaining gaps.

`swift.sanitizerSkips` maps `address` or `thread` to test-name patterns passed as
`--skip` only for that sanitizer. Use this for documented instrumentation-only
constraints, not ordinary failures; the default debug/release tests still run
those cases. For example, AemiProtobuf's existing ASan recursion exception:

```json
{"swift":{"sanitizerSkips":{"address":["deeply nested input is refused at the limit"]}}}
```

Quality's swift-format check uses the project's `.swift-format`, except for a rule whose verdict depends on the
platform: `BeginDocumentationCommentWithOneLineSummary` finds a comment's first sentence with NaturalLanguage on macOS
and with a period heuristic elsewhere (it ends a sentence at "e.g." and drops inline code). On Linux, quality runs with
that rule off, through a configuration written outside the project; macOS runs and hooks still check it.

`quality.discipline` adds swift-format's `NeverForceUnwrap` and `NeverUseForceTry` over the shipped targets. Only those
two rules' findings count, and the step's summary counts them apart from the textual findings: a formatting problem is
the swift-format check's, reported once, there.

A package's `.build` may be a symbolic link to a directory outside the sources. When its target is gone, SwiftPM fails
with "The file “<package>” couldn’t be saved in the folder “<parent>”"; before it runs SwiftPM, swift-ci recreates the
target and says so.

A command with `tla` instead of `run` checks TLA+ models with TLC (the pinned `tla2tools.jar`, run with Java, so on
a runner that has it: macOS, or a Linux runner without the Swift container). Every `<Module>.cfg` in the directory
must hold; every `<Module>.buggy.cfg` is a control that must be refuted, which shows the checker can fail. Each run has
a state directory of its own outside the repository: TLC's default is named after the current second, beside the
specification, so a model that ends within a second made the next one fail. The verdict comes from TLC's error line,
not its exit status alone: an invariant false in the initial state exits 151, as a configuration error does.

A command with `git` instead of `run` copies repositories at pinned commits into the project, usually `before` the
checks whose tests read them (a conformance suite, a corpus kept out of the repository). Only that commit is fetched,
without history, and the copy must be the commit named: git names a commit by the hash of its content, so the commit is
the integrity check, and a 40-character hash is required. The copy has no `.git` and a `.swift-ci-commit` stamp; a run
with the same commit does nothing, one with another commit replaces it, and an interrupted fetch leaves no partial copy.
`into` must stay inside the root (not `.git` or `.ci`); `.build/fixtures/<name>` keeps it out of the tree.

`platforms` builds each scheme with `xcodebuild build` for each platform, with the selected Xcode's toolchain (a
swift.org toolchain has no iOS, tvOS, watchOS or visionOS standard library), unsigned, without the macro and plugin
trust prompts, and with `SWIFT_SUPPRESS_WARNINGS=NO`: Xcode's `-suppress-warnings` for dependencies conflicts with
the `-warnings-as-errors` of a dependency that declares `treatAllWarnings(as: .error)`, as the family's packages do.

`swift.testSkips` does the same for one build mode, `debug`, `release`, `address` or `thread`, on Linux and macOS:
for a test whose fixed deadline an unoptimized build misses, which the release tests still run. Prefer fixing the
test; record why where the skip is.

For a weekly caller cron, set `"scheduledMaxCommitAgeHours": 168` so a commit
from earlier in the week still receives the scheduled checks. The default
24-hour idle window suits a daily cron; `null` disables the idle skip. This is
an age-based optimization, not a stored last-success checkpoint.

Build caches use the check, OS, Swift version, manifests/resolution, CI configuration
and commit as their exact identity. Each new successful default-branch revision
refreshes the immutable cache; restores prefer a matching manifest/configuration
before falling back to the same check/toolchain. Failed builds do not replace the
last successful tree. This avoids freezing the build tree at the first commit
that used a given manifest.

A key never matches twice, so each save would leave the previous commit's copy behind and a repository would fill its
10 GB with them (GitHub then evicts the least recently used entry, which another job may need). After a save, the job
runs `swift-ci cache prune`: it deletes the default branch's entries of the same name and manifests (older commits) and
those nothing has read for seven days, and keeps entries of other manifests that were read lately, since a repository
may hold several packages sharing a cache name. The caller grants `actions: write` for it; without that permission the
job warns and deletes nothing. The CLI's own cache is pruned the same way.

A checkout gives every file a new time, which would make a restored build compile everything again. `swift-ci run`
keeps, inside `.build`, the time of each tracked file by the git object of its content (`.build/swift-ci/source-times.tsv`),
and after the next checkout gives the unchanged files their time back: only what changed compiles again.

For independently reproduced Linux dependency/runtime leaks,
`swift.linuxLeakSuppressions` accepts additional stack **symbols**, not wildcards
or suppression-file syntax. Keep a standalone reproduction and removal condition
in the consuming repository. These additions apply only to Linux ASan, alongside
the documented runtime defaults; all other leak reports remain enabled.

The Linux ThreadSanitizer run suppresses one report, `race:AemiKernel14ByteBufferPool`: a pool of buffers behind a
`Synchronization.Mutex`, which ThreadSanitizer (Swift 6.4.1, Linux) does not model, so it reports every access to the
guarded value as a Swift access race. A program of a few lines with a `Mutex`-guarded array and eight threads reproduces it,
and it makes any command-line run that encodes JSON on two threads exit 66 under the sanitizer, with its tests failing on
the exit code. A race anywhere else is still reported. It suppresses swift-subprocess's for the same reason: its I/O
registrations and process monitor live in `Mutex`es (`race:Subprocess7AsyncIO`, `race:Subprocess12Registration`,
`race:Subprocess37_unregisterProcessDescriptorAndNotify`).

`swift.linuxRaceSuppressions` adds stack **symbols** to that list, not wildcards or suppression-file syntax, for a
project's own types whose shared state lives in a `Mutex` and whose reports show both accesses inside it: the sanitizer's
blind spot, never a race in the project's code. Name the type as narrowly as the reports allow, and say in the consuming
repository which `Mutex` it is. They apply only to the Linux ThreadSanitizer run.

Linux executable archives link with an `$ORIGIN` runtime search path so their
bundled Swift libraries are discoverable after extraction. The root-action CI
smoke runs the real archive command in a disposable container, verifies its
checksum, hides the installed Swift runtime and executes the extracted binary.
Runtime copy errors are fatal rather than silently producing incomplete bundles.

### Naming convention

Workflows use `CI`; the reusable workflow and action use `Swift CI`. Caller jobs
are labelled `Checks`. Shared jobs read `Plan`, `Gate`, `Release`, or
`<Purpose> · <Mode> · <Platform> · <Toolchain>` (for example,
`Tests · Debug · Linux · Swift 6.4.1`). Advisory jobs retain an explicit marker.

Specialized jobs use the same purpose vocabulary: `Compatibility`, `Integration`,
`Generated Sources`, `Kernels`, `Conformance`, `Verification`, `Performance`,
`Mutation`, `Fuzzing`, `Coverage`, and `Documentation`. Steps use verb-led labels
such as `Setup · Install Swift`, `Cache · Restore SwiftPM`, and
`Artifacts · Upload Archives`. Custom commands may set `title` for this label;
`id` remains their stable CLI/configuration identity.

Display labels are separate from job IDs, CLI IDs, cache namespaces and artifact
names. Renaming display labels **does change Actions check-run names**: repositories
with required status contexts must update those contexts before adopting a naming
revision. Use the shared `Gate` or repository aggregate gate rather than requiring
every matrix-expanded label. Names alone do not change check coverage or cadence.

## Several packages in one repository

Call the reusable workflow once per package with `package-path`; each package keeps its own `.ci/action.json` and
`.ci/swift-ci`. Runs, caches, archives and change detection are scoped to the package (a change outside it is not
its change), so two calls in one run never cancel or overwrite each other:

```yaml
jobs:
  core:
    name: AtelierCore
    uses: g-cqd/swift-ci/.github/workflows/swift-ci.yml@<commit>
    with: { package-path: Packages/AtelierCore }
```

## Contributing & Security

- [Adoption Guide](.ci/ADOPTION.md)
- [Contributing](CONTRIBUTING.md)
- [Security](SECURITY.md)
- [License](LICENSE)
## Privacy & Verification

- **Privacy:** `swift-ci` collects zero telemetry and sends no data to maintainer-operated services. See [`PRIVACY.md`](PRIVACY.md).
- **Security & Signatures:** Commits and release tags are GPG-signed (`1BF1 901A 8C67 2E9B C12E 1B31 9FE7 C7E8 522E E497`). See [`SECURITY.md`](SECURITY.md).
