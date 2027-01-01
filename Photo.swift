// One photo: the check before it, the press of the shutter, and the transfer to the Mac.
import Foundation

// MARK: - Values that the app reads and does not change

enum Exposure: Equatable { case seconds(Double, text: String), bulb, unknown }

struct CameraInfo: Equatable {
    let mode: String, takesPhotos: Bool, exposure: Exposure, aperture: String, compensation: String
    let focusMode: String, manualFocus: Bool, metering: String, battery: Int?, keepsCopyOnCard: Bool

    init(_ all: [UInt16: Property]) {
        func value(_ code: UInt16) -> UInt64? { all[code]?.current }
        let modes: [UInt64: String] = [1: "M", 2: "P", 3: "A", 4: "S", 0x8000: "Auto"]
        mode = value(0x500E).flatMap { modes[$0] } ?? "other"
        takesPhotos = value(0x500E).flatMap { modes[$0] } != nil
        exposure = Self.exposure(value(0xD20D))
        aperture = value(0x5007).map { $0 == 0 || $0 >= 0xFFFE ? "unknown" : "f/" + String(format: "%g", Double($0) / 100) } ?? "unknown"
        compensation = value(0x5010).map { String(format: "%+.1f EV", Double(Int16(truncatingIfNeeded: $0)) / 1000) } ?? "unknown"
        let focus: [UInt64: String] = [1: "Manual", 2: "AF-S", 0x8004: "AF-C", 0x8005: "AF-A", 0x8006: "DMF"]
        focusMode = value(0x500A).flatMap { focus[$0] } ?? "other"
        manualFocus = value(0x500A) == 1
        let meters: [UInt64: String] = [0x8001: "Multi", 0x8002: "Center", 0x8003: "Entire Screen Avg.", 0x8004: "Spot: Standard", 0x8005: "Spot: Large", 0x8006: "Highlight"]
        metering = value(0x500B).flatMap { meters[$0] } ?? "other"
        battery = value(0xD218).flatMap { $0 <= 100 ? Int($0) : nil }
        keepsCopyOnCard = value(0xD222) == 0x11 || value(0xD222) == 0x10
    }
    /// The high half is the numerator, and the low half is the denominator. Zero is Bulb.
    static func exposure(_ v: UInt64?) -> Exposure {
        guard let v else { return .unknown }
        if v == 0 { return .bulb }
        let n = v >> 16, d = v & 0xFFFF
        guard n > 0, d > 0, v < 0xFFFF_FFFF else { return .unknown }
        let s = Double(n) / Double(d)
        return .seconds(s, text: n == 1 && d > 1 ? "1/\(d) s" : String(format: "%g s", s))
    }
}

// MARK: - The permit and the waiting photo

/// The proof that one press gives one photo now. Only `check` can make it.
struct PhotoPermit {
    let limit: Double, manualFocus: Bool
    private init(limit: Double, manualFocus: Bool) { self.limit = limit; self.manualFocus = manualFocus }

    static func check(_ all: [UInt16: Property]) -> Result<PhotoPermit, Failure> {
        let info = CameraInfo(all)
        guard info.takesPhotos else { return .failure(Failure("Turn the mode dial to P, A, S, M, or Auto to take a photo.")) }
        guard all[Setting.driveMode.code]?.current == 1 else { return .failure(Failure("Set Drive Mode to Single Shooting to take a photo.")) }
        guard all[ShutterButton.half.code]?.enabled == true, all[ShutterButton.full.code]?.enabled == true else {
            return .failure(Failure("The camera does not permit a photo now."))
        }
        switch info.exposure {
        case .bulb: return .failure(Failure("The app cannot use Bulb. Set a shutter speed to take a photo."))
        // The noise reduction after a long exposure can take as long as the exposure.
        case .seconds(let s, _): return .success(PhotoPermit(limit: 2 * s + 15, manualFocus: info.manualFocus))
        case .unknown: return .success(PhotoPermit(limit: 75, manualFocus: info.manualFocus))
        }
    }
}

/// The proof that the camera holds a finished photo. A request for a photo that does not exist can crash the camera.
struct WaitingPhoto {
    init?(_ all: [UInt16: Property]) {
        // The high bit means "finished", and the low bits are the count. A value of 1 means "not finished".
        guard let v = all[0xD215]?.current, v > 0x8000, v <= 0xFFFF else { return nil }
    }
}

struct PhotoFile: Equatable {
    let name: String, size: Int
    /// Reads the description of the photo. A bad name gets a safe name, so the photo is never lost for its name.
    init(_ d: Data) throws {
        let b = [UInt8](d)
        guard b.count >= 52 else { throw Failure("The camera sent a bad photo description.") }
        size = (0..<4).reduce(0) { $0 | Int(b[8 + $1]) << (8 * $1) }
        let raw = b[4] == 0x01 && b[5] == 0xB1
        let count = b.count > 52 ? min(Int(b[52]), (b.count - 53) / 2) : 0
        let units = (0..<count).map { UInt16(b[53 + 2 * $0]) | UInt16(b[54 + 2 * $0]) << 8 }.prefix { $0 != 0 }
        let text = String(decoding: units, as: UTF16.self)
        let safe = text.range(of: #"^[A-Za-z0-9_-]+\.[A-Za-z0-9]{3,4}$"#, options: .regularExpression) != nil
        name = safe ? text : raw ? "photo.ARW" : "photo.JPG"
    }
}

/// The folder for new photos. It never writes over a file.
struct PhotoFolder {
    let url: URL
    static let standard = PhotoFolder(url: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures/Sony Live View", isDirectory: true))

    /// Checks the folder before the transfer, because the camera deletes a photo from its memory after the transfer.
    func prepare(for size: Int) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let free = try url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage ?? 0
        guard free > Int64(size) + 200_000_000 else { throw Failure("The disk is almost full. The photo is still in the camera.") }
    }
    func save(_ name: String, _ data: Data) throws -> URL {
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        for n in 1...999 {
            let file = url.appendingPathComponent(n == 1 ? name : "\(base)-\(n).\(ext)")
            do { try data.write(to: file, options: .withoutOverwriting); return file }
            catch CocoaError.fileWriteFileExists { continue }
        }
        throw Failure("The folder has too many photos with the name \(name).")
    }
}

// MARK: - The sequence

/// The part of the camera connection that a photo needs.
@MainActor protocol CameraPort: AnyObject {
    var openedAt: Date { get }
    func send(_ c: Command, timeout: Double) async throws -> Data
}

struct SavedPhoto: Equatable { let file: URL, warning: String? }
enum PhotoResult: Equatable { case saved([SavedPhoto]), refused(String), noPhoto(String), unknown(String) }

@MainActor struct PhotoTaker {
    let camera: CameraPort, folder: PhotoFolder

    private func read() async throws -> [UInt16: Property] { try properties(in: try await camera.send(.allProperties, timeout: 5)) }

    /// Presses the shutter one time. It never repeats a press.
    func take() async -> PhotoResult {
        let permit: PhotoPermit
        do {
            _ = try await saveWaiting()   // An old photo in the camera memory must not count as the new one.
            // The a7 III needs 3 seconds after the connection before it can take a photo.
            let wait = 3 - Date().timeIntervalSince(camera.openedAt)
            if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
            switch PhotoPermit.check(try await read()) {
            case .success(let p): permit = p
            case .failure(let why): return .refused(why.description)
            }
        } catch { return .refused("\(error)") }

        var problem: String?
        do {
            _ = try await camera.send(.press(.half, permit), timeout: 5)
            _ = try await camera.send(.press(.full, permit), timeout: 5)
            try await holdForFocus(permit)
        } catch { problem = "\(error)" }
        for button in [ShutterButton.full, .half] where !(await release(button)) {
            problem = "The app could not release the shutter button. Disconnect the USB cable."
        }

        let end = Date().addingTimeInterval(permit.limit)
        do {
            while Date() < end {
                if WaitingPhoto(try await read()) != nil { return .saved(try await saveWaiting()) }
                try await Task.sleep(for: .milliseconds(150))
            }
        } catch { return .unknown("The result of the photo is unknown. \(error)") }
        if let problem { return .unknown("The result of the photo is unknown. \(problem)") }
        return .noPhoto("The camera took no photo. Possibly it did not find the focus.")
    }

    /// Holds the button until the camera has the focus or gives up, for 2 seconds at most.
    private func holdForFocus(_ permit: PhotoPermit) async throws {
        if permit.manualFocus { return try await Task.sleep(for: .milliseconds(100)) }
        let end = Date().addingTimeInterval(2)
        while Date() < end {
            let all = try await read()
            if [2, 3, 6].contains(all[0xD213]?.current) || WaitingPhoto(all) != nil { return }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private func release(_ button: ShutterButton) async -> Bool {
        for _ in 1...3 { if (try? await camera.send(.release(button), timeout: 3)) != nil { return true } }
        return false
    }

    /// Moves all finished photos from the camera memory to the folder.
    func saveWaiting() async throws -> [SavedPhoto] {
        var saved: [SavedPhoto] = []
        for _ in 1...50 {
            guard let photo = WaitingPhoto(try await read()) else { break }
            let file = try PhotoFile(try await camera.send(.photoInfo(photo), timeout: 10))
            try folder.prepare(for: file.size)
            let data = try await camera.send(.photoData(photo), timeout: 90)
            let warning = data.count == file.size ? nil : "The file has \(data.count) bytes, but the camera reported \(file.size)."
            do { saved.append(SavedPhoto(file: try folder.save(file.name, data), warning: warning)) } catch {
                // The camera has no copy in its memory now, so the app tries a second folder before it reports the error.
                let second = PhotoFolder(url: FileManager.default.temporaryDirectory)
                saved.append(SavedPhoto(file: try second.save(file.name, data), warning: "Move this file. The app could not use the photo folder: \(error)"))
            }
            try await Task.sleep(for: .milliseconds(200))   // The count in the camera needs a moment to change.
        }
        return saved
    }
}
