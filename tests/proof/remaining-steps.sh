#!/usr/bin/env bash
# Remaining on-device proof steps (each needs the Mac's admin password typed by a person).
# Run one step at a time:  PROOF_DIR=<dir> tests/proof/remaining-steps.sh <step>
#
#   approve       Open "QDL Capture Probe.app" for review. Click Approve… and enter the password
#                 in the quiet-display-helper prompt. Then click Launch in the app.
#   probe-log     Show the capture probe log (frames captured, and ppid = helper pid when launched quietly)
#   tamper        Add a fake entry to the approved-app list file (keeps a backup). The app must show
#                 "failed verification" and refuse launches.
#   untamper      Restore the backup. The list verifies again.
#   resign        Re-sign the probe ad-hoc (signature no longer matches). Launch must be refused.
#   unresign      Re-sign the probe with the Developer ID again. Launch works again.
#   outside       Open the probe normally (not through the helper). After granting it Screen
#                 Recording, the purple Screen Sharing pill must appear while it captures.
#   shot <name>   Screenshot + menu bar crop (proof.sh)
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
PROBE="/Applications/QDL Capture Probe.app"
LIST="$HOME/Library/Application Support/QuietDisplayLauncher/approved-apps.json"
case "${1:-}" in
approve) open -a "/Applications/Quiet Display Launcher.app" "$PROBE" ;;
probe-log) tail -20 "$HOME/Library/Logs/QDLCaptureProbe.log"; pgrep -fl quiet-display-helper ;;
tamper)
    cp "$LIST" "$LIST.bak"
    python3 -I - "$LIST" <<'PY'
import base64, json, sys
p = sys.argv[1]
f = json.load(open(p))
payload = json.loads(base64.b64decode(f["payload"]))
evil = dict(payload["entries"][0]); evil["id"] = "planted"; evil["path"] = "/Applications/Planted.app"; evil["name"] = "Planted"
payload["entries"].append(evil)
f["payload"] = base64.b64encode(json.dumps(payload).encode()).decode()
json.dump(f, open(p, "w"))
print("added a planted entry without re-signing the list")
PY
    ;;
untamper) mv "$LIST.bak" "$LIST" ;;
resign) codesign --force --sign - "$PROBE" && codesign -dv "$PROBE" 2>&1 | grep -E "Signature|TeamIdentifier" ;;
unresign)
    ID="$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/ {print $2; exit}')"
    codesign --force --sign "$ID" --options runtime --timestamp "$PROBE" && codesign -dv "$PROBE" 2>&1 | grep TeamIdentifier ;;
outside) QDL_PROBE_SECONDS=30 open "$PROBE" ;;
shot) "$HERE/proof.sh" shot "$2" ;;
*) sed -n '2,19p' "$0"; exit 2 ;;
esac
