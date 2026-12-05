# macOS Screen-Sharing Indicator Research (macOS 27.2.1)

This document records the investigation behind `displaylink-quiet-launcher`, including supported routes ruled out, macOS 27.2.1 binary findings, why the `screen -dmS` workaround worked, why a dedicated launcher is cleaner and safer, and what remains to be validated on physical DisplayLink hardware.

## 1. Problem Statement

On Apple Silicon Macs, there is no public DriverKit framebuffer or virtual display output API that allows third-party USB display adapters (DisplayLink) to receive display frames directly from WindowServer. As a result, DisplayLink Manager (`DisplayLinkUserAgent`) creates a virtual display and captures it continuously using ScreenCaptureKit / display stream APIs.

Because macOS treats any active ScreenCaptureKit display stream as screen sharing, ControlCenter displays a persistent, wide purple menu bar pill (`DisplayLink Manager is sharing your screen` / `Stop Sharing`) for the entire time a DisplayLink monitor is connected.

## 2. Supported Routes Checked and Ruled Out

Before building a workaround, all Apple-supported configuration paths were checked on macOS 27.2.1 (SIP enabled):

1. **System Settings / Control Center:**
   No user-facing toggle exists to hide or collapse the screen-sharing menu bar indicator.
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

Inspection of system daemons and logs on macOS 27.2.1 (SIP enabled) revealed two distinct indicator pipelines:

### Pipeline A: Giant Purple Screen-Sharing Pill (`ControlCenter` `audiovideo` / `contentSharing`)
- When a process starts an `SCStream`, `/usr/libexec/replayd` resolves the responsible/attributing process for the capture session and publishes a content-sharing stream update (`com.apple.controlcenter:contentSharing`).
- `ControlCenter` (`com.apple.controlcenter:audiovideo`) receives the attributed bundle/process identifier and attempts to resolve its localized display name and app metadata via LaunchServices.
- If the attributed process is a standalone CLI binary that is **not** inside a LaunchServices-registered `.app` bundle, LaunchServices returns `OSStatus error -10814` (`kLSApplicationNotFoundErr`):
  ```
  ControlCenter [com.apple.controlcenter:audiovideo] Unable to get localized name for displaylink-quiet-launcher-test. The operation couldn’t be completed. (OSStatus error -10814.)
  ```
- When LaunchServices lookup fails with `-10814`, `ControlCenter` (and `MenuBarAgent` / content-sharing menu bar item) **does not render the giant purple screen-sharing pill**.

### Pipeline B: Tiny 4px Purple Privacy Dot (`replayd` -> `systemstatusd` -> `ControlCenter` `sensor-indicators`)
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

`displaylink-quiet-launcher` isolates the exact minimal mechanism into a dedicated, ~300-line C binary:
- Runs directly under a user `LaunchAgent` (`ppid == 1`, session leader) with no Terminal window and no `screen` dependency.
- Scopes the Screen Recording TCC grant exclusively to `displaylink-quiet-launcher`.
- Hardcodes `/Applications/DisplayLink Manager.app/Contents/MacOS/DisplayLinkUserAgent`, rejects symlinks, and enforces DisplayLink's Apple Developer ID code signature (`com.displaylink.DisplayLinkUserAgent`, Team ID `73YQY62QM3`) via `Security.framework`.

## 5. Automated Verification on macOS 27.2.1 (No Physical DisplayLink Hardware)

Because the development machine (Shorty, macOS 27.2.1, SIP enabled) has no DisplayLink hardware attached, `make test` validates the mechanism end-to-end using a test-only build (`-DALLOW_TEST_TARGET`, compiled out of the production binary):

1. Compiles and ad-hoc signs a temporary LaunchServices-registered `SCStream` `.app` bundle (`TestCaptureProbe.app`) and registers it with `lsregister -f`.
2. Launches `TestCaptureProbe` under `displaylink-quiet-launcher-test --daemonize` (reparenting to PID 1 as a session leader, mirroring `launchd`).
3. Confirms live ScreenCaptureKit frames are captured (`CAPTURED_FRAMES=44` in ~4s).
4. Queries macOS unified logs and asserts `ControlCenter` (`com.apple.controlcenter:audiovideo`) logs `Unable to get localized name for displaylink-quiet-launcher-test` with `OSStatus error -10814`.
5. Unregisters `TestCaptureProbe.app` (`lsregister -u`) and removes all temporary files.

## 6. Pending Validation with Physical DisplayLink Hardware

The following items should be verified on a Mac with a physical DisplayLink dock/adapter connected:

1. **First-time TCC grant flow:** Run `./scripts/install.sh`, verify `displaylink-quiet-launcher` appears in *System Settings > Privacy & Security > Screen & System Audio Recording*, toggle it on, and run `launchctl kickstart -k gui/$(id -u)/com.arthaxllc.displaylink-quiet-launcher`.
2. **DisplayLink code signature verification:** Confirm `--check` passes against the installed `/Applications/DisplayLink Manager.app/Contents/MacOS/DisplayLinkUserAgent` (Team ID `73YQY62QM3`, identifier `com.displaylink.DisplayLinkUserAgent`).
3. **Visual menu bar check:** Confirm DisplayLink drives the external monitor normally, the DisplayLink menu bar icon remains functional, the giant purple screen-sharing pill does **not** appear, and the tiny 4px purple dot next to the clock behaves as expected.
4. **Sleep/wake and hot-plug resilience:** Verify DisplayLink reconnects cleanly after display hot-plug and system sleep/wake without triggering the pill or crashing the LaunchAgent.
5. **Other apps unaffected:** Start screen sharing in Zoom/Chrome/OBS while DisplayLink is active and confirm the normal purple screen-sharing pill still appears for those apps.
