# Pain points of mutation testing on iOS, and what mutate-ios does about them

## It is slow

The established Swift tool, Muter, compiles its mutants in once (version 17, measured here) and then runs the project's whole test command in a new process for every mutant. On an app
that is an `xcodebuild test` session, with an app launch, per mutant: about 14 s each on the sample app.

| Cost | Per mutant in Muter 17 | mutate-ios |
|---|---|---|
| Build | one build with every mutant in it (`@inlinable` code does not compile) | one build of a copy with every mutant in it, inlinable code included; reruns build incrementally |
| Test process | `swift test` or `xcodebuild test`: process start, bundle load, app launch | one warm worker process serves every mutant; switching is one memory store |
| Tests run | the whole suite | the tests whose probe saw the mutant's exact site; previous killers first; stop at the first failure |
| Repeated runs | everything again | unchanged files and tests reuse the verdict |
| Pull requests | the whole project, or a hand-made file list | `--since origin/main`: changed lines only |
| Hangs | the per-mutant test command's own timeout | budget from the covering tests' measured baseline; the worker is killed and replaced |

## Mutants that do not compile

Source-level mutation in a typed language makes many variants that cannot compile, and a schemata
build compiles all of them. mutate-ios maps each compiler error back to the variant it sits in, drops
those mutants, builds again (incrementally), and remembers them for the next run. They show up as
compile errors in the reports, never in the score.

Two cheap guards avoid most of them up front: no `+` → `-` in a `+` chain that joins text or collections
(`Mutation/TextConcat.swift`), and no statement removal where the statement may be an implicit return.
On a 531-file iOS app the first guard removed 27 of 4,854 mutants, which before had cost 13 extra build
rounds of about 30 s each, most of them type-checker timeouts.

## It is noisy

Mutants that cannot fail a reasonable test bury the real survivors:

- Logging and assertions: `print`, `debugPrint`, `NSLog`, `os_log`, `Logger.debug/info/…`, `assert`,
  `precondition`, `fatalError`, and every expression inside their arguments. Add your own with
  `--ignore-calls`.
- SwiftUI: statements in view builders are views, not side effects; `#Preview` and `PreviewProvider`
  are not behaviour. Conditions inside a `body` (`if count > 1`) are still mutated.
- Generated code: SwiftGen, R.swift, Sourcery, protobuf, Apollo, anything marked `@generated` or
  `DO NOT EDIT`.
- Equivalent returns: `return 0` is not replaced with `0`, `return nil` not with `nil`; a returned
  comparison is left to the conditional operators instead of a duplicate `!(a < b)`.
- Constructing a value as a statement (`Thing()`) is not a call worth removing.

## A kill can be a lie

A mutant that throws or traps in the middle of shared state can leave the test process subtly broken,
and the next mutant's test fails for a reason the mutation never reached. Every kill is confirmed: the
killing test runs once more with no mutant active; if it fails there too, the process is replaced and
the mutant is judged again on a fresh one.

## The score covers code nobody meant to test

A file no test reaches at all is a coverage gap, not a test-quality signal, and it drags a score down
until nobody looks at it. Such files are ignored and counted apart (`--count-untested` brings them
back). Uncovered lines inside tested files still count: those are the gaps worth closing.

`// mutate: disable` comments leave out what is deliberately untested, where it is written, with a
reason that the report shows.

## Reports are hard to act on

- The console ends with the score, the directories sorted worst first, the first survivors with
  `file:line` and the tests that cover mutants but never kill one.
- `index.html` is one self-contained file: source view with per-line markers, a hint for each survivor
  naming the input or assertion that is missing, a Survivors tab, a Tests tab, dark mode.
- `report.json` follows the Stryker schema; `summary.md` is ready for a pull-request comment and is
  appended to `$GITHUB_STEP_SUMMARY`.
