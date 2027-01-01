// Shows the real window and saves pictures of it.
// window: uses recorded data and no camera. It also opens a menu, and checks that the menu stays open when other values change.
// camera: uses the camera and counts frames. change: also changes JPEG Image Size and ISO, and restores each value.
// Use: window <output folder> <window|camera|change> <all-properties.bin>
import SwiftUI

setvbuf(stdout, nil, _IOLBF, 0)
let out = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true), mode = CommandLine.arguments[2], change = mode == "change"

@MainActor func wait(_ seconds: Double, until done: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end { if done() { return true }; try? await Task.sleep(for: .milliseconds(20)) }
    return done()
}
@MainActor func picture(_ w: NSWindow, _ name: String) {
    guard let v = w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return print("no picture \(name)") }
    v.cacheDisplay(in: v.bounds, to: rep)
    do { try rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name)) } catch { print("\(error)") }
}
/// Uses the same request as the control. True when the camera shows the value.
@MainActor func set(_ m: CameraModel, _ s: Setting, _ v: UInt64) async -> Bool {
    let start = Date(); m.change(s, to: v)
    _ = await wait(40) { m.job == nil }
    let ok = m.readings[s]?.current == v
    print("\(ok ? "pass" : "FAIL")  \(m.message.map { "\($0)" } ?? "no message") (\(String(format: "%.1f", Date().timeIntervalSince(start))) s)")
    return ok
}

@MainActor func test(_ m: CameraModel, _ w: NSWindow) async -> Int32 {
    picture(w, "1-start.png")
    guard await wait(30, until: { m.state == .live && m.frame != nil }) else { print("FAIL  not live: \(m.state)"); picture(w, "2-failed.png"); return 1 }
    let first = m.frameCount, start = Date()
    try? await Task.sleep(for: .seconds(5))
    print("pass  live: \(String(format: "%.1f", Double(m.frameCount - first) / Date().timeIntervalSince(start))) frames per second")
    for s in Setting.allCases { print("      \(s.name): \(m.readings[s]?.currentName ?? "none"), changeable \(m.readings[s]?.changeable ?? false)") }
    picture(w, "2-live.png")
    guard change else { return 0 }
    var code: Int32 = 0
    for (s, original, new) in [(Setting.jpegSize, UInt64(1), UInt64(2)), (.iso, isoAuto, 100)] {
        guard m.readings[s]?.current == original else { print("SKIPPED  \(s.name): unexpected start value"); code = 1; continue }
        if !(await set(m, s, new)) { code = 1 }
        picture(w, "3-\(s).png")
        var restored = false
        for _ in 1...3 where !restored { restored = m.readings[s]?.current == original ? true : await set(m, s, original) }
        if !restored { print("NOT RESTORED  \(s.name)"); return 3 }
    }
    return code
}

/// The recorded data with other exposure values, as the camera reports them in the mode M.
func recorded(_ all: [UInt16: Property], speed: UInt64, enabled: Bool) -> [UInt16: Property] {
    var out = all
    for s in [Setting.shutterSpeed, .aperture] {
        let p = all[s.code]!
        out[s.code] = Property(width: p.width, writable: false, enabled: enabled, current: s == .shutterSpeed ? speed : p.current, choices: p.choices)
    }
    return out
}
/// Sends a click to the window of this test only.
@MainActor func click(_ w: NSWindow, x: Double, fromTop y: Double) {
    let point = NSPoint(x: x, y: w.contentView!.bounds.height - y)
    for type in [NSEvent.EventType.leftMouseUp, .leftMouseDown] {
        let e = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                   context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!
        app.postEvent(e, atStart: true)   // The last event goes first.
    }
}

@MainActor func testWithNoCamera(_ m: CameraModel, _ w: NSWindow) async throws -> Int32 {
    let all = try properties(in: try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[3])))
    m.show(recorded(all, speed: 1 << 16 | 125, enabled: true)); try await Task.sleep(for: .milliseconds(500)); picture(w, "1-mode-M.png")
    m.show(all); try await Task.sleep(for: .milliseconds(500)); picture(w, "2-mode-P.png")
    var opened = 0, closed = 0
    let center = NotificationCenter.default
    nonisolated(unsafe) var menu: NSMenu?   // AppKit sends these notifications on the main thread.
    center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { opened += 1; menu = $0.object as? NSMenu }
    center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: nil) { _ in closed += 1 }
    click(w, x: 1136, fromTop: 306)   // The ISO menu.
    guard await wait(3, until: { opened > 0 }), let menu else { print("FAIL  the menu did not open"); return 1 }
    let titles = menu.items.map(\.title)
    guard titles.contains("ISO AUTO") else { print("FAIL  another menu opened: \(titles)"); menu.cancelTracking(); return 1 }
    for d in [60, 80, 100, 160, 200] as [UInt64] { m.show(recorded(all, speed: 1 << 16 | d, enabled: false)); try await Task.sleep(for: .milliseconds(300)) }
    let ok = closed == 0 && m.readings[.shutterSpeed]?.currentName == "1/200 s"
    print("\(ok ? "pass" : "FAIL")  an open menu stays open when the shutter speed changes with the light (closed \(closed) times, \(m.readings[.shutterSpeed]?.currentName ?? "no speed"))")
    menu.cancelTracking(); _ = await wait(2) { closed > 0 }
    return ok ? 0 : 1
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
Task { @MainActor in
    let model = CameraModel()
    let w = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 1180, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
    w.title = "Sony Live View test"; w.contentView = NSHostingView(rootView: ContentView(model: model)); w.orderFront(nil)
    if mode == "window" {
        do { exit(try await testWithNoCamera(model, w)) } catch { print("FAIL  \(error)"); exit(1) }
    }
    model.start()
    let code = await test(model, w)
    await model.stop(); print("session closed"); exit(code)
}
app.run()
