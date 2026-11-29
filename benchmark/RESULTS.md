# mutate-ios against Muter

Measured 2026-11-29 on an Apple M4 Pro (14 cores), macOS 26.5, Xcode 26.6, iPhone 17 Pro simulator,
mutate-ios 0.1.0 (release build), Muter 17 (Homebrew). Each tool ran alone, one after the other, on a fresh
copy of the project (`benchmark/bench.py`). Times are wall clock for the whole command. One run per case.

## What is compared

Muter 17 also compiles its mutants in once (its per-mutant logs show no compilation), then runs the
project's whole test command (`swift test` or `xcodebuild test`) in a new process for every mutant.
mutate-ios builds once too, then keeps test processes warm and runs only the tests that reach each
mutant's site. The operator sets differ: Muter has relational replacement (one variant per operator, e.g.
`<` → `>`), logical connector, side-effect removal and ternary swap; mutate-ios has eight operators
(below), so it makes more mutants on the same code. The "Muter's operators" rows restrict mutate-ios to
its closest equivalents (`NEGATE_CONDITIONALS`, `CONDITIONALS_BOUNDARY`, `LOGICAL_OPERATORS`, `VOID_CALLS`).

mutate-ios runs:

- **cold**: no state at all; the copy builds from scratch.
- **unchanged rerun**: nothing changed since the last run; the previous results stand.
- **full, warm copy**: `--full`, so every mutant runs again; only the incremental build is saved.

## Swift package: `samples/ShopKit` (22 XCTest tests)

| | Mutants (run) | Time | Per mutant run |
|---|---:|---:|---:|
| Muter 17 | 58 (58) | 84.5 s | 1.46 s |
| mutate-ios, cold | 122 (97) | 22.9 s | |
| mutate-ios, full, warm copy | 122 (97) | 2.0 s | 0.02 s |
| mutate-ios, Muter's operators, warm copy | 76 (57) | 2.6 s | 0.05 s |
| mutate-ios, unchanged rerun | 122 | 0.1 s | |

mutate-ios counts 4 mutants that do not compile and 7 in a file no test reaches as not run (listed in the
report, not scored), and 1 left out by a `// mutate: disable` comment. Mutation score: mutate-ios 66.4 %,
Muter 68 % (different mutant sets).

## iOS app: `samples/TipJar` (SwiftUI, app-hosted unit tests, 8 tests, simulator)

| | Mutants (run) | Time | Per mutant run |
|---|---:|---:|---:|
| Muter 17 | 12 (12) | 168.1 s | 14.0 s |
| mutate-ios, cold | 45 (34) | 16.2 s | |
| mutate-ios, full, warm copy | 45 (34) | 11.6 s | |
| mutate-ios, Muter's operators, warm copy | 21 (15) | 13.2 s | |
| mutate-ios, unchanged rerun | 45 | 0.5 s | |

On a simulator most of mutate-ios's time is the one `build-for-testing` and starting the worker test
session (5 to 10 s); the 34 mutants themselves took under half a second. Muter pays a test session per mutant.

## Public package: apple/swift-algorithms (commit 8fdd7fe, 224 XCTest tests)

Three files for the comparison (`Chunked.swift`, `Rotate.swift`, `Partition.swift`):

| | Mutants (run) | Time |
|---|---:|---:|
| Muter 17 | 104 found | did not run: its baseline build fails |
| mutate-ios, cold | 156 (150) | 52.4 s |
| mutate-ios, full, warm copy | 156 (150) | 25.5 s |
| mutate-ios, Muter's operators, warm copy | 96 (94) | 21.4 s |
| mutate-ios, unchanged rerun | 156 | 0.1 s |

Muter 17 stops before the first mutant: `Chunked.swift:71:10: error: enum '__SwiftMutator' is fileprivate and
cannot be referenced from an '@inlinable' function`. swift-algorithms marks nearly every function
`@inlinable` (457 places). mutate-ios's helpers are `@usableFromInline internal`, which inlinable code may call.

11 of the 150 mutants run are timeouts (genuine non-terminating loops, e.g. a loop bound that never moves);
each costs the 5 s budget plus a fresh worker, about half of the warm run's 25.5 s.

The whole package with mutate-ios, cold: 863 mutants in 25 files, 1 min 41 s (build 47 s, mutants 53 s),
score 88.3 %.

## Do the verdicts agree?

On the mutants both tools make (same file, line and change: `==`/`!=`, `&&`/`||`, a removed call),
`benchmark/compare.py`:

| Project | Matched mutants | Same verdict |
|---|---:|---:|
| ShopKit | 15 | 15 (100 %) |
| TipJar | 2 | 2 (100 %) |

Few mutants match because Muter replaces `<` with `>` where mutate-ios makes `<=` and `>=`. 17 matched
pairs is a small sample; it shows no disagreement, not a measured agreement rate.

## Reproduce

```bash
swift build -c release
python3 benchmark/bench.py shopkit tipjar algos
python3 benchmark/compare.py shopkit
```

Needs `muter` on the `PATH` (`brew install muter-mutation-testing/formulae/muter`) and an iPhone simulator.
Raw logs and reports land in `benchmark/work/` (not committed).
