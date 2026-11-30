# mutate-ios

Fast mutation testing for Swift packages and iOS apps, by Dev Scenario. The iOS counterpart of
[mutate-jvm](https://github.com/devscenario/mutate-jvm): same ideas, same reports.

A mutation test changes your code on purpose (`<` becomes `<=`, a call is removed, a return value is
replaced) and checks that a test fails. A change no test notices is a gap in the assertions, even
where line coverage is 100 %.

```
Mutation score 66.4 %  █████████████░░░░░░░
  killed 73  survived 24  no coverage 13  · 110 scored of 122 mutants · 22 tests · 10.6 s
  1 files are reached by no test: 7 mutants ignored, not scored (--count-untested to count them)
  4 mutants do not compile and were left out

  Survivors to look at first
  ✗ Sources/ShopKit/Cart.swift:21  subtotal >= minimum → subtotal > minimum  1 test covers it
  ✗ Sources/ShopKit/Cart.swift:71  newQuantity > Cart.maxPerLine → newQuantity >= Cart.maxPerLine  9 tests cover it
```

## Why it is fast

Muter, the established Swift tool, compiles its mutants in once (since version 17) and then runs the
project's whole test command in a new process for every mutant: on an app, a simulator test session per
mutant. mutate-ios builds once too, and then never starts a test process it does not have to:

| Cost | Muter 17 | mutate-ios |
|---|---|---|
| Building | one build with every mutant compiled in | the same, plus mutants that do not compile are found by the compiler, dropped and remembered |
| Test process | `swift test` / `xcodebuild test` per mutant (process start, app launch, simulator session) | warm workers: one test process serves every mutant |
| Tests per mutant | the whole suite | only the tests whose probe recorded the mutant's site, previous killers first, stop at the first failure |
| Rerun | everything again | unchanged files and tests reuse the last verdict; an unchanged project returns at once |
| Pull requests | a file list by hand | `--since origin/main`: only the lines the change touched |
| `@inlinable` code (most library code) | baseline does not compile | mutated |

Measured on an M4 Pro ([benchmark/RESULTS.md](benchmark/RESULTS.md)): the sample package in 22.9 s cold and
2.0 s warm against Muter's 84.5 s (with more mutants); the sample iOS app in 16.2 s against 168.1 s;
apple/swift-algorithms (863 mutants, 224 tests) in 1 min 41 s cold, where Muter 17 cannot run.

## Install

```bash
brew tap devscenario/mutate-ios https://github.com/devscenario/mutate-ios
brew trust devscenario/mutate-ios  # Homebrew loads formulae from a new tap only once it is trusted
brew install mutate-ios            # the latest release; --HEAD builds main from source
```

or from source:

```bash
git clone https://github.com/devscenario/mutate-ios && cd mutate-ios
swift build -c release
cp .build/release/mutate-ios /usr/local/bin/
```

Releases (a `v*` tag) attach a universal binary and update the formula (`.github/workflows/release.yml`).

Needs Xcode 16 or later (Swift 5.10+ in the code under test). Runs XCTest and Swift Testing (`@Test`)
tests, mixed in one target or apart.

## Use

Swift package (runs `swift build --build-tests`, then the package's XCTest bundle):

```bash
mutate-ios                       # in the package directory
mutate-ios path/to/package --workers 4
```

Xcode project or workspace (one `build-for-testing` on an iPhone simulator, then `test-without-building`):

```bash
mutate-ios --project App.xcodeproj --scheme App
mutate-ios --workspace App.xcworkspace --scheme App --destination "platform=iOS Simulator,name=iPhone 16"
mutate-ios --project App.xcodeproj --scheme App --workers 3   # three simulators in parallel
```

Reports land in `.mutate-ios/report/`: `index.html` (self-contained, source view, survivors, tests),
`report.json` (Stryker mutation-testing schema v2: works with the Stryker dashboard and
mutation-testing-elements), `summary.md` (also appended to `$GITHUB_STEP_SUMMARY` on GitHub Actions).

| Option | |
|---|---|
| `--since origin/main` | only lines changed since the merge base: a pull-request check |
| `--files 'Sources/Cart/**'`, `--exclude '*Mock*.swift'` | narrow the files |
| `--operators NEGATE_CONDITIONALS,MATH` | choose operators |
| `--fail-below 70` | exit 1 under that score |
| `--full` | ignore the previous run's results |
| `--count-untested` | score files no test reaches instead of ignoring them |
| `--baseline-only` | build and run the tests once with probes, no mutants |
| `--ignore-calls track,Analytics.send` | treat these like logging: no mutants in them |

`mutate-ios --help` lists the rest. `mutate-ios schemata File.swift` prints what a file becomes.

## Operators

| Id | Change |
|---|---|
| `NEGATE_CONDITIONALS` | `==` ↔ `!=`, `<` → `>=`, `<=` → `>`, `>` → `<=`, `>=` → `<`, `===` ↔ `!==` |
| `CONDITIONALS_BOUNDARY` | `<` ↔ `<=`, `>` ↔ `>=` |
| `MATH` | `+` ↔ `-`, `*` ↔ `/`, `%` → `*`, and `+=`, `-=`, `*=`, `/=` |
| `LOGICAL_OPERATORS` | `&&` ↔ `\|\|` |
| `BOOLEAN_LITERALS` | `true` ↔ `false` |
| `REMOVE_NEGATION` | `!x` → `x` |
| `RETURN_VALUES` | `return x` → `nil`, `0`, `""`, `[]`, `[:]` or `!x`, from the declared type |
| `VOID_CALLS` | a call statement is removed |

## Objective-C

`.m`, `.mm` (Objective-C++) and `.c` files are mutated next to the Swift ones, the lightweight way: a
tokenizer and a small expression parser instead of a compiler front end.

- Conditions of `if`, `while` and `for`, `return` expressions and the right-hand side of assignments in
  function bodies get the relational, logical, `+`/`-`/`*`/`/`/`%`, `!` and `YES`/`NO` operators; compound
  assignments swap (`+=` ↔ `-=`, `*=` ↔ `/=`).
- Returns get a default of the declared type (`!x`, `0`, `nil`); a `return` in a block or a C++ lambda is
  that closure's own.
- Message sends and function calls standing alone as statements can be removed.
- Declarations are never parsed as expressions, so a pointer's `*` is never touched; `enum`, `struct` and
  file-scope initializers stay constant expressions; logging and assertion macros are left alone.
- Objective-C-only test targets get a worker written in Objective-C (XCTest); a target with Swift test files
  keeps the Swift one, which also runs Swift Testing.

The schemata and the compile-error loop are the Swift ones, in C; `#line` keeps compiler errors on your
file's lines. [samples/ObjCKit](samples/ObjCKit) is an Objective-C and Objective-C++ package (and Xcode
project) with Objective-C tests only.

## In Xcode

`--xcode-warnings` prints survivors as `file:line: warning:` lines; from a Run Script phase of a
"MutationTesting" target, Xcode shows them in the issue navigator and inline in the editor.
[docs/xcode-integration.md](docs/xcode-integration.md) has the recipe; [docs/xcode-cloud.md](docs/xcode-cloud.md)
the Xcode Cloud one.

## Less noise

- Mutants that do not type-check (`Money / Int`) are found by the compiler, dropped and remembered; they
  are listed as compile errors, never scored.
- No mutants in logging and assertions (`print`, `NSLog`, `os_log`, `Logger` methods, `assert`,
  `precondition`, `fatalError`) nor in their arguments.
- SwiftUI: no statement mutants in view builders (`body`, `@ViewBuilder`, container closures), nothing in
  `#Preview` or `PreviewProvider`.
- No `+` → `-` in a `+` chain that joins text or collections: a string literal or interpolation, a
  `String`/`Text`/`AttributedString` name, call or cast (SwiftUI modifiers on `Text` included), a String
  method such as `lowercased()`, a generated string (`L10n.x`, `Localizable.x`), an array literal,
  `x ?? []` or a `map`/`filter` call. Those variants never compile, and in long chains they made builds
  time out in the type checker. Detection is syntactic, so a `+` on text the file cannot see still gets
  a mutant and the compiler drops it.
- Generated files (SwiftGen, R.swift, Sourcery, protobuf, `// @generated`) are skipped.
- `main.swift` and other files with top-level statements are not mutated: their globals initialise as
  the code runs, before the helpers appended at the end exist.
- `#if` conditions, enum raw values, default arguments and `@inlinable` bodies are left alone.
- Files no test reaches are ignored and counted apart, so the score measures the code you test.
- `// mutate: disable` comments, as in mutate-jvm:

```swift
let retries = 3 + 2            // mutate: disable: tuned by hand
// mutate: disable next-line MATH
// mutate: disable … // mutate: restore
```

## Pull requests

`--since auto` mutates only the lines the pull request changed (the base branch comes from the CI), and
`--review` reports back to the pull request: a summary comment kept up to date, and the surviving mutants
on their lines.

| Host | Comment | Lines | Token |
|---|---|---|---|
| GitHub Actions | issue comment | check run annotations (up to 200) | `GITHUB_TOKEN` with `pull-requests: write`, `checks: write` |
| GitLab CI | merge request note | `gl-code-quality.json` as a `codequality` report artifact | `GITLAB_TOKEN` (`api` scope) for the note |
| Bitbucket Pipelines | pull request comment | inline comments | `BITBUCKET_TOKEN` (`pullrequest:write`) |
| Azure Pipelines | closed summary thread, a `mutation-score` status | active threads | `SYSTEM_ACCESSTOKEN` |

Without a token nothing is posted: GitHub and Azure still get annotations in the job log, and
`review.md`, `review.json` and `gl-code-quality.json` are written next to the report either way.
`MUTATE_REVIEW_TOKEN` overrides the host's own variable. A review never fails the run; `--fail-below` does.

```yaml
# GitHub Actions
permissions: { contents: read, pull-requests: write, checks: write }
steps:
  - uses: actions/checkout@v4
    with: { fetch-depth: 0 }
  - uses: actions/cache@v4
    with: { path: .mutate-ios, key: mutate-ios-${{ github.head_ref }}, restore-keys: mutate-ios- }
  - run: mutate-ios --since auto --review --fail-below 60
    env: { GITHUB_TOKEN: "${{ secrets.GITHUB_TOKEN }}" }
  - uses: actions/upload-artifact@v4
    with: { name: mutation-report, path: .mutate-ios/report }
```

The cache keeps the copy's build and the history, so the next run builds incrementally and reruns only
what changed.

### Stryker dashboard

`--dashboard` uploads `report.json` to the [Stryker dashboard](https://dashboard.stryker-mutator.io) with
`STRYKER_DASHBOARD_API_KEY` (or `MUTATE_DASHBOARD_API_KEY`) and prints a badge for the README. Project
and version come from the CI (`github.com/org/repo`, the branch) unless `--dashboard-project`,
`--dashboard-version` or `--dashboard-module` say otherwise.

## Documentation

- [Architecture](docs/architecture.md): schemata, probes, workers, the build loop
- [Pain points](docs/pain-points.md): what makes mutation testing hard on iOS and what this does about it
- [Benchmark](benchmark/RESULTS.md): against Muter, measured
- [Xcode integration](docs/xcode-integration.md), [Xcode Cloud](docs/xcode-cloud.md)

## Not yet

- Objective-C: expressions inside macros (`#define`) and message-send arguments (`[a foo:x + 1]`) are left
  alone, and C++ templates inside a condition (`a < b<c>`) cost a build round before they are dropped.
- No Xcode source-editor extension, by choice: [docs/xcode-integration.md](docs/xcode-integration.md) says
  why the build-phase warnings are the integration instead.

## License

Apache 2.0
