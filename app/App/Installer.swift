import AppKit
import CryptoKit
import Foundation

/// Sets up and removes the helper, its LaunchAgent, and the system preferences the app manages.
///
/// The helper is copied out of the app bundle to ~/Library/Application Support/QuietDisplayLauncher
/// and run from there: a process whose executable lives inside an .app bundle can be resolved by
/// LaunchServices, which brings the purple Screen Sharing pill back (see docs/packaging.md).
enum Installer {
    static var uid: String { String(getuid()) }
    static let defaults = UserDefaults.standard

    static var bundledHelperURL: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/\(QDL.helperExecutableName)")
    }

    @discardableResult
    static func run(_ tool: String, _ args: [String]) -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return (-1, "\(error)") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    static var agentLoaded: Bool {
        run("/bin/launchctl", ["print", "gui/\(uid)/\(QDL.agentLabel)"]).0 == 0
    }

    static var isInstalled: Bool {
        FileManager.default.fileExists(atPath: QDL.installedHelperURL.path)
            && (FileManager.default.fileExists(atPath: QDL.launchAgentURL.path)
                || FileManager.default.fileExists(atPath: QDL.sessionAgentURL.path))
    }

    static var launchAtLogin: Bool {
        FileManager.default.fileExists(atPath: QDL.launchAgentURL.path)
    }

    private static func sha256(_ url: URL) -> Data? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        return Data(SHA256.hash(data: d))
    }

    private static func agentPlist() -> Data {
        let dict: [String: Any] = [
            "Label": QDL.agentLabel,
            "ProgramArguments": [QDL.installedHelperURL.path],
            "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false],
            "ProcessType": "Interactive",
            "StandardOutPath": QDL.logURL.path,
            "StandardErrorPath": QDL.logURL.path,
        ]
        return try! PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
    }

    /// Idempotent first-run / update setup. Returns a human-readable error, or nil.
    static func ensureInstalled(defaultLaunchAtLogin: Bool = true) -> String? {
        let fm = FileManager.default
        removeLegacyInstall()
        do {
            try fm.createDirectory(at: QDL.supportDirectory, withIntermediateDirectories: true)
            chmod(QDL.supportDirectory.path, 0o700)
            try fm.createDirectory(at: QDL.logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.createDirectory(at: QDL.launchAgentURL.deletingLastPathComponent(), withIntermediateDirectories: true)

            guard fm.fileExists(atPath: bundledHelperURL.path) else {
                return "The helper is missing from the app bundle. Re-download the app."
            }
            let needsCopy = sha256(bundledHelperURL) != sha256(QDL.installedHelperURL)
            let firstInstall = !isInstalled
            if needsCopy {
                if agentLoaded { bootoutAndWait() }
                let tmp = QDL.supportDirectory.appendingPathComponent(".helper.new")
                try? fm.removeItem(at: tmp)
                try fm.copyItem(at: bundledHelperURL, to: tmp)
                removexattr(tmp.path, "com.apple.quarantine", 0)
                chmod(tmp.path, 0o755)
                _ = try fm.replaceItemAt(QDL.installedHelperURL, withItemAt: tmp)
            }

            let wantLogin = firstInstall ? defaultLaunchAtLogin : launchAtLogin
            try writeAgentPlist(launchAtLogin: wantLogin)

            if firstInstall || defaults.object(forKey: "savedDisplayLinkAutostart") == nil {
                // DisplayLink must not start itself at login (that instance would show the pill).
                let current = CFPreferencesCopyAppValue("AppAutostart" as CFString,
                                                        QDL.displayLinkBundleID as CFString)
                defaults.set((current as? NSNumber)?.intValue ?? 1, forKey: "savedDisplayLinkAutostart")
            }
            CFPreferencesSetAppValue("AppAutostart" as CFString, 0 as CFNumber, QDL.displayLinkBundleID as CFString)
            CFPreferencesAppSynchronize(QDL.displayLinkBundleID as CFString)

            if !agentLoaded {
                let plist = wantLogin ? QDL.launchAgentURL : QDL.sessionAgentURL
                var (rc, out) = run("/bin/launchctl", ["bootstrap", "gui/\(uid)", plist.path])
                var attempts = 0
                while rc != 0 && !agentLoaded && attempts < 10 {
                    attempts += 1
                    usleep(500_000)   // launchd may still be tearing down the previous instance
                    (rc, out) = run("/bin/launchctl", ["bootstrap", "gui/\(uid)", plist.path])
                }
                if rc != 0 && !agentLoaded { return "launchctl bootstrap failed: \(out)" }
            }
            return nil
        } catch {
            return "Setup failed: \(error.localizedDescription)"
        }
    }

    /// `launchctl bootout` returns before launchd has fully removed the job; wait for it.
    static func bootoutAndWait() {
        run("/bin/launchctl", ["bootout", "gui/\(uid)/\(QDL.agentLabel)"])
        var tries = 0
        while agentLoaded && tries < 40 { usleep(250_000); tries += 1 }
    }

    static func writeAgentPlist(launchAtLogin: Bool) throws {
        let data = agentPlist()
        if launchAtLogin {
            try data.write(to: QDL.launchAgentURL, options: .atomic)
            try? FileManager.default.removeItem(at: QDL.sessionAgentURL)
        } else {
            try data.write(to: QDL.sessionAgentURL, options: .atomic)
            try? FileManager.default.removeItem(at: QDL.launchAgentURL)
        }
    }

    static func setLaunchAtLogin(_ on: Bool) -> String? {
        do { try writeAgentPlist(launchAtLogin: on); return nil }
        catch { return error.localizedDescription }
    }

    static func restartHelper() {
        if agentLoaded {
            run("/bin/launchctl", ["kickstart", "-k", "gui/\(uid)/\(QDL.agentLabel)"])
        } else {
            _ = ensureInstalled()
        }
    }

    /// Removes the 0.x command-line install (different label and folder).
    static func removeLegacyInstall() {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let plist = home.appendingPathComponent("Library/LaunchAgents/\(QDL.legacyAgentLabel).plist")
        let dir = home.appendingPathComponent("Library/Application Support/\(QDL.legacySupportFolder)")
        if fm.fileExists(atPath: plist.path) || run("/bin/launchctl", ["print", "gui/\(uid)/\(QDL.legacyAgentLabel)"]).0 == 0 {
            run("/bin/launchctl", ["bootout", "gui/\(uid)/\(QDL.legacyAgentLabel)"])
            try? fm.removeItem(at: plist)
        }
        if fm.fileExists(atPath: dir.path) { try? fm.removeItem(at: dir) }
    }

    // MARK: Control Center Screen Mirroring icon

    static let ccDomain = "com.apple.controlcenter" as CFString

    static var screenMirroringHidden: Bool {
        let v = CFPreferencesCopyValue("ScreenMirroring" as CFString, ccDomain,
                                       kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
        return (v as? NSNumber)?.intValue == 8
    }

    static func setScreenMirroringHidden(_ hide: Bool) {
        let key = "ScreenMirroring" as CFString
        let visKey = "NSStatusItem Visible ScreenMirroring" as CFString
        if hide {
            if !screenMirroringHidden {
                let cur = CFPreferencesCopyValue(key, ccDomain, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
                defaults.set((cur as? NSNumber)?.intValue ?? 0, forKey: "savedScreenMirroring")
            }
            CFPreferencesSetValue(key, 8 as CFNumber, ccDomain, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
            CFPreferencesSetValue(visKey, kCFBooleanFalse, ccDomain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        } else {
            let saved = defaults.integer(forKey: "savedScreenMirroring")
            // 0 = key was absent before; 8 would hide again, so fall back to "Show When Active" (18).
            let restore: CFNumber? = (saved == 0 || saved == 8) ? 18 as CFNumber : saved as CFNumber
            CFPreferencesSetValue(key, restore, ccDomain, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
            CFPreferencesSetValue(visKey, nil, ccDomain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            defaults.removeObject(forKey: "savedScreenMirroring")
        }
        CFPreferencesSynchronize(ccDomain, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
        CFPreferencesSynchronize(ccDomain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        run("/usr/bin/killall", ["ControlCenter"])
    }

    // MARK: Uninstall

    /// Stops and removes everything the app installed and restores the settings it changed.
    static func uninstall() -> [String] {
        var notes: [String] = []
        let fm = FileManager.default
        _ = try? HelperClient.send(HelperRequest(command: .prepareUninstall), timeout: 15)
        run("/bin/launchctl", ["bootout", "gui/\(uid)/\(QDL.agentLabel)"])
        for url in [QDL.launchAgentURL, QDL.supportDirectory, QDL.logURL] {
            if fm.fileExists(atPath: url.path) { try? fm.removeItem(at: url) }
        }
        removeLegacyInstall()

        let autostart = defaults.object(forKey: "savedDisplayLinkAutostart") as? Int ?? 1
        CFPreferencesSetAppValue("AppAutostart" as CFString, autostart as CFNumber, QDL.displayLinkBundleID as CFString)
        CFPreferencesAppSynchronize(QDL.displayLinkBundleID as CFString)
        defaults.removeObject(forKey: "savedDisplayLinkAutostart")
        notes.append("Restored DisplayLink Manager's own start-at-login setting.")

        if screenMirroringHidden {
            setScreenMirroringHidden(false)
            notes.append("Restored the Control Center Screen Mirroring icon.")
        }
        defaults.removePersistentDomain(forName: QDL.appBundleID)
        let (rc, _) = run("/usr/bin/tccutil", ["reset", "ScreenCapture", QDL.helperIdentifier])
        notes.append(rc == 0
            ? "Removed the helper's Screen Recording permission."
            : "Remove “\(QDL.helperExecutableName)” from System Settings › Privacy & Security › Screen & System Audio Recording if it is still listed.")
        if fm.fileExists(atPath: QDL.displayLinkAppPath) {
            NSWorkspace.shared.open(URL(fileURLWithPath: QDL.displayLinkAppPath))
            notes.append("Started DisplayLink Manager normally (macOS will show its Screen Sharing indicator again).")
        }
        return notes
    }
}
