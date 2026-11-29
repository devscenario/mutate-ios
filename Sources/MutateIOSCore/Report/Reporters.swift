import Foundation

public enum Version {
    public static let current = "0.1.0"
}

extension Mutant {
    /// For the reports: the change with its operands, code spans in backticks.
    var reportDescription: String {
        switch mutationOperator {
        case .voidCalls: return "removed call `\(original)`"
        default: return "`\(original)` → `\(replacement)`"
        }
    }
}

enum Json {
    static func string(_ object: Any, pretty: Bool = false) -> String {
        var options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes]
        if pretty { options.insert(.prettyPrinted) }
        let data = (try? JSONSerialization.data(withJSONObject: object, options: options)) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    static func score(_ s: Score) -> [String: Any] {
        [
            "killed": s.killed, "survived": s.survived, "timeout": s.timeout, "noCoverage": s.noCoverage,
            "runError": s.runError, "ignored": s.ignored + s.compileError, "total": s.total,
            "percent": (s.percent as Any?) ?? NSNull(), "coveredPercent": (s.coveredPercent as Any?) ?? NSNull(),
        ]
    }
}

/// One self-contained HTML file: the template plus the run as JSON. No network, no external assets.
enum HtmlReporter {
    static let placeholder = "/*MUTATE_DATA*/"

    static func render(_ model: ReportModel) -> String {
        let data = Json.string(self.data(model)).replacingOccurrences(of: "<", with: "\\u003c")
        return ReportTemplate.html.replacingOccurrences(of: placeholder, with: data)
    }

    static func data(_ model: ReportModel) -> [String: Any] {
        let run = model.run
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        let t = run.timings
        return [
            "project": run.projectName,
            "scope": (run.scopeLabel as Any?) ?? NSNull(),
            "version": Version.current,
            "generatedAt": formatter.string(from: run.finishedAt),
            "thresholds": ["high": run.thresholds.high, "low": run.thresholds.low],
            "score": Json.score(run.score),
            "timings": ["analysis": t.analysisMs, "workers": t.workerStartMs, "discovery": t.discoveryMs, "baseline": t.baselineMs, "mutants": t.mutantsMs, "total": t.totalMs],
            "workers": run.workers,
            "reused": run.reusedFromHistory,
            "operators": run.operators.map(\.rawValue),
            "classes": run.mutatedFiles,
            "untestedClasses": model.untestedFiles,
            "untestedMutants": model.untestedMutants,
            "outsideScopeClasses": 0,
            "outsideScopeMutants": 0,
            "suppressedMutants": model.suppressedMutants,
            "files": model.files.map { file -> [String: Any] in
                [
                    "path": file.path, "language": "swift", "source": (file.source as Any?) ?? NSNull(), "classes": file.scopes,
                    "untested": file.isUntested, "score": Json.score(file.score),
                    "mutants": file.mutants.map { r -> [String: Any] in
                        [
                            "id": r.mutant.id, "line": r.mutant.line, "method": r.mutant.scope, "operator": r.mutant.mutationOperator.rawValue,
                            "description": r.mutant.reportDescription, "original": r.mutant.original, "replacement": r.mutant.replacement,
                            "status": r.status.rawValue, "killedBy": r.killedBy, "coveredBy": r.coveredBy, "testsRun": r.testsRun,
                            "duration": r.durationMs, "static": r.mutant.isStatic, "fromHistory": r.fromHistory, "copies": 1,
                            "message": (r.message as Any?) ?? NSNull(), "hint": (Hints.of(r) as Any?) ?? NSNull(),
                        ]
                    },
                ]
            },
            "tests": model.tests.map { t -> [String: Any] in
                ["name": t.outcome.name, "className": t.outcome.className, "status": t.outcome.status.rawValue,
                 "duration": t.outcome.durationMs, "kills": t.kills, "covers": t.covers, "message": (t.outcome.message as Any?) ?? NSNull()]
            },
            "baselineFailures": run.baselineFailures.map { ["name": $0.id, "message": ($0.message as Any?) ?? NSNull()] },
            "statuses": MutantStatus.allCases.map(\.rawValue),
            "skippedTests": run.tests.filter { $0.status == .skipped }.count,
        ]
    }
}

/// The Stryker mutation-testing report schema, version 2: opens in the Stryker dashboard,
/// mutation-testing-elements and the IDE plugins that read it.
enum StrykerJsonReporter {
    static func render(_ model: ReportModel) -> String {
        let run = model.run
        var files: [String: Any] = [:]
        for file in model.files {
            let lines = file.source?.components(separatedBy: "\n") ?? []
            files[file.path] = [
                "language": "swift",
                "source": file.source ?? "",
                "mutants": file.mutants.map { r -> [String: Any] in
                    let m = r.mutant
                    var endColumn = m.endColumn
                    if m.endLine == m.line, endColumn <= m.column { endColumn = (lines.indices.contains(m.line - 1) ? lines[m.line - 1].count : m.column) + 1 }
                    var mutant: [String: Any] = [
                        "id": String(m.id), "mutatorName": m.mutationOperator.rawValue, "replacement": m.replacement,
                        "description": m.reportDescription.replacingOccurrences(of: "`", with: ""),
                        "location": ["start": ["line": m.line, "column": m.column], "end": ["line": m.endLine, "column": endColumn]],
                        "status": r.isCompileError ? "CompileError" : r.status.strykerName,
                        "killedBy": r.killedBy, "coveredBy": r.coveredBy, "testsCompleted": r.testsRun, "static": m.isStatic, "duration": r.durationMs,
                    ]
                    if let message = r.message { mutant["statusReason"] = message }
                    return mutant
                },
            ]
        }
        let testFiles = Dictionary(grouping: model.tests) { $0.outcome.className }.mapValues { tests in
            ["tests": tests.map { ["id": $0.outcome.id, "name": $0.outcome.id] }]
        }
        let report: [String: Any] = [
            "schemaVersion": "2",
            "thresholds": ["high": run.thresholds.high, "low": run.thresholds.low],
            "projectRoot": run.projectRoot,
            "files": files,
            "testFiles": testFiles,
            "framework": ["name": "mutate-ios", "version": Version.current, "branding": ["homepageUrl": "https://github.com/devscenario/mutate-ios"]],
            "system": [
                "ci": ProcessInfo.processInfo.environment["CI"] != nil,
                "os": ["platform": "macOS", "version": ProcessInfo.processInfo.operatingSystemVersionString],
                "cpu": ["logicalCores": ProcessInfo.processInfo.activeProcessorCount],
            ],
            "performance": ["setup": run.timings.analysisMs + run.timings.workerStartMs, "initialRun": run.timings.baselineMs, "mutation": run.timings.mutantsMs],
        ]
        return Json.string(report)
    }
}

/// A summary for pull requests and CI job summaries (`$GITHUB_STEP_SUMMARY`).
enum MarkdownReporter {
    static func render(_ model: ReportModel) -> String {
        let run = model.run
        let s = run.score
        var out = "## \(run.projectName): \(Format.percent(s.percent)) mutation score\n\n"
        if let scope = run.scopeLabel { out += "Scope: \(scope).\n\n" }
        if run.results.isEmpty { return out + "Nothing to mutate: the changes touch no mutable code.\n" }
        out += "| Killed | Timeout | Survived | No coverage | Run errors | Total | Tests | Time |\n|---:|---:|---:|---:|---:|---:|---:|---:|\n"
        out += "| \(s.killed) | \(s.timeout) | \(s.survived) | \(s.noCoverage) | \(s.runError) | \(s.total) | \(run.tests.count) | \(Format.duration(run.timings.totalMs)) |\n\n"
        if model.groups.count > 1 {
            out += "| Directory | Score | Mutants | Survived | No coverage |\n|---|---:|---:|---:|---:|\n"
            for g in model.groups {
                out += "| `\(g.name.isEmpty ? "." : g.name)` | \(Format.percent(g.score.percent)) | \(g.score.total) | \(g.score.survived) | \(g.score.noCoverage) |\n"
            }
            out += "\n"
        }
        let survivors = model.survivors.filter { $0.status == .survived }
        if !survivors.isEmpty {
            out += "### Survivors to look at first\n\n"
            for r in survivors.prefix(15) {
                let n = r.coveredBy.count
                out += "- `\(r.mutant.file):\(r.mutant.line)` \(r.mutant.reportDescription) (\(n) covering test\(n == 1 ? "" : "s"))\n"
            }
            if survivors.count > 15 { out += "- … and \(survivors.count - 15) more in the HTML report\n" }
            out += "\n"
        }
        if model.untestedFiles > 0 { out += "> \(model.untestedFiles) files are reached by no test: \(model.untestedMutants) mutants ignored and not scored.\n\n" }
        if model.compileErrors > 0 { out += "> \(model.compileErrors) mutants do not compile and were left out.\n\n" }
        if !run.baselineFailures.isEmpty { out += "> \(run.baselineFailures.count) tests failed without mutations and were excluded.\n\n" }
        return out
    }
}
