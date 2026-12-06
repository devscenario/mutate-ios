# Changelog

## Unreleased

- A baseline test that crashes or hangs no longer takes the tests that ran before it in the same
  process with it. They had no result at all, so their coverage was lost and the mutants only they
  reach were reported as not covered (or their files as untested). Now only that test fails and the
  others run again.
- A kill from history is reused only while the killer's own test class is unchanged; deleting or
  editing the killing test while another class still covered the line kept the old "killed".
- `--full` keeps the history of files outside the run (`--full --files A.swift` forgot all the others).
- "Nothing changed since the last run" also looks at files without mutants (protocols, constants,
  test helpers, generated files); a change there used to return the previous results.
- A file is a test file only when it imports `XCTest` itself. `import XCTestDynamicOverlay` in a
  production file made it a test file: not mutated, and given a worker that needs XCTest.
- Only a file named exactly `API.swift` (Apollo) counts as generated; `CartAPI.swift` and the like
  were silently skipped.
- `--since`: untracked Objective-C and C files count as changed, like Swift ones; a project reached
  through a symlink (`/tmp`, `/var`), a path with spaces and a user's `diff.noprefix` no longer make
  the change look empty.
- `// mutate: disable A` followed by `// mutate: disable B` before a `restore` keeps both disabled;
  the second used to cancel the first.
- A number that does not parse (`--fail-below 8O`, `--workers many`) is an error. It was ignored,
  which turned the `--fail-below` gate off.
- `**/` in `--files` and `--exclude` also matches no directory: `Sources/**/*.swift` covers
  `Sources/A.swift`.
- The pull request comment's table escapes `|`, so a `||` mutant no longer breaks its row.
- `return true` / `return false` where the return-value operator makes no mutant (a closure, an
  optional return type, `--operators BOOLEAN_LITERALS`) gets a boolean-literal mutant; it had none.
- Objective-C: the clauses of a `for ( ; ; )` header are no longer taken for statements (an
  assignment or a call there produced a variant that never compiled, dropped a build round later).
- A test's time budget is not started from a marker file read while it was still empty.
- The build loop rewrites only the files that lost a mutant in a round, not every file.

- Each test of a mutant has its own time budget (1.5 × its baseline + 5 s) instead of one budget for all
  the covering tests, so a hang in the first of thirty tests ends in seconds, not in about a minute.
- A worker whose process crashed is killed with its launcher and its folder removed. Before, an
  `xcodebuild` lingered for about 50 s per crash beside the next worker, and its result bundle stayed
  on disk (11 GB on a 531-file app). A run also removes the worker folders an interrupted run left.
- Static mutants run against the tests that reach the same file, not against every passing test.
- A baseline test that hangs fails after 60 s on its own; the rest of the baseline goes on in a fresh
  process. Before, the whole share waited 30 minutes and failed with it.
- Workers skip Swift Testing when no test file imports `Testing`.
- Mutant durations reach the reports (they were always 0).
- Files with a top-level `#Preview` are mutated again (the first `main.swift` fix above skipped them too).

- No `+` → `-` mutants in `+` chains that join text or collections (string literals and interpolation,
  `String`/`Text`/`AttributedString` names, calls and casts, String methods, generated strings,
  array literals, `?? []`, `map`/`filter` calls). Their variants never compile and made long chains
  time out in the type checker.
- The build loop goes on while each round drops a mutant that does not compile (limit 200, was 12), and
  saves the dropped mutants after every round, so a stopped run resumes without repeating them.
- `main.swift` is not mutated; the app crashed at launch when its top-level code called a helper before
  the helper's state was initialised.

## 0.1.0

First release.
