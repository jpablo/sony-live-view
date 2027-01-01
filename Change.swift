// One change of a setting: the check before it, the write or the steps, and the check after it.
import Foundation

/// The result of a job.
enum Message: Equatable { case done(String), problem(String) }

@MainActor struct SettingChanger {
    let camera: CameraPort
    var limit = 3.0                                  // The time in seconds for the camera to show a move.
    let show: ([UInt16: Property]) -> Void           // Gets all new data, so that the window shows each step.
    let betweenSteps: () async throws -> Void

    /// Changes one setting. It checks the choice against new data first, and it reports success only after the camera shows the value.
    func apply(_ choice: Choice) async -> Message {
        let s = choice.setting
        do {
            let all = try properties(in: try await camera.send(.allProperties, timeout: 5))
            guard let r = Reading(s, in: all), r.changeable, r.choices.contains(choice) else { return .problem(notPermitted(s)) }
            switch choice.way {
            case .steps(let dial): return try await move(dial, to: choice, from: r)
            case .write(let write):
                var reply = ""
                do { _ = try await camera.send(.set(write), timeout: 5) } catch { reply = " \(error)" }   // The read below shows the real result.
                let seen = try await read(s, seconds: 5) { $0.current == choice.value }
                return seen.current == choice.value ? .done("\(s.name) is now \(choice.name).")
                    : .problem("\(s.name) did not change to \(choice.name). It is \(seen.currentName).\(reply)")
            }
        } catch { return .problem("The result of the change to \(s.name) is unknown. \(error)") }
    }
    private func notPermitted(_ s: Setting) -> String {
        "The camera does not permit this change to \(s.name) now." + (s.whenLocked.map { " \($0)" } ?? "")
    }

    /// Moves to the choice by steps. Each move must go in the correct direction, so the search always ends.
    private func move(_ dial: Dial, to choice: Choice, from start: Reading) async throws -> Message {
        let s = dial.setting; var now = start, last: Step?
        while true {
            switch nextMove(s, from: now.current, to: choice.value, order: now.choices.map(\.value), last: last) {
            case .done: return .done("\(s.name) is now \(choice.name).")
            case .passed: return .problem("The camera does not stop at \(choice.name) with its settings now. \(s.name) is \(now.currentName).")
            case .unknownPosition: return .problem("The camera cannot go to \(choice.name) from this value. \(s.name) is \(now.currentName).")
            case .step(let step):
                guard now.changeable else { return .problem("\(notPermitted(s)) The change stopped at \(now.currentName).") }
                let before = now
                _ = try await camera.send(.step(dial, step), timeout: 5)
                now = try await read(s, seconds: limit) { $0.current != before.current }
                guard now.current != before.current else {
                    return .problem("\(s.name) stays at \(now.currentName). The camera or the lens does not go to \(choice.name) now.")
                }
                if let a = s.position(before.current), let b = s.position(now.current), (b > a) != step.up {
                    return .problem("\(s.name) moved away from \(choice.name), so the app stopped. It is \(now.currentName).")
                }
                last = step
                try await betweenSteps()
            }
        }
    }

    /// Reads until the condition is true or the time ends. It returns the last value.
    private func read(_ s: Setting, seconds: Double, until done: (Reading) -> Bool) async throws -> Reading {
        let end = Date().addingTimeInterval(seconds)
        while true {
            let all = try properties(in: try await camera.send(.allProperties, timeout: 5))
            guard let r = Reading(s, in: all) else { throw Failure("The camera does not report \(s.name).") }
            show(all)
            if done(r) || Date() >= end { return r }
            try await Task.sleep(for: .milliseconds(80))
        }
    }
}
