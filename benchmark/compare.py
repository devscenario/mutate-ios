#!/usr/bin/env python3
"""Verdict agreement between mutate-ios and Muter on the mutants both make.

Usage: python3 benchmark/compare.py <target>   (after bench.py; reads benchmark/work)

A pair is the same file and line with the same change: an operator swapped the same way (`==`/`!=`,
`&&`/`||`, and the relational swaps both tools make) or a removed call. A line with two candidates for
one change is skipped as ambiguous. Detected = killed or timeout (mutate-ios), failed (Muter).
"""
import json, os, sys

WORK = os.path.join(os.path.dirname(os.path.abspath(__file__)), "work")
OPS = ["===", "!==", "==", "!=", "<=", ">=", "&&", "||", "<", ">"]


def op_change(before, after):
    """The operator pair where two texts first differ, e.g. ('<', '<=')."""
    i = 0
    while i < min(len(before), len(after)) and before[i] == after[i]:
        i += 1
    start = i
    while start > 0 and before[start - 1] in "=!<>&|":
        start -= 1
    def token(text):
        for op in OPS:
            if text.startswith(op, start):
                return op
        return None
    return token(before), token(after)


def ours(target):
    report = json.load(open(os.path.join(WORK, f"{target}-mutate-ios", ".mutate-ios", "report-full", "report.json")))
    found = {}
    for path, f in report["files"].items():
        for m in f["mutants"]:
            line = m["location"]["start"]["line"]
            name = os.path.basename(path)
            if m["mutatorName"] == "VOID_CALLS":
                key = (name, line, "call")
            else:
                original = m["description"].split(" → ")[0]
                key = (name, line) + op_change(original, m["replacement"])
            found.setdefault(key, []).append(m["status"])
    return found


def muters(target):
    report = json.load(open(os.path.join(WORK, f"{target}-muter.json")))
    found = {}
    for f in report["fileReports"]:
        for m in f["appliedOperators"]:
            point, snap = m["mutationPoint"], m["mutationSnapshot"]
            name, line = os.path.basename(point["filePath"]), point["position"]["line"]
            if point["mutationOperatorId"] == "RemoveSideEffects":
                key = (name, line, "call")
            elif point["mutationOperatorId"] in ("RelationalOperatorReplacement", "ChangeLogicalConnector"):
                key = (name, line, snap["before"], snap["after"])
            else:
                continue
            found.setdefault(key, []).append(m["testSuiteOutcome"])
    return found


def main():
    target = sys.argv[1]
    a, b = ours(target), muters(target)
    pairs = agree = 0
    disagreements = []
    for key in sorted(set(a) & set(b)):
        if len(a[key]) != 1 or len(b[key]) != 1:
            continue
        mine, theirs = a[key][0], b[key][0]
        if mine in ("Ignored", "CompileError") or theirs not in ("failed", "passed"):
            continue
        pairs += 1
        if (mine in ("Killed", "Timeout")) == (theirs == "failed"):
            agree += 1
        else:
            disagreements.append((key, mine, theirs))
    print(f"{target}: {pairs} matched mutants, {agree} same verdict ({100 * agree / max(1, pairs):.0f} %)")
    for key, mine, theirs in disagreements:
        print(f"  {key}: mutate-ios {mine}, Muter {theirs}")


if __name__ == "__main__":
    main()
