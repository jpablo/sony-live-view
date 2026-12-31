// The owner of the camera connection. One loop sends all commands, so two commands never run at the same time.
import AppKit
import ImageCaptureCore
import Observation

@MainActor @Observable final class CameraModel {
    enum State: Equatable { case searching, connecting, live, failed(String) }
    enum Message: Equatable { case done(String), problem(String) }

    private(set) var state = State.searching
    private(set) var frame: NSImage?
    private(set) var readings: [Setting: Reading] = [:]
    private(set) var pending: Choice?          // The change that the loop will make or makes now.
    private(set) var message: Message?
    @ObservationIgnored private(set) var frameCount = 0

    @ObservationIgnored private let finder = CameraFinder()
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var stopping = false
    @ObservationIgnored private var link: CameraLink?
    @ObservationIgnored private var failedDevice: ICCameraDevice?

    func start() {
        guard loop == nil else { return }
        finder.start()
        loop = Task { await run() }
    }
    /// Waits until the loop closes the session.
    func stop() async { stopping = true; finder.stop(); link?.cancelOpen(); await loop?.value }

    func tryAgain() {
        guard let d = failedDevice else { return }
        failedDevice = nil; state = .connecting; finder.tryAgain(d)
    }

    /// The only way to change a setting. The control calls it with a value that the user chose.
    func request(_ setting: Setting, _ value: UInt64) {
        guard state == .live, pending == nil, let r = readings[setting], r.changeable, r.current != value,
              let choice = r.choices.first(where: { $0.value == value }) else { return }
        message = nil; pending = choice
    }

    private func run() async {
        for await device in finder.cameras {
            if stopping { break }
            state = .connecting; message = nil
            let link = CameraLink(device); self.link = link
            do { try await link.open(); try await serve(link) } catch {
                state = link.removed ? .searching : .failed("\(error)")
                failedDevice = link.removed ? nil : device
            }
            await link.close(); self.link = nil
            frame = nil; readings = [:]; pending = nil
            if stopping { break }
        }
    }

    private func serve(_ link: CameraLink) async throws {
        var nextRead = Date.distantPast, lastFrame = Date()
        while !stopping {
            if Date() >= nextRead { show(try properties(in: try await link.send(.allProperties))); nextRead = Date().addingTimeInterval(0.5) }
            state = .live
            if let choice = pending {
                message = await apply(choice, link)
                pending = nil; nextRead = .distantPast
            }
            if try await showFrame(link) { lastFrame = Date() }
            else if Date().timeIntervalSince(lastFrame) > 8 { throw Failure("The camera sent no picture for 8 seconds.") }
            else { try await Task.sleep(for: .milliseconds(10)) }
        }
    }

    /// Shows the newest frame. False means that the camera has no new frame yet.
    private func showFrame(_ link: CameraLink) async throws -> Bool {
        do {
            guard let data = jpeg(in: try await link.send(.previewFrame)), let image = NSImage(data: data) else { return false }
            frame = image; frameCount += 1
            return true
        } catch is Refused { return false }
    }

    private func show(_ all: [UInt16: Property]) {
        let new = Dictionary(uniqueKeysWithValues: Setting.allCases.compactMap { s in Reading(s, in: all).map { (s, $0) } })
        if new != readings { readings = new }   // Without this check, an open menu can close.
    }

    /// Changes one setting. It checks the choice against new data first, and it reports success only after the camera shows the value.
    private func apply(_ choice: Choice, _ link: CameraLink) async -> Message {
        let s = choice.setting
        do {
            guard let r = Reading(s, in: try properties(in: try await link.send(.allProperties))), r.changeable, r.choices.contains(choice) else {
                return .problem("The camera does not permit this change to \(s.name) now.")
            }
            if let write = choice.directWrite {
                var reply = ""
                do { _ = try await link.send(.set(write)) } catch { reply = " \(error)" }   // The read below shows the real result.
                let seen = try await read(s, link, seconds: 5) { $0 == choice.value }
                return seen == choice.value ? .done("\(s.name) is now \(choice.name).")
                    : .problem("\(s.name) did not change to \(choice.name). It is \(s.label(seen)?.name ?? "another value").\(reply)")
            }
            return try await stepISO(to: choice, from: r, link)
        } catch { return .problem("The result of the change to \(s.name) is unknown. \(error)") }
    }

    private func stepISO(to choice: Choice, from start: Reading, _ link: CameraLink) async throws -> Message {
        let order = start.choices.map(\.value); var now = start.current, last: Step?
        for _ in 0...order.count {
            switch isoMove(from: now, to: choice.value, order: order, last: last) {
            case .done: return .done("ISO is now \(choice.name).")
            case .impossible: return .problem("The camera cannot go to \(choice.name). The ISO is \(Setting.iso.label(now)?.name ?? "another value").")
            case .step(let step):
                _ = try await link.send(.stepISO(step))
                let before = now
                now = try await read(.iso, link, seconds: 3) { $0 != before }
                guard now != before else { return .problem("The ISO did not move. It is \(Setting.iso.label(now)?.name ?? "another value").") }
                last = step
                _ = try await showFrame(link)
            }
        }
        return .problem("The ISO did not reach \(choice.name).")
    }

    /// Reads until the condition is true or the time ends. It returns the last value.
    private func read(_ s: Setting, _ link: CameraLink, seconds: Double, until done: (UInt64) -> Bool) async throws -> UInt64 {
        let end = Date().addingTimeInterval(seconds)
        while true {
            let all = try properties(in: try await link.send(.allProperties))
            guard let value = all[s.code]?.current else { throw Failure("The camera does not report \(s.name).") }
            show(all)
            if done(value) || Date() >= end { return value }
            try await Task.sleep(for: .milliseconds(80))
        }
    }
}
