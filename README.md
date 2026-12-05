# displaylink-quiet-launcher

A minimal, zero-dependency macOS launcher and LaunchAgent installer that eliminates both persistent purple menu bar pills caused by DisplayLink Manager on macOS — the **Screen Sharing** pill (`is sharing your screen` / `Stop Sharing`) and the **Screen Mirroring** pill (two overlapping rectangles) — without disabling SIP/AMFI, without modifying `DisplayLink Manager.app`, without hiding screen capture indicators for any other app, and without flashing Terminal.app or relying on `screen`.

## How It Works

Because Apple Silicon has no public DriverKit framebuffer/display API, DisplayLink Manager (`DisplayLinkUserAgent`) creates a `CGVirtualDisplay` and captures it via ScreenCaptureKit / display stream APIs. On macOS, that triggers **two** purple menu bar pills:

1. **Screen Sharing pill (screen + person icon):** macOS `replayd` attributes the ScreenCaptureKit stream to the session-leading parent process. When `displaylink-quiet-launcher` — a standalone CLI Mach-O binary (not an `.app` bundle, so not registered in LaunchServices) — runs as a session leader under `launchd` (or via `--daemonize`) and supervises `DisplayLinkUserAgent` as its child:
   - `replayd` attributes the ScreenCaptureKit stream to `displaylink-quiet-launcher`.
   - `ControlCenter` (`com.apple.controlcenter:audiovideo`) looks up `displaylink-quiet-launcher` in LaunchServices, receives `OSStatus error -10814` (`kLSApplicationNotFoundErr`), and **does not render the purple Screen Sharing menu bar pill**.
   - `DisplayLinkUserAgent` continues capturing frames normally and keeps its own menu bar icon.
   - **All other apps** (Zoom, OBS, Chrome, Slack, FaceTime, etc.) remain completely unaffected and immediately show the normal purple Screen Sharing pill when they capture.
2. **Screen Mirroring pill (two overlapping rectangles):** Control Center displays this pill whenever DisplayLink's `CGVirtualDisplay` is active. `install.sh` hides it natively via Apple's Control Center preference (`ScreenMirroring = 8`, `"NSStatusItem Visible ScreenMirroring" = false`, equivalent to **System Settings > Control Center > Screen Mirroring -> Don't Show in Menu Bar**). Pass `--keep-screen-mirroring` to `install.sh` if you prefer to keep that menu bar icon.

## What Is Hidden vs. What Stays

| macOS Indicator | Status | Why |
| --- | --- | --- |
| Purple **Screen Sharing** menu bar pill (screen + person icon / `is sharing your screen`) | **Hidden** (DisplayLink only) | `ControlCenter` cannot resolve the standalone CLI parent in LaunchServices (`OSStatus -10814`). |
| Purple **Screen Mirroring** menu bar pill (two overlapping rectangles) | **Hidden** by default (optional via `--keep-screen-mirroring`) | Native Apple Control Center preference (`ScreenMirroring = 8` / "Don't Show in Menu Bar"). |
| Tiny 4px purple privacy dot to the right of the clock | **Stays** | `/usr/libexec/replayd` (`SCMediaAttributionManager`) only skips publishing to `STMediaStatusDomainPublisher` (`systemstatusd` / `SensorIndicatorsController`) if the client holds Apple's private entitlement `com.apple.private.screencapturekit.suppress-screen-indicator`, which requires disabling SIP/AMFI. |
| Screen-sharing pill for every other app | **Stays** | Only DisplayLink is launched by `displaylink-quiet-launcher`. |

## Verified on Real Hardware

Verified on **Shorty (macOS 27.2.1, SIP enabled)** with a physical **Elgato Prompter** DisplayLink display running at **1024×600 @ 60 Hz**:

- Both purple menu bar pills (Screen Sharing + Screen Mirroring) are 100% gone while Elgato Prompter is online at 1024×600 @ 60 Hz and DisplayLink's own menu bar icon works normally.
- Starting screen capture in another app while DisplayLink is active immediately displays the purple Screen Sharing pill for that app.
- Only the tiny 4px purple privacy dot to the right of the clock remains.

## Security Properties

- **DisplayLink-only in production builds:** The production binary hardcodes `/Applications/DisplayLink Manager.app/Contents/MacOS/DisplayLinkUserAgent` and never accepts an arbitrary executable path via CLI arguments or environment variables.
- **Symlink & code signature validation:** Before executing anything, the launcher checks `lstat()` on both `/Applications/DisplayLink Manager.app` and `DisplayLinkUserAgent` (rejecting symlinks and non-regular files) and verifies the Apple code signature via `Security.framework` against DisplayLink's designated requirement (`com.displaylink.DisplayLinkUserAgent`, Team ID `73YQY62QM3`).
- **SIP / AMFI untouched:** No kernel extensions, no binary patching, no private entitlements, no `sudo` required.
- **Zero third-party dependencies:** Pure C linked only against Apple's `CoreGraphics`, `Security`, and `CoreFoundation` frameworks.

## Installation

Prerequisites:
- macOS with Xcode Command Line Tools (`clang`)
- [DisplayLink Manager](https://www.synaptics.com/products/displaylink-graphics/downloads/macos) installed in `/Applications/DisplayLink Manager.app`

Install (no `sudo` required):

```sh
./scripts/install.sh
```

To keep Control Center's Screen Mirroring menu bar icon instead of hiding it:

```sh
./scripts/install.sh --keep-screen-mirroring
```

What `install.sh` does:
1. Builds a universal (`arm64` + `x86_64`) binary and signs it (uses `CODESIGN_IDENTITY` if set, otherwise ad-hoc `-`).
2. Installs it to `~/Library/Application Support/DisplayLinkQuietLauncher/displaylink-quiet-launcher`.
3. Disables DisplayLink Manager's own LaunchServices autostart (`defaults write com.displaylink.DisplayLinkUserAgent AppAutostart -int 0`).
4. Unless `--keep-screen-mirroring` is passed, hides Control Center's Screen Mirroring menu bar icon (`ScreenMirroring = 8`, `"NSStatusItem Visible ScreenMirroring" = false`, and restarts `ControlCenter`).
5. Installs `~/Library/LaunchAgents/com.arthaxllc.displaylink-quiet-launcher.plist` (`RunAtLoad = true`, `KeepAlive = { SuccessfulExit = false }`, logging to `~/Library/Logs/displaylink-quiet-launcher.log`).
6. Checks Screen Recording permission:
   - If already granted, loads and starts the LaunchAgent immediately.
   - If not yet granted, calls `--request-permission` to register `displaylink-quiet-launcher` in **System Settings > Privacy & Security > Screen & System Audio Recording** and prints the `launchctl` command to start it once you toggle the switch on.

## CLI Reference

```sh
displaylink-quiet-launcher [OPTIONS]
```

| Flag | Behavior |
| --- | --- |
| *(no args)* | Foreground supervisor mode for `launchd`. Verifies Screen Recording permission (exit `2`) and DisplayLink binary/signature (exit `3`), ensures session leadership, spawns `DisplayLinkUserAgent`, forwards `SIGTERM`/`SIGINT`/`SIGHUP`, and exits with child's status. |
| `--daemonize` | Performs the same checks, then forks + `setsid()` before supervising `DisplayLinkUserAgent` (for manual CLI launches outside `launchd`). |
| `--check` | Checks DisplayLink installation/signature and `CGPreflightScreenCaptureAccess()`. Exits `0` only if all checks pass. |
| `--request-permission` | Calls `CGRequestScreenCaptureAccess()`, prints the resolved binary path, and prints next steps. |
| `--version`, `-v` | Prints version and exits `0`. |
| `--help`, `-h` | Prints usage and exits `0`. |

## Building & Testing

```sh
make build   # Build universal binary in build/displaylink-quiet-launcher
make test    # Run unit tests + live macOS ControlCenter integration test
make clean   # Remove build/
```

The live integration test compiles a separate test-only binary (`-DALLOW_TEST_TARGET`, never shipped in production), registers a temporary `SCStream` `.app` bundle with LaunchServices, verifies real frames are captured while `ControlCenter` logs `OSStatus error -10814`, and then unregisters and deletes the temporary `.app`.

## Uninstalling

```sh
./scripts/uninstall.sh
```

This unloads and removes the LaunchAgent plist and `~/Library/Application Support/DisplayLinkQuietLauncher`.

To re-enable DisplayLink Manager's built-in autostart:

```sh
defaults write com.displaylink.DisplayLinkUserAgent AppAutostart 1
```

To restore Control Center's Screen Mirroring menu bar icon:

```sh
defaults -currentHost write com.apple.controlcenter ScreenMirroring -int 18 && killall ControlCenter
```

(Or set **System Settings > Control Center > Screen Mirroring** back to "Show When Active" or "Always Show in Menu Bar".)

## Troubleshooting

- **Exit code 2 (`Screen Recording permission is not granted`):**
  Run `"$HOME/Library/Application Support/DisplayLinkQuietLauncher/displaylink-quiet-launcher" --request-permission`, toggle `displaylink-quiet-launcher` on in **System Settings > Privacy & Security > Screen & System Audio Recording**, and restart the agent:
  ```sh
  launchctl kickstart -k gui/$(id -u)/com.arthaxllc.displaylink-quiet-launcher
  ```
- **Exit code 3 (`DisplayLink verification failed`):**
  Ensure DisplayLink Manager is installed at `/Applications/DisplayLink Manager.app` and has not been modified or replaced by a symlink.
- **Giant purple pill still appears:**
  Check that DisplayLink Manager wasn't launched directly via Spotlight/Finder or its own login item (`pgrep -fl DisplayLinkUserAgent`). Quit it and restart via `launchctl kickstart -k gui/$(id -u)/com.arthaxllc.displaylink-quiet-launcher`.
- **Logs:**
  Check `~/Library/Logs/displaylink-quiet-launcher.log`.

## Technical Research

See [docs/research.md](docs/research.md) for the full macOS 27.2.1 internals analysis (`system-override`, `replayd`, `ControlCenter`, `MenuBarAgent`) and comparison against the `screen -dmS` workaround.
