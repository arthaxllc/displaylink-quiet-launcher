import Darwin
import Foundation

enum HelperClientError: Error, LocalizedError {
    case notRunning
    case io(String)
    case helper(String)
    var errorDescription: String? {
        switch self {
        case .notRunning: return "The helper is not running."
        case .io(let s): return s
        case .helper(let s): return s
        }
    }
}

/// Talks to quiet-display-helper over its Unix domain socket (one request per connection).
enum HelperClient {
    static func send(_ req: HelperRequest, timeout: Int = 5) throws -> HelperResponse {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw HelperClientError.io("socket() failed") }
        defer { close(fd) }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: timeout, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(QDL.socketURL.path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { throw HelperClientError.io("socket path too long") }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard rc == 0 else { throw HelperClientError.notRunning }

        var out = try QDLJSON.encoder().encode(req)
        out.append(0x0A)
        let written = out.withUnsafeBytes { write(fd, $0.baseAddress!, $0.count) }
        guard written == out.count else { throw HelperClientError.io("write failed") }

        var data = Data()
        var buf = [UInt8](repeating: 0, count: 65536)
        while !data.contains(0x0A) {
            let n = read(fd, &buf, buf.count)
            if n <= 0 { break }
            data.append(contentsOf: buf.prefix(n))
        }
        guard let line = data.split(separator: 0x0A).first else {
            throw HelperClientError.io("no reply from helper (timed out)")
        }
        return try QDLJSON.decoder().decode(HelperResponse.self, from: Data(line))
    }

    static func status() throws -> HelperStatus {
        let r = try send(HelperRequest(command: .status))
        guard let s = r.status else { throw HelperClientError.helper(r.error ?? "no status") }
        return s
    }
}
