import AppKit
import SwiftUI

extension Notification.Name {
    static let reviewAppRequest = Notification.Name("QDLReviewApp")
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Apps dropped on the Dock icon or opened with the app go to the same approval sheet as Add App….
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.pathExtension == "app" {
            NotificationCenter.default.post(name: .reviewAppRequest, object: url)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !UserDefaults.standard.bool(forKey: "showMenuBarItem")
    }
}

@main
struct QuietDisplayLauncherApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = AppModel()
    @AppStorage("showMenuBarItem") private var showMenuBarItem = false

    var body: some Scene {
        Window(QDL.appName, id: "main") {
            SettingsView()
                .environmentObject(model)
                .onAppear { model.setupIfNeeded() }
        }
        .windowResizability(.contentSize)

        MenuBarExtra(isInserted: $showMenuBarItem) {
            MenuBarContent().environmentObject(model)
        } label: {
            Image(systemName: "display")
        }
    }
}

struct MenuBarContent: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(model.status.map { displayLinkLine($0.displayLink) } ?? "Helper not running")
        Divider()
        Button("Restart DisplayLink Quietly") { model.restartDisplayLink() }
        Button("Open \(QDL.appName)…") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        Divider()
        Link("Website", destination: URL(string: "https://arthax.net/quiet-display-launcher.html")!)
        Link("Check for updates on GitHub", destination: URL(string: "https://github.com/arthaxllc/displaylink-quiet-launcher/releases/latest")!)
        Divider()
        Button("Quit") { NSApp.terminate(nil) }
    }
}

func displayLinkLine(_ d: DisplayLinkStatus) -> String {
    switch d.state {
    case .notInstalled: return "DisplayLink Manager is not installed"
    case .signatureInvalid: return "DisplayLink Manager failed its signature check"
    case .stopped: return "DisplayLink Manager is not running"
    case .waitingForPermission: return "Waiting for Screen Recording permission"
    case .runningQuietly: return "DisplayLink Manager is running quietly"
    case .runningOutside: return "DisplayLink Manager was opened outside the quiet launcher"
    }
}

struct StatusRow: View {
    let title: String
    let value: String
    let good: Bool?
    var body: some View {
        HStack {
            Text(title)
            Spacer()
            if let good {
                Image(systemName: good ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(good ? .green : .orange)
            }
            Text(value).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @AppStorage("showMenuBarItem") private var showMenuBarItem = false
    @State private var confirmUninstall = false

    var body: some View {
        Form {
            if let err = model.setupError {
                Section { Label(err, systemImage: "xmark.octagon.fill").foregroundStyle(.red) }
            }
            statusSection
            optionsSection
            approvedSection
            Section {
                HStack {
                    Button("Show Log") { model.revealLog() }
                    Button("Restart Helper") { model.restartHelper() }
                    Spacer()
                    Button("Uninstall…", role: .destructive) { confirmUninstall = true }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Version \(QDL.version)")
                        .font(.footnote).foregroundStyle(.secondary)
                    HStack(spacing: 12) {
                        Link("Website", destination: URL(string: "https://arthax.net/quiet-display-launcher.html")!)
                        Link("Check for updates on GitHub", destination: URL(string: "https://github.com/arthaxllc/displaylink-quiet-launcher/releases/latest")!)
                    }
                    .font(.footnote)
                    Text("Not affiliated with Synaptics or DisplayLink.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 560)
        .frame(minHeight: 620)
        .overlay(alignment: .bottom) { banner }
        .sheet(item: $model.pendingApproval) { d in ApprovalSheet(details: d) }
        .onReceive(NotificationCenter.default.publisher(for: .reviewAppRequest)) { note in
            if let url = note.object as? URL { model.review(url) }
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            guard let p = providers.first else { return false }
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                if let url, url.pathExtension == "app" {
                    DispatchQueue.main.async { model.review(url) }
                }
            }
            return true
        }
        .confirmationDialog("Uninstall \(QDL.appName)?", isPresented: $confirmUninstall) {
            Button("Uninstall and Move App to Trash", role: .destructive) { model.uninstall(moveToTrash: true) }
            Button("Uninstall, Keep App", role: .destructive) { model.uninstall(moveToTrash: false) }
        } message: {
            Text("This stops the helper, removes its LaunchAgent, approved app list and log, restores DisplayLink Manager's own start-at-login setting and the Screen Mirroring icon, and starts DisplayLink Manager normally.")
        }
    }

    @ViewBuilder var banner: some View {
        if let text = model.busy ?? model.message {
            HStack {
                if model.busy != nil { ProgressView().controlSize(.small) }
                Text(text).font(.callout)
                if model.busy == nil {
                    Button { model.message = nil } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
                }
            }
            .padding(10)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
            .padding()
        }
    }

    var statusSection: some View {
        Section("Status") {
            if let s = model.status {
                StatusRow(title: "Helper", value: "Running (v\(s.helperVersion), pid \(s.helperPID))", good: true)
                StatusRow(title: "Screen Recording permission",
                          value: s.screenRecordingGranted ? "Granted" : "Not granted", good: s.screenRecordingGranted)
                if !s.screenRecordingGranted {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Turn on “\(QDL.helperExecutableName)” in System Settings › Privacy & Security › Screen & System Audio Recording. DisplayLink starts automatically once it is on.")
                            .font(.callout).foregroundStyle(.secondary)
                        Button("Open Screen Recording Settings") { model.openScreenRecordingSettings() }
                    }
                }
                StatusRow(title: "DisplayLink Manager", value: displayLinkLine(s.displayLink),
                          good: s.displayLink.state == .runningQuietly)
                if s.displayLink.state == .runningQuietly && s.displayLinkMayNeedRestart == true {
                    Label("Screen Recording was just turned on. If your DisplayLink display stays dark, click Restart DisplayLink Quietly.",
                          systemImage: "info.circle")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if s.displayLink.state == .runningOutside {
                    Text("It will show the purple Screen Sharing indicator. Use Restart DisplayLink Quietly to relaunch it through the helper.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if let p = s.displayLink.problem, s.displayLink.state != .runningQuietly {
                    Text(p).font(.callout).foregroundStyle(.orange)
                }
                Button("Restart DisplayLink Quietly") { model.restartDisplayLink() }
                    .disabled(s.displayLink.state == .notInstalled)
                if s.screenRecordingGranted {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Display stays dark? macOS can report the permission as granted before it is. Check that “\(QDL.helperExecutableName)” is on, then restart DisplayLink.")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("Check…") { model.openScreenRecordingSettings() }.controlSize(.small)
                    }
                }
            } else {
                StatusRow(title: "Helper", value: model.helperError ?? "Starting…", good: false)
                Button("Start Helper") { model.restartHelper() }
            }
        }
    }

    var optionsSection: some View {
        Section("Options") {
            Toggle("Start DisplayLink quietly at login", isOn: Binding(
                get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
            Toggle("Show \(QDL.appName) in the menu bar", isOn: $showMenuBarItem)
        }
    }

    var approvedSection: some View {
        Section {
            if let s = model.status {
                if !s.listTrusted {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("The approved app list failed verification and is being ignored: \(s.listState).",
                              systemImage: "lock.trianglebadge.exclamationmark")
                            .foregroundStyle(.red)
                        Button("Reset List…") { model.resetList() }
                    }
                }
                ForEach(s.entries) { e in EntryRow(e: e) }
                if let r = s.lastRefusal {
                    Label("Last refused launch: \(r)", systemImage: "hand.raised.fill")
                        .font(.callout).foregroundStyle(.orange)
                }
            }
            Button("Add App…") { model.chooseApp() }
                .disabled(model.status == nil || model.status?.listTrusted == false)
        } header: {
            Text("Approved apps")
        } footer: {
            Text("Apps here are launched by the helper and use its Screen Recording permission without the purple Screen Sharing indicator. Each app's code signature is checked against the approved signing requirement before every launch.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

struct EntryRow: View {
    @EnvironmentObject var model: AppModel
    let e: EntryStatus
    var body: some View {
        HStack(alignment: .top) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: e.entry.path))
                .resizable().frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(e.entry.name).fontWeight(.medium)
                    if e.builtIn { Text("Built-in").font(.caption).foregroundStyle(.secondary) }
                    if !e.runningPIDs.isEmpty { Text("Running").font(.caption).foregroundStyle(.green) }
                }
                Text("\(e.entry.bundleID) · Team ID \(e.entry.teamID)").font(.caption).foregroundStyle(.secondary)
                if !e.signatureOK {
                    Label(e.problem ?? "Signature check failed", systemImage: "xmark.seal.fill")
                        .font(.caption).foregroundStyle(.red)
                }
            }
            Spacer()
            if !e.builtIn {
                Button("Launch") { model.launch(e) }.disabled(!e.signatureOK)
                Button { model.remove(e) } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless).help("Remove from the approved list")
            }
        }
    }
}

struct ApprovalSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let details: SigningDetails

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: details.path)).resizable().frame(width: 48, height: 48)
                VStack(alignment: .leading) {
                    Text("Approve “\(details.name)”?").font(.title3).bold()
                    Text("It will be able to record the screen without the purple Screen Sharing indicator.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 6) {
                GridRow { Text("Path").foregroundStyle(.secondary); Text(details.path).textSelection(.enabled) }
                GridRow { Text("Bundle ID").foregroundStyle(.secondary); Text(details.bundleID).textSelection(.enabled) }
                GridRow { Text("Team ID").foregroundStyle(.secondary); Text(details.teamID).bold().textSelection(.enabled) }
                GridRow { Text("Signed by").foregroundStyle(.secondary); Text(details.signingAuthority).textSelection(.enabled) }
                GridRow {
                    Text("Requirement").foregroundStyle(.secondary)
                    Text(details.designatedRequirement).font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled).lineLimit(6)
                }
            }
            Text("Only approve apps you trust. macOS will ask for your password or Touch ID to confirm. If the app's signature ever stops matching, it will be refused.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { model.pendingApproval = nil; dismiss() }.keyboardShortcut(.cancelAction)
                Button("Approve…") { model.approve(details) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520)
    }
}

extension SigningDetails: Identifiable { var id: String { path } }
