import SwiftUI

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = CameraModel()
    private let control = ControlServer()
    func applicationDidFinishLaunching(_ n: Notification) {
        model.start()
        do { try control.start { [model] in await model.handle($0) } } catch { model.controlProblem = "\(error)" }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ a: NSApplication) -> Bool { true }
    /// Closes the camera session before the app stops.
    func applicationShouldTerminate(_ a: NSApplication) -> NSApplication.TerminateReply {
        control.stop()
        Task { await model.stop(); print("session closed after \(model.frameCount) frames"); a.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }
}

@main struct LiveViewApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    var body: some Scene {
        Window("Sony Live View", id: "main") { ContentView(model: delegate.model) }
            .defaultSize(width: 1180, height: 700)
    }
}
