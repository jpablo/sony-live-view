// Writes property data in the format of the camera, for the simulated cameras.
import Foundation

func encode(_ all: [UInt16: Property]) -> Data {
    all.reduce(bytes(UInt64(all.count))) { d, e in
        let (code, p) = e, type: UInt16 = [1: 2, 2: 4, 4: 6, 8: 8][p.width]!
        let head = bytes(code) + bytes(type) + bytes(UInt8(p.writable ? 1 : 0)) + bytes(UInt8(p.enabled ? 1 : 2))
        let list = p.choices.reduce(bytes(UInt8(2)) + bytes(UInt16(p.choices.count))) { $0 + bytes($1).prefix(p.width) }
        return d + head + bytes(p.current).prefix(p.width) + bytes(p.current).prefix(p.width) + (p.choices.isEmpty ? bytes(UInt8(0)) : list)
    }
}
