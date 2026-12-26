import UIKit

/// The camera behind "Try without a camera": it lives in the app, so people can use the remote without a
/// supported camera at hand. It behaves like the PEN-F (`DemoSettings`), and its live view and photos are
/// drawn by the app (`DemoScene`), so every dial shows in the picture.
@MainActor
final class DemoDriver: CameraDriver {
    static let name = "Demo camera"

    unowned let camera: CameraModel
    private let studio = DemoStudio()
    private var settings = DemoSettings()
    /// 0 = focused on the pinwheel, 1 = on the town behind it.
    private var focus = 0.0
    private let started = Date()
    private var liveView: Task<Void, Never>?
    private var photos: [(file: CameraImage, jpeg: Data)] = []
    private var openedAt: Date?
    private static let folder = "/DCIM/100DEMO"
    private static let cardHolds = 999

    init(camera: CameraModel) { self.camera = camera }

    var liveViewFormat: LiveViewFormat { .pushed }
    var capabilities: CameraCapabilities { CameraCapabilities(movie: true, lastShotReview: true, focusDrive: true) }

    private var look: DemoLook { DemoLook(settings, focus: focus) }
    private var clock: Double { Date().timeIntervalSince(started) }
    /// The demo hasn't been left in the meantime.
    private var isCurrent: Bool { camera.driver === self }

    func connect() async {
        camera.liveInfo.battery = 86
        camera.liveInfo.apertureRange = 1.8...22
        camera.liveInfo.focalLength = 25
        camera.liveInfo.aspectRatio = "4:3"
        countShots()
    }

    func teardown() { liveView?.cancel() }
    func probe() async -> Bool { true }

    // MARK: - Live view and settings

    func startLiveView() async {
        liveView?.cancel()
        liveView = camera.pullLiveView(every: .milliseconds(40)) { [weak self] in
            guard let self else { return nil }
            return await self.studio.jpeg(self.look, at: self.clock, live: true)
        }
    }

    func stopLiveView() async { liveView?.cancel() }

    func refreshProperties() async {
        camera.properties = Dictionary(uniqueKeysWithValues: DemoSettings.options.map { name, options in
            (name, CameraProperty(name: name, settable: settings.isSettable(name), value: settings.values[name] ?? "", options: options))
        })
    }

    func setProperty(_ name: String, to value: String, reportErrors: Bool) async -> Bool {
        let taken = settings.set(name, to: value)
        if !taken, reportErrors { camera.report(CameraError("The demo camera can't change that in this mode.")) }
        await refreshProperties()
        return taken
    }

    // MARK: - Focus

    func focus(at normalized: CGPoint) async {
        let tap = camera.focusTaps
        camera.liveInfo.afState = 0
        // As long as a lens takes to get there.
        try? await Task.sleep(for: .milliseconds(250))
        guard isCurrent, tap == camera.focusTaps else { return }
        focus = DemoScene.isPinwheel(normalized) ? 0 : 1
        camera.showAFResult(true, at: normalized)
    }

    func driveFocus(farther: Bool, step: FocusStepSize) async throws -> FocusDriveResult {
        guard farther ? focus < 1 : focus > 0 else { return .endOfTravel }
        let move = switch step { case .fine: 0.05; case .medium: 0.12; case .coarse: 0.25 }
        focus = min(1, max(0, focus + (farther ? move : -move)))
        return .moved
    }

    // MARK: - Shooting

    func shutterPressed() async {
        let look = look, pressed = clock
        let seconds = camera.beginShot()
        try? await Task.sleep(for: .seconds(max(0.12, seconds)))
        guard isCurrent else { return }
        await take(look, at: pressed)
        guard isCurrent else { return }
        camera.exposureStartedAt = nil
        camera.exposureDuration = nil
        if !camera.isContinuousDrive { camera.isShooting = false }
    }

    func shutterReleased() async {
        if camera.isContinuousDrive { camera.isShooting = false }
    }

    func toggleOpenExposure() async {
        guard let opened = openedAt else {
            openedAt = Date()
            camera.isShooting = true
            camera.exposureStartedAt = openedAt
            camera.exposureDuration = nil
            return
        }
        openedAt = nil
        let elapsed = Date().timeIntervalSince(opened)
        var look = look
        look.seconds = elapsed
        look.stops = settings.stops(afterOpen: elapsed)
        camera.endShot()
        await take(look, at: clock - elapsed)
    }

    func toggleMovie() async {
        camera.setRecordingMovie(!camera.isRecordingMovie)
        if !camera.isRecordingMovie { camera.showToast("The demo camera doesn't keep videos") }
    }

    /// Takes the photo, shows it as the last shot and puts it on the card.
    private func take(_ look: DemoLook, at time: Double) async {
        guard let jpeg = await studio.jpeg(look, at: time, live: false), isCurrent else { return }
        store(jpeg, date: Date())
        countShots()
        camera.lastShot = await UIImage(data: jpeg)?.byPreparingForDisplay()
        camera.shotCounter += 1
    }

    private func countShots() { camera.liveInfo.shotsRemaining = max(0, Self.cardHolds - photos.count) }

    // MARK: - Card

    private func store(_ jpeg: Data, date: Date) {
        let name = String(format: "DEMO%04d.JPG", photos.count + 1)
        photos.append((CameraImage(directory: Self.folder, name: name, size: jpeg.count, attributes: 0, date: date), jpeg))
    }

    func openGallery() async {
        camera.mode = .play
        if photos.isEmpty { await addSamples() }
        guard isCurrent else { return }
        camera.cardFolders = [CardFolder(path: Self.folder, name: "100DEMO", count: photos.count, isForeign: false)]
        camera.images = photos.map(\.file).reversed()
    }

    /// An empty card would have nothing to show: a few photos of the same scene, taken differently.
    private func addSamples() async {
        let shots: [(changes: KeyValuePairs<String, String>, focus: Double)] = [
            (["focalvalue": "1.8"], 0), (["focalvalue": "11"], 1), (["focalvalue": "1.8"], 1),
            (["takemode": "S", "shutspeedvalue": "2"], 0),
        ]
        for (index, shot) in shots.enumerated() {
            var settings = DemoSettings()
            for (name, value) in shot.changes { _ = settings.set(name, to: value) }
            guard let jpeg = await studio.jpeg(DemoLook(settings, focus: shot.focus), at: Double(index) * 0.37, live: false) else { continue }
            store(jpeg, date: Date().addingTimeInterval(Double(index - shots.count) * 1_800))
        }
        countShots()
    }

    private func jpeg(of image: CameraImage) throws -> Data {
        guard let photo = photos.first(where: { $0.file.path == image.path }) else { throw CameraError("That photo isn't on the demo card.") }
        return photo.jpeg
    }

    func thumbnail(for image: CameraImage) async -> UIImage? {
        guard let data = try? jpeg(of: image) else { return nil }
        return await UIImage(data: data)?.byPreparingThumbnail(ofSize: CGSize(width: 400, height: 300))
    }

    func preview(for image: CameraImage) async throws -> UIImage {
        guard let picture = UIImage(data: try jpeg(of: image)) else { throw CameraError("Couldn't decode the photo.") }
        return picture
    }

    func downloadOriginal(_ image: CameraImage) async throws -> Data { try jpeg(of: image) }
}

/// Draws the demo's pictures off the main thread, one at a time.
private final class DemoStudio: @unchecked Sendable {
    private let queue = DispatchQueue(label: "demo camera", qos: .userInitiated)
    private lazy var scene = DemoScene()   // only touched on `queue`

    func jpeg(_ look: DemoLook, at time: Double, live: Bool) async -> Data? {
        await withCheckedContinuation { done in
            queue.async { done.resume(returning: autoreleasepool { self.scene.jpeg(look, at: time, live: live) }) }
        }
    }
}
