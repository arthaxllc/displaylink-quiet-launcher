# Quiet Display Launcher

A small macOS app that starts **DisplayLink Manager** so that macOS does not show the big purple
**Screen Sharing** pill (“DisplayLink Manager is sharing your screen”) the whole time a DisplayLink
display is connected, and that can hide Control Center's **Screen Mirroring** icon. SIP stays on,
DisplayLink Manager is not modified, and every other app that records the screen still shows the
pill as usual.

> Quiet Display Launcher is an independent project. It is not affiliated with, endorsed by or
> sponsored by Synaptics Incorporated. DisplayLink is a trademark of Synaptics Incorporated.

## Install

1. Download `QuietDisplayLauncher-<version>.dmg` from the repository's **Releases** page.
2. Open it and drag **Quiet Display Launcher** to **Applications**.
3. Open **Quiet Display Launcher** from Applications. On first run it sets up its background helper
   by itself (no Terminal needed). macOS will say that a background item was added.
4. Allow **Screen Recording** for `quiet-display-helper`: when macOS asks, click **Open System
   Settings** (or use **Check…** / **Open Screen Recording Settings** in the app) and turn
   `quiet-display-helper` on under **Privacy & Security › Screen & System Audio Recording**.
   macOS asks for an administrator password for this change.
5. Click **Restart DisplayLink Quietly** in the app. Your DisplayLink display comes up, with no
   purple Screen Sharing pill.
6. DisplayLink Manager 17 shows its own setup wizard. Its step 2 (Screen Recording) completes
   through the helper. For step 3, turn on **DisplayLink Manager** under **System Settings ›
   General › Login Items & Extensions › App Background Activity** (administrator password again).
   Until then, clicking DisplayLink's menu bar icon reopens the wizard instead of its menu.
   Quiet Display Launcher already stops DisplayLink from starting itself at login, so this does
   not bring the pill back.
7. Done. From now on DisplayLink Manager starts quietly at every login.

Requirements: macOS 13 or later (Apple silicon or Intel) and
[DisplayLink Manager](https://www.synaptics.com/products/displaylink-graphics/downloads/macos)
installed in `/Applications`. The app is signed with a Developer ID and notarized by Apple.

Project website: [arthax.net](https://arthax.net/). To check for a newer version, visit [GitHub Releases](https://github.com/arthaxllc/displaylink-quiet-launcher/releases/latest).

### Uninstall

Open the app, click **Uninstall…**, and choose **Uninstall and Move App to Trash**. This stops
the helper, removes its LaunchAgent, approved-app list, keychain key and log, turns DisplayLink
Manager's own start-at-login back on, restores the Screen Mirroring icon if the app hid it, and
starts DisplayLink Manager normally.

Manual uninstall (if the app is already gone):

```sh
launchctl bootout gui/$(id -u)/com.arthaxllc.QuietDisplayLauncher.helper
rm -f ~/Library/LaunchAgents/com.arthaxllc.QuietDisplayLauncher.helper.plist
rm -rf ~/Library/Application\ Support/QuietDisplayLauncher ~/Library/Logs/QuietDisplayLauncher.log
security delete-generic-password -s com.arthaxllc.QuietDisplayLauncher.approved-apps
defaults write com.displaylink.DisplayLinkUserAgent AppAutostart -int 1
```

Then remove `quiet-display-helper` from **Screen & System Audio Recording**.

## The app

- **Status:** whether the helper runs, whether it has Screen Recording permission, and whether
  DisplayLink Manager runs quietly, is stopped, or was opened some other way (then it shows the
  pill).
- **Restart DisplayLink Quietly:** quits any running DisplayLink Manager and starts it again through
  the helper. If DisplayLink Manager gets opened some other way (Finder, Spotlight, or DisplayLink's
  own services relaunching it after a crash) while the helper is running it, the helper replaces that
  copy within a few seconds (at most three times in five minutes).
- **Start DisplayLink quietly at login** (on by default).
- The app hides the Screen Mirroring icon by default. To show it again, use **System Settings > Menu
  Bar / Control Center > Screen Mirroring**.
- **Menu bar app:** Quiet Display Launcher runs in the macOS menu bar (not in the Dock) with
  status, the restart button, and access to the settings window.
- **Approved apps:** other apps you want launched the same way (for example a screen recorder you
  trust). See below.

DisplayLink Manager keeps its own menu bar icon, menu and settings window.

### Approved apps

Click **Add App…** and choose an app (or drag the app onto the window), and check the sheet: name, path, bundle ID, developer Team ID,
signing certificate and code signing requirement. Click **Approve…**; macOS then asks for Touch ID
or your password (this prompt comes from the helper itself). Approved apps get a **Launch** button.

- Only apps signed with an Apple-issued certificate and a Team ID can be added (no unsigned or
  ad-hoc signed apps).
- The app's code signing requirement is stored, and the helper checks the app against it before
  every launch. A modified or re-signed app is refused, and the refusal is shown in the app.
- The list is signed with a key kept in your login keychain. A list file edited or dropped in by
  anything else is rejected as a whole.
- Approved apps run with the helper's Screen Recording permission and without the pill. Only add
  apps you trust. Quit an app before launching it through Quiet Display Launcher.

Details: [docs/threat-model.md](docs/threat-model.md).

## How it works

DisplayLink Manager drives DisplayLink displays on Apple silicon by capturing a virtual display
with ScreenCaptureKit, which makes macOS show the purple Screen Sharing pill. Control Center only
draws that pill when it can resolve the capturing process's responsible app in LaunchServices.

The app installs `quiet-display-helper`, a plain command-line executable (not an `.app` bundle),
to `~/Library/Application Support/QuietDisplayLauncher/` and runs it as a per-user LaunchAgent.
The helper holds the Screen Recording permission and starts DisplayLink Manager's
`DisplayLinkUserAgent` as its own child. Captures are attributed to the helper, LaunchServices
cannot resolve it (`OSStatus -10814`), and Control Center skips the pill. Any other app that
records the screen is unaffected.

The helper is copied out of the app bundle on purpose: see [docs/packaging.md](docs/packaging.md).
The research behind the approach is in [docs/research.md](docs/research.md).

| Indicator | Result |
| --- | --- |
| Purple Screen Sharing pill for DisplayLink | Hidden |
| Purple Screen Mirroring icon | Hidden by default; control its visibility in System Settings |
| Small purple privacy dot next to the clock | Stays (hiding it needs a private Apple entitlement) |
| Screen Sharing pill for every other app | Stays |

## Troubleshooting

- **The pill is back:** DisplayLink Manager was probably opened from Finder, Spotlight or its own
  login item. Click **Restart DisplayLink Quietly**.
- **“Waiting for Screen Recording permission”:** turn on `quiet-display-helper` in Screen & System
  Audio Recording. DisplayLink starts within a few seconds after that.
- **Logs:** `~/Library/Logs/QuietDisplayLauncher.log` (**Show Log** in the app).

## Building from source

Needs Xcode command line tools (Swift 5.9 or later).

```sh
make build    # build/Quiet Display Launcher.app (universal, ad-hoc signed for local use)
make test     # non-interactive self-test (list signing, tampering, signature checks)
CODESIGN_IDENTITY=auto NOTARY_PROFILE=<notarytool profile> make release   # signed, notarized DMG + ZIP
```

Layout: `app/Shared` (IPC types and constants), `app/Helper` (the helper), `app/App` (SwiftUI
settings app), `scripts/` (build and release), `tests/` (self-test and a small screen-capture test
app used for manual checks).

Version 0.x was a command-line installer (`scripts/install.sh`). Version 1.0 removes that install
automatically on first run.

## License

Quiet Display Launcher is licensed under the [MIT License](LICENSE).
