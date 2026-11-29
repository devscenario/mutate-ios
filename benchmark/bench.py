#!/usr/bin/env python3
"""mutate-ios against Muter on the same code, run one after the other on an otherwise idle machine.

Usage: python3 benchmark/bench.py [shopkit] [algos] [tipjar] [--reuse-muter]   (default: all targets)
--reuse-muter keeps a target's Muter result from an earlier run (Muter's numbers do not depend on mutate-ios).

Each target is copied fresh into benchmark/work/<target>-<tool>. mutate-ios runs four times: cold (no
state at all, the copy builds from scratch), an unchanged rerun (history), --full on the warm copy (every
mutant runs again, no history) and --full with Muter's operator set. Muter runs once with its defaults.
Results go to benchmark/work/results.json; RESULTS.md is written by hand from them.
"""
import json, os, shutil, subprocess, sys, time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
WORK = os.path.join(ROOT, "benchmark", "work")
TOOL = os.path.join(ROOT, ".build", "release", "mutate-ios")
MUTER = shutil.which("muter") or "/opt/homebrew/bin/muter"
ALGOS_REPO = "https://github.com/apple/swift-algorithms"
ALGOS_COMMIT = "8fdd7fe21dc07a4538d6b3b7c873f497ab4d60fe"
ALGOS_FILES = ["Sources/Algorithms/Chunked.swift", "Sources/Algorithms/Rotate.swift", "Sources/Algorithms/Partition.swift"]
# Muter's operators, as mutate-ios operators: relational replacement, logical connector, side-effect removal.
MATCHED = "NEGATE_CONDITIONALS,CONDITIONALS_BOUNDARY,LOGICAL_OPERATORS,VOID_CALLS"


def sh(cmd, cwd, log):
    started = time.monotonic()
    with open(log, "w") as out:
        code = subprocess.call(cmd, cwd=cwd, stdout=out, stderr=subprocess.STDOUT)
    return round(time.monotonic() - started, 1), code


def fresh_copy(src, dst):
    shutil.rmtree(dst, ignore_errors=True)
    shutil.rmtree(dst + "_mutated", ignore_errors=True)
    shutil.rmtree(dst + "_muter_logs", ignore_errors=True)
    subprocess.check_call(["rsync", "-a", "--exclude", ".build", "--exclude", ".mutate-ios", "--exclude", ".git", src + "/", dst + "/"])


def simulator():
    out = json.loads(subprocess.check_output(["xcrun", "simctl", "list", "devices", "available", "-j"]))
    phones = [d for rt, ds in sorted(out["devices"].items(), reverse=True) if "iOS" in rt for d in ds if d["name"].startswith("iPhone")]
    device = next((d for d in phones if d["state"] == "Booted"), phones[0])
    subprocess.call(["xcrun", "simctl", "boot", device["udid"]], stderr=subprocess.DEVNULL)
    subprocess.call(["xcrun", "simctl", "bootstatus", device["udid"], "-b"], stdout=subprocess.DEVNULL)
    return device


def stryker_counts(path):
    report = json.load(open(path))
    counts = {}
    for f in report["files"].values():
        for m in f["mutants"]:
            counts[m["status"]] = counts.get(m["status"], 0) + 1
    return counts


def run_mutate_ios(name, src, extra):
    dst = os.path.join(WORK, f"{name}-mutate-ios")
    fresh_copy(src, dst)
    runs = {}
    for label, flags in [("cold", []), ("rerun", []), ("full", ["--full"]), ("matched", ["--full", "--operators", MATCHED])]:
        seconds, code = sh([TOOL] + extra + flags + ["--output", f".mutate-ios/report-{label}"], dst, os.path.join(WORK, f"{name}-mutate-ios-{label}.log"))
        runs[label] = {"seconds": seconds, "exit": code, "counts": stryker_counts(os.path.join(dst, f".mutate-ios/report-{label}/report.json"))}
        print(f"  mutate-ios {label}: {seconds} s {runs[label]['counts']}", flush=True)
    return runs


def run_muter(name, src, config, files):
    if "--reuse-muter" in sys.argv and name in PREVIOUS and "muter" in PREVIOUS[name]:
        print(f"  muter: reusing the earlier measurement {PREVIOUS[name]['muter']['seconds']} s", flush=True)
        return PREVIOUS[name]["muter"]
    dst = os.path.join(WORK, f"{name}-muter")
    fresh_copy(src, dst)
    with open(os.path.join(dst, "muter.conf.yml"), "w") as f:
        f.write(config)
    args = [MUTER, "run", "--skip-update-check", "--format", "json", "--output", os.path.join(WORK, f"{name}-muter.json")]
    for path in files:
        args += ["--files-to-mutate", path]
    seconds, code = sh(args, dst, os.path.join(WORK, f"{name}-muter.log"))
    report = json.load(open(os.path.join(WORK, f"{name}-muter.json")))
    outcomes = {}
    for f in report["fileReports"]:
        for m in f["appliedOperators"]:
            outcomes[m["testSuiteOutcome"]] = outcomes.get(m["testSuiteOutcome"], 0) + 1
    print(f"  muter: {seconds} s {outcomes}", flush=True)
    return {"seconds": seconds, "exit": code, "outcomes": outcomes, "score": report.get("globalMutationScore")}


PREVIOUS = {}
SPM_MUTER = "arguments:\n- test\nexecutable: /usr/bin/swift\nexclude:\n- Package.swift\nexcludeCalls: []\ncoverageThreshold: 0e+0\n"


def main():
    targets = [a for a in sys.argv[1:] if not a.startswith("--")] or ["shopkit", "algos", "tipjar"]
    os.makedirs(WORK, exist_ok=True)
    subprocess.check_call(["swift", "build", "-c", "release"], cwd=ROOT, stdout=subprocess.DEVNULL)
    results_path = os.path.join(WORK, "results.json")
    results = json.load(open(results_path)) if os.path.exists(results_path) else {}
    PREVIOUS.update(results)
    results["machine"] = subprocess.check_output(["sysctl", "-n", "machdep.cpu.brand_string"]).decode().strip()
    results["cores"] = os.cpu_count()
    results["xcode"] = subprocess.check_output(["xcodebuild", "-version"]).decode().split("\n")[0]
    results["muter"] = subprocess.check_output([MUTER, "--version"]).decode().strip()
    for target in targets:
        print(target, flush=True)
        # Copies of finished targets are removed to keep disk use small; logs and reports stay.
        if target == "shopkit":
            src = os.path.join(ROOT, "samples", "ShopKit")
            results[target] = {"mutate-ios": run_mutate_ios(target, src, []), "muter": run_muter(target, src, SPM_MUTER, [])}
        elif target == "algos":
            src = os.path.join(WORK, "swift-algorithms")
            if not os.path.isdir(src):
                subprocess.check_call(["git", "clone", "-q", ALGOS_REPO, src])
            subprocess.check_call(["git", "checkout", "-q", ALGOS_COMMIT], cwd=src)
            files = ["--files", ",".join(ALGOS_FILES)]
            results[target] = {"mutate-ios": run_mutate_ios(target, src, files), "muter": run_muter(target, src, SPM_MUTER, ALGOS_FILES)}
        elif target == "tipjar":
            src = os.path.join(ROOT, "samples", "TipJar")
            device = simulator()
            destination = f"platform=iOS Simulator,id={device['udid']}"
            config = ("arguments:\n- -project\n- TipJar.xcodeproj\n- -scheme\n- TipJar\n- -destination\n- " + destination +
                      "\n- test\nexecutable: /usr/bin/xcodebuild\nexclude: []\nexcludeCalls: []\ncoverageThreshold: 0e+0\n")
            results[target] = {"simulator": device["name"],
                               "mutate-ios": run_mutate_ios(target, src, ["--project", "TipJar.xcodeproj", "--scheme", "TipJar", "--destination", destination]),
                               "muter": run_muter(target, src, config, [])}
        json.dump(results, open(results_path, "w"), indent=2)


if __name__ == "__main__":
    main()
