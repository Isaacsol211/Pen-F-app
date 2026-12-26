import UIKit

/// A press of the Fire Shutter control, which has about 30 s in the background (see `FireShutterIntent`).
extension CameraModel {
    /// What a press came to: `short` for the control (about 30 characters), `long` for Siri and Shortcuts.
    struct FireResult: Equatable {
        var state: FireShutterState
        var long: String

        static func done(_ short: String, _ long: String? = nil) -> Self { .init(state: .done(message: short), long: long ?? short) }
        static func failed(_ short: String, _ long: String? = nil) -> Self { .init(state: .failed(message: short), long: long ?? short) }
    }

    /// The longest timed bulb a press starts with the app off the screen. iOS stops the app some 30 s
    /// later, and with it the timer that has to close the shutter.
    static let longestBackgroundBulb: Double = 20

    /// Connects if need be, takes a photo (or stops the exposure or movie that's running) and says how it
    /// went. Never joins Wi-Fi, which iOS only allows on screen, and never starts live view. Every way
    /// out saves a final state, so the control can't stick on "Connecting".
    func fireFromControl() async -> String {
        // A second press while the first is still at it.
        guard !firingFromControl else { return "Already taking a photo" }
        firingFromControl = true
        defer { firingFromControl = false }
        debugLog("fire: pressed, in \(Bundle.main.bundleIdentifier ?? "?"), camera \(phase)")
        let background = BackgroundTime("Fire Shutter")
        let started = Date()
        let result = await fire(deadline: started.addingTimeInterval(25))
        FireShutterStore.save(result.state)
        debugLog(String(format: "fire: %@ after %.1f s", result.long, Date().timeIntervalSince(started)))
        // Read again once the result has worn off, while iOS still lets the app run.
        Task {
            try? await Task.sleep(for: .seconds(SavedFireShutterState.resultStays + 0.3))
            FireShutterStore.reload()
            background.end()
        }
        return result.long
    }

    private func fire(deadline: Date) async -> FireResult {
        await AppUnlock.shared.ready()
        guard AppUnlock.shared.isUnlocked else { return .failed("Unlock Shutterlink in the app") }

        // The control is for the real camera.
        if isDemo { teardown() }
        if phase == .connected, let result = await stopWhatRuns() { return result }
        if phase == .connected {
            // The app may have been suspended since the camera last answered.
            let answered = await finished(within: 4) { await self.driver?.probe() ?? false } ?? false
            if answered {
                // The dials may have been turned meanwhile, to Bulb for one.
                _ = await finished(within: 3) { await self.refreshProperties() }
            } else {
                debugLog("fire: the connection is stale")
                teardown()
            }
        }
        if phase != .connected, let failure = await connectForFire(deadline: min(deadline, Date().addingTimeInterval(12))) {
            return failure
        }
        guard await isReadyToFire(within: 3) else {
            return .failed("The camera isn't ready", "The camera isn't ready to shoot. Open Shutterlink to see why.")
        }
        // It connected to a camera that was already at it.
        if let result = await stopWhatRuns() { return result }
        FireShutterStore.save(.firing)
        return await takePhoto(deadline: deadline)
    }

    /// As on the Watch, a press while a movie or an open exposure runs stops it. Anything else that keeps
    /// the shutter busy is left alone.
    private func stopWhatRuns() async -> FireResult? {
        if interval.running || bracket.running {
            return .failed("A series is running", "A series is running. Stop it in Shutterlink first.")
        }
        let movie = isRecordingMovie
        guard movie || isShooting else { return nil }
        guard movie || isOpenEndedShutter else {
            return .failed("Still exposing", "The camera is still taking the last photo.")
        }
        if movie { await toggleMovie() } else { await toggleOpenExposure() }
        // The stop's own reply isn't checked, so make sure the camera was there to hear it.
        guard await finished(within: 5, { await self.driver?.probe() ?? false }) == true else {
            return .failed("Check the camera", "Couldn't reach the camera to stop it. It may still be \(movie ? "recording" : "exposing").")
        }
        return .done(movie ? "Recording stopped" : "Exposure stopped")
    }

    /// Nil once connected.
    private func connectForFire(deadline: Date) async -> FireResult? {
        let notFound = FireResult.failed("Camera not found", "Camera not found. Turn on the camera's Wi-Fi and check the \(Platform.device) has joined it.")
        let seconds = max(1, deadline.timeIntervalSinceNow)
        if phase == .connecting {
            // The app is at it already.
            FireShutterStore.save(.connecting(cameraName: connectingTo?.name))
            _ = await finished(within: seconds) { while self.phase == .connecting { try? await Task.sleep(for: .milliseconds(100)) } }
            return phase == .connected ? nil : notFound
        }
        guard let saved = savedCameras.first else {
            return .failed("Connect in the app first", "Connect to your camera in Shutterlink once first.")
        }
        FireShutterStore.save(.connecting(cameraName: saved.name))
        liveViewWaitsForScreen = true
        let connecting = Task { await connect(to: saved, waitingUntil: deadline, joinWiFi: false) }
        _ = await finished(within: seconds) { await connecting.value }
        guard phase == .connected else {
            let denied = lastError == NetworkInfo.localNetworkDeniedMessage
            // The control says it; the app shouldn't greet with it later.
            connecting.cancel()
            Task { await connecting.value; if phase == .disconnected { lastError = nil } }
            return denied ? .failed("Allow Local Network access", NetworkInfo.localNetworkDeniedMessage) : notFound
        }
        return nil
    }

    private func isReadyToFire(within seconds: Double) async -> Bool {
        if phase == .connected, mode != .rec, !isSwitchingMode { Task { await enterRecMode() } }
        let ready = await finished(within: seconds) {
            // The settings too: they tell whether the shutter is on Bulb.
            while !(self.mode == .rec && !self.isSwitchingMode && !self.properties.isEmpty) {
                if self.phase != .connected { return }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        return ready != nil && phase == .connected
    }

    private func takePhoto(deadline: Date) async -> FireResult {
        lastError = nil
        if isMovieMode {
            await toggleMovie()
            return isRecordingMovie ? .done("Recording started") : refused
        }
        if isOpenEndedShutter {
            guard bulbTimer > 0 else {
                return .failed("Set a bulb timer first", "The camera is on Bulb. Set a bulb timer in Shutterlink first, so the exposure ends.")
            }
            guard UIApplication.shared.applicationState != .background || bulbTimer <= Self.longestBackgroundBulb else {
                return .failed("Open the app for this bulb",
                               "iOS can't time a bulb of \(Self.durationLabel(bulbTimer)) with Shutterlink closed. Start it in the app, or set \(Int(Self.longestBackgroundBulb)) s or less.")
            }
            let background = BackgroundTime("Timed bulb")
            await toggleOpenExposure()
            let seconds = bulbTimer
            Task {
                while isShooting { try? await Task.sleep(for: .milliseconds(200)) }
                try? await Task.sleep(for: .seconds(1))   // for the camera to hear the stop
                background.end()
            }
            guard isShooting else { return refused }
            return FireResult(state: .exposing(until: Date().addingTimeInterval(seconds)), long: "Bulb started · \(Self.durationLabel(seconds))")
        }

        let before = shotCounter
        let background = BackgroundTime("Photo")
        let shot = Task {
            await shoot()
            background.end()
        }
        let wait = max(1, min(deadline.timeIntervalSinceNow, 8))
        guard await finished(within: wait, { await shot.value }) != nil else {
            // The camera has the command and ends the exposure itself.
            let left = exposureDuration.flatMap { length in exposureStartedAt.map { $0.addingTimeInterval(length) } }
            return FireResult(state: .exposing(until: max(left ?? .distantPast, Date().addingTimeInterval(2))),
                              long: exposureDuration.map { "Exposing \(Self.durationLabel($0))… check the camera" } ?? "Taking the photo… check the camera")
        }
        return shotCounter > before ? .done("Shot taken") : refused
    }

    private var refused: FireResult {
        defer { lastError = nil }
        return .failed("The camera didn't shoot", lastError ?? "The camera didn't take the photo.")
    }

    /// What `work` returns, or nil when it isn't done after `seconds`. It goes on by itself then.
    private func finished<T>(within seconds: Double, _ work: @escaping @MainActor () async -> T) async -> T? {
        var result: T?
        Task { result = await work() }
        let end = Date().addingTimeInterval(seconds)
        while result == nil, Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
        return result
    }
}

/// A little more time to run off the screen, until `end` or until iOS calls it in.
@MainActor
private final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    init(_ name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { MainActor.assumeIsolated { self.end() } }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
