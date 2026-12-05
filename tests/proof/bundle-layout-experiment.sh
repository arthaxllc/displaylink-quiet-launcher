#!/usr/bin/env bash
# Experiment for docs/packaging.md: run the helper straight from inside the app bundle instead of
# the copy in Application Support, then compare the menu bar. `run` switches, `restore` switches back.
set -euo pipefail
LABEL=com.arthaxllc.QuietDisplayLauncher.helper
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
IN_BUNDLE="/Applications/Quiet Display Launcher.app/Contents/Helpers/quiet-display-helper"
COPY="$HOME/Library/Application Support/QuietDisplayLauncher/quiet-display-helper"
switch_to() {
    launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
    plutil -replace ProgramArguments -json "[\"$1\"]" "$PLIST"
    launchctl bootstrap "gui/$(id -u)" "$PLIST"
    sleep 5
    ps -axo pid,ppid,command | grep -E "quiet-display-helper|DisplayLinkUserAgent" | grep -v grep
}
case "${1:-}" in
run) switch_to "$IN_BUNDLE" ;;
restore) switch_to "$COPY" ;;
*) echo "usage: $0 run|restore"; exit 2 ;;
esac
