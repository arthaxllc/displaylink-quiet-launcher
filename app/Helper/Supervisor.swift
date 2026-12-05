import CoreGraphics
import Darwin
import Foundation
import LocalAuthentication

func log(_ message: String) {
    let ts = ISO8601DateFormatter().string(from: Date())
    FileHandle.standardError.write("\(ts) \(QDL.helperExecutableName): \(message)\n".data(using: .utf8)!)
}

/// All mutable state lives on `queue`. Blocking work (local authentication, code validation of
/// large bundles) happens off-queue and hops back.
final class Supervisor {
    let queue = DispatchQueue(label: "supervisor")
    private let store = ApprovedListStore()
    private let selfPath: String

    private var screenRecordingGranted = false
    private var permissionTimer: DispatchSourceTimer?

    private var dlWanted = true
    private var dlPID: pid_t?
    private var dlProblem: String?
    private var dlCrashTimes: [Date] = []
    private var appPIDs: [pid_t: String] = [:]   // pid -> entry id
    private var lastRefusal: String?
    private var grantedLate = false
    private var unsurePolls = 0

    private var dlVerifyCache: (Date, String?)?
    private var validationCache: [String: (Date, Result<Void, Error>)] = [:]
    private var sources: [DispatchSourceProtocol] = []

    init(selfPath: String) {
        self.selfPath = selfPath
    }

    // MARK: Startup

    func start() {
        queue.async { [self] in
            installSignalHandlers()
            // At startup the permission usually exists already; trust preflight here.
            screenRecordingGranted = childPreflight() != 2
            if screenRecordingGranted {
                log("Screen Recording permission granted")
                startDisplayLink(replaceOutside: true)
            } else {
                log("Screen Recording permission missing; asking macOS to register the helper")
                _ = CGRequestScreenCaptureAccess()
                pollPermission()
            }
        }
    }

    private func installSignalHandlers() {
        // SIGCHLD must stay at its default action: ignoring it makes the kernel reap children
        // automatically, and then exits (DisplayLink quitting or crashing) are never noticed.
        for sig in [SIGTERM, SIGINT, SIGHUP, SIGPIPE] { signal(sig, SIG_IGN) }
        signal(SIGCHLD, SIG_DFL)
        let chld = DispatchSource.makeSignalSource(signal: SIGCHLD, queue: queue)
        chld.setEventHandler { [weak self] in self?.reapChildren() }
        // Safety net in case a SIGCHLD is coalesced or missed.
        let sweep = DispatchSource.makeTimerSource(queue: queue)
        sweep.schedule(deadline: .now() + 5, repeating: 5)
        sweep.setEventHandler { [weak self] in
            self?.reapChildren()
            self?.replaceOutsideDisplayLink()
        }
        sweep.resume()
        sources.append(sweep)
        chld.resume()
        sources.append(chld)
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            let s = DispatchSource.makeSignalSource(signal: sig, queue: queue)
            s.setEventHandler { [weak self] in self?.shutdown(signal: sig) }
            s.resume()
            sources.append(s)
        }
    }

    private func shutdown(signal sig: Int32) {
        log("received signal \(sig); stopping DisplayLink and exiting")
        dlWanted = false
        if let pid = dlPID { Processes.terminate(pid) }
        try? FileManager.default.removeItem(at: QDL.socketURL)
        exit(0)
    }

    /// CGPreflightScreenCaptureAccess caches its answer per process, so ask a fresh child.
    private func pollPermission() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 3, repeating: 3)
        t.setEventHandler { [weak self] in
            guard let self else { return }
            let result = self.childPreflight()
            self.unsurePolls = result == 3 ? self.unsurePolls + 1 : 0
            // Preflight alone was seen saying "granted" while the prompt was still open, so wait for
            // the stronger signal, or for preflight to agree for a minute.
            if result == 0 || self.unsurePolls >= 20 {
                log("Screen Recording permission is now granted")
                self.screenRecordingGranted = true
                self.grantedLate = true
                self.permissionTimer?.cancel()
                self.permissionTimer = nil
                self.startDisplayLink(replaceOutside: true)
            }
        }
        t.resume()
        permissionTimer = t
    }

    private func childPreflight() -> Int32 {
        var pid: pid_t = 0
        let argv: [UnsafeMutablePointer<CChar>?] = [strdup(selfPath), strdup("--preflight"), nil]
        defer { argv.forEach { free($0) } }
        guard posix_spawn(&pid, selfPath, nil, nil, argv, environ) == 0 else { return 2 }
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
        return (status & 0x7f) == 0 ? (status >> 8) & 0xff : 2
    }

    // MARK: DisplayLink

    private func startDisplayLink(replaceOutside: Bool) {
        guard dlPID == nil else { return }
        guard screenRecordingGranted else {
            dlProblem = "waiting for Screen Recording permission"
            return
        }
        do {
            try CodeSigning.verifyDisplayLink()
        } catch {
            dlProblem = "\(error)"
            lastRefusal = "DisplayLink Manager: \(error)"
            log("refusing to launch DisplayLink: \(error)")
            return
        }
        if replaceOutside {
            for pid in Processes.pids(runningExecutable: QDL.displayLinkExecutablePath) {
                log("stopping DisplayLink instance \(pid) that was started outside the quiet launcher")
                Processes.terminate(pid)
            }
        }
        do {
            let pid = try Processes.spawnVerified(executable: QDL.displayLinkExecutablePath,
                                                  requirement: QDL.displayLinkRequirement)
            dlPID = pid
            dlProblem = nil
            log("started DisplayLink Manager quietly (pid \(pid))")
        } catch {
            dlProblem = "\(error)"
            lastRefusal = "DisplayLink Manager: \(error)"
            log("failed to start DisplayLink: \(error)")
        }
    }

    private func reapChildren() {
        var tracked = Array(appPIDs.keys)
        if let dl = dlPID { tracked.append(dl) }
        for pid in tracked {
            var status: Int32 = 0
            guard waitpid(pid, &status, WNOHANG) == pid else { continue }
            let signaled = (status & 0x7f) != 0
            let code = (status >> 8) & 0xff
            if pid == dlPID {
                dlPID = nil
                log("DisplayLink exited (\(signaled ? "signal \(status & 0x7f)" : "status \(code)"))")
                if !signaled && code == 0 {
                    dlWanted = false   // user quit DisplayLink from its menu; respect that
                } else if dlWanted {
                    scheduleDisplayLinkRestart()
                }
            } else {
                appPIDs[pid] = nil
            }
        }
    }

    /// DisplayLink's own services can relaunch DisplayLinkUserAgent through LaunchServices (seen
    /// right after it crashed). That copy shows the purple pill and competes for the display, so
    /// replace it with a quiet one. Rate-limited so the two can never fight in a loop.
    private var outsideReplacements: [Date] = []
    private func replaceOutsideDisplayLink() {
        guard dlWanted, screenRecordingGranted else { return }
        let outside = Processes.pids(runningExecutable: QDL.displayLinkExecutablePath).filter { $0 != dlPID }
        guard !outside.isEmpty else { return }
        let now = Date()
        outsideReplacements = outsideReplacements.filter { now.timeIntervalSince($0) < 300 }
        guard outsideReplacements.count < 3 else { return }   // leave it; the app shows "opened outside"
        outsideReplacements.append(now)
        log("DisplayLink was started outside the quiet launcher (pid \(outside)); replacing it")
        if let pid = dlPID {
            dlPID = nil
            Processes.terminate(pid)
        }
        startDisplayLink(replaceOutside: true)
    }

    private func scheduleDisplayLinkRestart() {
        let now = Date()
        dlCrashTimes = dlCrashTimes.filter { now.timeIntervalSince($0) < 120 } + [now]
        if dlCrashTimes.count > 5 {
            dlProblem = "DisplayLink keeps exiting; automatic restarts paused"
            dlWanted = false
            return
        }
        queue.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, self.dlWanted else { return }
            self.startDisplayLink(replaceOutside: false)
        }
    }

    private func restartDisplayLink() {
        grantedLate = false
        dlVerifyCache = nil
        dlWanted = true
        dlCrashTimes = []
        if let pid = dlPID {
            dlPID = nil
            Processes.terminate(pid)
        }
        startDisplayLink(replaceOutside: true)
    }

    private func stopDisplayLink() {
        dlWanted = false
        if let pid = dlPID {
            dlPID = nil
            Processes.terminate(pid)
        }
    }

    private func displayLinkStatus() -> DisplayLinkStatus {
        let outside = Processes.pids(runningExecutable: QDL.displayLinkExecutablePath).filter { $0 != dlPID }
        if !FileManager.default.fileExists(atPath: QDL.displayLinkExecutablePath) {
            return DisplayLinkStatus(state: .notInstalled, quietPID: nil, outsidePIDs: outside, problem: nil)
        }
        if let pid = dlPID {
            return DisplayLinkStatus(state: outside.isEmpty ? .runningQuietly : .runningOutside,
                                     quietPID: pid, outsidePIDs: outside, problem: dlProblem)
        }
        if !outside.isEmpty {
            return DisplayLinkStatus(state: .runningOutside, quietPID: nil, outsidePIDs: outside, problem: dlProblem)
        }
        if !screenRecordingGranted {
            return DisplayLinkStatus(state: .waitingForPermission, quietPID: nil, outsidePIDs: [], problem: nil)
        }
        if let p = dlProblem, p.contains("signature") || p.contains("symlink") {
            return DisplayLinkStatus(state: .signatureInvalid, quietPID: nil, outsidePIDs: [], problem: p)
        }
        return DisplayLinkStatus(state: .stopped, quietPID: nil, outsidePIDs: [], problem: dlProblem)
    }

    // MARK: Approved apps

    private func cachedValidation(_ entry: ApprovedEntry) -> Result<Void, Error> {
        if let (t, r) = validationCache[entry.id], Date().timeIntervalSince(t) < 30 { return r }
        let r = Result { _ = try CodeSigning.verifyForLaunch(entry) }
        validationCache[entry.id] = (Date(), r)
        return r
    }

    private func builtInEntry() -> EntryStatus {
        let e = ApprovedEntry(id: "builtin.displaylink", name: "DisplayLink Manager",
                              path: QDL.displayLinkAppPath, bundleID: QDL.displayLinkBundleID,
                              teamID: QDL.displayLinkTeamID, designatedRequirement: QDL.displayLinkRequirement,
                              addedAt: Date(timeIntervalSince1970: 0))
        if dlVerifyCache == nil || Date().timeIntervalSince(dlVerifyCache!.0) > 30 {
            var problem: String?
            do { try CodeSigning.verifyDisplayLink() } catch { problem = "\(error)" }
            dlVerifyCache = (Date(), problem)
        }
        let problem = dlVerifyCache?.1
        let ok = problem == nil
        return EntryStatus(entry: e, builtIn: true, signatureOK: ok, problem: problem,
                           runningPIDs: dlPID.map { [$0] } ?? [])
    }

    func status() -> HelperStatus {
        let load = store.load()
        var entries = [builtInEntry()]
        var listState = "ok"
        var trusted = true
        switch load {
        case .trusted(let list):
            if list.isEmpty { listState = "empty" }
            for e in list {
                var ok = true
                var problem: String?
                if case .failure(let err) = cachedValidation(e) { ok = false; problem = "\(err)" }
                let pids = appPIDs.filter { $0.value == e.id }.map { $0.key }
                entries.append(EntryStatus(entry: e, builtIn: false, signatureOK: ok, problem: problem,
                                           runningPIDs: pids))
            }
        case .rejected(let why):
            listState = why
            trusted = false
        }
        return HelperStatus(helperVersion: QDL.version, helperPath: selfPath, helperPID: getpid(),
                            screenRecordingGranted: screenRecordingGranted,
                            displayLink: displayLinkStatus(), listState: listState, listTrusted: trusted,
                            entries: entries, lastRefusal: lastRefusal,
                            displayLinkMayNeedRestart: grantedLate && dlPID != nil)
    }

    private func trustedEntries() throws -> [ApprovedEntry] {
        switch store.load() {
        case .trusted(let list): return list
        case .rejected(let why): throw SigningError.message("approved list rejected: \(why)")
        }
    }

    private func launch(id: String) throws {
        if id == "builtin.displaylink" { restartDisplayLink(); return }
        guard screenRecordingGranted else { throw SigningError.message("Screen Recording permission is not granted yet") }
        guard let entry = try trustedEntries().first(where: { $0.id == id }) else {
            throw SigningError.message("no approved app with that id")
        }
        validationCache[entry.id] = nil
        let exe: String
        do {
            exe = try CodeSigning.verifyForLaunch(entry)
        } catch {
            lastRefusal = "\(entry.name): \(error)"
            log("refused to launch \(entry.name) (\(entry.path)): \(error)")
            validationCache[entry.id] = (Date(), .failure(error))
            throw error
        }
        let pid: pid_t
        do {
            pid = try Processes.spawnVerified(executable: exe, requirement: entry.designatedRequirement)
        } catch {
            lastRefusal = "\(entry.name): \(error)"
            throw error
        }
        appPIDs[pid] = entry.id
        log("launched approved app \(entry.name) quietly (pid \(pid))")
    }

    // MARK: Local authentication

    /// Shows the system authentication dialog (Touch ID or the login password) from the helper
    /// itself, so approval does not depend on trusting whoever sent the request.
    static func authenticate(reason: String) throws {
        let ctx = LAContext()
        var err: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) else {
            throw SigningError.message("local authentication unavailable: \(err?.localizedDescription ?? "unknown")")
        }
        let sem = DispatchSemaphore(value: 0)
        var ok = false
        var failure: Error?
        ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { success, error in
            ok = success
            failure = error
            sem.signal()
        }
        sem.wait()
        guard ok else { throw SigningError.message("authentication failed: \(failure?.localizedDescription ?? "cancelled")") }
    }

    // MARK: Request handling

    /// `trustedClient` is true only when the peer is this project's signed settings app.
    func handle(_ req: HelperRequest, trustedClient: Bool, reply: @escaping (HelperResponse) -> Void) {
        func fail(_ msg: String) { reply(HelperResponse(ok: false, error: msg)) }
        let mutating: Set<HelperRequest.Command> = [.add, .remove, .resetList, .launch, .restartDisplayLink,
                                                    .stopDisplayLink, .prepareUninstall]
        if mutating.contains(req.command) && !trustedClient {
            log("rejected \(req.command.rawValue) from an unverified client")
            return fail("this request is only accepted from the signed \(QDL.appName) app")
        }
        switch req.command {
        case .status:
            queue.async { reply(HelperResponse(ok: true, status: self.status())) }
        case .inspect:
            guard let path = req.path else { return fail("missing path") }
            DispatchQueue.global().async {
                do { reply(HelperResponse(ok: true, details: try CodeSigning.inspectApp(at: path))) }
                catch { fail("\(error)") }
            }
        case .add:
            guard let path = req.path, let expected = req.expectedRequirement else { return fail("missing path") }
            DispatchQueue.global().async {
                do {
                    let d = try CodeSigning.inspectApp(at: path)
                    guard d.designatedRequirement == expected else {
                        throw SigningError.message("the app changed after it was inspected; try again")
                    }
                    if d.bundleID == QDL.displayLinkBundleID { throw SigningError.message("DisplayLink Manager is already built in") }
                    try Supervisor.authenticate(reason:
                        "approve “\(d.name)” (Team ID \(d.teamID)) to be launched with \(QDL.appName)'s Screen Recording permission")
                    self.queue.async {
                        do {
                            var list = try self.trustedEntries()
                            list.removeAll { $0.path == d.path || $0.bundleID == d.bundleID }
                            list.append(ApprovedEntry(id: UUID().uuidString, name: d.name, path: d.path,
                                                      bundleID: d.bundleID, teamID: d.teamID,
                                                      designatedRequirement: d.designatedRequirement,
                                                      addedAt: Date()))
                            try self.store.save(list)
                            log("approved \(d.name) (\(d.bundleID), team \(d.teamID))")
                            reply(HelperResponse(ok: true, status: self.status()))
                        } catch { fail("\(error)") }
                    }
                } catch { fail("\(error)") }
            }
        case .remove:
            guard let id = req.id else { return fail("missing id") }
            queue.async {
                do {
                    var list = try self.trustedEntries()
                    list.removeAll { $0.id == id }
                    try self.store.save(list)
                    reply(HelperResponse(ok: true, status: self.status()))
                } catch { fail("\(error)") }
            }
        case .resetList:
            DispatchQueue.global().async {
                do {
                    try Supervisor.authenticate(reason: "discard the approved app list that failed verification")
                    self.queue.async {
                        self.store.reset()
                        self.validationCache = [:]
                        reply(HelperResponse(ok: true, status: self.status()))
                    }
                } catch { fail("\(error)") }
            }
        case .launch:
            guard let id = req.id else { return fail("missing id") }
            queue.async {
                do { try self.launch(id: id); reply(HelperResponse(ok: true, status: self.status())) }
                catch { reply(HelperResponse(ok: false, error: "\(error)", status: self.status())) }
            }
        case .restartDisplayLink:
            queue.async {
                self.restartDisplayLink()
                reply(HelperResponse(ok: self.dlPID != nil, error: self.dlProblem, status: self.status()))
            }
        case .stopDisplayLink:
            queue.async { self.stopDisplayLink(); reply(HelperResponse(ok: true, status: self.status())) }
        case .prepareUninstall:
            queue.async {
                self.stopDisplayLink()
                self.store.reset()
                reply(HelperResponse(ok: true))
            }
        }
    }
}
