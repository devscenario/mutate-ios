import Foundation

/// The end of a run in the terminal: score, counts, slowest phases, the worst directories, the first
/// survivors with file:line, and the tests that cover mutants but never kill one.
enum ConsoleSummary {
    static func print(_ model: ReportModel, reports: [String], console c: Console) {
        let run = model.run
        let s = run.score
        c.print("")
        if let scope = run.scopeLabel { c.print(c.gray("  Scope: \(scope)")) }
        if run.results.isEmpty {
            c.print(c.bold("Nothing to mutate") + c.gray("  (no mutable code in scope; the score is not affected)"))
            return
        }
        if run.baselineOnly {
            let passed = run.tests.filter { $0.status == .passed }.count
            c.print(c.bold("Baseline only") + c.gray("  \(passed) tests passed, \(run.baselineFailures.count) failed · \(run.results.count) mutants · nothing was run, no score"))
            return
        }
        let paint: (String) -> String = {
            guard let p = s.percent else { return c.gray($0) }
            return p >= Double(run.thresholds.high) ? c.green($0) : p >= Double(run.thresholds.low) ? c.yellow($0) : c.red($0)
        }
        c.print(c.bold("Mutation score ") + paint(c.bold(Format.percent(s.percent))) + "  " + paint(Format.bar(s.percent)))
        c.print("  " + c.green("killed \(s.killed)") + "  " + (s.timeout > 0 ? c.blue("timeout \(s.timeout)") + "  " : "") +
            c.red("survived \(s.survived)") + "  " + c.yellow("no coverage \(s.noCoverage)") + (s.runError > 0 ? "  " + c.magenta("run errors \(s.runError)") : "") +
            c.gray("  · \(s.scored) scored of \(s.total) mutants · \(run.tests.count) tests · \(Format.duration(run.timings.totalMs))"))
        if let covered = s.coveredPercent, s.noCoverage > 0 { c.print(c.gray("  \(Format.percent(covered)) of the mutants tests reach are killed")) }
        if model.untestedFiles > 0 {
            c.print(c.yellow("  \(model.untestedFiles) files are reached by no test") + c.gray(": \(model.untestedMutants) mutants ignored, not scored (--count-untested to count them)"))
        }
        if model.compileErrors > 0 { c.print(c.gray("  \(model.compileErrors) mutants do not compile and were left out")) }
        if model.suppressedMutants > 0 { c.print(c.gray("  \(model.suppressedMutants) mutants left out by `// mutate: disable` comments, listed as ignored")) }
        if run.reusedFromHistory > 0 { c.print(c.gray("  \(run.reusedFromHistory) results reused from the previous run")) }
        let t = run.timings
        c.print(c.gray("  mutate + build \(Format.duration(t.analysisMs)) · workers \(Format.duration(t.workerStartMs)) · baseline \(Format.duration(t.baselineMs)) · mutants \(Format.duration(t.mutantsMs))"))

        if model.groups.count > 1 {
            c.print("")
            let width = min(60, max(9, model.groups.map(\.name.count).max() ?? 9))
            c.print(c.gray("  " + "Directory".padding(toLength: width, withPad: " ", startingAt: 0) + "   Score   Mutants  Survived  No cov"))
            for g in model.groups.sorted(by: { ($0.score.percent ?? 101) < ($1.score.percent ?? 101) }) {
                let name = g.name.count > width ? "…" + g.name.suffix(width - 1) : g.name.isEmpty ? "." : g.name
                c.print("  " + name.padding(toLength: width, withPad: " ", startingAt: 0) + "  " + pad(Format.percent(g.score.percent), 6) +
                    "  " + pad("\(g.score.total)", 7) + "  " + pad("\(g.score.survived)", 8) + "  " + pad("\(g.score.noCoverage)", 6))
            }
        }
        let survivors = model.survivors.filter { $0.status == .survived }
        if !survivors.isEmpty {
            c.print("")
            c.print(c.bold("  Survivors to look at first"))
            for r in survivors.prefix(10) {
                let n = r.coveredBy.count
                c.print("  " + c.red("✗") + " " + c.cyan("\(r.mutant.file):\(r.mutant.line)") + "  " + r.mutant.reportDescription.replacingOccurrences(of: "`", with: "") +
                    c.gray(n == 1 ? "  1 test covers it" : "  \(n) tests cover it"))
            }
            if survivors.count > 10 { c.print(c.gray("    … \(survivors.count - 10) more in the report")) }
        }
        let weak = model.tests.filter { $0.kills == 0 && $0.covers > 0 && $0.outcome.status == .passed }
        if !weak.isEmpty {
            c.print("")
            c.print(c.bold("  Tests that cover mutants but never kill one") + c.gray(" (\(weak.count))"))
            for t in weak.sorted(by: { $0.covers > $1.covers }).prefix(5) { c.print("  " + c.yellow("○") + " \(t.outcome.id)" + c.gray("  covers \(t.covers)")) }
        }
        if !run.baselineFailures.isEmpty {
            c.print(c.yellow("  \(run.baselineFailures.count) tests failed before mutation and were excluded; first: \(run.baselineFailures[0].id)"))
        }
        if let html = reports.first(where: { $0.hasSuffix(".html") }) {
            c.print("")
            c.print("  Report: " + c.cyan(URL(fileURLWithPath: html).absoluteString))
            for other in reports where other != html { c.print(c.gray("          \(other)")) }
        }
    }

    private static func pad(_ s: String, _ n: Int) -> String { String(repeating: " ", count: max(0, n - s.count)) + s }
}

public enum Reports {
    /// Writes index.html, report.json and summary.md to [dir] (and the job summary on GitHub Actions); returns the paths.
    public static func write(_ run: MutationRun, to dir: String, console: Console) throws -> [String] {
        let model = ReportModel(run: run)
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let html = dir + "/index.html", json = dir + "/report.json", md = dir + "/summary.md"
        try HtmlReporter.render(model).write(toFile: html, atomically: true, encoding: .utf8)
        try StrykerJsonReporter.render(model).write(toFile: json, atomically: true, encoding: .utf8)
        let summary = MarkdownReporter.render(model)
        try summary.write(toFile: md, atomically: true, encoding: .utf8)
        if let step = ProcessInfo.processInfo.environment["GITHUB_STEP_SUMMARY"], let handle = FileHandle(forWritingAtPath: step) {
            handle.seekToEndOfFile()
            handle.write(Data((summary + "\n").utf8))
            try? handle.close()
        }
        ConsoleSummary.print(model, reports: [html, json, md], console: console)
        return [html, json, md]
    }
}

extension Reports {
    /// The pull-request review and the dashboard upload, when asked for. Neither ever fails the run.
    static func publish(_ run: MutationRun, config: RunConfig, reportDir: String, console: Console, http: JsonHttp = URLSessionHttp(),
                        env: [String: String] = ProcessInfo.processInfo.environment) {
        if config.xcodeWarnings { xcodeWarnings(ReportModel(run: run), root: config.root).forEach(console.print) }
        guard config.review || config.dashboard else { return }
        let model = ReportModel(run: run)
        console.print("")
        if config.review {
            let review = ReviewReport(model: model, failBelow: config.failBelow, prefix: repositoryPrefix(config.root))
            ReviewHosts.publish(review, reportDir: reportDir, env: env, http: http, console: console)
        }
        if config.dashboard {
            let target = Dashboard.detect(env, project: config.dashboardProject, version: config.dashboardVersion,
                                          module: config.dashboardModule, baseUrl: config.dashboardUrl)
            Dashboard.publish(reportJson: StrykerJsonReporter.render(model), target: target, http: http, console: console)
        }
    }

    /// The project root's path inside its git repository, so findings carry repository-relative paths.
    static func repositoryPrefix(_ root: String) -> String {
        guard let top = try? Shell.run(["git", "rev-parse", "--show-toplevel"], in: root), top.succeeded else { return "" }
        let resolvedTop = URL(fileURLWithPath: top.output.trimmingCharacters(in: .whitespacesAndNewlines)).resolvingSymlinksInPath().path
        let resolvedRoot = URL(fileURLWithPath: root).resolvingSymlinksInPath().path
        return resolvedRoot == resolvedTop ? "" : resolvedRoot.relative(to: resolvedTop)
    }
}

extension Reports {
    /// Survivors and uncovered mutants as compiler-style lines. Printed by a Run Script build phase, Xcode
    /// shows them in the issue navigator and inline in the editor, like a build warning.
    static func xcodeWarnings(_ model: ReportModel, root: String) -> [String] {
        model.files.flatMap { file in
            file.mutants.filter { $0.status == .survived || $0.status == .noCoverage }.map { r in
                let what = r.status == .survived
                    ? "surviving mutant: \(r.mutant.reportDescription.replacingOccurrences(of: "`", with: "'"))" + (Hints.of(r).map { ". \($0.replacingOccurrences(of: "`", with: "'"))" } ?? "")
                    : "no test reaches this mutant: \(r.mutant.reportDescription.replacingOccurrences(of: "`", with: "'"))"
                return "\(root)/\(file.path):\(r.mutant.line):\(r.mutant.column): warning: mutate-ios: \(what)"
            }
        }
    }
}
