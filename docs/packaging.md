# Packaging: why the helper lives outside the app bundle

The app ships one notarized bundle:

```
Quiet Display Launcher.app/
  Contents/MacOS/QuietDisplayLauncher        SwiftUI settings app
  Contents/Helpers/quiet-display-helper      the helper (plain Mach-O, hardened runtime)
```

On first run (and after every update) the app copies the helper to
`~/Library/Application Support/QuietDisplayLauncher/quiet-display-helper`, removes the quarantine
attribute from the copy, and registers a per-user LaunchAgent
(`~/Library/LaunchAgents/com.arthaxllc.QuietDisplayLauncher.helper.plist`, or a session-only copy
in the support folder when "start at login" is off) that runs the copy.

The copy keeps the Developer ID signature and notarization of the helper inside the app, and it
has the same designated requirement on every update, so the Screen Recording permission survives
updates.

## Why not run the helper from inside the app?

The whole trick depends on Control Center failing to resolve the capturing process in
LaunchServices (`OSStatus -10814`). See the measurement below.

<!-- PACKAGING-EXPERIMENT -->
