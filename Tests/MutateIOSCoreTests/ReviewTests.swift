import XCTest
@testable import MutateIOSCore

/// Records requests and answers from a script keyed by method and URL prefix.
final class FakeHttp: JsonHttp {
    var requests: [(method: String, url: String, body: String?)] = []
    var answers: [(String, String, Int, String)] = []

    func answer(_ method: String, _ urlPrefix: String, status: Int = 200, _ body: String) { answers.append((method, urlPrefix, status, body)) }

    func send(_ method: String, _ url: String, body: String?, headers: [String: String]) throws -> (status: Int, body: String) {
        requests.append((method, url, body))
        if let match = answers.first(where: { $0.0 == method && url.hasPrefix($0.1) }) { return (match.2, match.3) }
        return (200, "{}")
    }
}

final class ReviewTests: XCTestCase {
    private func model(survivors: Int = 1) -> ReportModel {
        var results: [MutantResult] = []
        for i in 0..<survivors {
            let m = Mutant(id: i + 1, site: i, file: "Sources/A.swift", line: 10 + i, column: 5, endLine: 10 + i, endColumn: 9, mutationOperator: .conditionalsBoundary,
                           original: "a < \(i)", replacement: "a <= \(i)", description: "", scope: "f", isStatic: false, ignoredReason: nil)
            var r = MutantResult(mutant: m, status: .survived)
            r.coveredBy = ["ATests/testA"]
            results.append(r)
        }
        let killed = Mutant(id: 99, site: 99, file: "Sources/A.swift", line: 3, column: 1, endLine: 3, endColumn: 2, mutationOperator: .math,
                            original: "a + b", replacement: "a - b", description: "", scope: "f", isStatic: false, ignoredReason: nil)
        results.append(MutantResult(mutant: killed, status: .killed, killedBy: ["ATests/testA"]))
        let run = MutationRun(projectName: "P", projectRoot: "/nowhere", results: results, tests: [TestOutcome(id: "ATests/testA", status: .passed, durationMs: 1)],
                              baselineFailures: [], timings: Timings(), workers: 1, reusedFromHistory: 0, operators: [.conditionalsBoundary],
                              thresholds: (80, 60), scopeLabel: "changes since origin/main", finishedAt: Date(), mutatedFiles: 1, baselineOnly: false)
        return ReportModel(run: run)
    }

    private let github = ["GITHUB_REPOSITORY": "org/app", "GITHUB_REF": "refs/pull/42/merge", "GITHUB_SHA": "abc", "GITHUB_TOKEN": "t", "GITHUB_ACTIONS": "true",
                          "GITHUB_BASE_REF": "main"]

    func testATableCellEscapesPipes() {
        let m = Mutant(id: 1, site: 0, file: "Sources/A.swift", line: 4, column: 5, endLine: 4, endColumn: 11, mutationOperator: .logicalOperators,
                       original: "a || b", replacement: "a && b", description: "", scope: "f", isStatic: false, ignoredReason: nil)
        var result = MutantResult(mutant: m, status: .survived)
        result.coveredBy = ["ATests/testA"]
        let run = MutationRun(projectName: "P", projectRoot: "/nowhere", results: [result], tests: [], baselineFailures: [], timings: Timings(), workers: 1,
                              reusedFromHistory: 0, operators: [.logicalOperators], thresholds: (80, 60), scopeLabel: nil, finishedAt: Date(),
                              mutatedFiles: 1, baselineOnly: false)
        let markdown = ReviewReport(model: ReportModel(run: run), failBelow: nil, prefix: "").markdown()
        XCTAssertTrue(markdown.contains(#"`a \|\| b` → `a && b`"#), "an unescaped | ends the table cell, even inside a code span: \(markdown)")
    }

    func testFindingsAreRepositoryRelativeWithAHint() {
        let review = ReviewReport(model: model(), failBelow: nil, prefix: "ios")
        XCTAssertEqual(review.findings.map(\.path), ["ios/Sources/A.swift"])
        XCTAssertEqual(review.headline, "50.0 % mutation score, 1 survivor")
        XCTAssertEqual(review.conclusion, "neutral")
        XCTAssertTrue(review.findings[0].message.hasPrefix("`a < 0` → `a <= 0`; 1 test covers this line and still passes. They differ only when"))
        XCTAssertEqual(ReviewReport(model: model(), failBelow: 80, prefix: "").conclusion, "failure")
    }

    func testGitHubCreatesTheCommentAndAChecksRunInBatches() throws {
        let http = FakeHttp()
        http.answer("GET", "https://api.github.com/repos/org/app/issues/42/comments", "[]")
        http.answer("POST", "https://api.github.com/repos/org/app/check-runs", #"{"id": 7}"#)
        let review = ReviewReport(model: model(survivors: 120), failBelow: nil, prefix: "")
        let (host, target) = try XCTUnwrap(ReviewHosts.detect(github))
        XCTAssertEqual(target.pullRequest, "42")
        let done = try host.publish(review, target, http)
        XCTAssertEqual(http.requests.map { "\($0.method) \($0.url)" }, [
            "GET https://api.github.com/repos/org/app/issues/42/comments?per_page=100",
            "POST https://api.github.com/repos/org/app/issues/42/comments",
            "POST https://api.github.com/repos/org/app/check-runs",
            "PATCH https://api.github.com/repos/org/app/check-runs/7",
            "PATCH https://api.github.com/repos/org/app/check-runs/7",
        ])
        XCTAssertTrue(http.requests[1].body!.contains(ReviewReport.marker))
        XCTAssertTrue(http.requests[1].body!.contains("[A.swift:10](https://github.com/org/app/blob/abc/Sources/A.swift#L10)"))
        XCTAssertEqual(done.last, #"check run "mutate-ios" neutral with 120 annotations"#)
    }

    func testGitLabUpdatesItsOwnNote() throws {
        let env = ["GITLAB_CI": "true", "CI_PROJECT_ID": "5", "CI_PROJECT_PATH": "g/app", "CI_MERGE_REQUEST_IID": "3", "GITLAB_TOKEN": "t",
                   "CI_MERGE_REQUEST_TARGET_BRANCH_NAME": "develop"]
        let http = FakeHttp()
        http.answer("GET", "https://gitlab.com/api/v4/projects/5/merge_requests/3/notes", #"[{"id": 1, "body": "other"}, {"id": 9, "body": "<!-- mutate-ios --> old"}]"#)
        let (host, target) = try XCTUnwrap(ReviewHosts.detect(env))
        _ = try host.publish(ReviewReport(model: model(), failBelow: nil, prefix: ""), target, http)
        XCTAssertEqual(http.requests.last?.method, "PUT")
        XCTAssertEqual(http.requests.last?.url, "https://gitlab.com/api/v4/projects/5/merge_requests/3/notes/9")
        XCTAssertEqual(ReviewHosts.baseRef(env), "origin/develop")
    }

    func testWithoutATokenOnlyLogCommandsAndFiles() throws {
        var env = github
        env["GITHUB_TOKEN"] = nil
        let (host, target) = try XCTUnwrap(ReviewHosts.detect(env))
        XCTAssertNil(target.token)
        let lines = host.logCommands(ReviewReport(model: model(), failBelow: nil, prefix: ""), target)
        XCTAssertEqual(lines.first, "::notice title=mutate-ios::50.0 % mutation score, 1 survivor")
        XCTAssertTrue(lines[1].hasPrefix("::warning file=Sources/A.swift,line=10,title=mutate-ios: surviving mutant::"))
        XCTAssertEqual(ReviewHosts.baseRef(env), "origin/main")
        XCTAssertNil(ReviewHosts.detect([:]))
    }

    func testAzureAndBitbucketAreDetected() {
        let azure = ["TF_BUILD": "True", "SYSTEM_COLLECTIONURI": "https://dev.azure.com/org/", "SYSTEM_TEAMPROJECT": "My App", "BUILD_REPOSITORY_ID": "r1",
                     "SYSTEM_PULLREQUEST_PULLREQUESTID": "8", "SYSTEM_PULLREQUEST_TARGETBRANCH": "refs/heads/main"]
        XCTAssertEqual(ReviewHosts.detect(azure)?.1.apiUrl, "https://dev.azure.com/org/My%20App/_apis/git/repositories/r1")
        XCTAssertEqual(ReviewHosts.baseRef(azure), "origin/main")
        let bitbucket = ["BITBUCKET_BUILD_NUMBER": "1", "BITBUCKET_WORKSPACE": "w", "BITBUCKET_REPO_SLUG": "app", "BITBUCKET_PR_ID": "4"]
        XCTAssertEqual(ReviewHosts.detect(bitbucket)?.0.name, "bitbucket")
    }

    func testDashboardTargetAndUpload() {
        let target = Dashboard.detect(["GITHUB_REPOSITORY": "org/app", "GITHUB_HEAD_REF": "feature/x", "STRYKER_DASHBOARD_API_KEY": "k"])
        XCTAssertEqual(target?.reportUrl, "https://dashboard.stryker-mutator.io/api/reports/github.com/org/app/feature%2Fx")
        XCTAssertEqual(target?.pageUrl, "https://dashboard.stryker-mutator.io/reports/github.com/org/app/feature%2Fx")
        XCTAssertNil(Dashboard.detect([:]))
        let http = FakeHttp()
        Dashboard.publish(reportJson: "{}", target: target, http: http, console: Console(color: false))
        XCTAssertEqual(http.requests.map(\.method), ["PUT"])
    }

    func testXcodeCloudPullRequestsGoToTheirGitHost() throws {
        var env = ["CI_XCODE_CLOUD": "TRUE", "CI_WORKFLOW": "PR", "CI_XCODEBUILD_ACTION": "test-without-building",
                   "CI_PULL_REQUEST_HTML_URL": "https://github.com/org/app/pull/12", "CI_PULL_REQUEST_NUMBER": "12",
                   "CI_PULL_REQUEST_SOURCE_COMMIT": "def", "CI_PULL_REQUEST_TARGET_BRANCH": "main", "GITHUB_TOKEN": "t"]
        let (host, target) = try XCTUnwrap(ReviewHosts.detect(env))
        XCTAssertEqual(host.name, "github")
        XCTAssertEqual([target.repository, target.pullRequest, target.headSha, target.apiUrl], ["org/app", "12", "def", "https://api.github.com"])
        XCTAssertEqual(ReviewHosts.baseRef(env), "origin/main")
        XCTAssertEqual(Dashboard.projectFrom(env), "github.com/org/app")
        env["CI_PULL_REQUEST_HTML_URL"] = "https://gitlab.com/group/sub/app/-/merge_requests/5"
        env["CI_PULL_REQUEST_NUMBER"] = nil
        let gitlab = try XCTUnwrap(ReviewHosts.detect(env))
        XCTAssertEqual([gitlab.0.name, gitlab.1.repository, gitlab.1.pullRequest], ["gitlab", "group%2Fsub%2Fapp", "5"])
        env["CI_PULL_REQUEST_HTML_URL"] = "https://bitbucket.org/ws/app/pull-requests/9"
        XCTAssertEqual(ReviewHosts.detect(env)?.1.repository, "ws/app")
    }

    func testXcodeWarningsAreCompilerStyleLines() {
        let lines = Reports.xcodeWarnings(model(), root: "/repo")
        XCTAssertEqual(lines.count, 1)
        XCTAssertTrue(lines[0].hasPrefix("/repo/Sources/A.swift:10:5: warning: mutate-ios: surviving mutant: 'a < 0' → 'a <= 0'. They differ only when"))
    }
}
