import Darwin
import Foundation

/// Apple extension: start the spawned process suspended so its signature can be checked before it runs.
private let POSIX_SPAWN_START_SUSPENDED_FLAG: Int16 = 0x0080

enum Processes {
    /// Spawns `executable` as a direct child of the helper (same session, so screen capture is
    /// attributed to the helper), checks the suspended child's signature against `requirement`,
    /// and only then lets it run.
    static func spawnVerified(executable: String, requirement: String) throws -> pid_t {
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        let flags: Int16 = Int16(POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK) | POSIX_SPAWN_START_SUSPENDED_FLAG
        posix_spawnattr_setflags(&attr, flags)
        var defaults = sigset_t()
        sigemptyset(&defaults)
        for s in [SIGTERM, SIGINT, SIGHUP, SIGCHLD, SIGPIPE] { sigaddset(&defaults, s) }
        posix_spawnattr_setsigdefault(&attr, &defaults)
        var empty = sigset_t()
        sigemptyset(&empty)
        posix_spawnattr_setsigmask(&attr, &empty)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)

        var pid: pid_t = 0
        let argv: [UnsafeMutablePointer<CChar>?] = [strdup(executable), nil]
        defer { argv.forEach { free($0) } }
        let rc = posix_spawn(&pid, executable, &actions, &attr, argv, environ)
        guard rc == 0 else {
            throw SigningError.message("could not start \(executable): \(String(cString: strerror(rc)))")
        }
        do {
            try CodeSigning.checkRunning(pid: pid, requirement: requirement)
        } catch {
            kill(pid, SIGKILL)
            var status: Int32 = 0
            waitpid(pid, &status, 0)
            throw error
        }
        kill(pid, SIGCONT)
        return pid
    }

    static func path(of pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        return n > 0 ? String(cString: buf) : nil
    }

    static func pids(runningExecutable executable: String) -> [pid_t] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let n = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard n > 0 else { return [] }
        return pids.prefix(Int(n)).filter { $0 > 0 && path(of: $0) == executable }
    }

    static func isAlive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 || errno == EPERM }

    /// Sends SIGTERM, waits up to `timeout` seconds, then SIGKILL.
    static func terminate(_ pid: pid_t, timeout: TimeInterval = 5) {
        kill(pid, SIGTERM)
        let deadline = Date().addingTimeInterval(timeout)
        var status: Int32 = 0
        while Date() < deadline {
            if waitpid(pid, &status, WNOHANG) == pid { return }  // our own child: reap it
            if kill(pid, 0) != 0 && errno == ESRCH { return }
            usleep(100_000)
        }
        kill(pid, SIGKILL)
        _ = waitpid(pid, &status, WNOHANG)
    }
}
