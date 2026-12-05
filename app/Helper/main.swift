// quiet-display-helper: a plain (non-bundle) executable run by a per-user LaunchAgent.
//
// Because it is not an app bundle, LaunchServices cannot resolve it, so Control Center does not
// draw the purple Screen Sharing pill for captures attributed to it. It holds the Screen Recording
// permission, launches DisplayLink Manager (and user-approved apps) as its own children after
// verifying their code signatures, and answers the settings app over a Unix domain socket.

import CoreGraphics
import Darwin
import Foundation

private let LOCAL_PEERTOKEN_OPT: Int32 = 0x006
private let SOL_LOCAL_LEVEL: Int32 = 0

/// CGPreflightScreenCaptureAccess() was seen returning true while the macOS permission prompt was
/// still pending. As a second signal, check that window titles of other processes are readable,
/// which macOS only allows with Screen Recording permission.
func screenRecordingReallyGranted() -> Bool {
    guard CGPreflightScreenCaptureAccess() else { return false }
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
        return false
    }
    let me = getpid()
    let others = list.filter {
        ($0[kCGWindowOwnerPID as String] as? Int32) != me
            && ($0[kCGWindowLayer as String] as? Int) == 0
            && ($0[kCGWindowOwnerName as String] as? String) != "Window Server"
    }
    if others.isEmpty { return true }  // nothing to test against; trust preflight
    return others.contains { !(($0[kCGWindowName as String] as? String) ?? "").isEmpty }
}

func selfExecutablePath() -> String {
    var size: UInt32 = 0
    _NSGetExecutablePath(nil, &size)
    var buf = [CChar](repeating: 0, count: Int(size) + 1)
    _NSGetExecutablePath(&buf, &size)
    return CodeSigning.canonicalPath(String(cString: buf)) ?? String(cString: buf)
}

final class SocketServer {
    let supervisor: Supervisor
    let clientRequirement: String
    private var listenFD: Int32 = -1
    private var source: DispatchSourceRead?

    init(supervisor: Supervisor) {
        self.supervisor = supervisor
        if let team = CodeSigning.ownTeamID() {
            clientRequirement = "anchor apple generic and identifier \"\(QDL.appBundleID)\" and certificate leaf[subject.OU] = \"\(team)\""
        } else {
            // Ad-hoc development build: there is no Team ID to pin. Never ship this.
            log("WARNING: helper is not Team-signed; accepting any client signed as \(QDL.appBundleID)")
            clientRequirement = "identifier \"\(QDL.appBundleID)\""
        }
    }

    func start() throws {
        let path = QDL.socketURL.path
        try FileManager.default.createDirectory(at: QDL.supportDirectory, withIntermediateDirectories: true)
        chmod(QDL.supportDirectory.path, 0o700)
        unlink(path)
        listenFD = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listenFD >= 0 else { throw SigningError.message("socket() failed: \(errno)") }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else {
            throw SigningError.message("socket path too long: \(path)")
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        let oldMask = umask(0o077)
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listenFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        umask(oldMask)
        guard rc == 0 else { throw SigningError.message("bind(\(path)) failed: \(String(cString: strerror(errno)))") }
        guard listen(listenFD, 16) == 0 else { throw SigningError.message("listen failed") }
        let src = DispatchSource.makeReadSource(fileDescriptor: listenFD, queue: DispatchQueue.global())
        src.setEventHandler { [weak self] in self?.acceptOne() }
        src.resume()
        source = src
    }

    private func acceptOne() {
        let fd = accept(listenFD, nil, nil)
        guard fd >= 0 else { return }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        DispatchQueue.global().async { self.serve(fd) }
    }

    private func peerIsTrusted(_ fd: Int32) -> Bool {
        var uid: uid_t = 0, gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0, uid == getuid() else { return false }
        var token = [UInt8](repeating: 0, count: 32)
        var len = socklen_t(token.count)
        guard getsockopt(fd, SOL_LOCAL_LEVEL, LOCAL_PEERTOKEN_OPT, &token, &len) == 0 else { return false }
        return CodeSigning.checkClient(auditToken: Data(token.prefix(Int(len))), requirement: clientRequirement)
    }

    private func serve(_ fd: Int32) {
        var uid: uid_t = 0, gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0, uid == getuid() else { close(fd); return }
        var tv = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while !data.contains(0x0A) && data.count < 65536 {
            let n = read(fd, &buf, buf.count)
            if n <= 0 { break }
            data.append(contentsOf: buf.prefix(n))
        }
        guard let line = data.split(separator: 0x0A).first,
              let req = try? QDLJSON.decoder().decode(HelperRequest.self, from: Data(line)) else {
            close(fd)
            return
        }
        let trusted = peerIsTrusted(fd)
        supervisor.handle(req, trustedClient: trusted) { resp in
            var out = (try? QDLJSON.encoder().encode(resp)) ?? Data("{\"ok\":false}".utf8)
            out.append(0x0A)
            out.withUnsafeBytes { raw in
                var off = 0
                while off < raw.count {
                    let n = write(fd, raw.baseAddress! + off, raw.count - off)
                    if n <= 0 { break }
                    off += n
                }
            }
            close(fd)
        }
    }
}

func usage() {
    print("""
    Usage: \(QDL.helperExecutableName) [--check | --preflight | --version | --help]

    Normally started by the \(QDL.agentLabel) LaunchAgent, which \(QDL.appName).app installs.
      (no args)     Run as the supervisor (LaunchAgent mode)
      --check       Print DisplayLink signature and Screen Recording permission status
      --preflight   Exit 0 if Screen Recording permission is granted, 3 if unsure, else 2
      --version     Print version
    """)
}

let args = Array(CommandLine.arguments.dropFirst())
switch args.first {
case "--help", "-h":
    usage(); exit(0)
case "--version", "-v":
    print("\(QDL.helperExecutableName) \(QDL.version)"); exit(0)
case "--preflight":
    // 0 = granted, 3 = preflight says granted but other windows' titles are unreadable, 2 = not granted
    if !CGPreflightScreenCaptureAccess() { exit(2) }
    exit(screenRecordingReallyGranted() ? 0 : 3)
case "--check":
    var rc: Int32 = 0
    do { try CodeSigning.verifyDisplayLink(); print("DisplayLink Manager signature: OK") }
    catch { print("DisplayLink Manager signature: FAIL (\(error))"); rc = 3 }
    let perm = CGPreflightScreenCaptureAccess()
    print("Screen Recording permission:   \(perm ? "OK" : "MISSING")")
    if rc == 0 && !perm { rc = 2 }
    exit(rc)
case nil:
    break
default:
    usage(); exit(64)
}

// Supervisor mode. Become a session leader if we are not one already (launchd makes us one).
if setsid() < 0 && errno != EPERM { log("setsid failed: \(errno)") }
let path = selfExecutablePath()
if path.contains(".app/Contents/") {
    log("note: running from inside an app bundle (\(path)); Control Center may attribute captures to that app")
}
let supervisor = Supervisor(selfPath: path)
let server = SocketServer(supervisor: supervisor)
do {
    try server.start()
} catch {
    log("cannot start control socket: \(error)")
    exit(1)
}
log("version \(QDL.version) started (pid \(getpid()))")
supervisor.start()
dispatchMain()
