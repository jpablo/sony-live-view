// Checks the photo sequence with a simulated camera. It takes no photo.
// Use: photo <all-properties.bin>
import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String) { print("\(ok ? "pass" : "FAIL")  \(what)"); if !ok { failures += 1 } }
let recorded = try properties(in: try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))

func with(_ all: [UInt16: Property], _ code: UInt16, _ value: UInt64, enabled: Bool = true) -> [UInt16: Property] {
    var out = all; let p = all[code]!
    out[code] = Property(width: p.width, writable: p.writable, enabled: enabled, current: value, choices: p.choices); return out
}
func encode(_ all: [UInt16: Property]) -> Data {
    all.reduce(bytes(UInt64(all.count))) { d, e in
        let (code, p) = e, type: UInt16 = [1: 2, 2: 4, 4: 6, 8: 8][p.width]!
        let head = bytes(code) + bytes(type) + bytes(UInt8(p.writable ? 1 : 0)) + bytes(UInt8(p.enabled ? 1 : 2))
        let list = p.choices.reduce(bytes(UInt8(2)) + bytes(UInt16(p.choices.count))) { $0 + bytes($1).prefix(p.width) }
        return d + head + bytes(p.current).prefix(p.width) + bytes(p.current).prefix(p.width) + (p.choices.isEmpty ? bytes(UInt8(0)) : list)
    }
}
func description(_ name: String, size: Int, format: UInt16 = 0xB101) -> Data {
    let units = Array(name.utf16) + [0]
    return Data(count: 4) + bytes(format) + Data(count: 2) + bytes(UInt32(size)) + Data(count: 40) + bytes(UInt8(units.count)) + units.reduce(Data()) { $0 + bytes($1) }
}

/// A camera that holds a list of photos and records each command.
@MainActor final class SimulatedCamera: CameraPort {
    var openedAt = Date(timeIntervalSinceNow: -60), state = recorded, log: [String] = [], waiting: [(Data, Data)] = []
    var focus: UInt64 = 2, givesPhoto = true, failPress = false, failReleases = 0, crashed = false, readsAfterPress = -1, unfinished = false
    let photo = (description("DSC00001.ARW", size: 5), Data([1, 2, 3, 4, 5]))
    func send(_ c: Command, timeout: Double) async throws -> Data {
        switch c {
        case .allProperties:
            if readsAfterPress >= 0 { readsAfterPress += 1; if readsAfterPress == 4, givesPhoto { waiting.append(photo) } }
            let count: UInt64 = waiting.isEmpty ? (unfinished ? 1 : 0) : 0x8000 + UInt64(waiting.count)
            return encode(with(with(state, 0xD215, count), 0xD213, focus))
        case .press(let b, _):
            log.append("press \(b)")
            if b == .full { if failPress { throw Failure("no reply") }; readsAfterPress = 0 }
        case .release(let b):
            if failReleases > 0 { failReleases -= 1; log.append("failed release \(b)"); throw Failure("no reply") }
            log.append("release \(b)")
        case .photoInfo: log.append("info"); if waiting.isEmpty { crashed = true; throw Failure("crash") }; return waiting[0].0
        case .photoData: log.append("data"); if waiting.isEmpty { crashed = true; throw Failure("crash") }; return waiting.removeFirst().1
        case .connect, .propertyList, .previewFrame, .set, .stepISO: log.append("other")
        }
        return Data()
    }
}

@MainActor func run() async throws {
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent("photo-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: temp) }
    let folder = PhotoFolder(url: temp), sequence = ["press half", "press full", "release full", "release half"]
    @Sendable @MainActor func take(_ c: SimulatedCamera) async -> PhotoResult { await PhotoTaker(camera: c, folder: folder).take() }

    let info = CameraInfo(recorded)
    check(info.mode == "P" && info.aperture == "f/2.8" && info.exposure == .seconds(1.0 / 30, text: "1/30 s") && info.compensation == "+0.0 EV"
          && info.focusMode == "AF-A" && info.metering == "Multi" && !info.keepsCopyOnCard, "the recorded values: P, f/2.8, 1/30 s, AF-A, Multi, PC Only")
    check(CameraInfo.exposure(0x0064_000A) == .seconds(10, text: "10 s") && CameraInfo.exposure(0) == .bulb && CameraInfo.exposure(0x1_0000) == .unknown, "shutter speeds: 10 s, Bulb, and a bad value")
    check(CameraInfo(with(recorded, 0x5010, UInt64(UInt16(bitPattern: -700)))).compensation == "-0.7 EV", "a negative exposure compensation")
    check(CameraInfo(with(recorded, 0xD222, 0x11)).keepsCopyOnCard, "PC+Camera keeps a copy on the card")

    if case .success(let p) = PhotoPermit.check(recorded) { check(p.limit > 15 && p.limit < 16, "a permit in P with Single Shooting") } else { check(false, "a permit in P with Single Shooting") }
    if case .success(let p) = PhotoPermit.check(with(recorded, 0xD20D, 0x12C_000A)) { check(p.limit == 75, "a longer limit for 30 s") } else { check(false, "a longer limit for 30 s") }
    for (state, what) in [(with(recorded, 0x5013, 0x8010), "continuous shooting"), (with(recorded, 0x5013, 0x8004), "the self-timer"), (with(recorded, 0x500E, 0x8050), "movie mode"),
                          (with(recorded, 0xD20D, 0), "Bulb"), (with(recorded, 0xD2C2, 1, enabled: false), "a disabled shutter")] {
        let c = SimulatedCamera(); c.state = state; let r = await take(c)
        if case .refused = r { check(c.log.isEmpty, "refused with no press: \(what)") } else { check(false, "refused with no press: \(what): \(r)") }
    }
    for (v, ok) in [(UInt64(0), false), (1, false), (0x8000, false), (0x8001, true), (0x8002, true)] {
        check((WaitingPhoto(with(recorded, 0xD215, v)) != nil) == ok, "the count 0x\(String(v, radix: 16)): \(ok ? "a photo waits" : "no photo")")
    }

    let a = SimulatedCamera(); let first = await take(a)
    check(first == .saved([SavedPhoto(file: temp.appendingPathComponent("DSC00001.ARW"), warning: nil)]) && a.log == sequence + ["info", "data"], "one photo: one press, the release, and one transfer")
    let b = SimulatedCamera(); let second = await take(b)
    check(second == .saved([SavedPhoto(file: temp.appendingPathComponent("DSC00001-2.ARW"), warning: nil)]), "the same name again: the first file stays")

    let old = SimulatedCamera(); old.waiting = [(description("OLD.ARW", size: 1), Data([9]))]; let third = await take(old)
    check(old.log == ["info", "data"] + sequence + ["info", "data"] && FileManager.default.fileExists(atPath: temp.appendingPathComponent("OLD.ARW").path) && third != .saved([]), "an old photo is saved before the press")

    let lost = SimulatedCamera(); lost.failPress = true; lost.givesPhoto = false
    lost.state = with(recorded, 0x500A, 1); let start = Date()
    async let lostResult = take(lost)
    let stuck = SimulatedCamera(); stuck.failReleases = 9; stuck.givesPhoto = false; async let stuckResult = take(stuck)
    let none = SimulatedCamera(); none.focus = 3; none.givesPhoto = false; none.unfinished = true; async let noneResult = take(none)
    let retry = SimulatedCamera(); retry.failReleases = 2; async let retryResult = take(retry)
    let results = await (lostResult, stuckResult, noneResult, retryResult)
    if case .unknown = results.0 { check(lost.log == sequence, "a lost reply: unknown result, one press, and the release") } else { check(false, "a lost reply: \(results.0)") }
    if case .unknown(let t) = results.1 { check(t.contains("Disconnect"), "a release that fails: the user gets an instruction") } else { check(false, "a release that fails: \(results.1)") }
    if case .noPhoto = results.2 { check(none.log == sequence && !none.crashed, "no focus: no photo, no transfer request, one press") } else { check(false, "no focus: \(results.2)") }
    if case .saved = results.3 { check(retry.log.filter { $0 == "press full" }.count == 1, "a release that fails two times: released, one photo") } else { check(false, "a release that fails two times: \(results.3)") }
    check(Date().timeIntervalSince(start) < 25, "the wait for a photo has a limit")

    check(try PhotoFile(description("DSC07847.ARW", size: 24_000_000)) == PhotoFile(description("DSC07847.ARW", size: 24_000_000)) && PhotoFile(description("DSC07847.ARW", size: 7)).name == "DSC07847.ARW", "the file name from the camera")
    for bad in ["../../.zshrc", "/etc/x.JPG", ".ARW", "", "a.b/c.ARW"] { check(try PhotoFile(description(bad, size: 1)).name == "photo.ARW", "a bad name gets a safe name: \(bad)") }
    check(try PhotoFile(description("", size: 1, format: 0x3801)).name == "photo.JPG" && (try? PhotoFile(Data(count: 20))) == nil, "a JPEG with no name, and data that is too short")
    let short = SimulatedCamera(); short.waiting = [(description("SHORT.ARW", size: 10), Data([1]))]
    let saved = try await PhotoTaker(camera: short, folder: folder).saveWaiting()
    check(saved.count == 1 && saved[0].warning != nil, "a wrong size: the photo is saved, with a warning")
}
Task { @MainActor in
    do { try await run() } catch { check(false, "\(error)") }
    print(failures == 0 ? "ALL PASS" : "\(failures) FAILED"); exit(failures == 0 ? 0 : 1)
}
RunLoop.main.run()
