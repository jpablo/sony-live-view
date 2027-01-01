// Checks the control tool, the socket, and the app side with no camera.
// Use: control <camera-control program>
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)   // The report stays complete if the process stops.
setenv("SONY_LIVE_VIEW_SOCKET", NSTemporaryDirectory() + "slv-\(getpid())/control.sock", 1)
let tool = CommandLine.arguments[1], folder = (socketPath as NSString).deletingLastPathComponent
var failures = 0
func check(_ ok: Bool, _ what: String) { print("\(ok ? "pass" : "FAIL")  \(what)"); if !ok { failures += 1 } }

func run(_ args: String...) async -> (code: Int32, text: String) {
    await withCheckedContinuation { c in
        DispatchQueue.global().async {
            let p = Process(), pipe = Pipe(); p.executableURL = URL(fileURLWithPath: tool); p.arguments = args
            p.standardOutput = pipe; p.standardError = pipe
            do { try p.run() } catch { return c.resume(returning: (-1, "\(error)")) }
            let d = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
            c.resume(returning: (p.terminationStatus, String(decoding: d, as: UTF8.self)))
        }
    }
}
func mode(_ path: String) -> Int { ((try? FileManager.default.attributesOfItem(atPath: path))?[.posixPermissions] as? Int) ?? -1 }

@MainActor func test() async throws {
    check(await run("status").code == 2, "no app: result 2")
    for bad in [[], ["shoot"], ["photo", "5"], ["set", "iso"]] as [[String]] {
        let r = bad.isEmpty ? await run() : bad.count == 1 ? await run(bad[0]) : await run(bad[0], bad[1])
        check(r.code == 64, "wrong use: \(bad.joined(separator: " "))")
    }
    let help = await run().text
    check(Setting.allCases.allSatisfy { help.contains($0.rawValue) }, "the help of the tool lists each of the \(Setting.allCases.count) settings")
    // A simple handler that records the requests.
    let picture = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0) }), server = ControlServer(); var seen: [Request.Action] = []
    try server.start { r in
        seen.append(r.action)
        return r.action == .frame ? Reply(ok: true, text: "", jpeg: picture) : Reply(ok: r.action != .photo, text: "reply é")
    }
    check(mode(folder) == 0o700 && mode(socketPath) == 0o600, "only the user can open the socket")
    let set = await run("set", "iso", "ISO 400"), file = folder + "/frame.jpg"
    check(set.code == 0 && set.text == "reply é\n" && seen == [.set(setting: "iso", value: "ISO 400")], "a request and its reply")
    check(await run("photo").code == 1, "a problem: result 1")
    check(await run("frame", file).code == 0 && (try? Data(contentsOf: URL(fileURLWithPath: file))) == picture, "a frame of 300,000 bytes is correct")
    check(await run("frame", file).code == 2, "a frame does not replace a file")
    let fd = socket(AF_UNIX, SOCK_STREAM, 0); setLimit(fd, seconds: 5)
    _ = try withSocketAddress(socketPath) { connect(fd, $0, $1) }; try writeAll(fd, Data("nonsense".utf8)); shutdown(fd, SHUT_WR)
    let bad = await Task.detached { try? JSONDecoder().decode(Reply.self, from: readAll(fd, limit: 1_000_000)) }.value; close(fd)
    check(bad?.ok == false, "a bad request gets an error, and the app continues")
    // A program that disconnects immediately must not stop the app.
    for _ in 1...200 { let c = socket(AF_UNIX, SOCK_STREAM, 0); _ = try withSocketAddress(socketPath) { connect(c, $0, $1) }; close(c) }
    try await Task.sleep(for: .milliseconds(300))
    check(await run("status").code == 0, "200 programs that disconnect immediately: the app still answers")
    check((try? ControlServer().start { _ in Reply(ok: true, text: "") }) == nil, "a second app does not take the socket")
    server.stop()
    check(!FileManager.default.fileExists(atPath: socketPath), "the socket file is removed at the end")

    // The real app side, with no camera.
    let old = socket(AF_UNIX, SOCK_STREAM, 0); _ = try withSocketAddress(socketPath) { bind(old, $0, $1) }; close(old)
    let model = CameraModel(), real = ControlServer(); try real.start { await model.handle($0) }
    check(await run("status").text.contains("finds no camera"), "an old socket file is replaced, and the status says that there is no camera")
    for r in [await run("photo"), await run("set", "iso", "ISO 400"), await run("choices", "iso")] { check(r.code == 1 && r.text.contains("no camera"), "no camera: a clear problem") }
    check(await run("set", "shutter", "1").text.contains("There is no setting"), "an unknown setting gets the list")
    model.claudeMayControl = false
    check(await run("photo").text.contains("turned off"), "the switch in the window stops the control")
    check(await model.handle(Request(version: 99, action: .status)).text.contains("different versions"), "a different version gets an instruction")
    real.stop(); try FileManager.default.removeItem(atPath: folder)
}
Task { @MainActor in
    do { try await test() } catch { check(false, "\(error)") }
    print(failures == 0 ? "ALL PASS" : "\(failures) FAILED"); exit(failures == 0 ? 0 : 1)
}
RunLoop.main.run()
