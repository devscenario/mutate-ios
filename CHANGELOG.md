# Changelog

## Unreleased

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
