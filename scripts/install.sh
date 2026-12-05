#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LABEL="com.arthaxllc.displaylink-quiet-launcher"
INSTALL_DIR="$HOME/Library/Application Support/DisplayLinkQuietLauncher"
INSTALL_BIN="$INSTALL_DIR/displaylink-quiet-launcher"
LAUNCH_AGENTS_DIR="$HOME/Library/LaunchAgents"
PLIST_PATH="$LAUNCH_AGENTS_DIR/$LABEL.plist"
LOG_DIR="$HOME/Library/Logs"
LOG_PATH="$LOG_DIR/displaylink-quiet-launcher.log"
UID_NUM="$(id -u)"

echo "==> Building displaylink-quiet-launcher..."
make -C "$REPO_ROOT" build

echo "==> Installing binary to $INSTALL_BIN..."
mkdir -p "$INSTALL_DIR" "$LAUNCH_AGENTS_DIR" "$LOG_DIR"
install -m 0755 "$REPO_ROOT/build/displaylink-quiet-launcher" "$INSTALL_BIN"

echo "==> Disabling DisplayLink Manager LaunchServices autostart..."
defaults write com.displaylink.DisplayLinkUserAgent AppAutostart -int 0

echo "==> Writing LaunchAgent plist to $PLIST_PATH..."
cat > "$PLIST_PATH" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>$INSTALL_BIN</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <dict>
        <key>SuccessfulExit</key>
        <false/>
    </dict>
    <key>StandardOutPath</key>
    <string>$LOG_PATH</string>
    <key>StandardErrorPath</key>
    <string>$LOG_PATH</string>
</dict>
</plist>
EOF

echo "==> Checking DisplayLink installation and Screen Recording permission..."
set +e
CHECK_OUT="$("$INSTALL_BIN" --check 2>&1)"
CHECK_RC=$?
set -e
echo "$CHECK_OUT"

if echo "$CHECK_OUT" | grep -q "Screen Recording permission:    OK"; then
    echo "==> Loading LaunchAgent ($LABEL)..."
    launchctl bootout "gui/$UID_NUM/$LABEL" 2>/dev/null || true
    launchctl bootstrap "gui/$UID_NUM" "$PLIST_PATH"
    if [ "$CHECK_RC" -eq 0 ]; then
        launchctl kickstart -k "gui/$UID_NUM/$LABEL"
        echo "==> Installed and started $LABEL."
    else
        echo "==> LaunchAgent loaded, but DisplayLink verification reported an issue above."
    fi
else
    echo "==> Screen Recording permission not yet granted; requesting registration..."
    "$INSTALL_BIN" --request-permission
    echo ""
    echo "After toggling it on in System Settings > Privacy & Security > Screen & System Audio Recording, run:"
    echo "  launchctl bootstrap gui/$UID_NUM \"$PLIST_PATH\" 2>/dev/null || true"
    echo "  launchctl kickstart -k gui/$UID_NUM/$LABEL"
fi
