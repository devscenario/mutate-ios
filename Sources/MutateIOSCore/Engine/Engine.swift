import Foundation

/// One mutation run: mutate → build the schemata copy once → start warm workers → baseline with probes →
/// run each mutant against the tests that reach it → reports and history.
public final class Engine {
    let config: RunConfig
    let console: Console
    let driver: ProjectDriver
    let workspace: Workspace
    var timings = Timings()

    public init(config: RunConfig, console: Console) {
        self.config = config
        self.console = console
        if let container = config.container {
            driver = XcodeDriver(root: config.root, container: container, scheme: config.scheme ?? "", destination: config.destination,
                                 lanes: config.workersGiven ? config.workers : 1)
        } else {
            driver = SwiftPackageDriver(root: config.root)
        }
        workspace = Workspace(sourceRoot: config.root)
    }

    public func run() throws -> MutationRun {
        let started = nowMs()
        try FileManager.default.createDirectory(atPath: workspace.stateDir, withIntermediateDirectories: true)
        try ensureIgnored()

        console.phase("Mutating sources")
        var phase = nowMs()
        let sources = try driver.sourceFiles().filter(selected)
        let changed = try config.since.map { try GitChanges.changedLines(since: $0, root: config.root) }
        let options = analyzerOptions
        var analyses = Analyzer.analyzeAll(root: config.root, files: sources, options: options, changedLines: changed, console: console)
        let total = analyses.reduce(0) { $0 + $1.mutants.count }
        console.info("\(total) mutants in \(analyses.count) of \(sources.count) files" + (config.since.map { ", lines changed since \($0)" } ?? ""))
        timings.analysisMs = nowMs() - phase
        if analyses.isEmpty { return finish(started: started, results: [], tests: [], failures: [], analyses: []) }

        let testFiles = try driver.testFiles()
        let fingerprint = self.fingerprint(analyses: analyses, changed: changed)
        if !config.full, !config.baselineOnly, let last = LastRun.load(lastRunPath), last.fingerprint == fingerprint {
            console.info("nothing changed since the last run: its results stand (--full to run again)")
            var run = finish(started: started, results: last.results, tests: last.tests, failures: last.failures, analyses: analyses)
            run.reusedFromHistory = last.results.filter { $0.status != .ignored }.count
            return run
        }
        let injected = Dictionary(uniqueKeysWithValues: testFiles.enumerated().map { ($0.element, "\(SupportCode.workerClassPrefix)\($0.offset)") })
        try driver.prepare(console: console)
        console.phase("Building the schemata copy")
        phase = nowMs()
        var compileErrors: [Int: String] = [:]
        // Whether a variant compiles depends on the code, not on earlier verdicts: kept even with --full.
        let knownErrors = History.load(historyPath).compileErrors ?? [:]
        for (index, analysis) in analyses.enumerated() {
            let known = analysis.mutants.filter { knownErrors["\(analysis.sourceHash)|\($0.key)"] != nil }
            guard !known.isEmpty else { continue }
            for m in known { compileErrors[m.id] = knownErrors["\(analysis.sourceHash)|\(m.key)"] }
            analyses[index] = Analyzer.reanalyze(analysis, root: config.root, options: options,
                                                 lines: changed.map { $0[analysis.path] ?? [] }, excluded: Set(known.map(\.id)))
        }
        try buildLoop(analyses: &analyses, testFiles: testFiles, injected: injected, changed: changed, compileErrors: &compileErrors)
        timings.buildMs = nowMs() - phase
        timings.analysisMs += timings.buildMs
        let sites = (analyses.flatMap { $0.mutants.map(\.site) }.max() ?? 0) + 1

        let bundles = try driver.bundles(workspace: workspace, injected: injected)
        guard !bundles.isEmpty else { throw MutateError.message("no test bundle found: no XCTest or Swift Testing file was compiled into a test target") }
        let lanes = laneCount
        let runner = MutantRunner(config: config, console: console, driver: driver, workspace: workspace, bundles: bundles, sites: sites, slots: lanes)
        runner.swiftTesting = testFiles.contains { ProjectFiles.read(config.root, $0).contains("import Testing") }
        defer { runner.shutdown() }

        console.phase("Starting workers")
        phase = nowMs()
        try runner.start()
        timings.workerStartMs = nowMs() - phase
        console.info("\(runner.slotCount) worker\(runner.slotCount == 1 ? "" : "s"), \(runner.allTests.count) tests in \(bundles.count) bundle\(bundles.count == 1 ? "" : "s")")

        console.phase("Baseline")
        phase = nowMs()
        let baseline = runner.baseline()
        timings.baselineMs = nowMs() - phase
        let passing = baseline.filter { $0.status == .passed }
        let failures = baseline.filter { $0.status == .failed }
        console.info("\(passing.count) passed, \(failures.count) failed (excluded), \(baseline.filter { $0.status == .skipped }.count) skipped · \(Format.duration(timings.baselineMs))")
        for failure in failures.prefix(3) { console.warn("fails without mutations: \(failure.id)\(failure.message.map { ": \($0)" } ?? "")") }

        let mutants = analyses.flatMap(\.mutants)
        runner.register(mutants)
        var plan = Planner(config: config, runner: runner, fileHashes: Dictionary(uniqueKeysWithValues: analyses.map { ($0.path, $0.sourceHash) }),
                           classHashes: TestClasses.hashes(root: config.root, testFiles: testFiles),
                           history: config.full ? History() : History.load(historyPath))
        var results = plan.initialResults(mutants: mutants, compileErrors: compileErrors)
        let toRun = results.indices.filter { results[$0].status == .survived && results[$0].message == Planner.pending }

        if config.baselineOnly {
            for i in toRun { results[i].status = .ignored; results[i].message = "baseline only: not run" }
        } else {
            console.phase("Running \(toRun.count) mutants" + (plan.reused > 0 ? " (\(plan.reused) reused from history)" : ""))
            phase = nowMs()
            runner.runMutants(&results, indices: toRun)
            timings.mutantsMs = nowMs() - phase
        }
        var run = finish(started: started, results: results, tests: baseline, failures: failures, analyses: analyses)
        run.reusedFromHistory = plan.reused
        if !config.baselineOnly {
            // Loaded even with --full: update() replaces the entries of this run's files and keeps the rest
            // (`--full --files A.swift` once forgot every other file).
            var history = History.load(historyPath)
            let analysed = Set(analyses.map(\.path))
            history.update(with: results.filter { !$0.isUntestedFile }, analysedFiles: analysed,
                           fileHashes: plan.fileHashes, classHashes: plan.classHashes)
            // Known compile errors stay while their file is unchanged, whatever operators this run used.
            let currentHashes = Set(plan.fileHashes.values)
            var known = (history.compileErrors ?? [:]).filter { key, _ in
                let parts = key.split(separator: "|", maxSplits: 2)
                return parts.count == 3 && (currentHashes.contains(String(parts[0])) || !analysed.contains(String(parts[1])))
            }
            for result in results where result.isCompileError {
                known["\(plan.fileHashes[result.mutant.file] ?? "")|\(result.mutant.key)"] = String((result.message ?? "").dropFirst("does not compile: ".count))
            }
            history.compileErrors = known
            try? history.save(historyPath)
            try? LastRun(fingerprint: fingerprint, results: results, tests: baseline, failures: failures).save(lastRunPath)
        }
        return run
    }

    /// Parallel workers: an Xcode run uses one simulator unless `--workers` asks for more.
    private var laneCount: Int { min(config.isXcode && !config.workersGiven ? 1 : config.workers, driver.maxWorkers) }

    var historyPath: String { workspace.stateDir + "/history.json" }
    var lastRunPath: String { workspace.stateDir + "/last-run.json" }

    /// Everything a run's verdicts depend on: sources, tests, build files, options and the tool itself.
    private func fingerprint(analyses: [FileAnalysis], changed: [String: Set<Int>]?) -> String {
        var parts = [Version.current, config.operators.map(\.rawValue).sorted().joined(separator: ","), config.ignoredCalls.sorted().joined(separator: ","),
                     "\(config.countUntested)", "\(config.timeoutFactor)", "\(config.timeoutConstantMs)", "\(config.confirmKills)",
                     config.scheme ?? "", config.destination ?? ""]
        parts += analyses.map { "\($0.path)=\($0.sourceHash)" }
        // Every source and test file, not only the mutated ones: a file without mutants (a protocol,
        // constants, a test helper, a generated file) changes verdicts as well.
        parts += ProjectFiles.swiftFiles(under: config.root, includeObjC: true).map { "\($0)=\(contentHash(ProjectFiles.read(config.root, $0)))" }
        parts += ProjectFiles.buildFiles(under: config.root).map { "\($0)=\(contentHash(ProjectFiles.read(config.root, $0)))" }
        if let changed { parts += changed.keys.sorted().map { "\($0):\(changed[$0]!.sorted())" } }
        return contentHash(parts.joined(separator: "\n"))
    }

    var analyzerOptions: Analyzer.Options {
        var options = Analyzer.Options()
        options.operators = config.operators
        options.ignoredCalls = config.ignoredCalls
        return options
    }

    private func selected(_ path: String) -> Bool {
        if !config.include.isEmpty && !config.include.contains(where: { Glob.matches($0, path) }) { return false }
        return !config.exclude.contains { Glob.matches($0, path) }
    }

    /// Builds the copy; a build error inside a variant drops that mutant and builds again.
    private func buildLoop(analyses: inout [FileAnalysis], testFiles: [String], injected: [String: String],
                           changed: [String: Set<Int>]?, compileErrors: inout [Int: String]) throws {
        var excluded: [String: Set<Int>] = Dictionary(uniqueKeysWithValues: analyses.map { ($0.path, $0.excluded) })
        let historyKeys = Dictionary(analyses.flatMap { a in a.mutants.map { ($0.id, "\(a.sourceHash)|\($0.key)") } }) { first, _ in first }
        // A large project can need many rounds (one "too complex" expression can cost two); go on while
        // each round drops something, and keep what was dropped so an interrupted run resumes from it.
        for round in 1...config.maxBuildRounds {
            var overrides: [String: String] = [:]
            for analysis in analyses { if let text = analysis.schemata { overrides[analysis.path] = text } }
            for path in testFiles {
                let index = Int(injected[path]!.dropFirst(SupportCode.workerClassPrefix.count))!
                overrides[path] = ProjectFiles.read(config.root, path) + (Analyzer.isCFamily(path) ? SupportCode.objcWorker(index: index) : SupportCode.worker(index: index))
            }
            try workspace.sync(overrides: overrides)
            let log = workspace.stateDir + "/build.log"
            let started = nowMs()
            let result = try driver.build(workspace: workspace, log: log)
            console.info("build \(round): \(result.succeeded ? "ok" : "errors") in \(Format.duration(nowMs() - started))")
            if result.succeeded { return }
            let diagnostics = CompileErrors.parse(result.output)
            var dropped = 0
            var touched: Set<String> = []
            var unmapped: [CompileErrors.Diagnostic] = []
            for diagnostic in diagnostics {
                let relative = diagnostic.file.relative(to: workspace.workRoot)
                guard let index = analyses.firstIndex(where: { $0.path == relative }), let text = analyses[index].schemata,
                      let ids = CompileErrors.mutants(at: diagnostic, in: text) else { unmapped.append(diagnostic); continue }
                for id in ids where compileErrors[id] == nil {
                    compileErrors[id] = diagnostic.message
                    excluded[relative, default: []].insert(id)
                    touched.insert(relative)
                    dropped += 1
                }
            }
            if dropped == 0 {
                let shown = unmapped.prefix(5).map { "\($0.file.relative(to: workspace.workRoot)):\($0.line): \($0.message)" }.joined(separator: "\n  ")
                throw MutateError.message("the copy does not build, and not because of a mutant:\n  \(shown.isEmpty ? String(result.output.suffix(3000)) : shown)\n  full log: \(log)")
            }
            console.debug("dropped \(dropped) mutants that do not compile")
            rememberCompileErrors(compileErrors, keys: historyKeys)
            for (index, analysis) in analyses.enumerated() where touched.contains(analysis.path) {
                analyses[index] = Analyzer.reanalyze(analysis, root: config.root, options: analyzerOptions,
                                                     lines: changed.map { $0[analysis.path] ?? [] }, excluded: excluded[analysis.path] ?? [])
            }
        }
        throw MutateError.message("the copy still does not build after \(config.maxBuildRounds) rounds; see \(workspace.stateDir)/build.log")
    }

    private func rememberCompileErrors(_ errors: [Int: String], keys: [Int: String]) {
        var history = History.load(historyPath)
        var known = history.compileErrors ?? [:]
        for (id, message) in errors { if let key = keys[id] { known[key] = message } }
        history.compileErrors = known
        try? history.save(historyPath)
    }

    private func finish(started: Int, results: [MutantResult], tests: [TestOutcome], failures: [TestOutcome], analyses: [FileAnalysis]) -> MutationRun {
        timings.totalMs = nowMs() - started
        return MutationRun(
            projectName: driver.name, projectRoot: config.root, results: results, tests: tests, baselineFailures: failures,
            timings: timings, workers: laneCount, reusedFromHistory: 0, operators: config.operators.sorted { $0.rawValue < $1.rawValue },
            thresholds: (config.thresholdHigh, config.thresholdLow), scopeLabel: config.since.map { "changes since \($0)" },
            finishedAt: Date(), mutatedFiles: analyses.count, baselineOnly: config.baselineOnly
        )
    }

    /// The state directory is the tool's own; keep it out of git without touching the project's .gitignore.
    private func ensureIgnored() throws {
        let path = workspace.stateDir + "/.gitignore"
        if !FileManager.default.fileExists(atPath: path) { try "*\n".write(toFile: path, atomically: true, encoding: .utf8) }
    }
}
