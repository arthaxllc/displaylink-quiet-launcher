#!/usr/bin/env bash
# Helpers for the manual on-hardware proof run. Screenshots and notes go to $PROOF_DIR.
#   proof.sh shot <name>     full-screen screenshot + menu bar crop
#   proof.sh state           helper status (JSON), process tree, pill-related ControlCenter log lines
#   proof.sh status          helper status JSON only
#   proof.sh send <json>     raw request to the helper socket (unauthenticated client)
set -euo pipefail
PROOF_DIR="${PROOF_DIR:?set PROOF_DIR}"
mkdir -p "$PROOF_DIR"
SOCK="$HOME/Library/Application Support/QuietDisplayLauncher/helper.sock"

send() { printf '%s\n' "$1" | nc -U "$SOCK"; }

case "${1:-}" in
shot)
    name="$2"
    screencapture -x "$PROOF_DIR/$name.png"
    w=$(sips -g pixelWidth "$PROOF_DIR/$name.png" | awk '/pixelWidth/ {print $2}')
    # Right half of the menu bar (status items), 2x scale.
    sips -c 80 $((w / 2)) --cropOffset 0 $((w / 2)) "$PROOF_DIR/$name.png" --out "$PROOF_DIR/$name-menubar.png" >/dev/null
    echo "$PROOF_DIR/$name.png"
    ;;
status) send '{"command":"status"}' ;;
send) send "$2" ;;
state)
    echo "== helper status"; send '{"command":"status"}' | python3 -m json.tool || true
    echo "== processes"
    ps -axo pid,ppid,sess,command | grep -E "quiet-display-helper|DisplayLinkUserAgent|QDLCaptureProbe" | grep -v grep || true
    echo "== ControlCenter -10814 lines (last 3m)"
    log show --last 3m --style compact --predicate 'process == "ControlCenter" AND eventMessage CONTAINS "10814"' 2>/dev/null | tail -5
    ;;
*) sed -n '2,7p' "$0"; exit 2 ;;
esac
