// The eight settings, their values, and the decisions about a change. This file has no effects.
import Foundation

struct Failure: Error, CustomStringConvertible { let description: String; init(_ d: String) { description = d } }

func bytes<T: FixedWidthInteger>(_ v: T) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }

// MARK: - The property data of the camera

struct Property: Equatable {
    let width: Int, writable: Bool, enabled: Bool, current: UInt64, choices: [UInt64]
}

/// Reads all properties. A layout error gives a failure, so no write follows from data that the app cannot read.
func properties(in data: Data) throws -> [UInt16: Property] {
    let b = [UInt8](data); var pos = 0; var out: [UInt16: Property] = [:]
    func take(_ n: Int) throws -> UInt64 {
        guard pos + n <= b.count else { throw Failure("The property data stops at byte \(pos).") }
        defer { pos += n }
        return (0..<n).reduce(0) { $0 | UInt64(b[pos + $1]) << (8 * UInt64($1)) }
    }
    let sizes: [UInt64: Int] = [1: 1, 2: 1, 3: 2, 4: 2, 5: 4, 6: 4, 7: 8, 8: 8]
    let count = try take(8)
    guard count <= 4096 else { throw Failure("The property count \(count) is not possible.") }
    for _ in 0..<count {
        let code = try take(2), type = try take(2), access = try take(1), enabled = try take(1)
        guard let n = sizes[type] else { throw Failure("Unknown data type \(type) at byte \(pos).") }
        _ = try take(n); let current = try take(n)
        var choices: [UInt64] = []
        switch try take(1) {
        case 0: break
        case 1: for _ in 0..<3 { _ = try take(n) }
        case 2: for _ in 0..<(try take(2)) { choices.append(try take(n)) }
        case let form: throw Failure("Unknown form \(form) at byte \(pos).")
        }
        out[UInt16(code)] = Property(width: n, writable: access == 1, enabled: enabled == 1, current: current, choices: choices)
    }
    guard pos == b.count else { throw Failure("\(b.count - pos) bytes of property data remain.") }
    return out
}

// MARK: - The settings

/// The complete set of settings that the app can change.
enum Setting: String, CaseIterable, Identifiable {
    case focusArea = "focus-area", driveMode = "drive-mode", iso, whiteBalance = "white-balance", dRangeOptimizer = "d-range-optimizer"
    case fileFormat = "file-format", jpegSize = "jpeg-size", aspectRatio = "aspect-ratio"
    var id: Self { self }

    var name: String {
        switch self {
        case .focusArea: "Focus Area"
        case .driveMode: "Drive Mode"
        case .iso: "ISO"
        case .whiteBalance: "White Balance"
        case .dRangeOptimizer: "D-Range Optimizer"
        case .fileFormat: "File Format"
        case .jpegSize: "JPEG Image Size"
        case .aspectRatio: "Aspect Ratio"
        }
    }
    /// A second effect of a change that the user cannot see in the control.
    var note: String? {
        switch self {
        case .fileFormat: "A JPEG choice also sets the JPEG quality."
        case .aspectRatio: "A change can move the focus point to the center."
        case .focusArea, .driveMode, .iso, .whiteBalance, .dRangeOptimizer, .jpegSize: nil
        }
    }
    var code: UInt16 {
        switch self {
        case .focusArea: 0xD22C
        case .driveMode: 0x5013
        case .iso: isoCode
        case .whiteBalance: 0x5005
        case .dRangeOptimizer: 0xD201
        case .fileFormat: 0x5004
        case .jpegSize: 0xD203
        case .aspectRatio: 0xD211
        }
    }
    var width: Int {
        switch self {
        case .focusArea, .driveMode, .whiteBalance: 2
        case .iso: 4
        case .dRangeOptimizer, .fileFormat, .jpegSize, .aspectRatio: 1
        }
    }
    /// The name of a value, with the menu group for a long list. Nil means that the app does not know the value.
    func label(_ v: UInt64) -> (group: String, name: String)? {
        if self == .driveMode { return driveModeLabel(v) }
        if self == .iso { return isoLabel(v).map { ("", $0) } }
        let names: [UInt64: String] = switch self {
        case .focusArea: [1: "Wide", 2: "Zone", 3: "Center", 0x101: "Flexible Spot: S", 0x102: "Flexible Spot: M",
                          0x103: "Flexible Spot: L", 0x104: "Expand Flexible Spot"]
        case .whiteBalance: [2: "Auto", 4: "Daylight", 0x8011: "Shade", 0x8010: "Cloudy", 6: "Incandescent",
                             0x8001: "Fluor.: Warm White", 0x8002: "Fluor.: Cool White", 0x8003: "Fluor.: Day White",
                             0x8004: "Fluor.: Daylight", 7: "Flash", 0x8030: "Underwater Auto", 0x8012: "C.Temp./Filter",
                             0x8020: "Custom 1", 0x8021: "Custom 2", 0x8022: "Custom 3"]
        case .dRangeOptimizer: [1: "Off", 0x1F: "Auto", 0x11: "Level 1", 0x12: "Level 2", 0x13: "Level 3", 0x14: "Level 4", 0x15: "Level 5"]
        case .fileFormat: [2: "JPEG, Standard", 3: "JPEG, Fine", 4: "JPEG, Extra fine", 0x10: "RAW",
                           0x12: "RAW & JPEG, Standard", 0x13: "RAW & JPEG, Fine", 0x14: "RAW & JPEG, Extra fine"]
        case .jpegSize: [1: "L", 2: "M", 3: "S"]
        case .aspectRatio: [1: "3:2", 2: "16:9"]
        case .driveMode, .iso: [:]
        }
        return names[v].map { ("", $0) }
    }
}

private func driveModeLabel(_ v: UInt64) -> (group: String, name: String)? {
    let plain: [UInt64: (String, String)] = [
        1: ("Single", "Single Shooting"),
        0x8010: ("Continuous", "Cont. Shooting: Hi+"), 2: ("Continuous", "Cont. Shooting: Hi"),
        0x8015: ("Continuous", "Cont. Shooting: Mid"), 0x8012: ("Continuous", "Cont. Shooting: Lo"),
        0x8004: ("Self-timer", "Self-timer: 10 Sec"), 0x8003: ("Self-timer", "Self-timer: 5 Sec"), 0x8005: ("Self-timer", "Self-timer: 2 Sec"),
        0x8008: ("Self-timer", "Self-timer: 10 Sec, 3 images"), 0x8009: ("Self-timer", "Self-timer: 10 Sec, 5 images"),
        0x800C: ("Self-timer", "Self-timer: 5 Sec, 3 images"), 0x800D: ("Self-timer", "Self-timer: 5 Sec, 5 images"),
        0x800E: ("Self-timer", "Self-timer: 2 Sec, 3 images"), 0x800F: ("Self-timer", "Self-timer: 2 Sec, 5 images"),
        0x8018: ("Other brackets", "WB Bracket: Lo"), 0x8028: ("Other brackets", "WB Bracket: Hi"),
        0x8019: ("Other brackets", "DRO Bracket: Lo"), 0x8029: ("Other brackets", "DRO Bracket: Hi"),
    ]
    if let p = plain[v] { return p }
    // An exposure bracket has the form 0x8NST: the image count N, the step S, and the type T.
    let images = v >> 8 & 0xF, step = v >> 4 & 0xF, type = v & 0xF
    guard v >> 12 == 8, [3, 5, 9].contains(images) else { return nil }
    let size: String
    switch (step, type) {
    case (3, 6), (3, 7), (5, 6), (5, 7), (7, 6), (7, 7): size = "0.\(step)"
    case (1...3, 0), (1...3, 1): size = "\(step).0"
    default: return nil
    }
    let continuous = type == 7 || type == 1
    return (continuous ? "Cont. brackets" : "Single brackets", "\(continuous ? "Cont." : "Single") Bracket: \(size) EV, \(images) images")
}

let isoCode: UInt16 = 0xD21E, isoAuto: UInt64 = 0xFFFFFF

/// Names only ISO AUTO and the plain values. The test on the camera went from ISO AUTO directly to 50, so 25 is not a real choice.
/// The values above 0xFFFFFF are for noise reduction with several frames. The app does not offer them.
private func isoLabel(_ v: UInt64) -> String? { v == isoAuto ? "ISO AUTO" : (50...204_800).contains(v) ? "ISO \(v)" : nil }

// MARK: - A checked choice

/// A value that the camera offered for a setting. Only `Reading` can make one.
struct Choice: Hashable {
    let setting: Setting, value: UInt64, group: String, name: String
    fileprivate init(_ s: Setting, _ v: UInt64, _ l: (group: String, name: String)) { setting = s; value = v; group = l.group; name = l.name }
    /// Nil for the ISO, which accepts only single steps.
    var directWrite: DirectWrite? { setting == .iso ? nil : DirectWrite(self) }
}

struct DirectWrite {
    let code: UInt16, payload: Data
    fileprivate init(_ c: Choice) { code = c.setting.code; payload = bytes(c.value).prefix(c.setting.width) }
}

/// The state of one setting, as the camera reported it.
struct Reading: Equatable {
    let current: UInt64, currentName: String, choices: [Choice], changeable: Bool

    init?(_ s: Setting, in all: [UInt16: Property]) {
        guard let p = all[s.code], p.width == s.width else { return nil }
        current = p.current
        currentName = s.label(p.current)?.name ?? "Other value (0x\(String(p.current, radix: 16)))"
        choices = p.choices.compactMap { v in s.label(v).map { Choice(s, v, $0) } }
        // The camera marks the ISO as read-only, because it accepts only steps.
        changeable = p.enabled && (p.writable || s == .iso) && !choices.isEmpty
    }
}

// MARK: - The ISO steps

enum Step: UInt8 { case up = 0x01, down = 0xFF }
enum ISOMove: Equatable { case done, step(Step), impossible }

/// The next ISO step. `last` is the step before this one: a turn means that the camera passed the target, so the search stops.
func isoMove(from current: UInt64, to target: UInt64, order: [UInt64], last: Step?) -> ISOMove {
    if current == target { return .done }
    guard let a = order.firstIndex(of: current), let b = order.firstIndex(of: target) else { return .impossible }
    let next: Step = b > a ? .up : .down
    return last == nil || last == next ? .step(next) : .impossible
}

/// The JPEG inside a live view reply, or nil when the reply has no complete JPEG.
func jpeg(in d: Data) -> Data? {
    guard let a = d.range(of: Data([0xFF, 0xD8, 0xFF])), let b = d.range(of: Data([0xFF, 0xD9]), options: .backwards),
          a.lowerBound < b.lowerBound else { return nil }
    return d.subdata(in: a.lowerBound..<b.upperBound)
}
