import Foundation

/// The pull request a CI job runs for, as one host names it.
struct ReviewTarget {
    var host: String
    /// `org/repo` (GitHub, Bitbucket), the project id (GitLab), the repository id (Azure).
    var repository: String
    /// GitLab's project path, Azure's project name.
    var project: String?
    var apiUrl: String
    var serverUrl: String
    var token: String?
    var pullRequest: String?
    var headSha: String?
    /// The host's job log understands annotation commands.
    var logCommands = false
}

/// One code host. Everything about a run is host-neutral ([ReviewReport]); an adapter only knows how its CI
/// names the pull request, how to post a comment and how to annotate a line.
protocol ReviewHost {
    var name: String { get }
    var title: String { get }
    func detect(_ env: [String: String]) -> ReviewTarget?
    /// The ref to diff against for the pull request's changes (`--since auto`).
    func baseRef(_ env: [String: String]) -> String?
    /// Line annotations the job log understands, needing no token.
    func logCommands(_ review: ReviewReport, _ target: ReviewTarget) -> [String]
    func link(_ target: ReviewTarget, _ finding: ReviewReport.Finding) -> String
    /// Posts the summary and the line annotations; returns what it did, one line each.
    func publish(_ review: ReviewReport, _ target: ReviewTarget, _ http: JsonHttp) throws -> [String]
}

extension ReviewHost {
    func logCommands(_ review: ReviewReport, _ target: ReviewTarget) -> [String] { [] }
    func label(_ f: ReviewReport.Finding) -> String { "\((f.path as NSString).lastPathComponent):\(f.line)" }
}

enum ReviewHosts {
    static let all: [ReviewHost] = [GitHubHost(), GitLabHost(), BitbucketHost(), AzureDevOpsHost()]
    static let logCommandLimit = 10
    static let inlineLimit = 30

    /// The host whose CI this is; `MUTATE_REVIEW_TOKEN` overrides the host's own token variable.
    static func detect(_ env: [String: String]) -> (ReviewHost, ReviewTarget)? {
        if let found = XcodeCloud.detect(env) {
            var (host, target) = found
            if let token = env["MUTATE_REVIEW_TOKEN"], !token.isEmpty { target.token = token }
            return (host, target)
        }
        for host in all {
            guard var target = host.detect(env) else { continue }
            if let token = env["MUTATE_REVIEW_TOKEN"], !token.isEmpty { target.token = token }
            return (host, target)
        }
        return nil
    }

    static func baseRef(_ env: [String: String]) -> String? {
        if XcodeCloud.isXcodeCloud(env) { return nonEmpty(env["CI_PULL_REQUEST_TARGET_BRANCH"]).map { "origin/\($0)" } }
        for host in all where host.detect(env) != nil { return host.baseRef(env) }
        return nil
    }

    /// Writes the review files, prints log annotations, posts when there is a token. Never fails the run.
    static func publish(_ review: ReviewReport, reportDir: String, env: [String: String], http: JsonHttp, console: Console) {
        let files = (try? review.write(to: reportDir)) ?? []
        let names = files.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")
        guard let (host, target) = detect(env) else {
            console.info("Review: not in a CI this version knows (GitHub Actions, GitLab CI, Bitbucket Pipelines, Azure Pipelines); \(names) are in \(reportDir)")
            return
        }
        guard target.token != nil else {
            if target.logCommands { host.logCommands(review, target).forEach(console.print) }
            console.info("\(host.title): no token in the environment, so nothing is posted; \(names) are in \(reportDir)")
            return
        }
        do {
            for line in try host.publish(review, target, http) { console.info("\(host.title): \(line)") }
        } catch {
            console.warn("\(host.title): could not report to \(target.repository): \(error)")
            if target.logCommands { host.logCommands(review, target).forEach(console.print) }
        }
    }

    static func escapeGitHub(_ text: String) -> String {
        text.replacingOccurrences(of: "%", with: "%25").replacingOccurrences(of: "\r", with: "%0D").replacingOccurrences(of: "\n", with: "%0A")
    }

    static func encodePath(_ segment: String) -> String {
        segment.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? segment
    }

    /// The first object in an array (or under [key]) whose [body] path contains the marker.
    static func objects(_ text: String, key: String? = nil) -> [[String: Any]] {
        let parsed = JsonValue.parse(text)
        if let key { return ((parsed as? [String: Any])?[key] as? [[String: Any]]) ?? [] }
        return parsed as? [[String: Any]] ?? []
    }

    static func id(_ value: Any?) -> Int? { (value as? Int) ?? (value as? NSNumber)?.intValue }
}

/// GitHub Actions: a marker-identified issue comment kept up to date, a check run with up to 200 line
/// annotations in batches of 50; `::warning` workflow commands when there is no token or the API refuses.
struct GitHubHost: ReviewHost {
    let name = "github", title = "GitHub"

    func detect(_ env: [String: String]) -> ReviewTarget? {
        guard let repository = env["GITHUB_REPOSITORY"], repository.contains("/") else { return nil }
        let event = env["GITHUB_EVENT_PATH"].flatMap { FileManager.default.contents(atPath: $0) }
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let pullRequest = event?["pull_request"] as? [String: Any]
        var number = ReviewHosts.id(pullRequest?["number"]).map(String.init)
        if number == nil, let ref = env["GITHUB_REF"], let match = ref.range(of: #"refs/pull/(\d+)/"#, options: .regularExpression) {
            number = ref[match].split(separator: "/")[2].description
        }
        // On a pull_request event GITHUB_SHA is the merge commit; annotations belong on the branch head.
        let head = (pullRequest?["head"] as? [String: Any])?["sha"] as? String ?? env["GITHUB_SHA"]
        return ReviewTarget(host: name, repository: repository, apiUrl: env["GITHUB_API_URL"] ?? "https://api.github.com",
                            serverUrl: env["GITHUB_SERVER_URL"] ?? "https://github.com", token: nonEmpty(env["GITHUB_TOKEN"]),
                            pullRequest: number, headSha: head, logCommands: env["GITHUB_ACTIONS"] == "true")
    }

    func baseRef(_ env: [String: String]) -> String? { nonEmpty(env["GITHUB_BASE_REF"]).map { "origin/\($0)" } }

    func logCommands(_ review: ReviewReport, _ target: ReviewTarget) -> [String] {
        ["::notice title=mutate-ios::\(review.headline)"] + review.survivors.prefix(ReviewHosts.logCommandLimit).map {
            "::warning file=\($0.path),line=\($0.line),title=mutate-ios: surviving mutant::\(ReviewHosts.escapeGitHub($0.message))"
        }
    }

    func link(_ target: ReviewTarget, _ f: ReviewReport.Finding) -> String {
        guard let sha = target.headSha else { return "`\(label(f))`" }
        return "[\(label(f))](\(target.serverUrl)/\(target.repository)/blob/\(sha)/\(f.path)#L\(f.line))"
    }

    func publish(_ review: ReviewReport, _ target: ReviewTarget, _ http: JsonHttp) throws -> [String] {
        let api = "\(target.apiUrl)/repos/\(target.repository)"
        let h = ["Authorization": "Bearer \(target.token ?? "")", "Accept": "application/vnd.github+json", "X-GitHub-Api-Version": "2022-11-28"]
        var done: [String] = []
        let markdown = review.markdown { link(target, $0) }
        if let pr = target.pullRequest {
            let existing = ReviewHosts.objects(try http.expect("GET", "\(api)/issues/\(pr)/comments?per_page=100", body: nil, headers: h))
                .first { ($0["body"] as? String)?.contains(ReviewReport.marker) == true }
            let body = Json.string(["body": markdown])
            if let id = ReviewHosts.id(existing?["id"]) {
                try http.expect("PATCH", "\(api)/issues/comments/\(id)", body: body, headers: h)
                done.append("updated the pull request comment")
            } else {
                try http.expect("POST", "\(api)/issues/\(pr)/comments", body: body, headers: h)
                done.append("commented on pull request #\(pr)")
            }
        } else {
            done.append("not a pull request, no comment")
        }
        guard let sha = target.headSha else { return done }
        let shown = Array(review.findings.prefix(200))
        let batches = stride(from: 0, to: max(shown.count, 1), by: 50).map { Array(shown[$0..<min($0 + 50, shown.count)]) }
        func output(_ batch: [ReviewReport.Finding]) -> [String: Any] {
            ["title": review.headline, "summary": String(markdown.drop { $0 != "\n" }.dropFirst()),
             "annotations": batch.map { ["path": $0.path, "start_line": $0.line, "end_line": $0.line,
                                         "annotation_level": $0.survived ? "warning" : "notice", "title": $0.title, "message": $0.message] }]
        }
        let created = JsonValue.parse(try http.expect("POST", "\(api)/check-runs", body: Json.string([
            "name": "mutate-ios", "head_sha": sha, "status": "completed", "conclusion": review.conclusion, "output": output(batches[0]),
        ]), headers: h)) as? [String: Any]
        if let id = ReviewHosts.id(created?["id"]) {
            for batch in batches.dropFirst() { try http.expect("PATCH", "\(api)/check-runs/\(id)", body: Json.string(["output": output(batch)]), headers: h) }
        }
        done.append("check run \"mutate-ios\" \(review.conclusion) with \(shown.count) annotation\(shown.count == 1 ? "" : "s")")
        return done
    }
}

/// GitLab CI: a marker-identified merge request note kept up to date (`GITLAB_TOKEN`, `api` scope). Line
/// annotations come from `gl-code-quality.json`, declared as a `codequality` report artifact.
struct GitLabHost: ReviewHost {
    let name = "gitlab", title = "GitLab"

    func detect(_ env: [String: String]) -> ReviewTarget? {
        guard env["GITLAB_CI"] == "true", let projectId = env["CI_PROJECT_ID"] else { return nil }
        let server = env["CI_SERVER_URL"] ?? "https://gitlab.com"
        return ReviewTarget(host: name, repository: projectId, project: env["CI_PROJECT_PATH"], apiUrl: env["CI_API_V4_URL"] ?? "\(server)/api/v4",
                            serverUrl: server, token: nonEmpty(env["GITLAB_TOKEN"]), pullRequest: nonEmpty(env["CI_MERGE_REQUEST_IID"]),
                            headSha: nonEmpty(env["CI_MERGE_REQUEST_SOURCE_BRANCH_SHA"]) ?? env["CI_COMMIT_SHA"])
    }

    func baseRef(_ env: [String: String]) -> String? {
        nonEmpty(env["CI_MERGE_REQUEST_DIFF_BASE_SHA"]) ?? nonEmpty(env["CI_MERGE_REQUEST_TARGET_BRANCH_NAME"]).map { "origin/\($0)" }
    }

    func link(_ target: ReviewTarget, _ f: ReviewReport.Finding) -> String {
        guard let path = target.project, let sha = target.headSha else { return "`\(label(f))`" }
        return "[\(label(f))](\(target.serverUrl)/\(path)/-/blob/\(sha)/\(f.path)#L\(f.line))"
    }

    func publish(_ review: ReviewReport, _ target: ReviewTarget, _ http: JsonHttp) throws -> [String] {
        guard let iid = target.pullRequest else { return ["not a merge request pipeline, no note"] }
        let api = "\(target.apiUrl)/projects/\(target.repository)/merge_requests/\(iid)"
        let h = ["PRIVATE-TOKEN": target.token ?? ""]
        let existing = ReviewHosts.objects(try http.expect("GET", "\(api)/notes?per_page=100", body: nil, headers: h))
            .first { ($0["body"] as? String)?.contains(ReviewReport.marker) == true }
        let body = Json.string(["body": review.markdown { link(target, $0) }])
        var done: [String]
        if let id = ReviewHosts.id(existing?["id"]) {
            try http.expect("PUT", "\(api)/notes/\(id)", body: body, headers: h)
            done = ["updated the merge request note"]
        } else {
            try http.expect("POST", "\(api)/notes", body: body, headers: h)
            done = ["commented on merge request !\(iid)"]
        }
        done.append("\(review.findings.count) findings in gl-code-quality.json; declare it as a codequality report artifact to see them in the diff")
        return done
    }
}

/// Bitbucket Cloud Pipelines: a summary comment kept up to date and one inline comment per survivor (the
/// previous run's are deleted first). Needs `BITBUCKET_TOKEN` with `pullrequest:write`.
struct BitbucketHost: ReviewHost {
    let name = "bitbucket", title = "Bitbucket"

    func detect(_ env: [String: String]) -> ReviewTarget? {
        guard nonEmpty(env["BITBUCKET_BUILD_NUMBER"]) != nil, let workspace = env["BITBUCKET_WORKSPACE"], let slug = env["BITBUCKET_REPO_SLUG"] else { return nil }
        return ReviewTarget(host: name, repository: "\(workspace)/\(slug)", apiUrl: "https://api.bitbucket.org/2.0", serverUrl: "https://bitbucket.org",
                            token: nonEmpty(env["BITBUCKET_TOKEN"]), pullRequest: nonEmpty(env["BITBUCKET_PR_ID"]), headSha: env["BITBUCKET_COMMIT"])
    }

    func baseRef(_ env: [String: String]) -> String? { nonEmpty(env["BITBUCKET_PR_DESTINATION_BRANCH"]).map { "origin/\($0)" } }

    func link(_ target: ReviewTarget, _ f: ReviewReport.Finding) -> String {
        guard let sha = target.headSha else { return "`\(label(f))`" }
        return "[\(label(f))](\(target.serverUrl)/\(target.repository)/src/\(sha)/\(f.path)#lines-\(f.line))"
    }

    func publish(_ review: ReviewReport, _ target: ReviewTarget, _ http: JsonHttp) throws -> [String] {
        guard let pr = target.pullRequest else { return ["not a pull request pipeline, no comment"] }
        let api = "\(target.apiUrl)/repositories/\(target.repository)/pullrequests/\(pr)/comments"
        let h = ["Authorization": "Bearer \(target.token ?? "")"]
        let ours = ReviewHosts.objects(try http.expect("GET", "\(api)?pagelen=100&q=deleted%3Dfalse", body: nil, headers: h), key: "values")
            .filter { (($0["content"] as? [String: Any])?["raw"] as? String)?.contains(ReviewReport.marker) == true }
        let body = Json.string(["content": ["raw": review.markdown { link(target, $0) }]])
        var done: [String]
        if let id = ReviewHosts.id(ours.first { $0["inline"] == nil }?["id"]) {
            try http.expect("PUT", "\(api)/\(id)", body: body, headers: h)
            done = ["updated the pull request comment"]
        } else {
            try http.expect("POST", api, body: body, headers: h)
            done = ["commented on pull request #\(pr)"]
        }
        for old in ours where old["inline"] != nil { if let id = ReviewHosts.id(old["id"]) { _ = try? http.send("DELETE", "\(api)/\(id)", body: nil, headers: h) } }
        let inline = review.survivors.prefix(ReviewHosts.inlineLimit)
        for f in inline {
            try http.expect("POST", api, body: Json.string([
                "content": ["raw": "\(ReviewReport.marker) **Surviving mutant**: \(f.message)"], "inline": ["path": f.path, "to": f.line],
            ]), headers: h)
        }
        done.append("\(inline.count) inline comments on surviving mutants")
        return done
    }
}

/// Azure Pipelines: a closed summary thread kept up to date, one active thread per survivor (the previous
/// run's are closed first), a pull request status, and `##vso[task.logissue]` annotations. Needs
/// `SYSTEM_ACCESSTOKEN` and the build service's "Contribute to pull requests" permission.
struct AzureDevOpsHost: ReviewHost {
    let name = "azure", title = "Azure DevOps"
    private let api = "api-version=7.1"

    func detect(_ env: [String: String]) -> ReviewTarget? {
        guard env["TF_BUILD"]?.lowercased() == "true", let collection = env["SYSTEM_COLLECTIONURI"].map({ $0.hasSuffix("/") ? String($0.dropLast()) : $0 }),
              let project = env["SYSTEM_TEAMPROJECT"], let repository = env["BUILD_REPOSITORY_ID"] ?? env["BUILD_REPOSITORY_NAME"] else { return nil }
        let p = ReviewHosts.encodePath(project)
        return ReviewTarget(host: name, repository: repository, project: project, apiUrl: "\(collection)/\(p)/_apis/git/repositories/\(repository)",
                            serverUrl: "\(collection)/\(p)/_git/\(repository)", token: nonEmpty(env["SYSTEM_ACCESSTOKEN"]),
                            pullRequest: nonEmpty(env["SYSTEM_PULLREQUEST_PULLREQUESTID"]),
                            headSha: nonEmpty(env["SYSTEM_PULLREQUEST_SOURCECOMMITID"]) ?? env["BUILD_SOURCEVERSION"], logCommands: true)
    }

    func baseRef(_ env: [String: String]) -> String? {
        nonEmpty(env["SYSTEM_PULLREQUEST_TARGETBRANCH"]).map { "origin/" + $0.replacingOccurrences(of: "refs/heads/", with: "") }
    }

    func logCommands(_ review: ReviewReport, _ target: ReviewTarget) -> [String] {
        review.survivors.prefix(ReviewHosts.logCommandLimit).map { "##vso[task.logissue type=warning;sourcepath=\($0.path);linenumber=\($0.line)]mutate-ios: \($0.message)" }
    }

    func link(_ target: ReviewTarget, _ f: ReviewReport.Finding) -> String {
        guard let sha = target.headSha else { return "`\(label(f))`" }
        return "[\(label(f))](\(target.serverUrl)?path=/\(f.path)&version=GC\(sha)&line=\(f.line)&lineEnd=\(f.line)&lineStartColumn=1&lineEndColumn=1)"
    }

    func publish(_ review: ReviewReport, _ target: ReviewTarget, _ http: JsonHttp) throws -> [String] {
        guard let pr = target.pullRequest else { return ["not a pull request build, no comment"] }
        let base = "\(target.apiUrl)/pullRequests/\(pr)"
        let h = ["Authorization": "Bearer \(target.token ?? "")"]
        let threads = ReviewHosts.objects(try http.expect("GET", "\(base)/threads?\(api)", body: nil, headers: h), key: "value")
        let ours = threads.filter { thread in
            ((thread["comments"] as? [[String: Any]])?.first?["content"] as? String)?.contains(ReviewReport.marker) == true && thread["isDeleted"] as? Bool != true
        }
        let markdown = review.markdown { link(target, $0) }
        var done: [String]
        let summary = ours.first { $0["threadContext"] == nil || $0["threadContext"] is NSNull }
        if let id = ReviewHosts.id(summary?["id"]), let comment = ReviewHosts.id((summary?["comments"] as? [[String: Any]])?.first?["id"]) {
            try http.expect("PATCH", "\(base)/threads/\(id)/comments/\(comment)?\(api)", body: Json.string(["content": markdown]), headers: h)
            done = ["updated the pull request comment"]
        } else {
            try http.expect("POST", "\(base)/threads?\(api)", body: thread(markdown, status: 4, at: nil), headers: h)
            done = ["commented on pull request \(pr)"]
        }
        for old in ours where !(old["threadContext"] == nil || old["threadContext"] is NSNull) {
            if let id = ReviewHosts.id(old["id"]) { _ = try? http.send("PATCH", "\(base)/threads/\(id)?\(api)", body: Json.string(["status": 4]), headers: h) }
        }
        let inline = review.survivors.prefix(ReviewHosts.inlineLimit)
        for f in inline { try http.expect("POST", "\(base)/threads?\(api)", body: thread("\(ReviewReport.marker) **Surviving mutant**: \(f.message)", status: 1, at: f), headers: h) }
        let state = review.conclusion == "failure" ? "failed" : "succeeded"
        try http.expect("POST", "\(base)/statuses?\(api)", body: Json.string([
            "state": state, "description": review.headline, "context": ["name": "mutation-score", "genre": "mutate-ios"],
        ]), headers: h)
        done.append("\(inline.count) inline threads on surviving mutants, status \(state)")
        return done
    }

    private func thread(_ content: String, status: Int, at f: ReviewReport.Finding?) -> String {
        var object: [String: Any] = ["status": status, "comments": [["parentCommentId": 0, "content": content, "commentType": 1]]]
        if let f {
            object["threadContext"] = ["filePath": "/\(f.path)", "rightFileStart": ["line": f.line, "offset": 1], "rightFileEnd": ["line": f.line, "offset": 1]]
        }
        return Json.string(object)
    }
}

func nonEmpty(_ value: String?) -> String? { value.flatMap { $0.isEmpty ? nil : $0 } }

/// Xcode Cloud: not a host of its own but a CI in front of GitHub, GitLab or Bitbucket. The pull request
/// comes from `CI_PULL_REQUEST_HTML_URL`; the token from a secret environment variable of the workflow
/// (`GITHUB_TOKEN`, `GITLAB_TOKEN`, `BITBUCKET_TOKEN` or `MUTATE_REVIEW_TOKEN`).
enum XcodeCloud {
    static func isXcodeCloud(_ env: [String: String]) -> Bool { env["CI_XCODE_CLOUD"] != nil || env["CI_XCODEBUILD_ACTION"] != nil && env["CI_WORKFLOW"] != nil }

    static func detect(_ env: [String: String]) -> (ReviewHost, ReviewTarget)? {
        guard isXcodeCloud(env), let url = nonEmpty(env["CI_PULL_REQUEST_HTML_URL"]).flatMap(URL.init(string:)), let server = url.host else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        let head = nonEmpty(env["CI_PULL_REQUEST_SOURCE_COMMIT"]) ?? env["CI_COMMIT"]
        let number = nonEmpty(env["CI_PULL_REQUEST_NUMBER"])
        let scheme = url.scheme ?? "https"
        if let pull = parts.firstIndex(of: "pull"), pull >= 2, server.contains("github") {
            let repository = parts[0..<pull].joined(separator: "/")
            let api = server == "github.com" ? "https://api.github.com" : "\(scheme)://\(server)/api/v3"
            return (GitHubHost(), ReviewTarget(host: "github", repository: repository, apiUrl: api, serverUrl: "\(scheme)://\(server)",
                                               token: nonEmpty(env["GITHUB_TOKEN"]), pullRequest: number ?? parts.last, headSha: head))
        }
        if let dash = parts.firstIndex(of: "-"), parts.count > dash + 2, parts[dash + 1] == "merge_requests" {
            let path = parts[0..<dash].joined(separator: "/")
            return (GitLabHost(), ReviewTarget(host: "gitlab", repository: ReviewHosts.encodePath(path), project: path, apiUrl: "\(scheme)://\(server)/api/v4",
                                               serverUrl: "\(scheme)://\(server)", token: nonEmpty(env["GITLAB_TOKEN"]), pullRequest: number ?? parts[dash + 2], headSha: head))
        }
        if server.contains("bitbucket"), let pull = parts.firstIndex(of: "pull-requests"), pull >= 2 {
            return (BitbucketHost(), ReviewTarget(host: "bitbucket", repository: parts[0..<pull].joined(separator: "/"), apiUrl: "https://api.bitbucket.org/2.0",
                                                  serverUrl: "https://bitbucket.org", token: nonEmpty(env["BITBUCKET_TOKEN"]), pullRequest: number ?? parts[pull + 1], headSha: head))
        }
        return nil
    }
}
