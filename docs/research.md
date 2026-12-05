# macOS Screen-Sharing Indicator Research (macOS 27.2.1)

> Historical research notes from version 0.x (the command-line `displaylink-quiet-launcher`). The mechanism is unchanged in 1.0; the launcher is now `quiet-display-helper`, installed and managed by the app. See [packaging.md](packaging.md) for the 1.0 layout.

This document records the investigation behind `displaylink-quiet-launcher`, including supported routes checked, macOS 27.2.1 binary findings, why the `screen -dmS` workaround worked, why a dedicated launcher is cleaner and safer, and real-hardware verification with an Elgato Prompter DisplayLink display.

## 1. Problem Statement

On Apple Silicon Macs, there is no public DriverKit framebuffer or virtual display output API that allows third-party USB display adapters (DisplayLink) to receive display frames directly from WindowServer. As a result, DisplayLink Manager (`DisplayLinkUserAgent`) creates a `CGVirtualDisplay` and captures it continuously using ScreenCaptureKit / display stream APIs.

Real-hardware testing revealed that this triggers **two** persistent purple menu bar pills for the entire time a DisplayLink monitor is connected:
1. **Screen Sharing pill (screen + person icon):** `DisplayLink Manager is sharing your screen` / `Stop Sharing`, triggered by ScreenCaptureKit capture attribution.
2. **Screen Mirroring pill (two overlapping rectangles):** triggered by Control Center whenever DisplayLink's `CGVirtualDisplay` is active.

## 2. Supported Routes Checked

Before building a workaround, all Apple-supported configuration paths were checked on macOS 27.2.1 (SIP enabled):

1. **System Settings / Control Center:**
   - **Screen Sharing pill:** No user-facing toggle exists to hide or collapse the screen-sharing menu bar indicator.
   - **Screen Mirroring pill:** Apple *does* provide a native setting: **System Settings > Control Center > Screen Mirroring -> "Don't Show in Menu Bar"**, backed by:
     ```bash
     defaults -currentHost write com.apple.controlcenter ScreenMirroring -int 8
     defaults write com.apple.controlcenter "NSStatusItem Visible ScreenMirroring" -bool false
     killall ControlCenter
     ```
2. **`/usr/bin/system-override`:**
   Inspected on macOS 27.2.1. Only supports camera-related overrides:
   - `suppress-sw-camera-indication-on-external-displays`
   - `legacy-camera-plugins-without-sw-camera-indication`
   There is no screen-capture or display-sharing override.
3. **MDM / PPPC (`PrivacyPreferencesPolicyControl`):**
   MDM profiles can pre-approve or deny TCC permissions (or allow standard users to approve Screen Recording), but cannot suppress the screen-sharing menu bar indicator.
4. **DisplayLink Manager settings:**
   DisplayLink Manager has no option to avoid the indicator because it cannot bypass ScreenCaptureKit on Apple Silicon.

## 3. macOS 27.2.1 Binary Findings

Inspection of system daemons, preferences, and logs on macOS 27.2.1 (SIP enabled) revealed three distinct indicator pipelines:

### Pipeline A: Purple Screen-Sharing Pill (`ControlCenter` `audiovideo` / `contentSharing`)
- When a process starts an `SCStream`, `/usr/libexec/replayd` resolves the responsible/attributing process for the capture session and publishes a content-sharing stream update (`com.apple.controlcenter:contentSharing`).
- `ControlCenter` (`com.apple.controlcenter:audiovideo`) receives the attributed bundle/process identifier and attempts to resolve its localized display name and app metadata via LaunchServices.
- If the attributed process is a standalone CLI binary that is **not** inside a LaunchServices-registered `.app` bundle, LaunchServices returns `OSStatus error -10814` (`kLSApplicationNotFoundErr`):
  ```
  ControlCenter [com.apple.controlcenter:audiovideo] Unable to get localized name for displaylink-quiet-launcher-test. The operation couldn’t be completed. (OSStatus error -10814.)
  ```
- When LaunchServices lookup fails with `-10814`, `ControlCenter` (and `MenuBarAgent` / content-sharing menu bar item) **does not render the purple Screen Sharing pill**.

### Pipeline B: Purple Screen-Mirroring Pill (`ControlCenter` `ScreenMirroring`)
- Whenever DisplayLink's `CGVirtualDisplay` is active, `ControlCenter` displays the purple Screen Mirroring menu bar pill (two overlapping rectangles).
- Setting `com.apple.controlcenter` `ScreenMirroring` to `8` (and `"NSStatusItem Visible ScreenMirroring"` to `false`) and restarting `ControlCenter` natively suppresses this pill — the same preference written by **System Settings > Control Center > Screen Mirroring -> "Don't Show in Menu Bar"**.
- The app applies this preference by default and has a switch to turn it back off.

### Pipeline C: Tiny 4px Purple Privacy Dot (`replayd` -> `systemstatusd` -> `ControlCenter` `sensor-indicators`)
- Independently of LaunchServices, `/usr/libexec/replayd` (`SCMediaAttributionManager`) publishes an active screen-capture attribution (`scr:<name>`) to `STMediaStatusDomainPublisher` (`systemstatusd`).
- `ControlCenter`'s `SensorIndicatorsController` (`com.apple.controlcenter:sensor-indicators`) renders the tiny 4px purple dot to the right of the menu bar clock whenever `systemstatusd` reports an active `scr` attribution.
- `replayd` only skips publishing to `STMediaStatusDomainPublisher` if the capturing client holds Apple's private entitlement:
  ```
  com.apple.private.screencapturekit.suppress-screen-indicator
  ```
- Private Apple entitlements require an Apple-signed provisioning profile or disabling SIP/AMFI, so keeping SIP enabled means the tiny 4px purple dot remains visible.

## 4. Why `screen -dmS` Worked — and Why a Dedicated Launcher Is Better

A known community workaround is launching `DisplayLinkUserAgent` inside a detached GNU `screen` session (`screen -dmS dl "/Applications/DisplayLink Manager.app/Contents/MacOS/DisplayLinkUserAgent"`):

- **Why it worked:** `screen -dmS` forks, detaches from the parent terminal (reparenting to `launchd` PID 1), calls `setsid()` to become a session leader, and stays alive as the parent of `DisplayLinkUserAgent`. Because `/usr/bin/screen` is a standalone CLI binary not registered in LaunchServices, `replayd` attributes the capture to `screen` and `ControlCenter` hits `-10814`.
- **Why `Terminal + screen` is problematic:**
  1. **Over-broad TCC grant:** Granting Screen Recording permission to `/usr/bin/screen` (or `Terminal.app`) grants Screen Recording access to *anything* run inside `screen` or Terminal.
  2. **UX friction:** Automating via Terminal.app flashes a Terminal window on login and leaves a stray detached `screen` session around.
  3. **No target verification:** `screen` will happily execute any binary or symlink passed to it.
  4. **Lifecycle management:** `screen` does not cleanly integrate with `launchd` `KeepAlive` supervision or signal forwarding without extra glue.

The 0.x `displaylink-quiet-launcher` (a ~300-line C binary, now replaced by `quiet-display-helper`) isolated the exact minimal mechanism:
- Runs directly under a user `LaunchAgent` (`ppid == 1`, session leader) with no Terminal window and no `screen` dependency.
- Scopes the Screen Recording TCC grant exclusively to `displaylink-quiet-launcher`.
- Hardcodes `/Applications/DisplayLink Manager.app/Contents/MacOS/DisplayLinkUserAgent`, rejects symlinks, and enforces DisplayLink's Apple Developer ID code signature (`com.displaylink.DisplayLinkUserAgent`, Team ID `73YQY62QM3`) via `Security.framework`.

## 5. Automated Verification on macOS 27.2.1

In version 0.x, `make test` validated the LaunchServices `-10814` mechanism end-to-end without requiring physical hardware attached, using a test-only build (`-DALLOW_TEST_TARGET`, compiled out of the production binary):

1. Compiles and ad-hoc signs a temporary LaunchServices-registered `SCStream` `.app` bundle (`TestCaptureProbe.app`) and registers it with `lsregister -f`.
2. Launches `TestCaptureProbe` under `displaylink-quiet-launcher-test --daemonize` (reparenting to PID 1 as a session leader, mirroring `launchd`).
3. Confirms live ScreenCaptureKit frames are captured (`CAPTURED_FRAMES=44` in ~4s).
4. Queries macOS unified logs and asserts `ControlCenter` (`com.apple.controlcenter:audiovideo`) logs `Unable to get localized name for displaylink-quiet-launcher-test` with `OSStatus error -10814`.
5. Unregisters `TestCaptureProbe.app` (`lsregister -u`) and removes all temporary files.

## 6. Real-Hardware Verification (Elgato Prompter on macOS 27.2.1)

Verified on **an M4 Pro Mac (macOS 27.2.1, SIP enabled)** with a physical **Elgato Prompter** DisplayLink display running at **1024×600 @ 60 Hz**:

1. **Two purple pills identified:** With DisplayLink Manager running normally, macOS displayed both the **Screen Sharing** pill (screen + person icon) and the **Screen Mirroring** pill (two overlapping rectangles, triggered by DisplayLink's `CGVirtualDisplay`).
2. **Screen Sharing pill eliminated:** Under `displaylink-quiet-launcher`, `ControlCenter` logged `OSStatus error -10814` and screenshots confirmed the purple Screen Sharing pill disappeared while DisplayLink's own menu bar icon continued working normally.
3. **Screen Mirroring pill eliminated:** Applying Apple's Control Center preference (`defaults -currentHost write com.apple.controlcenter ScreenMirroring -int 8`, `defaults write com.apple.controlcenter "NSStatusItem Visible ScreenMirroring" -bool false`, `killall ControlCenter`) eliminated the purple Screen Mirroring pill.
4. **Combined result:** With both applied, **both purple pills are 100% gone** while Elgato Prompter remains online at 1024×600 @ 60 Hz and DisplayLink's own icon works normally.
5. **Other apps unaffected:** Starting screen capture in another app while DisplayLink was active immediately displayed the purple Screen Sharing pill for that app.
6. **Remaining indicator:** Only the tiny 4px purple privacy dot to the right of the clock remains (requires Apple's private entitlement `com.apple.private.screencapturekit.suppress-screen-indicator` / SIP disabled).
