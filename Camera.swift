// The USB connection to the camera.
import Foundation
import ImageCaptureCore

enum ShutterButton { case half, full; var code: UInt16 { self == .half ? 0xD2C1 : 0xD2C2 } }

/// The complete set of commands.
enum Command {
    case connect(phase: UInt32), propertyList, allProperties, previewFrame   // These commands only read or open the session.
    case set(DirectWrite), step(Dial, Step)                                  // These commands change a setting.
    case press(ShutterButton, PhotoPermit), release(ShutterButton)           // These commands take a photo.
    case photoInfo(WaitingPhoto), photoData(WaitingPhoto)                    // These commands move a photo to the Mac.

    var code: UInt16 {
        switch self {
        case .connect: 0x9201
        case .propertyList: 0x9202
        case .allProperties: 0x9209
        case .previewFrame: 0x1009
        case .set: 0x9205
        case .step, .press, .release: 0x9207
        case .photoInfo: 0x1008
        case .photoData: 0x1009
        }
    }
    var params: [UInt32] {
        switch self {
        case .connect(let phase): [phase, 0, 0]
        case .propertyList: [0xC8]
        case .allProperties: []
        case .previewFrame: [0xFFFF_C002]   // The object that holds the newest live view frame.
        case .set(let write): [UInt32(write.code)]
        case .step(let dial, _): [UInt32(dial.setting.code)]
        case .press(let button, _), .release(let button): [UInt32(button.code)]
        case .photoInfo, .photoData: [0xFFFF_C001]   // The object that holds the oldest finished photo.
        }
    }
    var payload: Data? {
        switch self {
        case .connect, .propertyList, .allProperties, .previewFrame, .photoInfo, .photoData: nil
        case .set(let write): write.payload
        case .step(_, let step): bytes(step.code)
        case .press: bytes(UInt16(2))
        case .release: bytes(UInt16(1))
        }
    }
}

struct Refused: Error, CustomStringConvertible { let code: UInt16; var description: String { "The camera replied 0x\(String(code, radix: 16))." } }

/// A result that arrives one time: the first value wins, and a later one has no effect.
@MainActor final class Once<T: Sendable> {
    private var result: Result<T, Error>?; private var waiter: CheckedContinuation<T, Error>?
    func set(_ r: Result<T, Error>) {
        guard result == nil else { return }
        result = r; waiter?.resume(with: r); waiter = nil
    }
    func value(timeout: Double, _ what: String) async throws -> T {
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
            self?.set(.failure(Failure("\(what): no reply after \(Int(timeout)) seconds.")))
        }
        if let result { return try result.get() }
        return try await withCheckedThrowingContinuation { waiter = $0 }
    }
}

/// Finds Sony cameras. It gives one item for each camera that connects.
@MainActor final class CameraFinder: NSObject, @preconcurrency ICDeviceBrowserDelegate {
    let cameras: AsyncStream<ICCameraDevice>
    private let found: AsyncStream<ICCameraDevice>.Continuation, browser = ICDeviceBrowser()
    override init() { (cameras, found) = AsyncStream.makeStream(); super.init() }
    func start() {
        browser.delegate = self
        browser.browsedDeviceTypeMask = ICDeviceTypeMask(rawValue: ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue)!
        browser.start()
    }
    func stop() { browser.stop(); found.finish() }
    func tryAgain(_ c: ICCameraDevice) { found.yield(c) }
    func deviceBrowser(_ b: ICDeviceBrowser, didAdd d: ICDevice, moreComing: Bool) {
        if d.usbVendorID == 0x054C, let c = d as? ICCameraDevice { found.yield(c) }
    }
    func deviceBrowser(_ b: ICDeviceBrowser, didRemove d: ICDevice, moreGoing: Bool) {}
}

/// One session with one camera. The model sends one command at a time.
@MainActor final class CameraLink: NSObject, CameraPort, @preconcurrency ICCameraDeviceDelegate {
    let device: ICCameraDevice
    private(set) var openedAt = Date.distantFuture
    private(set) var removed = false
    private let opened = Once<Bool>(), closed = Once<Bool>(); private var transaction: UInt32 = 1
    init(_ d: ICCameraDevice) { device = d; super.init(); d.delegate = self }

    func open() async throws {
        requestOpen()
        // macOS can ask the user for a permission here, so this limit is long.
        _ = try await opened.value(timeout: 120, "Open the session")
        for phase: UInt32 in [1, 2] { _ = try await send(.connect(phase: phase)) }
        _ = try await send(.propertyList); _ = try await send(.connect(phase: 3))
        openedAt = Date()
        try await Task.sleep(for: .seconds(2))   // The first values after the connection are not valid yet.
    }
    func close() async {
        guard !removed, device.hasOpenSession else { return }
        requestClose()
        do { _ = try await closed.value(timeout: 4, "Close the session") } catch { print("warning: \(error)") }
    }
    /// Ends the wait for the session, so that the app can stop while macOS asks for a permission.
    func cancelOpen() { opened.set(.failure(Failure("The app stops."))) }
    // These calls are synchronous, because the async forms wait with no time limit.
    private func requestOpen() { device.requestOpenSession() }
    private func requestClose() { device.requestCloseSession() }

    func send(_ c: Command) async throws -> Data { try await send(c, timeout: 5) }
    func send(_ c: Command, timeout: Double) async throws -> Data {
        guard !removed else { throw Failure("The camera disconnected.") }
        let packet = bytes(UInt32(12 + 4 * c.params.count)) + bytes(UInt16(1)) + bytes(c.code) + bytes(transaction)
            + c.params.reduce(Data()) { $0 + bytes($1) }
        transaction += 1
        let reply = Once<Data>()
        device.requestSendPTPCommand(packet, outData: c.payload) { data, response, error in
            let r = [UInt8](response)
            DispatchQueue.main.async {
                if let error { return reply.set(.failure(error)) }
                guard r.count >= 8, r[4] == 3 else { return reply.set(.failure(Failure("The camera sent a bad reply."))) }
                let code = UInt16(r[6]) | UInt16(r[7]) << 8
                reply.set(code == 0x2001 ? .success(data) : .failure(Refused(code: code)))
            }
        }
        return try await reply.value(timeout: timeout, "Command 0x\(String(c.code, radix: 16))")
    }
    func device(_ d: ICDevice, didOpenSessionWithError e: Error?) { opened.set(e.map { .failure($0) } ?? .success(true)) }
    func device(_ d: ICDevice, didCloseSessionWithError e: Error?) { closed.set(e.map { .failure($0) } ?? .success(true)) }
    func didRemove(_ d: ICDevice) { removed = true; opened.set(.failure(Failure("The camera disconnected."))) }
    func cameraDevice(_ c: ICCameraDevice, didAdd i: [ICCameraItem]) {}
    func cameraDevice(_ c: ICCameraDevice, didRemove i: [ICCameraItem]) {}
    func cameraDevice(_ c: ICCameraDevice, didReceiveThumbnail t: CGImage?, for i: ICCameraItem, error: Error?) {}
    func cameraDevice(_ c: ICCameraDevice, didReceiveMetadata m: [AnyHashable: Any]?, for i: ICCameraItem, error: Error?) {}
    func cameraDevice(_ c: ICCameraDevice, didRenameItems i: [ICCameraItem]) {}
    func cameraDeviceDidChangeCapability(_ c: ICCameraDevice) {}
    func cameraDevice(_ c: ICCameraDevice, didReceivePTPEvent e: Data) {}
    func deviceDidBecomeReady(withCompleteContentCatalog d: ICCameraDevice) {}
    func cameraDeviceDidRemoveAccessRestriction(_ d: ICDevice) {}
    func cameraDeviceDidEnableAccessRestriction(_ d: ICDevice) {}
}
