// The owner of the camera connection. One loop sends all commands, so two commands never run at the same time.
import AppKit
import ImageCaptureCore
import Observation

@MainActor @Observable final class CameraModel {
    enum State: Equatable { case searching, connecting, live, failed(String) }
    enum Action: Equatable { case change(Choice), photo }
    struct Job { let action: Action, fromClaude: Bool, reply: ((Message) -> Void)? }

    private(set) var state = State.searching
    private(set) var frame: NSImage?
    private(set) var readings: [Setting: Reading] = [:]
    private(set) var info: CameraInfo?
    private(set) var photoProblem: String?     // Why a photo is not possible now. Nil when it is possible.
    private(set) var lastPhoto: URL?
    private(set) var job: Job?                 // The work that the loop will do or does now.
    private(set) var message: Message?
    var claudeMayControl = true
    var controlProblem: String?
    @ObservationIgnored private(set) var frameCount = 0
    @ObservationIgnored private(set) var latestJPEG: Data?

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

    /// Changes a setting for the window, with a value that the user chose.
    func change(_ setting: Setting, to value: UInt64) {
        guard let r = readings[setting], r.changeable, r.current != value, let choice = r.choices.first(where: { $0.value == value }) else { return }
        begin(Job(action: .change(choice), fromClaude: false, reply: nil))
    }
    /// Takes one photo for the window.
    func takePhoto() { begin(Job(action: .photo, fromClaude: false, reply: nil)) }
    /// Does one action for the command tool, and waits for the result.
    func perform(_ action: Action) async -> Message {
        await withCheckedContinuation { c in begin(Job(action: action, fromClaude: true, reply: { c.resume(returning: $0) })) }
    }
    var notReady: String {
        switch state {
        case .searching: "The app finds no camera. Set USB Connection to PC Remote, and connect the cable."
        case .connecting: "The app connects to the camera now. Try again in some seconds."
        case .failed(let why): "The camera did not connect. \(why)"
        case .live: "The camera sent no data yet. Try again."
        }
    }
    /// The only start of a job. The app does one job at a time, and each job gets exactly one result.
    private func begin(_ new: Job) {
        guard state == .live else { new.reply?(.problem(notReady)); return }
        guard job == nil else { new.reply?(.problem("The app does another job now. Try again.")); return }
        message = nil; job = new
    }
    private func finish(_ result: Message) { message = result; let done = job; job = nil; done?.reply?(result) }

    private func run() async {
        for await device in finder.cameras {
            if stopping { break }
            state = .connecting; message = nil
            let link = CameraLink(device); self.link = link
            do { try await link.open(); try await serve(link) } catch {
                state = link.removed ? .searching : .failed("\(error)")
                failedDevice = link.removed ? nil : device
            }
            if job != nil { finish(.problem("The connection ended, so the result is unknown.")) }
            await link.close(); self.link = nil
            frame = nil; latestJPEG = nil; readings = [:]; info = nil; photoProblem = nil
            if stopping { break }
        }
    }

    private func serve(_ link: CameraLink) async throws {
        let photos = PhotoTaker(camera: link, folder: .standard)
        let changer = SettingChanger(camera: link, show: { self.show($0) }, betweenSteps: { _ = try await self.showFrame(link) })
        var nextRead = Date.distantPast, lastFrame = Date(), nextSave = Date.distantPast
        while !stopping {
            if Date() >= nextRead {
                let all = try properties(in: try await link.send(.allProperties))
                show(all); nextRead = Date().addingTimeInterval(0.5)
                // A photo from the shutter button on the camera also goes to the Mac.
                if WaitingPhoto(all) != nil, Date() >= nextSave {
                    do { message = report(try await photos.saveWaiting()) } catch {
                        message = .problem("The app could not save a photo. \(error)"); nextSave = Date().addingTimeInterval(10)
                    }
                    lastFrame = Date()
                }
            }
            state = .live
            if let job {
                switch job.action {
                case .change(let choice): finish(await changer.apply(choice))
                case .photo:
                    switch await photos.take() {
                    case .saved(let files): finish(report(files))
                    case .refused(let why), .noPhoto(let why), .unknown(let why): finish(.problem(why))
                    }
                }
                nextRead = .distantPast; lastFrame = Date()   // The live view stops during a long exposure.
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
            frame = image; latestJPEG = data; frameCount += 1
            return true
        } catch is Refused { return false }
    }

    /// The tests also use this function, with recorded data.
    func show(_ all: [UInt16: Property]) {
        let new = Dictionary(uniqueKeysWithValues: Setting.allCases.compactMap { s in Reading(s, in: all).map { (s, $0) } })
        if new != readings { readings = new }   // Without this check, an open menu can close.
        let newInfo = CameraInfo(all)
        if newInfo != info { info = newInfo }
        let problem: String? = if case .failure(let why) = PhotoPermit.check(all) { why.description } else { nil }
        if problem != photoProblem { photoProblem = problem }
    }

    private func report(_ files: [SavedPhoto]) -> Message {
        guard let last = files.last else { return .problem("The camera reported a photo, but the app found no file.") }
        lastPhoto = last.file
        let text = files.map { "Photo saved: \($0.file.path)" + ($0.warning.map { " \($0)" } ?? "") }.joined(separator: "\n")
        return files.contains { $0.warning != nil } ? .problem(text) : .done(text)
    }
}
