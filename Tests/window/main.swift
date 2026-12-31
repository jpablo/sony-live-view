// Shows the real window with the camera, saves pictures of it, and counts frames.
// With "change", it also changes JPEG Image Size and ISO, and restores each value.
// Use: window <output folder> [change]
import SwiftUI

setvbuf(stdout, nil, _IOLBF, 0)
let out = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true), change = CommandLine.arguments.dropFirst(2).first == "change"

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
    let start = Date(); m.request(s, v)
    _ = await wait(40) { m.pending == nil }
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

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
Task { @MainActor in
    let model = CameraModel()
    let w = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 1180, height: 640), styleMask: [.titled], backing: .buffered, defer: false)
    w.title = "Sony Live View test"; w.contentView = NSHostingView(rootView: ContentView(model: model)); w.orderFront(nil)
    model.start()
    let code = await test(model, w)
    await model.stop(); print("session closed"); exit(code)
}
app.run()
