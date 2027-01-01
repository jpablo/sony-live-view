// The control of the app by the command tool.
import Foundation

/// Accepts one request for each connection, and sends one reply.
final class ControlServer: @unchecked Sendable {   // `start` and `stop` run on the main actor. The queue uses only the socket number.
    private var source: DispatchSourceRead?
    private let path: String
    init(path: String = socketPath) { self.path = path }

    @MainActor func start(_ handler: @escaping @MainActor (Request) async -> Reply) throws {
        // A write to a program that disconnected must give an error, and must not stop the app. The socket option alone is not
        // sufficient, because macOS refuses it for a connection that already ended.
        signal(SIGPIPE, SIG_IGN)
        let folder = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let probe = socket(AF_UNIX, SOCK_STREAM, 0); defer { close(probe) }
        if try withSocketAddress(path, { connect(probe, $0, $1) }) == 0 { throw Failure("The app is already open in another window.") }
        // No program answers on this path. Remove the file only if it is an old socket.
        var info = stat()
        if lstat(path, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFSOCK else { throw Failure("Another file is in the place of the control socket: \(path)") }
            unlink(path)
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketError("Make the control socket") }
        guard try withSocketAddress(path, { bind(fd, $0, $1) }) == 0, chmod(path, 0o600) == 0, listen(fd, 8) == 0 else {
            let e = SocketError("Open the control socket"); close(fd); throw e
        }
        let s = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .global(qos: .userInitiated))
        s.setEventHandler {
            let client = accept(fd, nil, nil)
            guard client >= 0 else { return }
            setLimit(client, seconds: 5)
            Task.detached {
                defer { close(client) }
                let reply: Reply
                do {
                    let data = try readAll(client, limit: 65_536)
                    if data.isEmpty { return }   // The program disconnected, for example a second copy of the app that looks for the first.
                    reply = await handler(try JSONDecoder().decode(Request.self, from: data))
                } catch { reply = Reply(ok: false, text: "The app could not read the request. \(error)") }
                do { try writeAll(client, try JSONEncoder().encode(reply)) } catch { print("control reply: \(error)") }
            }
        }
        s.setCancelHandler { close(fd) }
        s.resume(); source = s
    }
    @MainActor func stop() { guard let source else { return }; source.cancel(); self.source = nil; unlink(path) }
}

extension CameraModel {
    /// Answers one request. Each change goes through the same path as a change in the window.
    func handle(_ r: Request) async -> Reply {
        guard r.version == wireVersion else { return Reply(ok: false, text: "The tool and the app have different versions. Build the app again and open it again.") }
        guard claudeMayControl else { return Reply(ok: false, text: "The user turned off this control in the window.") }
        switch r.action {
        case .status: return Reply(ok: state == .live, text: statusText)
        case .choices(let id):
            guard let s = Setting(rawValue: id) else { return unknownSetting(id) }
            guard let reading = readings[s] else { return Reply(ok: false, text: notReady) }
            return Reply(ok: true, text: reading.choices.map(\.name).joined(separator: "\n"))
        case .set(let id, let name):
            guard let s = Setting(rawValue: id) else { return unknownSetting(id) }
            guard let reading = readings[s] else { return Reply(ok: false, text: notReady) }
            guard let choice = reading.choices.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
                return Reply(ok: false, text: "\(s.name) has no value \"\(name)\". The values are: \(reading.choices.map(\.name).joined(separator: "; "))")
            }
            if reading.current == choice.value { return Reply(ok: true, text: "\(s.name) is already \(choice.name).") }
            return reply(await perform(.change(choice)))
        case .frame:
            guard state == .live, let jpeg = latestJPEG else { return Reply(ok: false, text: notReady) }
            return Reply(ok: true, text: "One live view frame.", jpeg: jpeg)
        case .photo: return reply(await perform(.photo))
        }
    }
    private func reply(_ m: Message) -> Reply { switch m { case .done(let t): Reply(ok: true, text: t); case .problem(let t): Reply(ok: false, text: t) } }
    private func unknownSetting(_ id: String) -> Reply {
        Reply(ok: false, text: "There is no setting \"\(id)\". The settings are: \(Setting.allCases.map(\.rawValue).joined(separator: ", "))")
    }
    private var statusText: String {
        guard state == .live, let info else { return notReady }
        let shutter = switch info.exposure { case .seconds(_, let t): t; case .bulb: "Bulb"; case .unknown: "unknown" }
        return ([
            "Camera: connected, battery \(info.battery.map { "\($0)%" } ?? "unknown")",
            "Mode: \(info.mode), aperture \(info.aperture), shutter speed \(shutter), exposure compensation \(info.compensation)",
            "Focus mode: \(info.focusMode), metering: \(info.metering)",
            "Photos: saved on this Mac\(info.keepsCopyOnCard ? " and on the card" : " only, not on the card")",
            photoProblem.map { "Photo: not possible now. \($0)" } ?? "Photo: possible now",
        ] + Setting.allCases.map { "\($0.rawValue): \(readings[$0]?.currentName ?? "unknown")\(readings[$0]?.changeable == true ? "" : " (not changeable now)")" }).joined(separator: "\n")
    }
}
