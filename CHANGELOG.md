# Changelog

## Unreleased

- No `+` → `-` mutants in `+` chains that join text or collections (string literals and interpolation,
  `String`/`Text`/`AttributedString` names, calls and casts, String methods, generated strings,
  array literals, `?? []`, `map`/`filter` calls). Their variants never compile and made long chains
  time out in the type checker.
- The build loop goes on while each round drops a mutant that does not compile (limit 200, was 12), and
  saves the dropped mutants after every round, so a stopped run resumes without repeating them.
- `main.swift` and other files with top-level statements are not mutated; the app crashed at launch
  when their top-level code called a helper before its state was initialised.

## 0.1.0

First release.
