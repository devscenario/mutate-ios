# Xcode Cloud

Xcode Cloud runs `ci_scripts/ci_post_xcodebuild.sh` (next to the `.xcodeproj` or `.xcworkspace`) after
every `xcodebuild` action. [samples/TipJar/ci_scripts/ci_post_xcodebuild.sh](../samples/TipJar/ci_scripts/ci_post_xcodebuild.sh)
is a ready one: copy it into your project's `ci_scripts/` and make it executable.

What it does:

- Runs only after a passing test action (`CI_XCODEBUILD_ACTION=test-without-building`, exit code 0).
- Gets the tool: a released archive when `MUTATE_IOS_URL` is set, else it builds `mutate-ios` from source
  (`MUTATE_IOS_REF`, default `main`), which adds about three minutes.
- Finds the project from `CI_XCODE_PROJECT` and `CI_XCODE_SCHEME`, and uses the test action's simulator
  (`CI_TEST_DESTINATION_UDID`).
- On a pull request: fetches the target branch, mutates only the changed lines (`--since auto`) and
  reviews the pull request (`--review`).
- Fails the build under `MUTATE_IOS_FAIL_BELOW` percent (default 0: never).

## Reporting to the pull request

Xcode Cloud is a CI in front of GitHub, GitLab or Bitbucket. mutate-ios reads the pull request from
`CI_PULL_REQUEST_HTML_URL` and `CI_PULL_REQUEST_NUMBER`, and posts with a token you add to the workflow as
a secret environment variable:

| Git host | Variable | Needs |
|---|---|---|
| GitHub | `GITHUB_TOKEN` | a fine-grained token with Pull requests and Checks: read and write |
| GitLab | `GITLAB_TOKEN` | `api` scope |
| Bitbucket Cloud | `BITBUCKET_TOKEN` | `pullrequest:write` |

`MUTATE_REVIEW_TOKEN` works for any of them. Without a token the summary only goes to the build log.

Xcode Cloud keeps no files a script writes, so the HTML report is not downloadable there: use
`--review` for the pull request and `--dashboard` (with `STRYKER_DASHBOARD_API_KEY`) for a browsable
report.

## Status

The script was run locally with Xcode Cloud's variables set by hand, and the environment detection has
unit tests (`ReviewTests`); neither has run on Xcode Cloud itself.
