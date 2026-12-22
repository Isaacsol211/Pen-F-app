#if DEBUG
import Foundation

/// Debug builds only: `-linkTest <scenario> <brand> <127.0.0.1:port>` connects to a mock started with
/// `--drop-after` / `--drop-for`, does what the scenario says and logs every change with its time as
/// "LINKTEST …" lines on stderr.
///
///   watch     stays connected with live view on
///   idle      stays connected with live view off
///   bulb      a Bulb exposure with a 5 s timer (Olympus; the mock's drop should cover its end)
///   interval  eight frames, 1.5 s apart
///   exposure  one 30 s exposure (mock_penf.py --expose)
@MainActor
enum LinkSelfTest {
    static func runIfRequested(_ camera: CameraModel) {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-linkTest"), i + 3 < args.count, args[i + 3].hasPrefix("127.") else { return }
        camera.setBrand(CameraBrand(rawValue: args[i + 2]))
        camera.host = args[i + 3]
        Task { await run(camera, scenario: args[i + 1]) }
    }

    private static func run(_ camera: CameraModel, scenario: String) async {
        await camera.connect()
        let started = Date()
        func say(_ text: String) {
            debugLog(String(format: "LINKTEST %@ %5.1f s  %@", Date().formatted(.iso8601.time(includingFractionalSeconds: true)),
                            Date().timeIntervalSince(started), text))
        }
        guard camera.phase == .connected else { return say("couldn't connect: \(camera.lastError ?? "?")") }
        let watcher = Task { @MainActor in
            var last = ""
            while !Task.isCancelled {
                let frames = camera.lastFrameAt.map { Date().timeIntervalSince($0) < 1.2 } ?? false
                let now = "phase=\(camera.phase) \(linkText(camera)) frames=\(frames) shooting=\(camera.isShooting) shots=\(camera.shotCounter) "
                    + "interval=\(camera.interval.done)/\(camera.interval.total) error=\(camera.lastError?.prefix(60) ?? "-")"
                if now != last { say(now); last = now }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        switch scenario {
        case "idle":
            await camera.stopLiveView()
        case "bulb":
            _ = await camera.setProperty("takemode", to: "M")
            _ = await camera.setProperty("shutspeedvalue", to: "livebulb")
            let timer = camera.bulbTimer
            camera.bulbTimer = 5
            say("Bulb starts, stops itself after 5 s")
            await camera.toggleOpenExposure()
            camera.bulbTimer = timer
        case "interval":
            camera.startInterval(IntervalPlan(count: 8, seconds: 1.5))
        case "exposure":
            _ = await camera.setProperty("takemode", to: "M")
            _ = await camera.setProperty("shutspeedvalue", to: "30\"")
            say("30 s exposure starts")
            await camera.shoot()
            say("exposure done")
        default: break
        }
        try? await Task.sleep(for: .seconds(scenario == "exposure" ? 8 : 40))
        watcher.cancel()
        say("DONE shots=\(camera.shotCounter) interval=\(camera.interval.done)/\(camera.interval.total)")
    }

    private static func linkText(_ camera: CameraModel) -> String { "link=\(camera.link)" }
}
#endif
