// The messages between the app and the command tool. Both programs use this one definition.
import Foundation

let wireVersion = 1

struct Request: Codable, Equatable {
    enum Action: Codable, Equatable { case status, choices(setting: String), set(setting: String, value: String), frame, photo }
    var version = wireVersion
    let action: Action
}
struct Reply: Codable, Equatable { let ok: Bool, text: String; var jpeg: Data? = nil }

/// A socket file in a private folder of the user. There is no network port.
let socketPath = ProcessInfo.processInfo.environment["SONY_LIVE_VIEW_SOCKET"]
    ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Sony Live View/control.sock").path

struct SocketError: Error, CustomStringConvertible { let description: String; init(_ what: String) { description = "\(what): \(String(cString: strerror(errno)))" } }

/// Calls `body` with the address of the socket file.
func withSocketAddress<T>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) throws -> T {
    var a = sockaddr_un(); a.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    guard bytes.count < MemoryLayout.size(ofValue: a.sun_path) else { errno = ENAMETOOLONG; throw SocketError("The socket path") }
    withUnsafeMutableBytes(of: &a.sun_path) { $0.copyBytes(from: bytes) }
    return withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
}
func setLimit(_ fd: Int32, seconds: Int) {
    var t = timeval(tv_sec: seconds, tv_usec: 0), on: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &t, socklen_t(MemoryLayout<timeval>.size))
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &t, socklen_t(MemoryLayout<timeval>.size))
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
}
/// Reads until the other side ends its message.
func readAll(_ fd: Int32, limit: Int) throws -> Data {
    var out = Data(), buffer = [UInt8](repeating: 0, count: 65_536)
    while true {
        let n = read(fd, &buffer, buffer.count)
        if n == 0 { return out }
        if n < 0 { if errno == EINTR { continue }; throw SocketError("Read") }
        out.append(contentsOf: buffer[0..<n])
        guard out.count <= limit else { errno = EMSGSIZE; throw SocketError("Read") }
    }
}
func writeAll(_ fd: Int32, _ d: Data) throws {
    var sent = 0
    while sent < d.count {
        let n = d.withUnsafeBytes { write(fd, $0.baseAddress! + sent, d.count - sent) }
        if n < 0 { if errno == EINTR { continue }; throw SocketError("Write") }
        sent += n
    }
}
