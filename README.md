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
git clone https://github.com/devscenario/mutate-ios && cd mutate-ios
swift build -c release
cp .build/release/mutate-ios /usr/local/bin/
```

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

## Less noise

- Mutants that do not type-check (`Money / Int`) are found by the compiler, dropped and remembered; they
  are listed as compile errors, never scored.
- No mutants in logging and assertions (`print`, `NSLog`, `os_log`, `Logger` methods, `assert`,
  `precondition`, `fatalError`) nor in their arguments.
- SwiftUI: no statement mutants in view builders (`body`, `@ViewBuilder`, container closures), nothing in
  `#Preview` or `PreviewProvider`.
- Generated files (SwiftGen, R.swift, Sourcery, protobuf, `// @generated`) are skipped.
- `#if` conditions, enum raw values, default arguments and `@inlinable` bodies are left alone.
- Files no test reaches are ignored and counted apart, so the score measures the code you test.
- `// mutate: disable` comments, as in mutate-jvm:

```swift
let retries = 3 + 2            // mutate: disable: tuned by hand
// mutate: disable next-line MATH
// mutate: disable … // mutate: restore
```

## Pull requests on GitHub Actions

```yaml
- run: mutate-ios --since origin/${{ github.base_ref }} --fail-below 60
- uses: actions/upload-artifact@v4
  with: { name: mutation-report, path: .mutate-ios/report }
```

Cache `.mutate-ios` between runs (`actions/cache`) and the copy builds incrementally and unchanged
mutants are not run again.

## Documentation

- [Architecture](docs/architecture.md): schemata, probes, workers, the build loop
- [Pain points](docs/pain-points.md): what makes mutation testing hard on iOS and what this does about it
- [Benchmark](benchmark/RESULTS.md): against Muter, measured

## Not yet

Objective-C, parallel simulators for Xcode projects
(one worker per test bundle today), an Xcode source-editor extension, Xcode Cloud recipe, pull-request
comments and line annotations (`--review` in mutate-jvm).

## License

Apache 2.0
