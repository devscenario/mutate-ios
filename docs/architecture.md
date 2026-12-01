# Architecture

## One run

```
mutate-ios
  │
  ├─ 1. Analyzer          parse each source with SwiftSyntax → fold operators → rewrite every site into its schemata form
  ├─ 2. Workspace         rsync the project into .mutate-ios/work; write the rewritten files and the worker test into the copy
  ├─ 3. build loop        swift build --build-tests / xcodebuild build-for-testing; compiler errors inside a variant drop that mutant, build again
  ├─ 4. workers           start test processes that run the worker test and wait for commands
  ├─ 5. baseline          every test once, with probes: pass/fail, duration, the sites it reached
  ├─ 6. Planner           per mutant: ignored, compile error, untested file, no coverage, reused from history, or run
  ├─ 7. MutantRunner      one lane per worker pulls mutants: covering tests, killers first, stop at the first failure, confirm kills
  └─ 8. reports, history  console, index.html, report.json (Stryker v2), summary.md; .mutate-ios/history.json
```

Your sources are never written. Everything lives in `.mutate-ios/` next to `Package.swift` or the
Xcode project (it carries its own `.gitignore`).

## Mutant schemata

Swift on iOS has no bytecode to rewrite and no class loader to swap, so mutations are made in the source
and every mutant of a file is compiled in at once:

```swift
// return subtotal >= minimum ? subtotal.percent(percent) : .zero   becomes
return (__mutate_on_F(1, 2) ? (subtotal > minimum) : __mutate_is_F(3) ? (subtotal < minimum) : (subtotal >= minimum)) ? …
```

- `__mutate_on_F(site, id)` records the site's probe and tells whether mutant `id` is active;
  `__mutate_is_F(id)` checks the next variant. Only one branch runs, so operands are evaluated once
  whichever mutant is active.
- Statement mutants (a removed call) become `if !__mutate_on_F(site, id) { call() }`.
- Nested sites nest: the inner site's chain appears in each outer variant, so every combination of
  inner and outer stays reachable with only one mutant active. A binary expression whose rewritten
  text exceeds 6000 characters gets no mutants of its own, a guard against exponential growth.
- The helpers are appended to each rewritten file, so nothing is added to a target or a manifest. Their
  names carry a per-file suffix (`__mutate_on_<hash>`) and they are `@usableFromInline internal`, so
  `@inlinable` code may call them. They are `nonisolated` on Swift 6.2 and later (default main-actor isolation).

All copies in a process share one block of memory: `[active mutant][probe count][one byte per site]`.
The first file that runs allocates it and publishes its address in `MUTATE_IOS_STATE` (`pid:address`;
a child process inherits the variable but not the memory, hence the pid). Switching mutants is one
store; a probe is one byte store.

### Mutants that do not compile

`Money / Int` does not exist, and a schemata build compiles every variant. The build loop parses the
compiler's errors, re-parses the rewritten file and walks up from the error position: an error inside a
variant's `then` branch names that mutant. An error on a whole expression ("unable to type-check this
expression in reasonable time") drops the outermost site of the statement first; inner sites stay and go
only if they fail in a later round. Mutant ids never change between rounds. The loop goes on while each
round drops something (up to 200 rounds). Dropped mutants are stored in `history.json` with the file's
hash after every round, so an interrupted run and the next run leave them out before their first build.

Most of these never get made: a `+` chain that joins text or collections gets no `-` variants
(`Mutation/TextConcat.swift`, syntactic). `main.swift`, the one file with top-level statements, is not mutated,
since their globals, the helpers' state among them, initialise in order as the top-level code runs.

### Objective-C and C

`Mutation/ObjC/CMutator.swift` handles `.m`, `.mm` and `.c` files without a compiler front end: `CTokenizer`
drops comments, strings stay single tokens, preprocessor lines are skipped, and brackets are matched. The
condition of each `if`/`while`/`for`, each `return` expression and the right-hand side of each assignment
statement in a function body go through a precedence parser over the tokens: `?:`, `,` and assignments split an expression into parts; the lowest-precedence binary operator in
a binary position (after an operand: an identifier, a literal, `)` or `]`) splits it into operands, with
the full C precedence table so `&`, `|`, `<<` and `*` group correctly even though they are not mutated.
A paren group followed by an operand is a cast and stays whole; message sends and calls stay whole; `*` in
a binary position is multiplication (declarations are never parsed). A `{` preceded by `^`, `]` or a
lambda's parameter list opens a closure whose returns are its own. The
declared return type comes from the method signature (`- (BOOL)…`) or the C function's prefix; a `return`
inside a block literal has none.

The helpers are `static` C functions prepended to the file with the same `MUTATE_IOS_STATE` handshake as
the Swift ones, then `#line 1`, so compiler errors name the user's lines. Errors map back by tokenising
the rewritten text and finding the `( variant )` branch that holds the error's position; failing that,
the first site on the line.

### Static initialisers

`static let` and global initialisers run once per process, so switching later has no effect. Sites
inside them are marked static (syntactically) and run in a fresh worker started with
`MUTATE_IOS_ACTIVE=<id>`. Probes name only the test that first triggered the initialiser, so the run
adds the tests that reach any other site of the same file (every passing test when none does): a
value read by tests that never run the file's other code can be missed.

## Workers

Objective-C-only test targets get `SupportCode.objcWorker`, the same loop in Objective-C, appended to one
of their `.m` files; an Xcode run finds their target from the build's object files
(`<Target>.build/Objects-normal/<arch>/<file>.o`), since only Swift files are listed in `.SwiftFileList`.

A worker is an ordinary XCTest method, `__MutateIOSWorker_<n>.testWorker`, appended to each unit-test file
(XCTest or Swift Testing) of the copy. Outside a mutation run it returns at once. With `MUTATE_IOS_WORKER=<dir>` it indexes
`XCTestSuite.default`, writes `ready.json` and serves commands from that directory for the life of the
process: `in-<n>.json` → `out-<n>.json`, each written to a temporary name and renamed. Files work the
same for a host process (`xcrun xctest`) and a simulator (`xcodebuild test-without-building
-only-testing:<target>/<worker>`, environment through `TEST_RUNNER_`).

Swift Testing (`@Test`) runs in the same process when a test file imports `Testing` (otherwise the
controller sets `MUTATE_IOS_SWIFT_TESTING=0` and the worker skips it). The worker finds the library's JSON ABI entry point
with `dlsym("swt_abiv0_getEntryPoint")` (no `import Testing` in the injected code, so it works in targets
that do not use it), lists the `@Test` functions once (`{"listTests": true}`), and runs one at a time with
`{"filter": [<escaped test id>], "parallel": false}`, reading the event records: `issueRecorded` (a failure
unless known or a warning), `testSkipped`, `testEnded`. The call is async; the worker's thread spins its run
loop until it returns, so `@MainActor` tests run. A call costs about 2 ms. Test ids are `Module.Suite/name()`
(`Module/name()` for a free function); history tracks a suite by the file that declares it and a free
function by its test directory's files. A target with only Swift Testing files gets the worker too: the
injected code imports XCTest, which every test target links.

A command names the tests, the active mutant, whether to collect probes and whether to stop at the first
failure. The worker runs each test in place with `XCTestSuite(forTestCaseClass:)` → `run()`: failures are
recorded on the nested run, not on the worker's own test, and an `XCTestObservation` keeps the first
failure message. Before each test it writes the test id to `current`, which is read only when the
process dies. A process watched through `xcodebuild` is judged by the test process's own pid: a trap in
the app is a crash at once, while `xcodebuild` lives on.

The first failure in an XCTest process is slow (XCTest captures and symbolicates the call stack); with
several workers failing at once it ran past the time budget and showed up as false timeouts. Each worker
therefore records one deliberate failure in a throwaway test before it reports ready.

The controller times each test on its own: it watches `current`, and a test that runs past its budget
ends the command, however many tests were left. A dead process's launcher is killed at once (an
`xcodebuild` otherwise spends about 50 s writing a crash report and relaunching the app beside the
worker that replaces it), and its folder, result bundle included, is removed; a new run also removes
folders an interrupted run left. In the baseline, with no timings yet, each test may run for 60 s; one that hangs fails on its
own and the rest continue in a fresh process.

| Event | Verdict | Process |
|---|---|---|
| a test fails | killed, after the same test passes again with no mutant active | kept |
| the confirmation fails too | judged again on a fresh process, whose verdict stands | replaced |
| the process dies (a trap: index out of range, overflow, force unwrap) | killed by the test in `current` | launcher killed, replaced |
| a test still running after 1.5 × its own baseline + 5 s (+ 5 s when the process has not run its class yet) | timeout | killed, replaced |

Packages run `--workers` processes in parallel (default: half the cores, at most 8). An Xcode scheme
runs one worker per test bundle on one simulator by default; `--workers N` gives it N lanes, each with
its own simulator: the chosen one plus devices of the same type and runtime named "mutate-ios worker 2…N",
created on first use (about a minute, and about 1.5 GB of disk each) and reused afterwards. Each lane's
`xcodebuild test-without-building` writes its own result bundle in the worker's directory. Parallel
simulators pay off when the mutants take longer than starting a test session: on a small suite one is
as fast.

## Coverage and order

The baseline runs every test once with probes on, resetting the probe bytes before each test, so every
test knows exactly which sites it reached: finer than line coverage. A mutant runs only against the
tests that reached its site, previous killers in the same file first, then fastest first.

## History

An unchanged project (same sources, tests, manifests and project files, same options and tool version:
`last-run.json`) returns the previous results without building or starting a worker.

`.mutate-ios/history.json` stores per mutant key (`file|line|column|operator|replacement`) the verdict,
the killer, the covering tests, the file's hash and the hashes of the covering test classes' files. A
verdict is reused when the file is unchanged and every class covering the mutant now is unchanged and
covered it before. Changes in a dependency are not tracked; `--full` reruns everything.

## Pull requests

`--since <ref>` diffs against `git merge-base <ref> HEAD` (working tree included, untracked files
counted as wholly changed) and mutates only the changed lines. The baseline still runs every test, so
coverage is exact.

## Code map

| Path | Purpose |
|---|---|
| `Mutation/SchemataRewriter.swift` | the operators, filters and schemata text |
| `Mutation/SupportCode.swift` | the appended helpers and the worker test |
| `Mutation/CompileErrors.swift` | compiler errors back to mutants |
| `Mutation/Directives.swift`, `Noise.swift` | `// mutate: disable`, generated files, ignored calls, SwiftUI builders |
| `Project/*.swift` | Swift package and Xcode drivers, the work copy, `--since` |
| `Engine/*.swift` | the run, the planner, workers and scheduling, history |
| `Report/*.swift` | HTML (template in `Resources/report.html`, embedded by `scripts/embed-template.sh`), Stryker JSON, Markdown, console |
