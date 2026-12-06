import CryptoKit
import Foundation

/// What a code review wants from a run, independent of the host: a headline, a Markdown summary, and one
/// finding per surviving or uncovered mutant with a repository-relative path and line. Written next to the
/// other reports, so any CI can post them with its own tooling; the host adapters post the same content.
struct ReviewReport {
    static let marker = "<!-- mutate-ios -->"
    static let commentLimit = 30

    struct Finding {
        var path: String
        var line: Int
        var result: MutantResult

        var survived: Bool { result.status == .survived }
        var title: String { survived ? "Surviving mutant" : "No test reaches this mutant" }

        /// What changed, what the tests did about it, and what test would catch it.
        var message: String {
            let tests: String
            switch result.coveredBy.count {
            case _ where result.status == .noCoverage: tests = "no test reaches this line"
            case 1: tests = "1 test covers this line and still passes"
            case let n: tests = "\(n) tests cover this line and all still pass"
            }
            let hint = survived ? Hints.of(result).map { " \($0)" } ?? "" : ""
            return "\(result.mutant.reportDescription); \(tests).\(hint)"
        }
    }

    let model: ReportModel
    let failBelow: Double?
    /// Survivors first, then uncovered mutants, each in path and line order.
    let findings: [Finding]

    /// [prefix] is the project root's path inside the repository ("" when they are the same).
    init(model: ReportModel, failBelow: Double?, prefix: String) {
        self.model = model
        self.failBelow = failBelow
        let all = model.files.flatMap { file in
            file.mutants.filter { $0.status == .survived || $0.status == .noCoverage }
                .map { Finding(path: prefix.isEmpty ? file.path : prefix + "/" + file.path, line: $0.mutant.line, result: $0) }
        }
        findings = all.sorted { ($0.survived ? 0 : 1, $0.path, $0.line) < ($1.survived ? 0 : 1, $1.path, $1.line) }
    }

    var survivors: [Finding] { findings.filter(\.survived) }
    var uncovered: Int { findings.filter { !$0.survived }.count }

    var headline: String {
        let s = model.run.score
        if s.scored == 0 { return "nothing to mutate in this change" }
        return "\(Format.percent(s.percent)) mutation score, \(s.survived) survivor\(s.survived == 1 ? "" : "s")"
    }

    /// `failure` below `--fail-below`, `neutral` while survivors remain, `success` otherwise.
    var conclusion: String {
        let s = model.run.score
        if let failBelow, let percent = s.percent, percent < failBelow { return "failure" }
        return s.survived > 0 ? "neutral" : "success"
    }

    /// The summary comment; [link] turns a finding into a Markdown link to its line on the host.
    func markdown(link: (Finding) -> String = { "`\(($0.path as NSString).lastPathComponent):\($0.line)`" }) -> String {
        let run = model.run, s = run.score
        var out = "\(Self.marker)\n### mutate-ios: \(headline)\n\n"
        if let scope = run.scopeLabel { out += "Scope: \(scope).\n\n" }
        out += "| Killed | Timeout | Survived | No coverage | Mutants | Tests | Time |\n|---:|---:|---:|---:|---:|---:|---:|\n"
        out += "| \(s.killed) | \(s.timeout) | \(s.survived) | \(s.noCoverage) | \(s.total) | \(run.tests.count) | \(Format.duration(run.timings.totalMs)) |\n\n"
        let survivors = self.survivors
        if !survivors.isEmpty {
            out += "**Survivors to look at** (\(survivors.count))\n\n| Where | Mutation | Tests covering it |\n|---|---|---:|\n"
            for f in survivors.prefix(Self.commentLimit) { out += "| \(link(f)) | \(f.result.mutant.reportDescription.replacingOccurrences(of: "|", with: "\\|")) | \(f.result.coveredBy.count) |\n" }
            if survivors.count > Self.commentLimit { out += "| … | \(survivors.count - Self.commentLimit) more in the report | |\n" }
            out += "\n"
        }
        if uncovered > 0 { out += "\(uncovered) mutant\(uncovered == 1 ? "" : "s") no test reaches.\n" }
        let failures = run.baselineFailures.count
        if failures > 0 { out += "\(failures) test\(failures == 1 ? "" : "s") failed without mutations and were left out.\n" }
        out += "\n<sub>mutation score = (killed + timeout) / scored mutants; a mutant that survives is a change your tests would not notice.</sub>\n"
        return out
    }

    /// `{headline, conclusion, findings: [{path, line, level, title, message}]}`.
    func json() -> String {
        Json.string([
            "headline": headline, "conclusion": conclusion,
            "findings": findings.map { ["path": $0.path, "line": $0.line, "level": $0.survived ? "warning" : "notice", "title": $0.title, "message": $0.message] },
        ], pretty: true)
    }

    /// GitLab's Code Quality format: declared as a `codequality` report artifact, GitLab shows each finding
    /// in the merge request diff with no API call and no token.
    func codeQualityJson() -> String {
        Json.string(findings.map { f -> [String: Any] in
            let digest = SHA256.hash(data: Data("\(f.path):\(f.line):\(f.result.mutant.key)".utf8)).map { String(format: "%02x", $0) }.joined()
            return [
                "description": "mutate-ios: \(f.message)", "check_name": f.survived ? "surviving-mutant" : "uncovered-mutant",
                "fingerprint": String(digest.prefix(32)), "severity": f.survived ? "major" : "minor",
                "location": ["path": f.path, "lines": ["begin": f.line]],
            ]
        }, pretty: true)
    }

    /// `review.md`, `review.json` and `gl-code-quality.json` in [dir].
    func write(to dir: String) throws -> [String] {
        let files = [("review.md", markdown()), ("review.json", json()), ("gl-code-quality.json", codeQualityJson())]
        for (name, text) in files { try text.write(toFile: dir + "/" + name, atomically: true, encoding: .utf8) }
        return files.map { dir + "/" + $0.0 }
    }
}
