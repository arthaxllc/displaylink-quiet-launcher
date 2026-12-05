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
LaunchServices (`OSStatus -10814`). A process whose executable sits inside an `.app` bundle can be
mapped back to that bundle (and launchd treats agents inside a bundle as belonging to the app), which
risks Control Center finding a name and drawing the pill with "Quiet Display Launcher is sharing your
screen". The copied, non-bundle layout is the one that was measured on real hardware:

- Copy in `~/Library/Application Support` (shipping layout): **measured**. With the Elgato Prompter
  running at 1024×600, no Screen Sharing pill; Control Center logged `Unable to get localized name for
  quiet-display-helper … OSStatus error -10814`.
- Helper run directly from `Contents/Helpers` (alternative): **not measured yet**. It needs a separate
  Screen Recording grant (a different path), which needs an administrator password. Run
  `tests/proof/bundle-layout-experiment.sh run`, grant the permission, restart DisplayLink from the
  app, check the menu bar, then `… restore`.

Other notes from the hardware run:

- macOS reported Screen Recording as granted to the helper (`CGPreflightScreenCaptureAccess`) while
  the system TCC record was still denied. The app therefore shows a "Display stays dark?" hint.
- Turning on Screen Recording for the helper in System Settings asks for an administrator password.
- DisplayLink Manager 17 runs its own setup wizard. Its Screen Recording step completes through the
  helper's permission. Its "Allow Background Activity" step (Login Items) must be turned on by the
  user; until then its menu bar icon opens the wizard instead of its menu.
