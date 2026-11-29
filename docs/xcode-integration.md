# Survivors in Xcode

`--xcode-warnings` prints every surviving and uncovered mutant as a compiler-style line,

```
/path/App/TipCalculator.swift:14:15: warning: mutate-ios: surviving mutant: 'people > 0' → 'people >= 0'. They differ only when 'people' equals '0', …
```

and Xcode turns such lines from a Run Script build phase into issues: the issue navigator lists them and
the editor marks the line, like a build warning.

## A "MutationTesting" target

[samples/TipJar](../samples/TipJar) has one (see `project.yml`): an aggregate target with one Run Script
phase, [`ci_scripts/mutation-testing-phase.sh`](../samples/TipJar/ci_scripts/mutation-testing-phase.sh),
and a scheme of its own. Select the scheme and build (⌘B): the run takes as long as a mutation run (seconds
for an unchanged project), and the survivors appear as warnings.

To add it to your project:

1. File › New › Target › Other › Aggregate, named `MutationTesting`, with a scheme.
2. Add a Run Script phase that runs the script (copy it next to your project, set the scheme name in its
   last line), and untick "Based on dependency analysis" so it runs on every build.

The script clears the build's environment before it starts `mutate-ios`: the nested `xcodebuild` would
otherwise read the outer build's variables as build settings.

Checked with `xcodebuild -scheme MutationTesting build`: the result bundle lists the 10 warnings with their
files and lines.

## Why not a source-editor extension

An Xcode source-editor extension can only change the text of the open file when its command is chosen: it
cannot build, run tests or show results, and it needs a signed host app enabled in System Settings. The
build-phase warnings above put the results where an extension could not.
