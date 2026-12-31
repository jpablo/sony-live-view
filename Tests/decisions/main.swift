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
    let reported = all[s.code]!.choices
    check(r.changeable && !r.currentName.hasPrefix("Other"), "\(s.name): changeable, now \(r.currentName)")
    check(Set(r.choices.map(\.name)).count == r.choices.count, "\(s.name): the \(r.choices.count) names are all different")
    if s == .iso {
        check(r.choices.map(\.value) == reported.filter { $0 == isoAuto || (50...204_800).contains($0) }, "ISO: AUTO and the plain values only")
        check(r.choices.allSatisfy { $0.directWrite == nil }, "ISO: no direct write")
    } else {
        check(r.choices.map(\.value) == reported, "\(s.name): each of the \(reported.count) reported values has a name")
        check(r.choices.allSatisfy { $0.directWrite?.payload == bytes($0.value).prefix(s.width) && $0.directWrite?.code == s.code }, "\(s.name): each write has the correct code and size")
    }
    let p = all[s.code]!
    let off = Property(width: p.width, writable: p.writable, enabled: false, current: p.current, choices: p.choices)
    check(Reading(s, in: [s.code: off])?.changeable == false, "\(s.name): not changeable when the camera disables it")
}

/// A camera for the test: each step moves to the next value of its own list.
func walk(from: UInt64, to: UInt64, camera: [UInt64], order: [UInt64]) -> (end: UInt64, steps: Int, move: ISOMove) {
    var now = from, steps = 0, last: Step?
    while true {
        let move = isoMove(from: now, to: to, order: order, last: last)
        guard case .step(let s) = move, steps <= order.count else { return (now, steps, move) }
        let i = camera.firstIndex(of: now)! + (s == .up ? 1 : -1)
        now = camera[min(max(i, 0), camera.count - 1)]; steps += 1; last = s
    }
}
let order = Reading(.iso, in: all)!.choices.map(\.value)
check(order.allSatisfy { a in order.allSatisfy { b in let w = walk(from: a, to: b, camera: order, order: order); return w.end == b && w.move == .done } },
      "ISO: each of the \(order.count * order.count) pairs of values reaches the target")
let gap = order.filter { $0 != 100 }
check(walk(from: isoAuto, to: 100, camera: gap, order: order).move == .impossible, "ISO: the search stops when the camera passes the target")
check(isoMove(from: 0x1000064, to: 100, order: order, last: nil) == .impossible, "ISO: no step from a noise reduction value")

let frame = Data([1, 2, 0xFF, 0xD8, 0xFF, 9, 0xFF, 0xD9, 0, 0])
check(jpeg(in: frame) == Data([0xFF, 0xD8, 0xFF, 9, 0xFF, 0xD9]) && jpeg(in: frame.prefix(6)) == nil && jpeg(in: Data()) == nil, "the JPEG reader finds a complete frame only")
print(failures == 0 ? "ALL PASS" : "\(failures) FAILED"); exit(failures == 0 ? 0 : 1)
