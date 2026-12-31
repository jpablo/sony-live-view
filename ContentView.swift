import SwiftUI

struct ContentView: View {
    let model: CameraModel
    var body: some View {
        HStack(spacing: 0) {
            Preview(model: model).frame(minWidth: 480, maxWidth: .infinity, minHeight: 420, maxHeight: .infinity)
            Divider()
            Controls(model: model).frame(width: 330)
        }
    }
}

private struct Preview: View {
    let model: CameraModel
    var body: some View {
        ZStack {
            Color.black
            if let frame = model.frame {
                Image(nsImage: frame).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .accessibilityLabel("Live view from the camera")
            } else {
                Status(model: model).padding(32)
            }
        }
    }
}

private struct Status: View {
    let model: CameraModel
    var body: some View {
        VStack(spacing: 12) {
            switch model.state {
            case .searching:
                Text("Connect the camera").font(.title2)
                Text("Set the camera to ON. On the camera, set USB Connection to PC Remote. Then connect the USB cable.")
            case .connecting, .live:
                ProgressView().controlSize(.large).tint(.white)
                Text("The app connects to the camera…")
                Text("macOS can ask for access to a removable volume. The app needs this access to use the camera.")
            case .failed(let reason):
                Text("The camera did not connect").font(.title2)
                Text(reason)
                Text("Close other camera programs. Make sure that USB Connection is set to PC Remote. Then try again.")
                Button("Try Again") { model.tryAgain() }
            }
        }
        .multilineTextAlignment(.center).foregroundStyle(.white).frame(maxWidth: 420)
    }
}

private struct Controls: View {
    let model: CameraModel
    private let groups: [(String, [Setting])] = [
        ("Focus and drive", [.focusArea, .driveMode]),
        ("Exposure and color", [.iso, .whiteBalance, .dRangeOptimizer]),
        ("Image file", [.fileFormat, .jpegSize, .aspectRatio]),
    ]
    var body: some View {
        VStack(spacing: 0) {
            Form {
                ForEach(groups, id: \.0) { title, settings in
                    Section(title) { ForEach(settings) { SettingRow(model: model, setting: $0) } }
                }
            }
            .formStyle(.grouped)
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                switch (model.pending, model.message) {
                case (let choice?, _): Label("The app sets \(choice.setting.name) to \(choice.name)…", systemImage: "hourglass")
                case (nil, .done(let text)): Label(text, systemImage: "checkmark.circle").foregroundStyle(.green)
                case (nil, .problem(let text)): Label(text, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                case (nil, nil): Label("Choose a value to change the camera.", systemImage: "camera")
                }
                Text("This app does not save photos. Before you take photos, close the app and set USB Connection to Mass Storage.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading).padding(14).background(Color(nsColor: .windowBackgroundColor))
        }
    }
}

private struct SettingRow: View {
    let model: CameraModel, setting: Setting
    var body: some View {
        let reading = model.readings[setting]
        VStack(alignment: .leading, spacing: 4) {
            Picker(setting.name, selection: Binding(get: { reading?.current ?? 0 }, set: { model.request(setting, $0) })) {
                if let reading {
                    if !reading.choices.contains(where: { $0.value == reading.current }) { Text(reading.currentName).tag(reading.current) }
                    ForEach(groups(reading.choices), id: \.0) { title, choices in
                        if title.isEmpty { items(choices) } else { Section(title) { items(choices) } }
                    }
                } else { Text("—").tag(UInt64(0)) }
            }
            .pickerStyle(.menu)
            .disabled(reading?.changeable != true || model.pending != nil)
            if let note = setting.note { Text(note).font(.caption).foregroundStyle(.secondary) }
        }
    }
    private func items(_ choices: [Choice]) -> some View { ForEach(choices, id: \.value) { Text($0.name).tag($0.value) } }
    /// The groups in the order of the camera, with each title one time.
    private func groups(_ choices: [Choice]) -> [(String, [Choice])] {
        var titles: [String] = []
        for c in choices where !titles.contains(c.group) { titles.append(c.group) }
        return titles.map { t in (t, choices.filter { $0.group == t }) }
    }
}
