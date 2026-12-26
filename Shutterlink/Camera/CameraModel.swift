import ImageIO
import Photos
import SwiftUI

enum ConnectionPhase: Equatable {
    case disconnected, connecting, connected
}

/// The camera's operating mode. Shooting, live view and settings need `rec`;
/// browsing the card needs `play`.
enum CameraMode: String {
    case unknown, rec, play
}

struct CameraProperty: Identifiable, Hashable {
    var id: String { name }
    let name: String
    var settable: Bool
    var value: String
    var options: [String]
}

struct CardFolder: Identifiable, Hashable {
    var id: String { path }
    let path: String
    let name: String
    let count: Int
    /// A folder made by a different camera brand, which this camera may not list.
    var isForeign: Bool

    init(path: String, name: String, count: Int, isForeign: Bool? = nil) {
        self.path = path
        self.name = name
        self.count = count
        // Olympus names its folders 100OLYMP…; anything else came from another camera.
        self.isForeign = isForeign ?? !name.uppercased().hasSuffix("OLYMP")
    }
}

/// Where a photo can be fetched when the camera serves files by URL (Panasonic, via UPnP).
struct MediaURLs: Hashable {
    var thumbnail: URL?
    var preview: URL?
    var original: URL
    /// A smaller JPEG the camera serves (about 2,000 px), for quick saves; nil when it has none.
    var quick: URL? = nil
}

struct CameraImage: Identifiable, Hashable {
    var id: String { path }
    let directory: String
    let name: String
    let size: Int
    let attributes: Int
    let date: Date
    var urls: MediaURLs? = nil

    var path: String { directory + "/" + name }
    var isDirectory: Bool { attributes & 16 != 0 }
    var fileExtension: String { (name as NSString).pathExtension.uppercased() }
    var isVideo: Bool { ["MOV", "MP4", "AVI"].contains(fileExtension) }
}

@MainActor
@Observable
final class CameraModel {
    /// The one model the app and its Shortcuts actions share.
    static let shared = CameraModel()

    // MARK: Settings (saved between launches)

    /// The brand picked on the Connect screen, or the one auto-detect found for this connection.
    var brand: CameraBrand
    /// Find the brand by itself at connect (from the Wi-Fi network and by asking the camera).
    var autoDetectBrand: Bool
    /// Some bodies (LUMIX…) record video from any mode and the app can't read a photo/video switch,
    /// so it keeps its own Photo/Video switch for them.
    var videoMode = false
    var host: String
    var userAgent: String
    var liveViewQuality: String
    var touchShutter = false

    static let userAgents = ["OI.Share v2", "OlympusCameraKit"]

    // MARK: Connection

    var phase: ConnectionPhase = .disconnected
    /// The built-in demo camera (DemoDriver.swift) is connected, not a real one.
    private(set) var isDemo = false
    /// The brand to go back to when the demo ends; the demo camera behaves like an Olympus.
    @ObservationIgnored private var brandBeforeDemo: CameraBrand?
    /// Whether the connected camera can still be reached (LinkMonitor.swift); `.up` while disconnected.
    var link: LinkState = .up
    @ObservationIgnored var linkMonitor: LinkMonitor?
    /// Card files and new photos on their way from the camera, which can keep it from answering.
    @ObservationIgnored var transfers = 0
    var status: String?
    var lastError: String?
    /// Set when connecting was turned away because the free trial hasn't started or has ended: the
    /// unlock screen opens (RootView).
    var showUnlock = false
    var cameraName: String?
    var connectMode: String?
    var commands = CommandList()
    var rawCommandList = ""
    var rawDescList = ""
    var mode: CameraMode = .unknown
    var isSwitchingMode = false

    // MARK: Exposure & other settings

    var properties: [String: CameraProperty] = [:]

    // MARK: Live view

    var liveFrame: UIImage?
    /// Pixel size of the arriving frames; changes rarely, so views that only need the
    /// geometry don't redraw on every frame.
    var frameSize: CGSize = .zero
    @ObservationIgnored private var fpsUpdatedAt: CFTimeInterval = 0
    /// Same as liveFrame but updated a few times a second, for the blurred background.
    var ambientFrame: UIImage?
    @ObservationIgnored private var ambientUpdatedAt: CFTimeInterval = 0
    var liveInfo = LiveInfo()
    /// Live luminance histogram (64 bins, 0…1), refreshed a few times a second.
    var histogram: [Float] = []
    /// Loupe focus meter: smoothed sharpness, and the best seen since the loupe moved.
    var focusScore: Double?
    var focusPeak: Double = 0
    var focusFloor: Double = .infinity

    // MARK: Last shot, movie, interval timer

    /// Preview of the most recent capture, fetched right after shooting.
    var lastShot: UIImage?
    var isRecordingMovie = false
    var movieStartedAt: Date?
    var interval = IntervalState()
    /// The preset a `shutterlink://` link asked for, until it can open. Only in memory: closing the app
    /// forgets it.
    var linkedPreset: PresetRecipe?
    /// The preset Presets should open at, just now.
    var presetToShow: PresetRecipe?
    /// Short confirmation shown as a floating glass capsule ("Clock synced", …).
    var toast: String?
    @ObservationIgnored var intervalTask: Task<Void, Never>?
    var liveViewRunning = false
    var liveViewStartedAt: Date?
    var lastFrameAt: Date?
    var fps = 0
    /// Where the user last tapped, normalised 0…1 so it survives live-view size changes.
    var focusPoint: CGPoint?
    var isShooting = false
    var shotCounter = 0
    /// Set while a timed (≥ 1 s) or open-ended exposure is running.
    var exposureStartedAt: Date?
    /// Length of the timed exposure, nil when open-ended.
    var exposureDuration: Double?

    // MARK: Presets

    var presetSteps: [PresetStep] = []
    var presetRunning = false
    /// Which preset `presetSteps` belong to (a recipe id or a saved preset's UUID).
    var presetResultsFor: String?
    /// Settings from before the last preset, for Undo.
    var presetUndo: SettingsSnapshot?
    var savedPresets: [SavedPreset] = SavedPreset.load() {
        didSet { SavedPreset.store(savedPresets) }
    }

    // MARK: Motion trigger, exposing to the right

    var motion = MotionTrigger()
    /// How much the trigger box changed between the last two frames analysed (0…1).
    var motionLevel: Double = 0
    @ObservationIgnored var motionPrevious: [UInt8]?
    @ObservationIgnored var motionAnalyzedAt: CFTimeInterval = 0
    @ObservationIgnored var motionQuietUntil: CFTimeInterval = 0
    var ettrRunning = false

    // MARK: Scene assistant

    /// Suggestions from what live view shows (on by default; ⋯ menu).
    var sceneAssistantOn = UserDefaults.standard.object(forKey: "assistant.on") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(sceneAssistantOn, forKey: "assistant.on")
            if !sceneAssistantOn { sceneSuggestion = nil }
        }
    }
    var sceneSuggestion: SceneSuggestion?
    /// What the last look saw (for the request log and the self-test).
    var sceneSignals: SceneSignals?
    @ObservationIgnored var sceneSnoozed: [String: Date] = [:]
    @ObservationIgnored var sceneCandidate: String?
    @ObservationIgnored var sceneMisses = 0

    // MARK: Card browser

    var images: [CameraImage] = []
    /// Every folder in /DCIM with how many files the camera lists in it.
    var cardFolders: [CardFolder] = []
    var galleryLoading = false
    var galleryError: String?

    // MARK: Extras (peaking, timed bulb, bracketing, geotagging, smart import)

    /// Focus peaking overlay on live view; computed off the main thread a few times a second.
    var focusPeaking = UserDefaults.standard.bool(forKey: "ui.peaking") {
        didSet {
            UserDefaults.standard.set(focusPeaking, forKey: "ui.peaking")
            receiver?.setPeaking(focusPeaking)
            if !focusPeaking { peakingOverlay = nil }
        }
    }
    var peakingOverlay: UIImage?
    /// Stop Bulb / Live Time / Live Composite automatically after this many seconds (0 = off).
    var bulbTimer: Double = UserDefaults.standard.double(forKey: "bulbTimer") {
        didSet { UserDefaults.standard.set(bulbTimer, forKey: "bulbTimer") }
    }
    @ObservationIgnored var openExposureStopTask: Task<Void, Never>?
    var bracket = BracketState()
    @ObservationIgnored var bracketTask: Task<Void, Never>?
    /// Log where the phone is while connected, and add it to photos saved to Photos.
    var geotagging = UserDefaults.standard.bool(forKey: "geotag") {
        didSet {
            UserDefaults.standard.set(geotagging, forKey: "geotag")
            updateLocationLogging()
        }
    }
    @ObservationIgnored let locationLog = LocationLog()
    /// Starred card files, keyed by name and size so a reused file name on a new card doesn't match.
    var starred: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "stars") ?? []) {
        didSet { UserDefaults.standard.set(Array(starred), forKey: "stars") }
    }
    var rawImport: RawImportProgress?
    /// Bytes coming off the camera, counted as they arrive (all of this camera's HTTP clients share it).
    @ObservationIgnored let transferMeter = TransferMeter()
    /// The speed right now while files download (bytes per second), nil when nothing is downloading.
    var liveTransferRate: Double?
    /// The average speed of the last batch, for estimating how long the next one will take.
    var measuredTransferRate: Double?
    @ObservationIgnored var rawImportTask: Task<Void, Never>?

    // MARK: Camera Wi-Fi and auto-save (CameraWiFi.swift, AutoSave.swift)

    /// The camera's network as typed or scanned in Add a camera; Shutterlink joins it before connecting.
    var wifiSSID = ""
    var wifiPassword = ""
    /// The network joined for this connection, remembered with the camera once it answers.
    @ObservationIgnored var joinedNetwork: CameraNetwork?
    /// The home-screen camera being reconnected to, to tell whether a different one answered.
    @ObservationIgnored var connectingTo: SavedCamera?
    /// Save each new photo to Photos as it's taken.
    var autoSaveNewPhotos = UserDefaults.standard.bool(forKey: "autoSave") {
        didSet { UserDefaults.standard.set(autoSaveNewPhotos, forKey: "autoSave") }
    }
    /// Photos taken while auto-save was on that the camera couldn't send during live view (LUMIX);
    /// they're saved from the card the next time it's opened.
    var autoSavePending = 0
    @ObservationIgnored var autoSaveChain: Task<Void, Never>?

    // MARK: Request log

    var log: [LogEntry] = []

    /// The connected camera's protocol; nil while disconnected.
    @ObservationIgnored var driver: CameraDriver?
    /// What the connected camera can do (the selected brand's defaults while disconnected).
    var capabilities = CameraCapabilities()
    /// What the app knows about this body from its model table (nil for one not in it).
    var profile: ModelProfile?
    /// Advice for this body (e.g. "set Wi-Fi to Private"), shown until dismissed once per model.
    var cameraNote: String?
    /// Cameras this iPhone has connected to, most recent first (the home screen's cards).
    var savedCameras: [SavedCamera] = SavedCamera.load()
    @ObservationIgnored var receiver: LiveViewReceiver?
    @ObservationIgnored private(set) var udpPort: UInt16 = 40000
    @ObservationIgnored private var frameTimes: [CFTimeInterval] = []
    @ObservationIgnored private var thumbnailCache: [String: UIImage] = [:]
    @ObservationIgnored private var resumeLiveViewWhenActive = false
    /// A press of the Fire Shutter control is being dealt with (FireShutter.swift).
    @ObservationIgnored var firingFromControl = false
    /// The control made this connection: off the screen it goes without live view, which starts when the
    /// app is opened.
    @ObservationIgnored var liveViewWaitsForScreen = false
    /// Live-view size to go back to when the focus loupe closes.
    @ObservationIgnored var liveViewBeforeLoupe: String?

    init() {
        let defaults = UserDefaults.standard
        let savedBrand = defaults.string(forKey: "brand").flatMap(CameraBrand.init(rawValue:))
        let startBrand = savedBrand ?? .olympus
        // Existing installs keep the brand they picked; new ones start on auto-detect.
        let auto = defaults.object(forKey: "autoBrand") as? Bool ?? (savedBrand == nil)
        brand = startBrand
        autoDetectBrand = auto
        host = defaults.string(forKey: "host") ?? (auto ? "" : startBrand.defaultHost)
        userAgent = defaults.string(forKey: "userAgent") ?? "OI.Share v2"
        liveViewQuality = defaults.string(forKey: "lvqty") ?? "0640x0480"
        // 1280×960 tops out around 9 fps over the camera's Wi-Fi; start everyone on the smooth size once.
        if !defaults.bool(forKey: "lvqtyResetTo640") {
            liveViewQuality = "0640x0480"
            defaults.set(true, forKey: "lvqtyResetTo640")
        }
        fitLiveViewQualityToBrand()
        capabilities = brand.defaultCapabilities
    }

    /// LUMIX streams only 320×240 or 640×480; fall back to 640×480 if a bigger Olympus size was saved.
    private func fitLiveViewQualityToBrand() {
        let sizes = capabilities.liveViewSizes
        if !sizes.isEmpty, !sizes.contains(liveViewQuality) { liveViewQuality = "0640x0480" }
    }

    private func saveSettings() {
        let defaults = UserDefaults.standard
        defaults.set(brand.rawValue, forKey: "brand")
        defaults.set(autoDetectBrand, forKey: "autoBrand")
        defaults.set(host, forKey: "host")
        defaults.set(userAgent, forKey: "userAgent")
        defaults.set(liveViewQuality, forKey: "lvqty")
    }

    /// Switches camera family (nil = auto-detect), moving the address to the new family's default
    /// unless it was customised.
    func setBrand(_ newBrand: CameraBrand?) {
        guard phase == .disconnected else { return }
        let hostIsDefault = host.isEmpty || CameraBrand.allCases.contains { $0.defaultHost == host }
        // A typed address belongs to the brand it was typed for: keep it with that brand, and bring
        // back the new brand's own (or its usual one) rather than trying Nikon's port on a Canon.
        var typed = UserDefaults.standard.dictionary(forKey: "hostByBrand") as? [String: String] ?? [:]
        if !autoDetectBrand { typed[brand.rawValue] = hostIsDefault ? nil : host }
        UserDefaults.standard.set(typed, forKey: "hostByBrand")
        if let newBrand {
            host = typed[newBrand.rawValue] ?? newBrand.defaultHost
            brand = newBrand
            autoDetectBrand = false
        } else {
            if hostIsDefault { host = "" }
            autoDetectBrand = true
        }
        capabilities = brand.defaultCapabilities
        fitLiveViewQualityToBrand()
        saveSettings()
    }

    /// An HTTP client for `host` whose requests show up in the Request log.
    func makeHTTPClient(userAgent: String, allowedStatus: ClosedRange<Int> = 200...202) -> CameraHTTPClient {
        let client = CameraHTTPClient(host: connectionHost, userAgent: userAgent, allowedStatus: allowedStatus)
        client.onLog = { [weak self] entry in
            Task { @MainActor in self?.appendLog(entry) }
        }
        client.meter = transferMeter
        client.onContact = { [weak self] answered, sentAt in
            Task { @MainActor in
                if answered { self?.linkMonitor?.heard() } else { self?.linkMonitor?.missed(sentAt: sentAt) }
            }
        }
        return client
    }

    /// Pixel size of the live-view frames actually arriving (the camera's AF coordinate space).
    var frameSpace: CGSize {
        if frameSize != .zero { return frameSize }
        let parts = liveViewQuality.split(separator: "x").compactMap { Double($0) }
        return parts.count == 2 ? CGSize(width: parts[0], height: parts[1]) : CGSize(width: 640, height: 480)
    }

    static func liveViewLabel(_ quality: String) -> String {
        let size = quality.split(separator: "x").compactMap { Int($0) }.map(String.init).joined(separator: "×")
        switch quality {
        case "0320x0240": return "\(size) · fastest, blurry"
        case "0640x0480": return "\(size) · smooth (~30 fps)"
        case "1280x0960": return "\(size) · sharp (~9 fps)"
        default: return size
        }
    }

    /// The dial only offers what the mounted lens can do (the camera lists F1.0–F91 regardless).
    func dialOptions(for property: CameraProperty) -> CameraProperty {
        guard property.name == "focalvalue", let range = liveInfo.apertureRange else { return property }
        var filtered = property
        // Labels are rounded ("2.8" for a lens that says F2.83), so allow a little either side; the
        // next third stop is 12 % away.
        let lens = (range.lowerBound * 0.97)...(range.upperBound * 1.03)
        filtered.options = property.options.filter { Double($0).map(lens.contains) ?? true }
        guard !filtered.options.isEmpty else { return property }
        // The camera can report a value the lens can't do (e.g. "1.0"); show the nearest real stop.
        if !filtered.options.contains(property.value), let current = Double(property.value) {
            filtered.value = filtered.options.min {
                abs((Double($0) ?? 0) - current) < abs((Double($1) ?? 0) - current)
            } ?? property.value
        }
        return filtered
    }

    /// The shutter records video (a movie mode on the dial, or the app's Video switch).
    var isMovieMode: Bool {
        capabilities.videoSwitch ? videoMode : properties["takemode"]?.value.lowercased() == "movie"
    }

    var isContinuousDrive: Bool {
        properties["drivemode"]?.value.localizedCaseInsensitiveContains("continuous") ?? false
    }

    func isLiveViewStalled(at now: Date) -> Bool {
        guard liveViewRunning, let since = lastFrameAt ?? liveViewStartedAt else { return false }
        return now.timeIntervalSince(since) > 3
    }

    // MARK: - Connect / disconnect

    /// Connects; with a deadline, keeps trying until then (e.g. while iOS joins the camera's Wi-Fi
    /// after a Shortcut or the Action button opened the app).
    func connect(waitingUntil deadline: Date? = nil) async {
        guard phase == .disconnected else { return }
        guard await mayConnect() else { return }
        while true {
            await connectOnce()
            guard phase == .disconnected, let deadline, Date() < deadline, !Task.isCancelled else { return }
            let failure = lastError
            lastError = nil
            phase = .connecting
            status = "Waiting for the camera's Wi-Fi…"
            try? await Task.sleep(for: .seconds(2))
            phase = .disconnected
            status = nil
            if Date() >= deadline {
                lastError = failure
                return
            }
        }
    }

    /// Connecting to a camera needs the free trial or the unlock; otherwise the unlock screen opens.
    func mayConnect() async -> Bool {
        await AppUnlock.shared.ready()
        if AppUnlock.shared.isUnlocked { return true }
        showUnlock = true
        return false
    }

    /// The tools that need Shutterlink unlocked: they all work in the demo, which has nothing to do with
    /// the free trial.
    var toolsUnlocked: Bool { isDemo || AppUnlock.shared.isUnlocked }

    /// Opens the demo camera. It uses no network, doesn't start or need the free trial, and isn't
    /// remembered as one of your cameras.
    func connectDemo() async {
        guard phase == .disconnected else { return }
        debugLog("connect: demo camera")
        lastError = nil
        do { try startReceiver(format: .pushed) } catch { return report(error) }
        isDemo = true
        lastShot = nil
        brandBeforeDemo = brand
        brand = .olympus
        cameraName = DemoDriver.name
        let driver = DemoDriver(camera: self)
        self.driver = driver
        capabilities = driver.capabilities
        await driver.connect()
        phase = .connected
        KeepAwake.set(true)
        await enterRecMode()
    }

    private func connectOnce() async {
        guard phase == .disconnected else { return }
        host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        saveSettings()
        phase = .connecting
        lastError = nil
        status = "Looking for the camera…"
        debugLog("connect: brand=\(autoDetectBrand ? "auto" : brand.rawValue) host=\(host) wifi=\(NetworkInfo.wifiAddress() ?? "none") ua=\(userAgent)")

        do {
            var target = (brand: brand, host: host.isEmpty ? brand.defaultHost : host)
            if autoDetectBrand {
                status = "Finding out which camera this is…"
                guard let found = await BrandDetector.detect(host: host) else {
                    // Say so when iOS refused the probes, rather than "no camera answered".
                    throw CameraError(BrandDetector.lastProbeWasDenied
                        ? NetworkInfo.localNetworkDeniedMessage
                        : BrandDetector.notFoundMessage(wifi: NetworkInfo.wifiAddress()))
                }
                debugLog("auto-detect: \(found.brand.rawValue) at \(found.host)")
                target = found
                brand = found.brand
            } else if host.isEmpty, let nearby = await BrandDetector.nearbyHost(for: brand) {
                debugLog("\(brand.rawValue) answered at \(nearby)")
                target.host = nearby
            }
            Self.ssidHint = brand.ssidHint
            // The driver talks to the detected address; the saved setting stays as the user left it.
            activeHost = target.host
            let driver = brand.makeDriver(for: self)
            self.driver = driver
            capabilities = driver.capabilities
            try await driver.connect()
            capabilities = driver.capabilities
            fitLiveViewQualityToBrand()
            if let profile, !profile.notes.isEmpty,
               !(UserDefaults.standard.stringArray(forKey: "dismissedNotes") ?? []).contains(profile.name) {
                cameraNote = profile.notes.joined(separator: "\n\n")
            }

            try startReceiver(format: driver.liveViewFormat)
            phase = .connected
            linkMonitor = LinkMonitor(camera: self)
            UserDefaults.standard.set(true, forKey: "hasConnected")
            FireShutterTip.countConnection()
            await rememberConnectedCamera()
            restorePresetUndo()
            KeepAwake.set(true)
            status = nil
            updateLocationLogging()
            await enterRecMode()
        } catch {
            lastError = Self.describe(error, host: connectionHost)
            teardown()
        }
    }

    /// Where the connected camera is (the detected address when auto-detecting).
    var activeHost: String?

    /// The address drivers talk to: the connected one, else the setting, else the brand's default.
    var connectionHost: String { activeHost ?? (host.isEmpty ? brand.defaultHost : host) }

    /// Where the camera should be, to check the phone's Wi-Fi against: like `connectionHost`, but empty
    /// while the brand is still to be detected (the phone's network then decides the brand).
    var expectedHost: String {
        activeHost ?? (!host.isEmpty ? host : autoDetectBrand ? "" : brand.host(forWiFi: NetworkInfo.wifiAddress()))
    }

    /// Hides the camera note, and keeps it hidden for this model from now on.
    func dismissCameraNote() {
        if let name = profile?.name {
            var dismissed = UserDefaults.standard.stringArray(forKey: "dismissedNotes") ?? []
            if !dismissed.contains(name) { dismissed.append(name) }
            UserDefaults.standard.set(dismissed, forKey: "dismissedNotes")
        }
        cameraNote = nil
    }

    func disconnect() async {
        await stopLiveView()
        await driver?.disconnect()
        teardown()
    }

    func powerOff() async {
        guard let driver else { return }
        await stopLiveView()
        await driver.powerOff()
        teardown()
    }

    func teardown() {
        KeepAwake.set(false)
        linkMonitor?.stop()
        linkMonitor = nil
        link = .up
        driver?.teardown()
        driver = nil
        activeHost = nil
        profile = nil
        cameraNote = nil
        stopInterval()
        cancelBracket()
        // Undo and the motion trigger belong to this camera's session.
        presetUndo = nil
        presetSteps = []
        presetResultsFor = nil
        armMotion(false)
        sceneSuggestion = nil
        sceneCandidate = nil
        openExposureStopTask?.cancel()
        openExposureStopTask = nil
        rawImportTask?.cancel()
        autoSaveChain?.cancel()
        autoSaveChain = nil
        autoSavePending = 0
        joinedNetwork = nil
        peakingOverlay = nil
        receiver?.stop()
        receiver = nil
        phase = .disconnected
        status = nil
        mode = .unknown
        liveViewRunning = false
        liveFrame = nil
        frameSize = .zero
        liveInfo = LiveInfo()
        focusPoint = nil
        isShooting = false
        isRecordingMovie = false
        movieStartedAt = nil
        properties = [:]
        images = []
        thumbnailCache = [:]
        fps = 0
        if isDemo {
            isDemo = false
            cameraName = nil
            lastShot = nil
            if let brandBeforeDemo { brand = brandBeforeDemo }
            brandBeforeDemo = nil
        }
        capabilities = brand.defaultCapabilities
        updateLocationLogging()
    }

    private func startReceiver(format: LiveViewFormat) throws {
        var lastFailure: Error?
        for port in UInt16(40000)...UInt16(40010) {
            let receiver = LiveViewReceiver(port: port, format: format)
            receiver.onFrame = { [weak self] image, info, histogram, sharpness in
                self?.handleFrame(image, info)
                if let histogram { self?.histogram = histogram }
                if let sharpness { self?.updateFocusMeter(sharpness) }
            }
            receiver.onPeaking = { [weak self] overlay in
                guard let self, self.focusPeaking else { return }
                self.peakingOverlay = overlay.map { UIImage(cgImage: $0) }
            }
            receiver.onSummary = { [weak self] line in
                self?.appendLog(.note("LIVE", line))
            }
            receiver.setPeaking(focusPeaking)
            do {
                try receiver.start()
                self.receiver = receiver
                udpPort = port
                return
            } catch {
                lastFailure = error
            }
        }
        throw lastFailure ?? CameraError("Couldn't open a UDP port for live view.")
    }

    func scenePhaseChanged(_ scenePhase: ScenePhase) {
        guard phase == .connected else { return }
        switch scenePhase {
        case .background:
            if liveViewRunning {
                resumeLiveViewWhenActive = true
                Task { await stopLiveView() }
            }
        case .active:
            if resumeLiveViewWhenActive {
                resumeLiveViewWhenActive = false
                Task { await startLiveView() }
            }
        default:
            break
        }
    }

    // MARK: - Modes & live view

    /// Recording mode: required for live view, shooting and reading/changing settings.
    func enterRecMode() async {
        await driver?.enterRecMode()
    }

    func startLiveView() async {
        guard let driver, mode == .rec, !liveViewRunning else { return }
        if liveViewWaitsForScreen, UIApplication.shared.applicationState == .background {
            resumeLiveViewWhenActive = true
            return
        }
        liveViewWaitsForScreen = false
        liveViewRunning = true
        liveViewStartedAt = Date()
        lastFrameAt = nil
        await driver.startLiveView()
    }

    func stopLiveView() async {
        guard let driver, liveViewRunning else { return }
        liveViewRunning = false
        fps = 0
        await driver.stopLiveView()
    }

    func restartLiveView() async {
        await stopLiveView()
        await enterRecMode()
    }

    func changeLiveViewQuality(_ quality: String) async {
        guard quality != liveViewQuality else { return }
        liveViewQuality = quality
        saveSettings()
        liveFrame = nil
        frameSize = .zero
        await restartLiveView()
    }

    /// Pull-based drivers (Nikon, Canon, Sony) hand each live-view JPEG over here; it goes through
    /// the same decoding, histogram, peaking and focus meter as UDP frames.
    func submitLiveViewJPEG(_ jpeg: Data) {
        receiver?.submit(jpeg: jpeg)
    }

    private func handleFrame(_ image: UIImage?, _ info: LiveInfo?) {
        linkMonitor?.heard()
        guard liveViewRunning else { return }
        if let image {
            let now = CACurrentMediaTime()
            liveFrame = image
            // The loupe's mini-map only needs a few updates a second.
            if now - ambientUpdatedAt > 0.5 {
                ambientFrame = image
                ambientUpdatedAt = now
            }
            if image.size != frameSize { frameSize = image.size }
            // Only touch these a couple of times a second: each change redraws views that read them.
            if lastFrameAt.map({ Date().timeIntervalSince($0) > 0.5 }) ?? true { lastFrameAt = Date() }
            frameTimes.append(now)
            frameTimes.removeAll { now - $0 > 1 }
            if now - fpsUpdatedAt > 0.5 {
                fpsUpdatedAt = now
                if fps != frameTimes.count { fps = frameTimes.count }
            }
            if motion.armed || motion.editing { analyzeMotion(image) }
        }
        if let info, info != liveInfo { liveInfo = info }
    }

    // MARK: - Settings

    func refreshProperties() async {
        await driver?.refreshProperties()
    }

    /// Returns false (and reports why) if the camera refused the value.
    @discardableResult
    func setProperty(_ name: String, to value: String, reportErrors: Bool = true) async -> Bool {
        guard let driver else { return false }
        return await driver.setProperty(name, to: value, reportErrors: reportErrors)
    }

    // MARK: - Focus & shooting

    func tapFocus(normalized point: CGPoint) async {
        guard let driver, mode == .rec else { return }
        let normalized = CGPoint(x: min(max(point.x, 0), 1), y: min(max(point.y, 0), 1))
        focusPoint = normalized

        if touchShutter {
            await shoot()
            return
        }
        guard capabilities.tapToFocus else { return }
        focusTaps += 1
        await driver.focus(at: normalized)
    }

    /// Counts focus taps, so a driver can drop a tap's later steps once a newer tap has come in.
    @ObservationIgnored var focusTaps = 0

    func clearFocus() async {
        focusPoint = nil
        liveInfo.afState = 0
        await driver?.releaseFocus()
    }

    /// Live Composite / Live Time / Bulb: the exposure runs until told to stop.
    var isOpenEndedShutter: Bool {
        PropertyFormat.isOpenEnded(shutter: properties["shutspeedvalue"]?.value ?? "")
    }

    /// Press = start taking. In continuous drive the camera keeps shooting until release.
    func shutterPressed() async {
        guard let driver, mode == .rec, !isShooting else { return }
        await driver.shutterPressed()
    }

    func shutterReleased() async {
        await driver?.shutterReleased()
    }

    /// One full press and release: a single shot.
    func shoot() async {
        await shutterPressed()
        await shutterReleased()
    }

    /// Open-ended exposures: first tap starts, second tap stops.
    func toggleOpenExposure() async {
        guard let driver, mode == .rec else { return }
        let starting = !isShooting
        if !starting {
            openExposureStopTask?.cancel()
            openExposureStopTask = nil
            exposureDuration = nil
        }
        await driver.toggleOpenExposure()
        if starting, isShooting, bulbTimer > 0 { scheduleOpenExposureStop(after: bulbTimer) }
    }

    func toggleMovie() async {
        guard let driver, mode == .rec else { return }
        await driver.toggleMovie()
    }

    /// Grabs a preview of the capture that just finished, for the review thumbnail.
    func fetchLastShot() async {
        guard let driver, mode == .rec, capabilities.lastShotReview else { return }
        await driver.fetchLastShot()
    }

    /// Sets the camera's clock and time zone from the phone.
    @discardableResult
    func syncClock() async -> Bool {
        guard let driver, capabilities.clockSync else { return false }
        return await driver.syncClock()
    }

    /// A normalised point in the camera's AF space: the pixels of the frames actually arriving.
    func pixelPoint(_ normalized: CGPoint) -> CGPoint {
        let size = frameSpace
        return CGPoint(x: normalized.x * (size.width - 1), y: normalized.y * (size.height - 1))
    }

    /// Long or open exposure / movie in progress: anything that switches modes would ruin it.
    var isBusyExposing: Bool {
        isRecordingMovie || (isShooting && (isOpenEndedShutter || exposureStartedAt != nil))
    }

    static func pointString(_ p: CGPoint) -> String {
        String(format: "%04dx%04d", Int(p.x.rounded()), Int(p.y.rounded()))
    }

    // MARK: - Card browser

    func openGallery() async {
        guard let driver else { return }
        galleryLoading = true
        galleryError = nil
        defer { galleryLoading = false }
        await stopLiveView()
        await driver.openGallery()
        // Photos auto-save couldn't fetch during live view (LUMIX).
        await savePendingAutoSaves()
    }

    func closeGallery() async {
        await enterRecMode()
    }

    func thumbnail(for image: CameraImage) async -> UIImage? {
        if let cached = thumbnailCache[image.path] { return cached }
        guard let driver, let thumb = await driver.thumbnail(for: image) else { return nil }
        thumbnailCache[image.path] = thumb
        return thumb
    }

    func preview(for image: CameraImage) async throws -> UIImage {
        guard let driver else { throw CameraError("Not connected.") }
        return try await transferring { try await driver.preview(for: image) }
    }

    func downloadOriginal(_ image: CameraImage) async throws -> Data {
        guard let driver else { throw CameraError("Not connected.") }
        return try await transferring { try await driver.downloadOriginal(image) }
    }

    /// The original streamed into a temporary file of its own instead of held in memory (a 60 MB RAW
    /// would otherwise sit in memory more than once). The caller owns the file and deletes it.
    func downloadOriginalToFile(_ image: CameraImage) async throws -> URL {
        try await downloadToFile(SaveItem(image: image, quick: false))
    }

    /// The original, or with `item.quick` the camera's smaller JPEG, in a temporary file of its own.
    func downloadToFile(_ item: SaveItem) async throws -> URL {
        guard let driver else { throw CameraError("Not connected.") }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("Card downloads", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let ext = item.quick ? "jpg" : item.image.fileExtension.lowercased()
        let file = folder.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
        let counted = transferMeter.bytes
        do {
            try await transferring {
                if item.quick {
                    try await driver.downloadQuickCopy(item.image, to: file)
                } else {
                    try await driver.downloadOriginal(item.image, to: file)
                }
            }
        } catch {
            try? fm.removeItem(at: file)
            throw error
        }
        // Cameras that don't stream (Nikon) count the whole file when it's in.
        if transferMeter.bytes == counted, let size = (try? fm.attributesOfItem(atPath: file.path))?[.size] as? Int {
            transferMeter.add(size)
        }
        return file
    }

    /// Downloads `images` one after another, each straight to a file, and hands each file to `store`
    /// while the next one downloads, so the camera's Wi-Fi isn't left idle while Photos takes a file.
    /// `store` may move the file away; whatever it leaves is deleted. One result per image, in order;
    /// fewer when the task is cancelled part way.
    func transfer<T: Sendable>(_ images: [CameraImage], willStart: (Int) -> Void = { _ in },
                               store: @escaping @MainActor (URL, CameraImage) async throws -> T) async -> [Result<T, Error>] {
        await transfer(images.map { SaveItem(image: $0, quick: false) }, willStart: willStart) { file, item in
            try await store(file, item.image)
        }
    }

    /// Runs a download, counted in `transfers`.
    func transferring<T>(_ download: () async throws -> T) async rethrows -> T {
        transfers += 1
        defer { transfers -= 1 }
        return try await download()
    }

    /// `transfer` for originals and quick copies alike. While it runs, `liveTransferRate` follows the
    /// download speed; afterwards `measuredTransferRate` holds the batch's average for estimates.
    func transfer<T: Sendable>(_ items: [SaveItem], willStart: (Int) -> Void = { _ in },
                               store: @escaping @MainActor (URL, SaveItem) async throws -> T) async -> [Result<T, Error>] {
        let startBytes = transferMeter.bytes
        let started = Date()
        let sampler = Task { @MainActor [weak self] in
            // Speed over the last two seconds, updated twice a second.
            var samples: [(Date, Int)] = []
            while !Task.isCancelled, let self {
                samples.append((Date(), self.transferMeter.bytes))
                samples.removeAll { Date().timeIntervalSince($0.0) > 2.2 }
                if let first = samples.first, let last = samples.last, last.0.timeIntervalSince(first.0) > 0.4 {
                    self.liveTransferRate = Double(last.1 - first.1) / last.0.timeIntervalSince(first.0)
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        defer {
            sampler.cancel()
            liveTransferRate = nil
            let bytes = transferMeter.bytes - startBytes
            let seconds = Date().timeIntervalSince(started)
            // Quick copies don't count: the camera pauses to make each one, which says nothing about
            // how fast full-size files come.
            if bytes > 2_000_000, seconds > 0.5, !items.contains(where: \.quick) {
                measuredTransferRate = Double(bytes) / seconds
                rememberTransferRate(Double(bytes) / seconds)
            }
        }
        var results: [Result<T, Error>] = []
        var storing: Task<Result<T, Error>, Never>?
        for (index, item) in items.enumerated() {
            if Task.isCancelled { break }
            willStart(index)
            let file: URL
            do {
                file = try await downloadToFile(item)
            } catch {
                if let previous = storing { results.append(await previous.value); storing = nil }
                results.append(.failure(error))
                continue
            }
            if let previous = storing { results.append(await previous.value) }
            storing = Task { @MainActor in
                defer { try? FileManager.default.removeItem(at: file) }
                do { return .success(try await store(file, item)) } catch { return .failure(error) }
            }
        }
        if let storing { results.append(await storing.value) }
        return results
    }

    /// Returns whether the photo was geotagged.
    @discardableResult
    func saveOriginalToPhotos(_ image: CameraImage) async throws -> Bool {
        let access = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard access == .authorized || access == .limited else {
            throw CameraError("Photos access is off. Turn it on in \(Platform.photosSettings).")
        }
        let file = try await downloadOriginalToFile(image)
        defer { try? FileManager.default.removeItem(at: file) }
        return try await addToPhotos(fileAt: file, for: image)
    }

    /// Adds a downloaded file to Photos, with the logged location nearest its capture time when
    /// geotagging is on. Returns whether a location was added.
    @discardableResult
    func addToPhotos(_ data: Data, for image: CameraImage) async throws -> Bool {
        try await addToPhotos(.data(data), for: image)
    }

    /// The same from a file. With `move` Photos takes the file itself rather than a copy; pass false
    /// when the file is needed afterwards (Photos may refuse it).
    @discardableResult
    func addToPhotos(fileAt file: URL, for image: CameraImage, move: Bool = true, creationDate: Date? = nil) async throws -> Bool {
        try await addToPhotos(.file(file, move: move), for: image, creationDate: creationDate)
    }

    /// Whether this iOS can read the image: its header gives a size (reading only the header).
    static func isReadableImage(_ file: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return false }
        return (properties[kCGImagePropertyPixelWidth] as? Int ?? 0) > 0
    }

    private enum PhotoSource: Sendable {
        case data(Data)
        case file(URL, move: Bool)
    }

    /// A photo with More ▸ Color look's LUT applied.
    private struct AppliedLook: Sendable {
        let name: String
        let photo: Data
    }

    /// The photo with the chosen LUT, when there is one and the file is a JPEG or HEIF (a RAW's
    /// quick copy is a JPEG too; RAW files themselves are left alone).
    private func lookApplied(to source: PhotoSource, name: String) async -> AppliedLook? {
        guard let lut = ColorLooks.shared.active else { return nil }
        let original: Data? = switch source {
        case .data(let data): data
        case .file(let file, _): try? Data(contentsOf: file, options: .mappedIfSafe)
        }
        guard let original, Self.isPhotoFile(original) else { return nil }
        let started = Date()
        guard let photo = await Task.detached(priority: .userInitiated, operation: { lut.apply(to: original) }).value else {
            debugLog("color look \(name): couldn't apply \(lut.name), saving the camera's colours")
            return nil
        }
        debugLog("color look \(name): \(lut.name) applied in \(String(format: "%.2f", Date().timeIntervalSince(started))) s")
        return AppliedLook(name: lut.name, photo: photo)
    }

    /// `creationDate` for files without the camera's own date inside (quick copies may lack it).
    private func addToPhotos(_ source: PhotoSource, for image: CameraImage, creationDate: Date? = nil) async throws -> Bool {
        // Photos takes a file it can't read without complaint (it refuses the same bytes as data), so
        // check first: then a RAW this iOS can't open goes to Files instead of into Photos broken.
        if case .file(let file, _) = source, !image.isVideo, !Self.isReadableImage(file) {
            throw CameraError("Photos can't open \(image.name).")
        }
        let type: PHAssetResourceType = image.isVideo ? .video : .photo
        let filename = image.name
        let location = geotagging ? locationLog.location(near: image.date) : nil
        let look = image.isVideo ? nil : await lookApplied(to: source, name: filename)
        func create(edited: Bool) async throws {
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                options.originalFilename = filename
                if let look, !edited {
                    // The look alone, when Photos won't take it as an edit.
                    request.addResource(with: .photo, data: look.photo, options: options)
                } else {
                    switch source {
                    case .data(let data):
                        request.addResource(with: type, data: data, options: options)
                    case .file(let file, let move):
                        options.shouldMoveFile = move && look == nil
                        request.addResource(with: type, fileURL: file, options: options)
                    }
                }
                // With a look, the camera's photo stays the original and the look is Photos' edit of
                // it: Edit ▸ Revert brings the camera's colours back.
                if let look, edited, let placeholder = request.placeholderForCreatedAsset {
                    let output = PHContentEditingOutput(placeholderForCreatedAsset: placeholder)
                    output.adjustmentData = PHAdjustmentData(formatIdentifier: "com.apexcommerce.shutterlink.colorlook",
                                                             formatVersion: "1", data: Data(look.name.utf8))
                    try? look.photo.write(to: output.renderedContentURL)
                    request.contentEditingOutput = output
                }
                if let location { request.location = location }
                if let creationDate { request.creationDate = creationDate }
            }
        }
        do {
            try await create(edited: true)
        } catch where look != nil {
            debugLog("color look \(filename): Photos refused it as an edit (\(error.localizedDescription)), saving the look alone")
            try await create(edited: false)
        }
        if let look { debugLog("color look \(filename): \(look.name)") }
        if let location {
            debugLog("geotag \(filename): \(location.coordinate.latitude), \(location.coordinate.longitude)")
        }
        return location != nil
    }

    // MARK: - Log & errors

    func appendLog(_ entry: LogEntry) {
        log.append(entry)
        if log.count > 400 { log.removeFirst(log.count - 400) }
    }

    func clearLog() { log.removeAll() }

    func report(_ error: Error) {
        lastError = Self.describe(error, host: connectionHost)
    }

    /// The camera Wi-Fi name to mention in connection errors (set per brand on connect).
    static var ssidHint = "PEN-F-P-…"

    static func describe(_ error: Error, host: String) -> String {
        guard let urlError = error as? URLError else { return error.localizedDescription }

        // iOS reports a denied Local Network permission inside the error's network-path details.
        if NetworkInfo.isLocalNetworkDenied(urlError) {
            return NetworkInfo.localNetworkDeniedMessage
        }

        let reason: String
        switch urlError.code {
        case .timedOut: reason = "No reply from \(host) (timed out)."
        case .cannotConnectToHost: reason = "\(host) refused the connection."
        case .notConnectedToInternet, .dataNotAllowed: reason = "\(Platform.os) says there is no network route to \(host)."
        case .networkConnectionLost: reason = "The connection to \(host) dropped."
        case .cannotFindHost: reason = "Can't find \(host)."
        default: reason = urlError.localizedDescription
        }

        let network: String
        if let wifi = NetworkInfo.wifiAddress(), let subnet = NetworkInfo.otherNetwork(wifi, host: host) {
            network = "This \(Platform.device) is on another Wi-Fi network (\(wifi)), not the camera's (\(subnet).x). Open \(Platform.settings) ▸ Wi-Fi and join \(ssidHint); \(Platform.os) likes to switch back to a network with internet."
        } else if let wifi = NetworkInfo.wifiAddress() {
            network = "This \(Platform.device) is on Wi-Fi (\(wifi)), but probably not the camera's network: home routers often use 192.168.0.x too. Open \(Platform.settings) ▸ Wi-Fi and check it says \(ssidHint); \(Platform.os) likes to switch back to a network with internet. Also check Local Network is on for Shutterlink in \(Platform.settings) ▸ Privacy & Security."
        } else {
            network = "This \(Platform.device) isn't on Wi-Fi. Join \(ssidHint) in \(Platform.settings) ▸ Wi-Fi."
        }
        return "\(reason) \(network) [code \(urlError.code.rawValue)]"
    }
}
