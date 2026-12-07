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
  user. It is needed only for DisplayLink's menu: before it was on, the display already worked
  quietly, but DisplayLink's menu bar icon reopened the wizard instead of its menu and settings.
  After it was on, the Displays and Settings tabs opened normally, still with no pill.
- After DisplayLink was killed (crash test), DisplayLink's own services relaunched a second
  DisplayLinkUserAgent through LaunchServices within a second, outside the helper. The helper now
  replaces such an instance (rate-limited), and the display came back quietly.

## Hardware proof log (Elgato Prompter, macOS 27.2.1, SIP on, DisplayLink Manager 17.1)

| Check | Result |
| --- | --- |
| Notarized DMG, Gatekeeper first-open dialog, first run sets up helper without Terminal | Pass |
| In-place update keeps the helper running, the Screen Recording grant, and the approved list | Pass |
| Prompter at 1024×600 with no Screen Sharing pill; Control Center logs `-10814` for the helper | Pass |
| Screen Mirroring icon hidden by default; users can show it in System Settings | Pass |
| Restart DisplayLink Quietly brings the display up through the helper | Pass |
| DisplayLink crash: restarted by the helper; an outside relaunch is replaced | Pass |
| DisplayLink menu (Displays tab) and Settings tab open while running quietly | Pass (after DisplayLink's own Login Items step) |
| Same capture app opened normally (outside the list) shows the Screen Sharing pill | Pass |
| Approve signed app: sheet with Team ID + requirement, helper's own password prompt, launch as helper child, captures with no pill | Pass |
| Unsigned socket client asking the helper to launch | Refused |
| Approved list edited outside the app | Rejected as a whole, shown in the app |
| Approved app re-signed ad hoc | Shown as "signature no longer matches", launch refused |
| Helper run from inside the app bundle | Not measured |
