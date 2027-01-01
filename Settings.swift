// The eleven settings, their values, and the decisions about a change. This file has no effects.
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
    case focusArea = "focus-area", driveMode = "drive-mode"
    case shutterSpeed = "shutter-speed", aperture, iso, exposureCompensation = "exposure-compensation"
    case whiteBalance = "white-balance", dRangeOptimizer = "d-range-optimizer"
    case fileFormat = "file-format", jpegSize = "jpeg-size", aspectRatio = "aspect-ratio"
    var id: Self { self }

    var name: String {
        switch self {
        case .focusArea: "Focus Area"
        case .driveMode: "Drive Mode"
        case .shutterSpeed: "Shutter Speed"
        case .aperture: "Aperture"
        case .iso: "ISO"
        case .exposureCompensation: "Exposure Compensation"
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
        case .focusArea, .driveMode, .shutterSpeed, .aperture, .iso, .exposureCompensation, .whiteBalance, .dRangeOptimizer, .jpegSize: nil
        }
    }
    /// What the user can do on the camera when it does not permit a change.
    var whenLocked: String? {
        switch self {
        case .shutterSpeed: "To change it, turn the mode dial to M or S."
        case .aperture: "To change it, turn the mode dial to M or A."
        case .exposureCompensation: "To change it, set the exposure compensation dial to 0. In the mode M, also set ISO to ISO AUTO."
        case .focusArea, .driveMode, .iso, .whiteBalance, .dRangeOptimizer, .fileFormat, .jpegSize, .aspectRatio: nil
        }
    }
    var code: UInt16 {
        switch self {
        case .focusArea: 0xD22C
        case .driveMode: 0x5013
        case .shutterSpeed: 0xD20D
        case .aperture: 0x5007
        case .iso: 0xD21E
        case .exposureCompensation: 0x5010
        case .whiteBalance: 0x5005
        case .dRangeOptimizer: 0xD201
        case .fileFormat: 0x5004
        case .jpegSize: 0xD203
        case .aspectRatio: 0xD211
        }
    }
    var width: Int {
        switch self {
        case .focusArea, .driveMode, .whiteBalance, .aperture, .exposureCompensation: 2
        case .shutterSpeed, .iso: 4
        case .dRangeOptimizer, .fileFormat, .jpegSize, .aspectRatio: 1
        }
    }
    /// The name of a value, with the menu group for a long list. Nil means that the app does not know the value.
    func label(_ v: UInt64) -> (group: String, name: String)? {
        if self == .driveMode { return driveModeLabel(v) }
        let names: [UInt64: String] = switch self {
        case .shutterSpeed: [v: shutterLabel(v)].compactMapValues { $0 }
        case .aperture: [v: apertureRange.contains(v) ? String(format: "f/%g", Double(v) / 100) : nil].compactMapValues { $0 }
        case .iso: [v: v == isoAuto ? "ISO AUTO" : plainISO.contains(v) ? "ISO \(v)" : nil].compactMapValues { $0 }
        case .exposureCompensation: [v: String(format: "%+.1f EV", Double(Int16(truncatingIfNeeded: v)) / 1000)]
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
        case .driveMode: [:]
        }
        return names[v].map { ("", $0) }
    }

    /// The position of a value on the scale of a setting that accepts only steps: a step up goes to a higher position.
    /// The setting has no scale when the camera accepts a direct write.
    private var scale: ((UInt64) -> Double?)? {
        switch self {
        case .shutterSpeed: { v in switch Exposure(v) { case .seconds(let s): -s; case .bulb: -.infinity; case .unknown: nil } }
        case .aperture: { apertureRange.contains($0) ? Double($0) : nil }
        case .iso: { $0 == isoAuto ? 0 : plainISO.contains($0) ? Double($0) : nil }
        case .exposureCompensation: { Double(Int16(truncatingIfNeeded: $0)) }
        case .focusArea, .driveMode, .whiteBalance, .dRangeOptimizer, .fileFormat, .jpegSize, .aspectRatio: nil
        }
    }
    var steps: Bool { scale != nil }
    /// The app can ask for several steps in one command. The lists of the other two settings have values that the camera passes, so the
    /// number of steps to a value is not known.
    var largeSteps: Bool { self == .shutterSpeed || self == .aperture }
    func position(_ v: UInt64) -> Double? { scale?(v) }

    /// The values for a setting when the camera reports no list. The app only steps to them, so the camera decides if it has the value.
    var standardValues: [UInt64] {
        switch self {
        case .shutterSpeed: standardSpeeds
        case .aperture: standardApertures
        case .focusArea, .driveMode, .iso, .exposureCompensation, .whiteBalance, .dRangeOptimizer, .fileFormat, .jpegSize, .aspectRatio: []
        }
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

/// The app names only ISO AUTO and the plain values. The test on the camera went from ISO AUTO directly to 50, so 25 is not a real choice.
/// The values above 0xFFFFFF are for noise reduction with several frames. The app does not offer them.
let isoAuto: UInt64 = 0xFFFFFF
private let plainISO: ClosedRange<UInt64> = 50...204_800

/// The aperture is the f-number, multiplied by 100. The values 0, 0xFFFE, and 0xFFFF mean that the lens reports no aperture.
private let apertureRange: ClosedRange<UInt64> = 50...9900
/// The two lists have steps of 0.3 EV, as in libgphoto2. Bulb is not in the list, because the app cannot take a photo with it.
private let standardApertures: [UInt64] = [100, 110, 120, 140, 160, 180, 200, 220, 250, 280, 320, 350, 400, 450, 500, 560, 630, 710, 800, 900, 1000,
                                           1100, 1300, 1400, 1600, 1800, 2000, 2200, 2500, 2900, 3200, 3600]
private let standardSpeeds: [UInt64] = [300, 250, 200, 150, 130, 100, 80, 60, 50, 40, 32, 25, 20, 16, 13, 10, 8, 6, 5, 4].map { $0 << 16 | 10 }
    + [3, 4, 5, 6, 8, 10, 13, 15, 20, 25, 30, 40, 50, 60, 80, 100, 125, 160, 200, 250, 320, 400, 500, 640, 800, 1000, 1250, 1600, 2000, 2500,
       3200, 4000, 5000, 6400, 8000].map { 1 << 16 | $0 }

/// The time of a shutter speed. The high half of the value is the numerator, and the low half is the denominator. Zero is Bulb.
enum Exposure: Equatable {
    case seconds(Double), bulb, unknown
    init(_ v: UInt64?) {
        guard let v, v < 0xFFFF_FFFF else { self = .unknown; return }
        let n = v >> 16, d = v & 0xFFFF
        self = v == 0 ? .bulb : n > 0 && d > 0 ? .seconds(Double(n) / Double(d)) : .unknown
    }
}
private func shutterLabel(_ v: UInt64) -> String? {
    switch Exposure(v) {
    case .bulb: "Bulb"
    case .seconds(let s): v >> 16 == 1 && v & 0xFFFF > 2 ? "1/\(v & 0xFFFF) s" : String(format: "%g s", s)
    case .unknown: nil
    }
}

// MARK: - A checked choice

/// A value that the camera offered for a setting. Only `Reading` can make one.
struct Choice: Hashable {
    let setting: Setting, value: UInt64, group: String, name: String
    fileprivate init(_ s: Setting, _ v: UInt64, _ l: (group: String, name: String)) { setting = s; value = v; group = l.group; name = l.name }
    var way: Way { setting.steps ? .steps(Dial(setting)) : .write(DirectWrite(self)) }
}

/// How the app gives a choice to the camera.
enum Way { case write(DirectWrite), steps(Dial) }

/// A setting that the app can move by steps. Only a `Choice` can make one.
struct Dial { let setting: Setting; fileprivate init(_ s: Setting) { setting = s } }

struct DirectWrite {
    let code: UInt16, payload: Data
    fileprivate init(_ c: Choice) { code = c.setting.code; payload = bytes(c.value).prefix(c.setting.width) }
}

/// The state of one setting, as the camera reported it.
struct Reading: Equatable {
    let current: UInt64, currentName: String, choices: [Choice], changeable: Bool

    init?(_ s: Setting, in all: [UInt16: Property]) {
        guard let p = all[s.code], p.width == s.width else { return nil }
        let offered = (p.choices.isEmpty ? s.standardValues : p.choices).compactMap { v in s.label(v).map { Choice(s, v, $0) } }
        // The camera can list the values in another order, for example with 0 first.
        choices = s.steps ? offered.sorted { (s.position($0.value) ?? 0) < (s.position($1.value) ?? 0) } : offered
        // The same shutter speed can have two forms, for example 5/10 and 1/2. The reading uses the form in the list.
        current = s.position(p.current).flatMap { at in offered.first { s.position($0.value) == at }?.value } ?? p.current
        currentName = s.label(p.current)?.name ?? "Other value (0x\(String(p.current, radix: 16)))"
        // The camera marks a setting as read-only when it accepts only steps.
        changeable = p.enabled && (p.writable || s.steps) && !choices.isEmpty
    }
}

// MARK: - The steps

/// A move of one or more steps in one command. Up goes to a higher position.
struct Step: Equatable {
    let up: Bool, count: Int
    init(up: Bool, count: Int = 1) { self.up = up; self.count = min(max(count, 1), 100) }
    var code: UInt8 { UInt8(bitPattern: Int8(up ? count : -count)) }
}
enum Move: Equatable { case done, step(Step), passed, unknownPosition }

/// The next move to a value. `order` has the values that the app knows, and `last` is the move before this one.
/// The a7 III can do only a part of a large move, so the app asks for the rest. When a large move goes too far, the app returns by
/// single steps. When a single step goes too far, the camera does not have the value, so the search stops.
func nextMove(_ s: Setting, from current: UInt64, to target: UInt64, order: [UInt64], last: Step?) -> Move {
    guard let a = s.position(current), let b = s.position(target) else { return .unknownPosition }
    if a == b { return .done }
    let up = b > a, turned = last.map { $0.up != up } ?? false
    if turned, last?.count == 1 { return .passed }
    guard s.largeSteps, !turned, last?.count != 1 else { return .step(Step(up: up)) }
    return .step(Step(up: up, count: order.compactMap(s.position).filter { min(a, b)...max(a, b) ~= $0 && $0 != a }.count))
}

/// The JPEG inside a live view reply, or nil when the reply has no complete JPEG.
func jpeg(in d: Data) -> Data? {
    guard let a = d.range(of: Data([0xFF, 0xD8, 0xFF])), let b = d.range(of: Data([0xFF, 0xD9]), options: .backwards),
          a.lowerBound < b.lowerBound else { return nil }
    return d.subdata(in: a.lowerBound..<b.upperBound)
}
