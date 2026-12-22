import Foundation

// Tests for Shared/FireShutterState.swift, run by scripts/test-fire-shutter.sh.

var failures = 0
func check(_ condition: Bool, _ what: String, line: Int = #line) {
    if !condition { failures += 1; print("FAIL line \(line): \(what)") }
}
let now = Date(timeIntervalSince1970: 1_800_000_000)
func shown(_ state: FireShutterState, after seconds: TimeInterval) -> FireShutterState {
    SavedFireShutterState(state: state, at: now).current(now: now.addingTimeInterval(seconds))
}

let done = FireShutterState.done(message: "Shot taken"), failed = FireShutterState.failed(message: "Camera not found")
check(shown(done, after: 0) == done, "shows the result")
check(shown(done, after: 5.9) == done, "still there just before 6 s")
check(shown(done, after: 6) == .idle, "wears off after 6 s")
check(shown(failed, after: 5) == failed, "shows the failure")
check(shown(failed, after: 6.1) == .idle, "a failure wears off too")

let connecting = FireShutterState.connecting(cameraName: "PEN-F")
check(shown(connecting, after: 12) == connecting, "connecting lasts as long as a press can")
check(shown(connecting, after: 30) == .idle, "never sticks on Connecting")
check(shown(.firing, after: 31) == .idle, "never sticks on Firing")

let exposing = FireShutterState.exposing(until: now.addingTimeInterval(120))
check(shown(exposing, after: 119) == exposing, "exposing until its end")
check(shown(exposing, after: 120) == .idle, "then idle")
check(shown(done, after: -60) == .idle, "the clock was set back")
check(shown(.idle, after: 0) == .idle, "idle stays idle")

for state in [.idle, connecting, .connecting(cameraName: nil), .firing, exposing, done, failed] {
    let data = try JSONEncoder().encode(SavedFireShutterState(state: state, at: now))
    check(try JSONDecoder().decode(SavedFireShutterState.self, from: data).state == state, "survives saving: \(state)")
    check(!state.title.isEmpty && state.title.count <= 30, "a title that fits: \(state.title)")
}
check(done.status == "Shot taken" && failed.status == "Camera not found", "the status line")
check(connecting.status == "PEN-F", "names the camera while connecting")
check(FireShutterState.idle.status == nil, "no status when idle")

print(failures == 0 ? "FireShutterState: all checks passed" : "FireShutterState: \(failures) failed")
exit(failures == 0 ? 0 : 1)
