#if DEBUG
import Foundation

/// Debug builds only: `-fireFromControl <scenario> <127.0.0.1:port>` does what a press of the Fire Shutter
/// control does, against a mock PEN-F, and logs "FIRETEST …" lines on stderr.
///
///   shots    connects by itself, shoots, shoots again while connected, then twice at once
///   bulb     Bulb without a timer (refused), with a 5 s timer, and stopped by a second press
///   long     a 30 s exposure (mock_penf.py --expose), with a press during it
///   movie    starts and stops a recording
///   series   a press while an interval series runs (left alone)
///   stale    connected, but the camera is gone (--drop-after 5 --drop-for 60)
///   lost     a bulb running when the camera goes (--drop-after 5 --drop-for 60)
///   gone     not connected and no camera there (give a port nothing listens on)
///   new      no camera saved yet
@MainActor
enum FireShutterSelfTest {
    static func runIfRequested(_ camera: CameraModel) {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-fireFromControl"), i + 2 < args.count, args[i + 2].hasPrefix("127.") else { return }
        Task { await run(camera, scenario: args[i + 1], host: args[i + 2]) }
    }

    private static func run(_ camera: CameraModel, scenario: String, host: String) async {
        func say(_ text: String) { debugLog("FIRETEST \(text)") }
        func press(_ what: String) async {
            let started = Date()
            let answer = await camera.fireFromControl()
            say(String(format: "%@ → \"%@\" in %.1f s; control: %@; camera %@, shots %d, shooting %@, live view %@", what, answer,
                       Date().timeIntervalSince(started), FireShutterStore.current(now: Date()).title, "\(camera.phase)",
                       camera.shotCounter, "\(camera.isShooting)", "\(camera.liveViewRunning)"))
        }
        func shutter(_ value: String) async {
            _ = await camera.setProperty("takemode", to: "M")
            _ = await camera.setProperty("shutspeedvalue", to: value)
        }
        func wait(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

        let bulbTimer = camera.bulbTimer
        camera.savedCameras = scenario == "new" ? []
            : [SavedCamera(brand: .olympus, name: "PEN-F (mock)", host: host, lastUsed: Date())]
        if !["shots", "gone", "new"].contains(scenario) {
            camera.setBrand(.olympus)
            camera.host = host
            await camera.connect()
            guard camera.phase == .connected else { return say("couldn't connect") }
        }
        switch scenario {
        case "shots":
            await press("not connected")
            await wait(1)
            await press("connected")
            async let first: Void = press("two at once, 1st")
            async let second: Void = press("two at once, 2nd")
            _ = await (first, second)
            await wait(6.5)
            say("later the control says \(FireShutterStore.current(now: Date()).title)")
        case "bulb":
            await shutter("livebulb")
            camera.bulbTimer = 0
            await press("Bulb, no timer")
            camera.bulbTimer = 5
            await press("Bulb, 5 s timer")
            await wait(7)
            say("after 7 s: shooting \(camera.isShooting), control \(FireShutterStore.current(now: Date()).title)")
            camera.bulbTimer = 60
            await press("Bulb, 60 s timer")
            await wait(2)
            await press("again, to stop it")
        case "long":
            await shutter("30\"")
            await press("30 s exposure")
            await press("again during it")
            await wait(24)
            say("at the end: shooting \(camera.isShooting), shots \(camera.shotCounter), control \(FireShutterStore.current(now: Date()).title)")
        case "movie":
            _ = await camera.setProperty("takemode", to: "movie")
            await press("start a movie")
            await wait(2)
            await press("again")
        case "series":
            camera.startInterval(IntervalPlan(count: 4, seconds: 3))
            await wait(1)
            await press("during a series")
            say("series running: \(camera.interval.running)")
        case "stale":
            await wait(8)
            await press("the camera is gone")
            await wait(3)
        case "lost":
            await shutter("livebulb")
            camera.bulbTimer = 60
            await press("Bulb, 60 s timer")
            await wait(7)
            await press("to stop it, but the camera is gone")
        default:
            await press("no camera")
            await wait(3)
        }
        camera.bulbTimer = bulbTimer
        say("DONE phase=\(camera.phase) error=\(camera.lastError ?? "-")")
    }
}
#endif
