# Threat model: the helper and the approved app list

## What we protect

`quiet-display-helper` holds the macOS **Screen Recording** permission. Any process it starts
inherits that permission (macOS treats the helper as the "responsible" process), and its screen
captures do not show the purple Screen Sharing pill. A malicious program that got itself launched
by the helper could record the screen with no visible indicator other than the small privacy dot.

So the helper is treated as a security boundary: it must only ever start

1. DisplayLink Manager (`/Applications/DisplayLink Manager.app`), pinned to DisplayLink's Developer
   ID requirement (identifier `com.displaylink.DisplayLinkUserAgent`, Team ID `73YQY62QM3`), and
2. apps the user explicitly approved in the settings app, each pinned to the code signing
   requirement it had when approved.

## Attacker

Code running as the same macOS user, without admin rights and without the user's password,
that wants to make the helper launch something of its choosing. (An attacker with root or the
user's password can grant itself Screen Recording directly, so they are out of scope.)

## Controls

| Control | Where |
| --- | --- |
| The helper accepts no executable path on its command line or environment. | `app/Helper/main.swift` |
| Mutating requests (`add`, `remove`, `launch`, `restartDisplayLink`, `resetList`, …) are only accepted from a client whose code signature satisfies `identifier "com.arthaxllc.QuietDisplayLauncher" and anchor apple generic and certificate leaf[subject.OU] = <the helper's own Team ID>`, checked from the socket peer's audit token. The socket is `0600` in a `0700` folder and the peer UID must match. | `SocketServer.peerIsTrusted` |
| Adding or resetting the list requires local authentication **shown by the helper itself** (`LAContext`, Touch ID or login password), with the app name and Team ID in the prompt. The helper does not trust the settings app's word that the user approved. | `Supervisor.authenticate` |
| Only apps with an Apple-anchored signature and a Team ID are accepted. Unsigned and ad-hoc apps are rejected. The app's designated requirement (DR) and Team ID are stored. | `CodeSigning.inspectApp` |
| The helper re-inspects the app on `add` and refuses if its DR differs from what the user saw in the approval sheet. | `Supervisor.handle(.add)` |
| Before **every** launch: no symlinks in the path, full static validation (`SecStaticCodeCheckValidity` with `kSecCSStrictValidate`, all architectures, nested code) against the stored DR, and the Team ID must still match. | `CodeSigning.verifyForLaunch` |
| The process is spawned **suspended**, its running code is checked against the DR (`SecCodeCheckValidity` on the pid), and only then resumed; otherwise it is killed. This closes the gap between the file check and `exec`. | `Processes.spawnVerified` |
| The list file is HMAC-SHA256 signed. The 256-bit key and a generation counter live in a login-keychain item created by the helper. A file edited, dropped in or replayed from an older generation is rejected as a whole and shown in the app as "failed verification". | `ApprovedListStore` |
| The helper never shows keychain UI (`SecKeychainSetUserInteractionAllowed(false)`). An item planted by other code is not readable by the helper without a prompt (the keychain partition list only allows code from the creating team), so a planted key reads as an error and the list is rejected rather than trusted. | `ApprovedListStore.readKeyRecord` |
| The helper caches the key after first use. If the keychain key disappears or changes while it runs, the list is rejected. If the key is missing while a list file exists, the list is rejected. | `ApprovedListStore.load` |
| Hardened runtime on the app and the helper (no `DYLD_*` injection, no debugger attach without entitlements). Neither has any entitlements. | `scripts/build-app.sh` |

`tests/run-selftest.sh` checks the list tampering, replay, missing-key, unsigned, ad-hoc,
re-signed, modified-bundle and symlink cases without any UI.

## Known limits (residual risk)

- **Keychain item deleted and replanted before the helper next starts.** Any same-user process can
  delete the key with `security delete-generic-password` (no prompt). If it also deletes the list
  file, the helper starts with an empty list, which only removes approvals. To get an entry
  *trusted*, the attacker would have to plant a key item that the helper can read without a
  prompt; the login keychain's partition list blocks that for code not signed by this Team ID.
  A malicious app signed by the **same** Team ID could do it, so the boundary is only as strong
  as the signing identity.
- **Same-team code.** Anything signed with the same Developer ID team can pass the client check
  and read the key. Keep the signing identity private.
- **What an approved app does is its own business.** Approved apps run with the helper's Screen
  Recording permission and without the pill. Libraries or resources an approved app loads at run
  time are protected only by that app's own signature and hardened-runtime settings.
- **Other permissions.** Approved apps are children of the helper, so macOS asks for Camera,
  Microphone and other permissions on behalf of `quiet-display-helper`, not the app.
- **The tiny purple privacy dot stays.** Hiding it needs a private Apple entitlement; this project
  does not try.
- **Root/admin attackers** and attackers who know the user's password are out of scope.
- **Development builds** signed ad-hoc have no Team ID to pin; the helper then accepts any client
  signed with the app's identifier and logs a warning. Never distribute ad-hoc builds.
