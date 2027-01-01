// Checks the changes of settings with a simulated camera. It uses no camera.
// Use: change <all-properties.bin>
import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String) { print("\(ok ? "pass" : "FAIL")  \(what)"); if !ok { failures += 1 } }
let recorded = try properties(in: try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))

func signed(_ v: Int) -> UInt64 { UInt64(UInt16(bitPattern: Int16(v))) }
func speed(_ n: UInt64, _ d: UInt64) -> UInt64 { n << 16 | d }

/// A camera that moves through its own list of values. A step up goes to the next value in the list.
/// The a7 III did only a part of a large move: 15 of 23 steps, 12 of 23, and 6 of 9. It did each single step.
@MainActor final class SteppingCamera: CameraPort {
    let openedAt = Date.distantPast, setting: Setting, list: [UInt64]
    var now: UInt64, log: [Int] = [], reads = 0, takes: (Int) -> Int = { $0 < 3 ? 1 : $0 * 2 / 3 }, locksAfter = Int.max, stuck = false, reversed = false, losesReply = false
    private var pending: (value: UInt64, read: Int)?
    init(_ s: Setting, _ list: [UInt64], at now: UInt64) { setting = s; self.list = list; self.now = now }

    func send(_ c: Command, timeout: Double) async throws -> Data {
        switch c {
        case .allProperties:
            reads += 1
            if let p = pending, reads >= p.read { now = p.value; pending = nil }
            var all = recorded; let p = all[setting.code]!
            all[setting.code] = Property(width: p.width, writable: false, enabled: log.count < locksAfter, current: now, choices: p.choices)
            return encode(all)
        case .step(let dial, let step):
            check(dial.setting == setting && c.code == 0x9207 && c.params == [UInt32(setting.code)] && c.payload == Data([UInt8(truncatingIfNeeded: step.up ? step.count : -step.count)]),
                  "\(setting.name): a step has the correct command, code, and data")
            log.append(step.up ? step.count : -step.count)
            if losesReply { throw Failure("no reply") }
            let i = list.firstIndex(of: now)! + (step.up != reversed ? 1 : -1) * takes(step.count)
            if !stuck { pending = (list[min(max(i, 0), list.count - 1)], reads + 2) }   // The real camera also needs time to show a step.
        default: check(false, "\(setting.name): only reads and steps")
        }
        return Data()
    }
}

@MainActor func change(_ c: SteppingCamera, to name: String) async -> Message {
    var all = recorded; let p = all[c.setting.code]!
    all[c.setting.code] = Property(width: p.width, writable: false, enabled: true, current: c.now, choices: p.choices)
    guard let choice = Reading(c.setting, in: all)?.choices.first(where: { $0.name == name }) else { return .problem("no choice \(name)") }
    return await SettingChanger(camera: c, limit: 0.4, show: { _ in }, betweenSteps: {}).apply(choice)
}
func text(_ m: Message) -> String { switch m { case .done(let t), .problem(let t): t } }
func isProblem(_ m: Message) -> Bool { if case .problem = m { true } else { false } }

/// The values of a camera with the exposure step 0.3 EV. The camera reports the long speeds in tenths of a second.
let speeds = [speed(300, 10), speed(250, 10), speed(200, 10), speed(150, 10), speed(130, 10), speed(100, 10), speed(80, 10), speed(60, 10), speed(50, 10),
              speed(40, 10), speed(32, 10), speed(25, 10), speed(20, 10), speed(16, 10), speed(13, 10), speed(10, 10), speed(8, 10), speed(6, 10), speed(5, 10), speed(4, 10)]
    + [3, 4, 5, 6, 8, 10, 13, 15, 20, 25, 30, 40, 50, 60, 80, 100, 125, 160, 200, 250, 320, 400, 500, 640, 800, 1000, 1250, 1600, 2000, 2500, 3200, 4000, 5000, 6400, 8000].map { speed(1, $0) }
let halfSpeeds = [15, 20, 30, 45, 60, 90, 125, 180, 250, 350, 500].map { speed(1, $0) }
let lens: [UInt64] = [280, 320, 350, 400, 450, 500, 560, 630, 710, 800, 900, 1000, 1100, 1300, 1400, 1600, 1800, 2000, 2200]
let thirds = (-15...15).map { signed([0, 300, 700][abs($0) % 3] * ($0 < 0 ? -1 : 1) + $0 / 3 * 1000) }
let halves = (-10...10).map { signed($0 * 500) }

@MainActor func run() async {
    let a = SteppingCamera(.shutterSpeed, speeds, at: speed(1, 30)); var r = await change(a, to: "1/125 s")
    check(r == .done("Shutter Speed is now 1/125 s.") && a.now == speed(1, 125) && a.log == [6, 2, 1], "shutter speed: the app asks for the rest until the value is correct: \(a.log) \(text(r))")
    r = await change(a, to: "0.5 s")
    check(r == .done("Shutter Speed is now 0.5 s.") && a.now == speed(5, 10), "shutter speed: slower, and 5/10 is 0.5 s: \(text(r))")
    let bulb = SteppingCamera(.shutterSpeed, [0] + speeds, at: 0); r = await change(bulb, to: "30 s")
    check(r == .done("Shutter Speed is now 30 s.") && bulb.log == [1], "shutter speed: from Bulb to 30 s: \(text(r))")

    let f = SteppingCamera(.aperture, lens, at: 280); r = await change(f, to: "f/8")
    check(r == .done("Aperture is now f/8.") && f.now == 800 && f.log == [9, 3, 1], "aperture: \(f.log) \(text(r))")
    let wide = SteppingCamera(.aperture, lens, at: 320); r = await change(wide, to: "f/1.4")
    check(isProblem(r) && text(r).contains("f/2.8") && wide.log == [-7, -6], "aperture: the limit of the lens stops the search: \(text(r))")

    let e = SteppingCamera(.exposureCompensation, thirds, at: 0); r = await change(e, to: "-0.7 EV")
    check(r == .done("Exposure Compensation is now -0.7 EV.") && e.now == signed(-700) && e.log == [-1, -1], "exposure compensation: below zero, with single steps only: \(text(r))")
    r = await change(e, to: "+1.0 EV")
    check(r == .done("Exposure Compensation is now +1.0 EV.") && e.now == 1000, "exposure compensation: through zero: \(text(r))")
    let h = SteppingCamera(.exposureCompensation, halves, at: 0); r = await change(h, to: "+0.7 EV")
    check(isProblem(r) && text(r).contains("+1.0 EV") && h.log == [1, 1], "a value that the camera does not have: the search passes it one time and stops: \(text(r))")

    // With the exposure step 0.5 EV, the camera has fewer values than the list of the app, so the first move goes too far.
    let all = { (n: Int) in n }
    let half = SteppingCamera(.shutterSpeed, halfSpeeds, at: speed(1, 30)); half.takes = all; r = await change(half, to: "1/125 s")
    check(r == .done("Shutter Speed is now 1/125 s.") && half.log == [6, -1, -1], "a large move goes too far: the app returns by single steps: \(half.log) \(text(r))")
    let none = SteppingCamera(.shutterSpeed, halfSpeeds, at: speed(1, 30)); none.takes = all; r = await change(none, to: "1/100 s")
    check(isProblem(r) && text(r).contains("1/90 s") && none.log == [5, -1, -1], "a large move, and a value that the camera does not have: \(none.log) \(text(r))")
    let exact = SteppingCamera(.shutterSpeed, speeds, at: speed(1, 8000)); exact.takes = all; r = await change(exact, to: "30 s")
    check(r == .done("Shutter Speed is now 30 s.") && exact.log == [-54], "the longest move in one command: \(text(r))")

    let iso = SteppingCamera(.iso, [isoAuto, 50, 64, 80, 100, 125], at: isoAuto); r = await change(iso, to: "ISO 100")
    check(r == .done("ISO is now ISO 100.") && iso.log == [1, 1, 1, 1], "ISO: from AUTO to 100, with single steps only: \(text(r))")

    let turned = SteppingCamera(.shutterSpeed, speeds, at: speed(1, 30)); turned.locksAfter = 2; r = await change(turned, to: "1/1000 s")
    check(isProblem(r) && text(r).contains("mode dial") && turned.log.count == 2, "the user turns the mode dial during a change: the steps stop: \(text(r))")
    let locked = SteppingCamera(.aperture, lens, at: 280); locked.locksAfter = 0; r = await change(locked, to: "f/8")
    check(isProblem(r) && locked.log.isEmpty && text(r).contains("M or A"), "no step when the camera does not permit the change: \(text(r))")
    let stuck = SteppingCamera(.aperture, lens, at: 280); stuck.stuck = true; r = await change(stuck, to: "f/8")
    check(isProblem(r) && stuck.log.count == 1, "no repeated step when the value does not move: \(text(r))")
    let away = SteppingCamera(.aperture, lens, at: 560); away.reversed = true; r = await change(away, to: "f/8")
    check(isProblem(r) && away.log.count == 1 && text(r).contains("f/4.5"), "a step in the wrong direction stops the search: \(text(r))")
    let lost = SteppingCamera(.aperture, lens, at: 280); lost.losesReply = true; r = await change(lost, to: "f/8")
    check(isProblem(r) && text(r).contains("unknown") && lost.log.count == 1, "a lost reply: the result is unknown, and the step is not repeated: \(text(r))")
}
Task { @MainActor in
    await run()
    print(failures == 0 ? "ALL PASS" : "\(failures) FAILED"); exit(failures == 0 ? 0 : 1)
}
RunLoop.main.run()
