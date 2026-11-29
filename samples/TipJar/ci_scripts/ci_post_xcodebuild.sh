#!/bin/sh
# Xcode Cloud: mutation testing after a test action passed. On a pull request it mutates only the
# changed lines and comments on the pull request (--review, with a GITHUB_TOKEN, GITLAB_TOKEN or
# BITBUCKET_TOKEN secret in the workflow's environment); otherwise it tests the whole project.
# Xcode Cloud keeps no files from a script, so the summary goes to the log and the review to the PR.
set -eu

[ "${CI_XCODEBUILD_ACTION:-}" = "test-without-building" ] || exit 0
[ "${CI_XCODEBUILD_EXIT_CODE:-0}" = "0" ] || exit 0

repo="${CI_PRIMARY_REPOSITORY_PATH:?}"
cd "$repo"

# The tool: a released binary when MUTATE_IOS_URL points at one, else built from source (about 3 minutes).
if ! command -v mutate-ios >/dev/null 2>&1; then
  tools="${CI_DERIVED_DATA_PATH:-/tmp}/mutate-ios-tool"
  if [ -n "${MUTATE_IOS_URL:-}" ]; then
    mkdir -p "$tools/bin" && curl -fsSL "$MUTATE_IOS_URL" | tar -xz -C "$tools/bin"
    PATH="$tools/bin:$PATH"
  else
    [ -d "$tools/src" ] || git clone --quiet --depth 1 --branch "${MUTATE_IOS_REF:-main}" https://github.com/devscenario/mutate-ios "$tools/src"
    (cd "$tools/src" && swift build -c release --product mutate-ios)
    PATH="$tools/src/.build/release:$PATH"
  fi
fi

container=$(find . -maxdepth 3 -name "${CI_XCODE_PROJECT:?}" -not -path "*/.mutate-ios/*" | head -1)
flag=--project
case "$container" in *.xcworkspace) flag=--workspace ;; esac

set -- "$flag" "$container" --scheme "${CI_XCODE_SCHEME:?}" --fail-below "${MUTATE_IOS_FAIL_BELOW:-0}"
[ -n "${CI_TEST_DESTINATION_UDID:-}" ] && set -- "$@" --destination "platform=iOS Simulator,id=$CI_TEST_DESTINATION_UDID"
if [ -n "${CI_PULL_REQUEST_TARGET_BRANCH:-}" ]; then
  git fetch --quiet origin "$CI_PULL_REQUEST_TARGET_BRANCH:refs/remotes/origin/$CI_PULL_REQUEST_TARGET_BRANCH" || true
  set -- "$@" --since auto --review
fi

mutate-ios "$@"
