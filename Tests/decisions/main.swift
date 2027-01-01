// Checks the decisions with recorded camera data. It uses no camera.
// Use: decisions <all-properties.bin>
import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String) { print("\(ok ? "pass" : "FAIL")  \(what)"); if !ok { failures += 1 } }

let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
let all = try properties(in: data)
check(all.count == 60, "the parser reads 60 properties")
check((0..<data.count).allSatisfy { (try? properties(in: data.prefix($0))) == nil }, "the parser refuses the data at each shorter length")
check((try? properties(in: data + Data([0]))) == nil, "the parser refuses one byte too many")

for s in Setting.allCases {
    guard let r = Reading(s, in: all) else { check(false, "\(s.name): a reading"); continue }
    let p = all[s.code]!
    // The camera was in the mode P, so it did not permit a change to the shutter speed and the aperture.
    let locked = s == .shutterSpeed || s == .aperture
    check(r.changeable == !locked && !r.currentName.hasPrefix("Other"), "\(s.name): \(locked ? "not changeable in P" : "changeable"), now \(r.currentName)")
    check(Set(r.choices.map(\.name)).count == r.choices.count && r.choices.contains { $0.value == r.current }, "\(s.name): the \(r.choices.count) names are all different, and one is the current value")
    switch s {
    case .iso: check(r.choices.map(\.value) == p.choices.filter { $0 == isoAuto || (50...204_800).contains($0) }, "ISO: AUTO and the plain values only")
    case .shutterSpeed, .aperture: check(p.choices.isEmpty && r.choices.count > 30, "\(s.name): the camera gives no list, so the app uses the standard values")
    default: check(Set(r.choices.map(\.value)) == Set(p.choices), "\(s.name): each of the \(p.choices.count) reported values has a name")
    }
    check(r.choices.allSatisfy { c in
        switch c.way {
        case .write(let w): !s.steps && w.code == s.code && w.payload == bytes(c.value).prefix(s.width)
        case .steps(let dial): s.steps && dial.setting == s
        }
    }, "\(s.name): each change uses \(s.steps ? "steps" : "a direct write with the correct code and size")")
    for enabled in [true, false] {
        let other = Property(width: p.width, writable: p.writable, enabled: enabled, current: p.current, choices: p.choices)
        check(Reading(s, in: [s.code: other])?.changeable == enabled, "\(s.name): \(enabled ? "" : "not ")changeable when the camera \(enabled ? "permits" : "refuses") it")
    }
}
check(Setting.allCases.filter(\.steps) == [.shutterSpeed, .aperture, .iso, .exposureCompensation], "four settings use steps")
check(Setting.allCases.filter(\.largeSteps) == [.shutterSpeed, .aperture], "two settings accept several steps in one command")
check(Step(up: true).code == 1 && Step(up: false).code == 0xFF && Step(up: true, count: 23).code == 23 && Step(up: false, count: 23).code == 0xE9, "the codes of 1 and 23 steps, up and down")
check(Step(up: true, count: 0).count == 1 && Step(up: true, count: 500).code == 100 && Step(up: false, count: 500).code == 0x9C, "a move has 1 to 100 steps")
check(Set(Setting.allCases.map(\.code)).count == Setting.allCases.count, "each setting has its own code")

// The values and their names.
func name(_ s: Setting, _ v: UInt64) -> String? { s.label(v)?.name }
check(name(.shutterSpeed, 0x0001_1F40) == "1/8000 s" && name(.shutterSpeed, 0x012C_000A) == "30 s" && name(.shutterSpeed, 0x0005_000A) == "0.5 s"
      && name(.shutterSpeed, 0x0001_0003) == "1/3 s" && name(.shutterSpeed, 0x0020_000A) == "3.2 s" && name(.shutterSpeed, 0) == "Bulb" && name(.shutterSpeed, 0xFFFF_FFFF) == nil && name(.shutterSpeed, 0x1_0000) == nil,
      "shutter speeds: 1/8000 s to 30 s, Bulb, and two bad values")
check(name(.aperture, 280) == "f/2.8" && name(.aperture, 1100) == "f/11" && name(.aperture, 0) == nil && name(.aperture, 0xFFFF) == nil && name(.aperture, 0xFFFE) == nil, "apertures, and three values that mean no aperture")
check(name(.exposureCompensation, 0) == "+0.0 EV" && name(.exposureCompensation, 0xFD44) == "-0.7 EV" && name(.exposureCompensation, 5000) == "+5.0 EV", "exposure compensation with its sign")
let order = { (s: Setting) in Reading(s, in: all)!.choices.map(\.name) }
check(order(.shutterSpeed).first == "30 s" && order(.shutterSpeed).last == "1/8000 s" && !order(.shutterSpeed).contains("Bulb"), "shutter speed: from 30 s to 1/8000 s, and no Bulb")
check(order(.exposureCompensation).first == "-5.0 EV" && order(.exposureCompensation).last == "+5.0 EV" && order(.exposureCompensation)[20] == "+0.0 EV", "exposure compensation: in the order of the values")
let long = Reading(.shutterSpeed, in: [0xD20D: Property(width: 4, writable: false, enabled: true, current: 0x0005_000A, choices: [])])!
check(long.choices.contains { $0.value == long.current && $0.name == "0.5 s" }, "0.5 s in tenths is the same choice as 0.5 s in the list")
let odd = Reading(.shutterSpeed, in: [0xD20D: Property(width: 4, writable: false, enabled: true, current: 0x0001_02EE, choices: [])])!
check(odd.currentName == "1/750 s" && !odd.choices.contains { $0.value == odd.current }, "a value between two choices keeps its real name")

// The moves: from each value, a walk reaches each other value.
/// A camera for the test: each step moves to the next value of its own list. `takes` gives the steps that the camera really does.
func walk(_ s: Setting, from: UInt64, to: UInt64, camera: [UInt64], order: [UInt64], takes: (Int) -> Int = { $0 }) -> (end: UInt64, move: Move) {
    var now = from, steps = 0, last: Step?
    while true {
        let move = nextMove(s, from: now, to: to, order: order, last: last)
        guard case .step(let step) = move, steps <= camera.count else { return (now, move) }
        let i = camera.firstIndex(of: now)! + (step.up ? 1 : -1) * takes(step.count)
        now = camera[min(max(i, 0), camera.count - 1)]; steps += 1; last = step
    }
}
for s in Setting.allCases where s.steps {
    let values = Reading(s, in: all)!.choices.map(\.value)
    check(values.allSatisfy { a in values.allSatisfy { b in let w = walk(s, from: a, to: b, camera: values, order: values); return w.end == b && w.move == .done } },
          "\(s.name): each of the \(values.count * values.count) pairs of values reaches the target")
    check(values.allSatisfy { a in values.allSatisfy { b in walk(s, from: a, to: b, camera: values, order: values, takes: { $0 < 3 ? 1 : $0 / 2 }).end == b } },
          "\(s.name): each pair also reaches the target when the camera does only a part of each move")
}
let gap = Reading(.iso, in: all)!.choices.map(\.value).filter { $0 != 100 }
check(walk(.iso, from: isoAuto, to: 100, camera: gap, order: gap + [100]).move == .passed, "ISO: the search stops when the camera passes the target")
check(nextMove(.iso, from: 0x1000064, to: 100, order: gap, last: nil) == .unknownPosition, "ISO: no step from a noise reduction value")
check(nextMove(.shutterSpeed, from: 1 << 16 | 750, to: 1 << 16 | 1000, order: Reading(.shutterSpeed, in: all)!.choices.map(\.value), last: nil) == .step(Step(up: true, count: 2)),
      "from a value between two choices: 1/750 s to 1/1000 s has two values, 1/800 s and 1/1000 s")
check(nextMove(.driveMode, from: 1, to: 2, order: [1, 2], last: nil) == .unknownPosition, "no step for a setting with a direct write")

let frame = Data([1, 2, 0xFF, 0xD8, 0xFF, 9, 0xFF, 0xD9, 0, 0])
check(jpeg(in: frame) == Data([0xFF, 0xD8, 0xFF, 9, 0xFF, 0xD9]) && jpeg(in: frame.prefix(6)) == nil && jpeg(in: Data()) == nil, "the JPEG reader finds a complete frame only")
print(failures == 0 ? "ALL PASS" : "\(failures) FAILED"); exit(failures == 0 ? 0 : 1)
