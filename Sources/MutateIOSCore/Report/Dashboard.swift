import Foundation

/// Where a report goes on the Stryker dashboard: `PUT <baseUrl>/<project>/<version>[?module=…]` with the API
/// key in `X-Api-Key`. [project] is the repository as the dashboard names it (`github.com/org/repo`),
/// [version] a branch or tag.
struct DashboardTarget: Equatable {
    var baseUrl: String
    var project: String
    var version: String
    var module: String?
    var apiKey: String?

    private var moduleQuery: String { module.map { "?module=\(ReviewHosts.encodePath($0))" } ?? "" }
    var reportUrl: String { "\(baseUrl)/\(project)/\(ReviewHosts.encodePath(version))\(moduleQuery)" }
    var pageUrl: String { "\(baseUrl.replacingOccurrences(of: "/api/reports", with: ""))/reports/\(project)/\(ReviewHosts.encodePath(version))\(moduleQuery)" }

    /// A Markdown badge for the README, from the dashboard's badge API through shields.io.
    var badge: String {
        let badgeUrl = "https://badge-api.stryker-mutator.io/\(project)/\(ReviewHosts.encodePath(version))\(moduleQuery)"
        return "[![Mutation testing badge](https://img.shields.io/endpoint?style=flat&url=\(ReviewHosts.encodePath(badgeUrl)))](\(pageUrl))"
    }
}

enum Dashboard {
    static let defaultUrl = "https://dashboard.stryker-mutator.io/api/reports"

    /// The target from options and the CI environment; nil when the project cannot be told.
    static func detect(_ env: [String: String], project: String? = nil, version: String? = nil, module: String? = nil, baseUrl: String? = nil) -> DashboardTarget? {
        guard let project = nonEmpty(project) ?? projectFrom(env) else { return nil }
        let key = nonEmpty(env["MUTATE_DASHBOARD_API_KEY"]) ?? nonEmpty(env["STRYKER_DASHBOARD_API_KEY"])
        var base = nonEmpty(baseUrl) ?? defaultUrl
        if base.hasSuffix("/") { base.removeLast() }
        return DashboardTarget(baseUrl: base, project: project, version: nonEmpty(version) ?? versionFrom(env) ?? "local", module: nonEmpty(module), apiKey: key)
    }

    /// `github.com/org/repo` and the equivalents on GitLab, Bitbucket Cloud and Azure DevOps.
    static func projectFrom(_ env: [String: String]) -> String? {
        if let repo = env["GITHUB_REPOSITORY"], repo.contains("/") { return "github.com/\(repo)" }
        if let path = env["CI_PROJECT_PATH"], path.contains("/") { return "\(env["CI_SERVER_HOST"] ?? "gitlab.com")/\(path)" }
        if let full = env["BITBUCKET_REPO_FULL_NAME"], full.contains("/") { return "bitbucket.org/\(full)" }
        if let url = nonEmpty(env["CI_PULL_REQUEST_HTML_URL"]).flatMap(URL.init(string:)), let host = url.host, XcodeCloud.isXcodeCloud(env) {
            let parts = url.path.split(separator: "/")
            if parts.count >= 2 { return "\(host)/\(parts[0])/\(parts[1])" }
        }
        if env["TF_BUILD"] != nil, let project = env["SYSTEM_TEAMPROJECT"], let repo = env["BUILD_REPOSITORY_NAME"] { return "dev.azure.com/\(project)/\(repo)" }
        return nil
    }

    /// The branch the job runs for: a pull request's own branch, else the ref that was pushed.
    static func versionFrom(_ env: [String: String]) -> String? {
        [env["GITHUB_HEAD_REF"], env["GITHUB_REF_NAME"], env["CI_MERGE_REQUEST_SOURCE_BRANCH_NAME"], env["CI_COMMIT_REF_NAME"],
         env["BITBUCKET_BRANCH"], env["CI_PULL_REQUEST_SOURCE_BRANCH"], env["CI_BRANCH"], env["SYSTEM_PULLREQUEST_SOURCEBRANCH"]?.replacingOccurrences(of: "refs/heads/", with: ""), env["BUILD_SOURCEBRANCHNAME"]]
            .compactMap(nonEmpty).first
    }

    /// PUTs the Stryker JSON; prints the report page and the badge, or why nothing was sent. Never fails the run.
    static func publish(reportJson: String, target: DashboardTarget?, http: JsonHttp, console: Console) {
        guard let target else {
            console.info("Dashboard: no project to report to; pass --dashboard-project github.com/org/repo or run in a CI this version knows")
            return
        }
        guard let key = target.apiKey else {
            console.info("Dashboard: no API key in STRYKER_DASHBOARD_API_KEY or MUTATE_DASHBOARD_API_KEY, so nothing is uploaded for \(target.project)")
            return
        }
        do {
            let response = try http.expect("PUT", target.reportUrl, body: reportJson, headers: ["X-Api-Key": key])
            let href = (JsonValue.parse(response) as? [String: Any])?["href"] as? String ?? target.pageUrl
            console.info("Dashboard: report uploaded to \(href)")
            console.info("Badge:     \(target.badge)")
        } catch {
            console.warn("Dashboard: could not upload the report for \(target.project)/\(target.version): \(error)")
        }
    }
}
