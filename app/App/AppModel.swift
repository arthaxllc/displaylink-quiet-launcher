import AppKit
import Foundation
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    @Published var status: HelperStatus?
    @Published var helperError: String?
    @Published var setupError: String?
    @Published var busy: String?
    @Published var message: String?
    @Published var pendingApproval: SigningDetails?
    @Published var launchAtLogin = Installer.launchAtLogin
    @Published var screenMirroringHidden = Installer.screenMirroringHidden

    private var timer: Timer?
    private var didSetup = false

    func setupIfNeeded() {
        guard !didSetup else { return }
        didSetup = true
        let firstRun = !Installer.isInstalled
        Task.detached {
            let err = Installer.ensureInstalled()
            await MainActor.run {
                self.setupError = err
                self.launchAtLogin = Installer.launchAtLogin
                if firstRun && err == nil && !UserDefaults.standard.bool(forKey: "didApplyMirroringDefault") {
                    // Hide the Screen Mirroring icon by default on first run (switch can undo it).
                    Installer.setScreenMirroringHidden(true)
                    self.screenMirroringHidden = Installer.screenMirroringHidden
                }
                UserDefaults.standard.set(true, forKey: "didApplyMirroringDefault")
                self.refresh()
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func refresh() {
        Task.detached {
            do {
                let s = try HelperClient.status()
                await MainActor.run { self.status = s; self.helperError = nil }
            } catch {
                await MainActor.run { self.status = nil; self.helperError = error.localizedDescription }
            }
        }
    }

    private func perform(_ label: String, _ req: HelperRequest, timeout: Int = 30,
                         success: String? = nil) {
        busy = label
        message = nil
        Task.detached {
            let result = Result { try HelperClient.send(req, timeout: timeout) }
            await MainActor.run {
                self.busy = nil
                switch result {
                case .success(let r):
                    if let s = r.status { self.status = s }
                    self.message = r.ok ? success : (r.error ?? "The helper refused the request.")
                case .failure(let e):
                    self.message = e.localizedDescription
                }
                self.refresh()
            }
        }
    }

    func restartDisplayLink() {
        perform("Restarting DisplayLink…", HelperRequest(command: .restartDisplayLink),
                success: "DisplayLink Manager restarted quietly.")
    }

    func launch(_ e: EntryStatus) {
        perform("Launching \(e.entry.name)…", HelperRequest(command: .launch, id: e.id),
                success: "\(e.entry.name) launched quietly.")
    }

    func remove(_ e: EntryStatus) {
        perform("Removing…", HelperRequest(command: .remove, id: e.id), success: "Removed \(e.entry.name).")
    }

    func resetList() {
        perform("Waiting for authentication…", HelperRequest(command: .resetList), timeout: 300,
                success: "The approved app list was reset.")
    }

    func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Review"
        panel.message = "Choose an app to launch through \(QDL.appName)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        review(url)
    }

    /// Asks the helper to inspect an app and shows the approval sheet. Nothing is added until the
    /// user clicks Approve… and passes the helper's own authentication prompt.
    func review(_ url: URL) {
        guard status?.listTrusted == true else { message = "Reset the approved app list first."; return }
        busy = "Checking signature…"
        message = nil
        Task.detached {
            let result = Result { try HelperClient.send(HelperRequest(command: .inspect, path: url.path), timeout: 60) }
            await MainActor.run {
                self.busy = nil
                switch result {
                case .success(let r):
                    if let d = r.details { self.pendingApproval = d } else { self.message = r.error ?? "Cannot inspect that app." }
                case .failure(let e): self.message = e.localizedDescription
                }
            }
        }
    }

    func approve(_ d: SigningDetails) {
        pendingApproval = nil
        perform("Waiting for authentication…",
                HelperRequest(command: .add, path: d.path, expectedRequirement: d.designatedRequirement),
                timeout: 300, success: "Approved \(d.name).")
    }

    func setLaunchAtLogin(_ on: Bool) {
        if let err = Installer.setLaunchAtLogin(on) { message = err }
        launchAtLogin = Installer.launchAtLogin
    }

    func setScreenMirroringHidden(_ on: Bool) {
        Installer.setScreenMirroringHidden(on)
        screenMirroringHidden = Installer.screenMirroringHidden
    }

    func restartHelper() {
        busy = "Restarting helper…"
        Task.detached {
            Installer.restartHelper()
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            await MainActor.run { self.busy = nil; self.refresh() }
        }
    }

    func openScreenRecordingSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }

    func revealLog() {
        NSWorkspace.shared.activateFileViewerSelecting([QDL.logURL])
    }

    func uninstall(moveToTrash: Bool) {
        busy = "Uninstalling…"
        timer?.invalidate()
        Task.detached {
            let notes = Installer.uninstall()
            await MainActor.run {
                self.busy = nil
                let alert = NSAlert()
                alert.messageText = "\(QDL.appName) was uninstalled"
                alert.informativeText = notes.joined(separator: "\n")
                    + (moveToTrash ? "\n\nThe app will now move itself to the Trash." : "\n\nYou can now move the app to the Trash.")
                alert.runModal()
                if moveToTrash {
                    NSWorkspace.shared.recycle([Bundle.main.bundleURL]) { _, _ in
                        DispatchQueue.main.async { NSApp.terminate(nil) }
                    }
                } else {
                    NSApp.terminate(nil)
                }
            }
        }
    }
}
