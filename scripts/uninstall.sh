#!/usr/bin/env bash
set -euo pipefail

LABEL="com.arthaxllc.displaylink-quiet-launcher"
INSTALL_DIR="$HOME/Library/Application Support/DisplayLinkQuietLauncher"
PLIST_PATH="$HOME/Library/LaunchAgents/$LABEL.plist"
UID_NUM="$(id -u)"

echo "==> Stopping and unloading LaunchAgent ($LABEL)..."
launchctl bootout "gui/$UID_NUM/$LABEL" 2>/dev/null || true

if [ -f "$PLIST_PATH" ]; then
    echo "==> Removing $PLIST_PATH..."
    rm -f "$PLIST_PATH"
fi

if [ -d "$INSTALL_DIR" ]; then
    echo "==> Removing $INSTALL_DIR..."
    rm -rf "$INSTALL_DIR"
fi

echo "==> Uninstall complete."
echo "If you want DisplayLink Manager to launch automatically at login again, run:"
echo "  defaults write com.displaylink.DisplayLinkUserAgent AppAutostart 1"
echo ""
echo "If you want to restore Control Center's Screen Mirroring menu bar icon, run:"
echo "  defaults -currentHost write com.apple.controlcenter ScreenMirroring -int 18 && killall ControlCenter"
echo "(Or set System Settings > Control Center > Screen Mirroring to \"Show When Active\" / \"Always Show in Menu Bar\".)"
