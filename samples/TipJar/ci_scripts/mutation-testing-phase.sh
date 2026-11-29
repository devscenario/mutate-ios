#!/bin/sh
# Run Script phase of the "MutationTesting" target: build that scheme (Cmd-B) and the surviving mutants
# show up in Xcode's issue navigator and inline in the editor, like build warnings.
# The outer build's environment is cleared: the nested xcodebuild would read its variables as settings.
tool=$(command -v mutate-ios || ls /opt/homebrew/bin/mutate-ios /usr/local/bin/mutate-ios "$SRCROOT/../../.build/release/mutate-ios" "$SRCROOT/../../.build/debug/mutate-ios" 2>/dev/null | head -1)
if [ -z "$tool" ]; then echo "warning: mutate-ios not found; see https://github.com/devscenario/mutate-ios#install"; exit 0; fi
exec env -i HOME="$HOME" PATH="/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin" DEVELOPER_DIR="$DEVELOPER_DIR" \
  "$tool" --project "$PROJECT_FILE_PATH" --scheme TipJar --xcode-warnings
