package com.apexcommerce.shutterlink.camera

import android.content.Context
import android.content.SharedPreferences
import android.graphics.Bitmap
import android.graphics.RectF
import android.net.wifi.WifiManager
import android.util.LruCache
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import org.json.JSONObject
import java.io.IOException
import java.io.InterruptedIOException
import java.net.ConnectException
import java.net.NoRouteToHostException
import java.net.UnknownHostException
import kotlin.coroutines.cancellation.CancellationException
import kotlin.math.abs

/**
 * The connection/mode state machine; forwards everything to the driver (port of CameraModel.swift).
 * All state is Compose state and is only changed on the main thread.
 */
class CameraModel private constructor(val context: Context) {
    companion object {
        @Volatile private var instance: CameraModel? = null

        fun get(context: Context): CameraModel = instance ?: synchronized(this) {
            instance ?: CameraModel(context.applicationContext).also {
                instance = it
                CameraNetwork.init(context.applicationContext)
            }
        }

        val userAgents = listOf("OI.Share v2", "OlympusCameraKit")

        /** The camera Wi-Fi name to mention in connection errors (set per brand on connect). */
        var ssidHint = "PEN-F-P-…"

        fun liveViewLabel(quality: String): String {
            val size = quality.split("x").mapNotNull { it.toIntOrNull() }.joinToString("×")
            return when (quality) {
                "0320x0240" -> "$size · fastest, blurry"
                "0640x0480" -> "$size · smooth (~30 fps)"
                "1280x0960" -> "$size · sharp (~9 fps)"
                else -> size
            }
        }

        fun pointString(x: Double, y: Double): String = fmt("%04dx%04d", Math.round(x), Math.round(y))

        fun durationLabel(seconds: Double): String {
            val total = Math.round(seconds).toInt()
            if (total < 60) return "$total s"
            val m = total / 60
            val s = total % 60
            return if (s == 0) "$m min" else fmt("%d:%02d", m, s)
        }
    }

    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    val prefs: SharedPreferences = context.getSharedPreferences("shutterlink", Context.MODE_PRIVATE)

    // MARK: Settings (saved between launches)

    /** The brand picked on the Connect screen, or the one auto-detect found for this connection. */
    var brand by mutableStateOf(CameraBrand.OLYMPUS)
    /** Find the brand by itself at connect (from the Wi-Fi network and by asking the camera). */
    var autoDetectBrand by mutableStateOf(true)
    /** Bodies whose photo/video mode can't be read get the app's own Video switch. */
    var videoMode by mutableStateOf(false)
    var host by mutableStateOf("")
    var userAgent by mutableStateOf(prefs.getString("userAgent", null) ?: "OI.Share v2")
    var liveViewQuality by mutableStateOf(prefs.getString("lvqty", null) ?: "0640x0480")
    var touchShutter by mutableStateOf(false)

    // MARK: Connection

    var phase by mutableStateOf(ConnectionPhase.DISCONNECTED)
    /** Add a camera's Wi-Fi fields (typed, or filled by a scanned QR code). */
    var wifiSsid by mutableStateOf("")
    var wifiPassword by mutableStateOf("")
    /** The camera network Shutterlink joined for this connection, saved with the camera once it connects. */
    var joinedNetwork: WifiCredentials? = null
    /** The home-screen camera being reconnected to, to tell whether a different one answered. */
    var connectingTo: SavedCamera? = null
    var status by mutableStateOf<String?>(null)
    var lastError by mutableStateOf<String?>(null)
    /** Set when connecting was turned away because the free trial has ended: the unlock screen opens. */
    var showUnlock by mutableStateOf(false)
    var cameraName by mutableStateOf<String?>(null)
    var commands = CommandList()
    var rawCommandList by mutableStateOf("")
    /**
     * What the camera said about itself at connect (LUMIX: capability, lens, state, then its settings
     * as first read), for checking a new body against. Belongs in a copied Request log.
     */
    var rawDescList by mutableStateOf("")
    var mode by mutableStateOf(CameraMode.UNKNOWN)
    var isSwitchingMode by mutableStateOf(false)

    // MARK: Settings on the camera

    var properties by mutableStateOf<Map<String, CameraProperty>>(emptyMap())

    /** Changes one property's value in place (if the camera has it). */
    fun updateValue(name: String, value: String) {
        val p = properties[name] ?: return
        properties = properties + (name to p.copy(value = value))
    }

    // MARK: Live view

    var liveFrame by mutableStateOf<ImageBitmap?>(null)
    /** Pixel size of the arriving frames (the camera's AF coordinate space); changes rarely. */
    var frameWidth by mutableStateOf(0)
    var frameHeight by mutableStateOf(0)
    var liveInfo by mutableStateOf(LiveInfo())
    var histogram by mutableStateOf<FloatArray?>(null)
    var focusScore by mutableStateOf<Double?>(null)
    var focusPeak by mutableStateOf(0.0)
    var focusFloor by mutableStateOf(Double.POSITIVE_INFINITY)

    // MARK: Last shot, movie, sequences

    var lastShot by mutableStateOf<ImageBitmap?>(null)
    var isRecordingMovie by mutableStateOf(false)
    var movieStartedAt by mutableStateOf<Long?>(null)
    var interval by mutableStateOf(IntervalState())
    var toast by mutableStateOf<String?>(null)
    var intervalJob: Job? = null
    var liveViewRunning by mutableStateOf(false)
    var liveViewStartedAt: Long? = null
    var lastFrameAt by mutableStateOf<Long?>(null)
    var fps by mutableStateOf(0)
    /** Where the user last tapped, normalised 0…1 so it survives live-view size changes. */
    var focusPoint by mutableStateOf<Pair<Double, Double>?>(null)
    var isShooting by mutableStateOf(false)
    var shotCounter by mutableStateOf(0)
    /** Set while a timed (≥ 1 s) or open-ended exposure is running (ms since 1970). */
    var exposureStartedAt by mutableStateOf<Long?>(null)
    /** Length of the timed exposure, null when open-ended. */
    var exposureDuration by mutableStateOf<Double?>(null)

    // MARK: Presets

    var presetSteps by mutableStateOf<List<PresetStep>>(emptyList())
    var presetRunning by mutableStateOf(false)
    /** Which preset `presetSteps` belong to (a recipe id or a saved preset's id). */
    var presetResultsFor by mutableStateOf<String?>(null)
    /** Settings from before the last preset, for Undo. */
    var presetUndo by mutableStateOf<SettingsSnapshot?>(null)
    /** "My presets", for every brand (each remembers the brand it was saved on). */
    var savedPresets by mutableStateOf(SavedPresets.load(prefs))

    // MARK: Motion trigger, exposing to the right

    var motion by mutableStateOf(MotionTrigger())
    /** How much the trigger box changed between the last two frames analysed (0…1). */
    var motionLevel by mutableStateOf(0.0)
    var motionPrevious: IntArray? = null
    var motionAnalyzedAt = 0L
    var motionQuietUntil = 0L
    var ettrRunning by mutableStateOf(false)

    // MARK: Scene assistant

    /** "Scene suggestions" in the ··· menu; on by default. */
    var sceneAssistantOn by mutableStateOf(prefs.getBoolean("assistant.on", true))

    // MARK: Auto-save (see AutoSave.kt)

    /** "Save new photos to the gallery" in the ··· menu. */
    var autoSaveNewPhotos by mutableStateOf(prefs.getBoolean("autoSave", false))
    /** Photos taken that auto-save takes from the card when it's next opened (LUMIX). */
    var autoSavePending by mutableStateOf(0)
    var autoSavedCount by mutableStateOf(0)
    var autoSaveChain: Job? = null
    /** More ▸ Color look: the LUT every JPEG saved to the gallery gets (see ColorLook.kt). */
    val colorLooks by lazy { ColorLooks(context, prefs) }
    /** More ▸ "Volume buttons take a picture" (see VolumeShutter.kt). */
    var volumeShutter by mutableStateOf(prefs.getBoolean("volumeShutter", false))
    var sceneSuggestion by mutableStateOf<SceneSuggestion?>(null)
    /** What the last look saw (scene names), for the self-test. */
    var sceneSignals: SceneSignals? = null
    /** ML Kit's own labels from the last look. */
    var sceneRawLabels: Map<String, Float> = emptyMap()
    /** Suggestion id → time (ms) until which it stays away. */
    var sceneSnoozed: Map<String, Long> = emptyMap()
    var sceneCandidate: String? = null
    var sceneMisses = 0
    /** Debug: scene labels that stand in for ML Kit's ("night_sky:0.97,sky:0.9"), to try the suggestions. */
    var sceneLabelOverride: Map<String, Float>? = null

    fun changeSceneAssistant(on: Boolean) {
        sceneAssistantOn = on
        prefs.edit().putBoolean("assistant.on", on).apply()
        if (!on) sceneSuggestion = null
    }
    /** The latest live-view frame as a Bitmap, for metering (ETTR, ramping, ND). */
    var latestBitmap: Bitmap? = null

    // MARK: Card browser

    var images by mutableStateOf<List<CameraImage>>(emptyList())
    var cardFolders by mutableStateOf<List<CardFolder>>(emptyList())
    var galleryLoading by mutableStateOf(false)
    var galleryError by mutableStateOf<String?>(null)

    // MARK: Extras

    var focusPeaking by mutableStateOf(prefs.getBoolean("ui.peaking", false))
    var peakingOverlay by mutableStateOf<ImageBitmap?>(null)
    /** Stop Bulb / Live Time / Live Composite automatically after this many seconds (0 = off). */
    var bulbTimer by mutableStateOf(prefs.getFloat("bulbTimer", 0f).toDouble())
    var openExposureStopJob: Job? = null
    var bracket by mutableStateOf(BracketState())
    var bracketJob: Job? = null
    /** Starred card files, keyed by name and size so a reused file name on a new card doesn't match. */
    var starred by mutableStateOf<Set<String>>(prefs.getStringSet("stars", emptySet())?.toSet() ?: emptySet())
    var rawImport by mutableStateOf<RawImportProgress?>(null)
    /** Bytes coming off the camera, counted as they arrive (all of this camera's HTTP clients share it). */
    val transferMeter = java.util.concurrent.atomic.AtomicLong(0)
    /** The speed right now while files download (bytes per second), null when nothing is downloading. */
    var liveTransferRate by mutableStateOf<Double?>(null)
    /** The average speed of the last batch, for estimating how long the next one will take. */
    var measuredTransferRate by mutableStateOf<Double?>(null)
    var rawImportJob: Job? = null

    // MARK: Request log

    val log = mutableStateListOf<LogEntry>()

    /** The connected camera's protocol; null while disconnected. */
    var driver: CameraDriver? = null
    /** What the connected camera can do (the selected brand's defaults while disconnected). */
    var capabilities by mutableStateOf(CameraCapabilities())
    /** What the app knows about this body from its model table (null for one not in it). */
    var profile: ModelProfile? = null
    /** Advice for this body (e.g. "set Wi-Fi to Private"), shown until dismissed once per model. */
    var cameraNote by mutableStateOf<String?>(null)
    /** Cameras this phone has connected to, most recent first (the home screen's cards). */
    var savedCameras by mutableStateOf(SavedCameras.load(prefs))
    var receiver: LiveViewReceiver? = null
    var udpPort = 40000
        private set
    private val frameTimes = ArrayDeque<Long>()
    private var fpsUpdatedAt = 0L
    private val thumbnailCache = LruCache<String, Bitmap>(300)
    private var resumeLiveViewWhenActive = false
    /** Live-view size to go back to when the focus loupe closes. */
    var liveViewBeforeLoupe: String? = null
    /** Where the connected camera is (the detected address when auto-detecting). */
    var activeHost: String? = null
    /** Debug: bind to Wi-Fi even for the mocks' address, to test the binding in the emulator. */
    var forceWifiBinding = false

    init {
        val savedBrand = CameraBrand.fromId(prefs.getString("brand", null))
        brand = savedBrand ?: CameraBrand.OLYMPUS
        autoDetectBrand = prefs.getBoolean("autoBrand", savedBrand == null)
        host = prefs.getString("host", null) ?: if (autoDetectBrand) "" else brand.defaultHost
        capabilities = brand.defaultCapabilities
    }

    /** LUMIX streams only 320×240 or 640×480; fall back to 640×480 if a bigger Olympus size was saved. */
    private fun fitLiveViewQualityToBrand() {
        val sizes = availableLiveViewSizes
        if (sizes.isNotEmpty() && liveViewQuality !in sizes) liveViewQuality = "0640x0480"
    }

    fun saveSettings() {
        prefs.edit()
            .putString("brand", brand.id)
            .putBoolean("autoBrand", autoDetectBrand)
            .putString("host", host)
            .putString("userAgent", userAgent)
            .putString("lvqty", liveViewQuality)
            .apply()
    }

    fun setPeaking(on: Boolean) {
        focusPeaking = on
        prefs.edit().putBoolean("ui.peaking", on).apply()
        receiver?.peakingOn = on
        if (!on) peakingOverlay = null
    }

    fun changeBulbTimer(seconds: Double) {
        bulbTimer = seconds
        prefs.edit().putFloat("bulbTimer", seconds.toFloat()).apply()
    }

    /**
     * Switches camera family (null = auto-detect). A typed address belongs to the brand it was typed for:
     * it stays with that brand, and the new brand gets its own (or its usual one) back, rather than
     * trying Nikon's port on a Canon.
     */
    fun selectBrand(newBrand: CameraBrand?) {
        if (phase != ConnectionPhase.DISCONNECTED) return
        val hostIsDefault = host.isEmpty() || CameraBrand.entries.any { it.defaultHost == host }
        val typed = typedHosts().toMutableMap()
        if (!autoDetectBrand) {
            if (hostIsDefault) typed.remove(brand.id) else typed[brand.id] = host
        }
        prefs.edit().putString("hostByBrand", JSONObject(typed).toString()).apply()
        if (newBrand != null) {
            host = typed[newBrand.id] ?: newBrand.defaultHost
            brand = newBrand
            autoDetectBrand = false
        } else {
            if (hostIsDefault) host = ""
            autoDetectBrand = true
        }
        capabilities = brand.defaultCapabilities
        fitLiveViewQualityToBrand()
        saveSettings()
    }

    /** Addresses typed for each brand (brand id → address). */
    private fun typedHosts(): Map<String, String> = runCatching {
        val o = JSONObject(prefs.getString("hostByBrand", null) ?: return emptyMap())
        o.keys().asSequence().associateWith { o.getString(it) }
    }.getOrDefault(emptyMap())

    /** An HTTP client for the camera whose requests show up in the Request log. */
    fun makeHttpClient(userAgent: String, allowedStatus: IntRange = 200..202): CameraHttpClient =
        CameraHttpClient(connectionHost, userAgent, allowedStatus, { entry -> scope.launch { appendLog(entry) } }, transferMeter)

    /** Pixel size of the live-view frames actually arriving (the camera's AF coordinate space). */
    val frameSpace: Pair<Double, Double>
        get() {
            if (frameWidth != 0) return frameWidth.toDouble() to frameHeight.toDouble()
            val parts = liveViewQuality.split("x").mapNotNull { it.toDoubleOrNull() }
            return if (parts.size == 2) parts[0] to parts[1] else 640.0 to 480.0
        }

    /** The dial only offers what the mounted lens can do (the camera lists F1.0–F91 regardless). */
    fun dialOptions(property: CameraProperty): CameraProperty {
        val range = liveInfo.apertureRange
        if (property.name != "focalvalue" || range == null) return property
        // Labels are rounded ("2.8" for a lens that says F2.83), so allow a little either side; the next
        // third stop is 12 % away.
        val lens = (range.start * 0.97)..(range.endInclusive * 1.03)
        val options = property.options.filter { o -> o.toDoubleOrNull()?.let { it in lens } ?: true }
        if (options.isEmpty()) return property
        // The camera can report a value the lens can't do (e.g. "1.0"); show the nearest real stop.
        val current = property.value.toDoubleOrNull()
        val value = if (property.value in options || current == null) property.value
            else options.minBy { abs((it.toDoubleOrNull() ?: 0.0) - current) }
        return property.copy(options = options, value = value)
    }

    /** Live-view sizes this camera offers; empty when it has only one. */
    val availableLiveViewSizes: List<String> get() = capabilities.liveViewSizes

    /** The shutter records video (a movie mode on the dial, or the app's Video switch). */
    val isMovieMode: Boolean
        get() = if (capabilities.videoSwitch) videoMode else properties["takemode"]?.value?.lowercase() == "movie"

    val isContinuousDrive: Boolean
        get() = properties["drivemode"]?.value?.contains("continuous", ignoreCase = true) == true

    fun isLiveViewStalled(now: Long): Boolean {
        if (!liveViewRunning) return false
        val since = lastFrameAt ?: liveViewStartedAt ?: return false
        return now - since > 3000
    }

    // MARK: - Connect / disconnect

    /** Connects; with a deadline, keeps trying until then (e.g. while the phone joins the camera's Wi-Fi). */
    suspend fun connect(waitUntil: Long? = null) {
        if (phase != ConnectionPhase.DISCONNECTED) return
        if (!mayConnect()) return
        while (true) {
            connectOnce()
            if (phase != ConnectionPhase.DISCONNECTED || waitUntil == null || System.currentTimeMillis() >= waitUntil) return
            val failure = lastError
            lastError = null
            phase = ConnectionPhase.CONNECTING
            status = "Waiting for the camera's Wi-Fi…"
            delay(2000)
            phase = ConnectionPhase.DISCONNECTED
            status = null
            if (System.currentTimeMillis() >= waitUntil) {
                lastError = failure
                return
            }
        }
    }

    /** Connecting to a camera needs the free trial or the unlock; otherwise the unlock screen opens. */
    fun mayConnect(): Boolean {
        if (com.apexcommerce.shutterlink.billing.AppUnlock.get(context).isUnlocked) return true
        showUnlock = true
        return false
    }

    fun connectInBackground() {
        scope.launch { connect() }
    }

    private suspend fun connectOnce() {
        if (phase != ConnectionPhase.DISCONNECTED) return
        host = host.trim()
        saveSettings()
        phase = ConnectionPhase.CONNECTING
        lastError = null
        status = "Looking for the camera…"

        try {
            // Use the camera's Wi-Fi even though it has no internet (see CameraNetwork).
            var target = host.ifEmpty { brand.defaultHost }
            if (forceWifiBinding || !CameraNetwork.isLocalTestHost(if (autoDetectBrand && host.isEmpty()) "192.168.0.1" else target)) {
                status = "Holding on to the camera's Wi-Fi…"
                CameraNetwork.acquireWifi()
            }
            debugLog("connect: brand=${if (autoDetectBrand) "auto" else brand.id} host=$host wifi=${CameraNetwork.wifiAddress() ?: "none"} ua=$userAgent")
            if (autoDetectBrand) {
                status = "Finding out which camera this is…"
                val found = BrandDetector.detect(host)
                    // Not on a camera's access point: a LUMIX may have joined the same router (Via Network).
                    ?: (if (host.isEmpty()) discoverLumix() else null)?.let { CameraBrand.PANASONIC to it }
                    ?: throw CameraException(BrandDetector.notFoundMessage(CameraNetwork.wifiAddress(), CameraNetwork.wifiSsid(), BrandDetector.isSamsung))
                debugLog("auto-detect: ${found.first.id} at ${found.second}")
                brand = found.first
                target = found.second
            } else if (host.isEmpty()) {
                BrandDetector.nearbyHost(brand)?.let {
                    debugLog("${brand.id} answered at $it")
                    target = it
                }
                // LUMIX picked, phone off 192.168.54.x: the usual address first, then a search of this network.
                if (brand == CameraBrand.PANASONIC && target == brand.defaultHost &&
                    LumixDiscovery.shouldDiscover(CameraNetwork.wifiAddress()) && !BrandDetector.probe(brand, target)) {
                    discoverLumix()?.let { target = it }
                }
            }
            ssidHint = brand.ssidHint
            // The driver talks to the detected address; the saved setting stays as the user left it.
            activeHost = target
            val driver = brand.makeDriver(this)
            this.driver = driver
            capabilities = driver.capabilities
            driver.connect()
            capabilities = driver.capabilities
            fitLiveViewQualityToBrand()
            profile?.takeIf { it.notes.isNotEmpty() && it.name !in dismissedNotes }?.let { cameraNote = it.notes.joinToString("\n\n") }
            startReceiver(driver.liveViewFormat)
            phase = ConnectionPhase.CONNECTED
            prefs.edit().putBoolean("hasConnected", true).apply()
            rememberConnectedCamera()
            restorePresetUndo()
            status = null
            enterRecMode()
        } catch (e: CancellationException) {
            teardown()
            throw e
        } catch (e: Throwable) {
            debugLog("connect failed: $e")
            lastError = describe(e, connectionHost)
            teardown()
        }
    }

    /**
     * A LUMIX on the phone's Wi-Fi found by an SSDP search, when the phone isn't on a LUMIX access point;
     * null when none answered (or the phone is on one). Logged, so problem reports show the search.
     */
    private suspend fun discoverLumix(): String? {
        if (!LumixDiscovery.shouldDiscover(CameraNetwork.wifiAddress())) return null
        status = "Looking for a LUMIX on this Wi-Fi network…"
        val started = System.currentTimeMillis()
        val found = LumixDiscovery.discover()
        val summary = if (found.isEmpty()) "no LUMIX answered" else found.joinToString { "${it.host} ${it.model ?: "LUMIX"}" }
        appendLog(LogEntry(started, "SSDP", "LUMIX search on this network: $summary", null, System.currentTimeMillis() - started, summary, note = true))
        return found.firstOrNull()?.host
    }

    /** The address drivers talk to: the connected one, else the setting, else the brand's default. */
    val connectionHost: String
        get() = activeHost ?: host.ifEmpty { brand.defaultHost }

    /**
     * Where the camera should be, to check the phone's Wi-Fi against: like [connectionHost], but empty
     * while the brand is still to be detected (the phone's network then decides the brand).
     */
    val expectedHost: String
        get() = activeHost ?: host.ifEmpty { if (autoDetectBrand) "" else brand.host(CameraNetwork.wifiAddress()) }

    /** Models whose camera note the user has dismissed. */
    private val dismissedNotes: Set<String> get() = prefs.getStringSet("dismissedNotes", emptySet()) ?: emptySet()

    /** Hides the camera note, and keeps it hidden for this model from now on. */
    fun dismissCameraNote() {
        profile?.name?.let { prefs.edit().putStringSet("dismissedNotes", dismissedNotes + it).apply() }
        cameraNote = null
    }

    suspend fun disconnect() {
        stopLiveView()
        runCatching { driver?.disconnect() }
        teardown()
        // Let go of a network the app joined, so the phone goes back to its usual Wi-Fi.
        CameraNetwork.leaveJoined()
    }

    suspend fun powerOff() {
        val driver = driver ?: return
        stopLiveView()
        runCatching { driver.powerOff() }
        teardown()
        CameraNetwork.leaveJoined()
    }

    private fun teardown() {
        // A failed attempt keeps the joined network for the next try; an ended session lets it go.
        if (phase == ConnectionPhase.CONNECTED) joinedNetwork = null
        driver?.teardown()
        driver = null
        activeHost = null
        profile = null
        cameraNote = null
        rawDescList = ""
        stopInterval()
        cancelBracket()
        // Undo and the motion trigger belong to this camera's session.
        presetUndo = null
        presetSteps = emptyList()
        presetResultsFor = null
        armMotion(false)
        latestBitmap = null
        sceneSuggestion = null
        sceneCandidate = null
        sceneSignals = null
        autoSaveChain?.cancel()
        autoSaveChain = null
        autoSavePending = 0
        autoSavedCount = 0
        openExposureStopJob?.cancel()
        openExposureStopJob = null
        rawImportJob?.cancel()
        peakingOverlay = null
        receiver?.stop()
        receiver = null
        phase = ConnectionPhase.DISCONNECTED
        status = null
        mode = CameraMode.UNKNOWN
        liveViewRunning = false
        liveFrame = null
        frameWidth = 0
        frameHeight = 0
        liveInfo = LiveInfo()
        focusPoint = null
        isShooting = false
        isRecordingMovie = false
        movieStartedAt = null
        exposureStartedAt = null
        exposureDuration = null
        properties = emptyMap()
        images = emptyList()
        thumbnailCache.evictAll()
        fps = 0
        capabilities = brand.defaultCapabilities
        CameraNetwork.release()
    }

    private fun startReceiver(format: LiveViewFormat) {
        var lastFailure: Exception? = null
        for (port in 40000..40010) {
            val r = LiveViewReceiver(port, format)
            r.onFrame = { image, info, histogram, sharpness ->
                handleFrame(image, info)
                if (histogram != null) this.histogram = histogram
                if (sharpness != null) updateFocusMeter(sharpness)
            }
            r.onPeaking = { overlay -> if (focusPeaking) peakingOverlay = overlay?.asImageBitmap() }
            r.onSummary = { line -> appendLog(LogEntry.note("LIVE", line)) }
            r.peakingOn = focusPeaking
            try {
                r.start()
                receiver = r
                udpPort = port
                return
            } catch (e: Exception) {
                lastFailure = e
            }
        }
        throw lastFailure ?: CameraException("Couldn't open a UDP port for live view.")
    }

    /** The app went to the background (true) or came back (false). */
    fun appBackgrounded(background: Boolean) {
        // Android may have cut the kept-alive connections while the app was away.
        if (!background) Http.dropIdleConnections()
        if (phase != ConnectionPhase.CONNECTED) return
        if (background) {
            if (liveViewRunning && !isBusyExposing) {
                resumeLiveViewWhenActive = true
                scope.launch { stopLiveView() }
            }
        } else if (resumeLiveViewWhenActive) {
            resumeLiveViewWhenActive = false
            scope.launch { startLiveView() }
        }
    }

    // MARK: - Modes & live view

    /** Recording mode: required for live view, shooting and reading/changing settings. */
    suspend fun enterRecMode() {
        driver?.enterRecMode()
    }

    suspend fun startLiveView() {
        val driver = driver ?: return
        if (mode != CameraMode.REC || liveViewRunning) return
        liveViewRunning = true
        liveViewStartedAt = System.currentTimeMillis()
        lastFrameAt = null
        driver.startLiveView()
    }

    suspend fun stopLiveView() {
        val driver = driver ?: return
        if (!liveViewRunning) return
        liveViewRunning = false
        fps = 0
        driver.stopLiveView()
    }

    suspend fun restartLiveView() {
        stopLiveView()
        enterRecMode()
    }

    suspend fun changeLiveViewQuality(quality: String) {
        if (quality == liveViewQuality) return
        liveViewQuality = quality
        saveSettings()
        liveFrame = null
        frameWidth = 0
        frameHeight = 0
        restartLiveView()
    }

    /** Pull-based drivers (Nikon, Canon, Sony) hand each live-view JPEG over here. */
    fun submitLiveViewJpeg(jpeg: ByteArray) {
        receiver?.submit(jpeg)
    }

    private fun handleFrame(image: Bitmap?, info: LiveInfo?) {
        if (!liveViewRunning) return
        if (image != null) {
            liveFrame = image.asImageBitmap()
            latestBitmap = image
            // Compose state ignores writes of an equal value, so these only recompose on a size change.
            frameWidth = image.width
            frameHeight = image.height
            val now = System.currentTimeMillis()
            // Only touch these a couple of times a second: each change recomposes what reads them.
            if (lastFrameAt.let { it == null || now - it > 500 }) lastFrameAt = now
            frameTimes.addLast(now)
            while (frameTimes.isNotEmpty() && now - frameTimes.first() > 1000) frameTimes.removeFirst()
            if (now - fpsUpdatedAt > 500) {
                fpsUpdatedAt = now
                fps = frameTimes.size
            }
            if (motion.armed || motion.editing) analyzeMotion(image)
        }
        if (info != null && info != liveInfo) {
            // The receiver only knows what the stream says; keep what drivers learned by polling.
            liveInfo = info.copy(
                battery = info.battery ?: liveInfo.battery,
                shotsRemaining = info.shotsRemaining ?: liveInfo.shotsRemaining,
                apertureRange = info.apertureRange ?: liveInfo.apertureRange,
                focalLength = info.focalLength ?: liveInfo.focalLength,
            )
        }
    }

    // MARK: - Settings

    suspend fun refreshProperties() {
        driver?.refreshProperties()
    }

    /** Returns false (and reports why) if the camera refused the value. */
    suspend fun setProperty(name: String, value: String, reportErrors: Boolean = true): Boolean =
        driver?.setProperty(name, value, reportErrors) ?: false

    // MARK: - Focus & shooting

    suspend fun tapFocus(x: Double, y: Double) {
        val driver = driver ?: return
        if (mode != CameraMode.REC) return
        val nx = x.coerceIn(0.0, 1.0)
        val ny = y.coerceIn(0.0, 1.0)
        focusPoint = nx to ny
        if (touchShutter) {
            shutterPressed()
            shutterReleased()
        } else if (capabilities.tapToFocus) {
            focusTaps++
            driver.focus(nx, ny)
        }
    }

    /** Counts focus taps, so a driver can drop a tap's later steps once a newer tap has come in. */
    var focusTaps = 0

    suspend fun clearFocus() {
        focusPoint = null
        liveInfo = liveInfo.copy(afState = 0)
        driver?.releaseFocus()
    }

    /** Live Composite / Live Time / Bulb: the exposure runs until told to stop. */
    val isOpenEndedShutter: Boolean
        get() = PropertyFormat.isOpenEnded(properties["shutspeedvalue"]?.value ?: "")

    /** Press = start taking. In continuous drive the camera keeps shooting until release. */
    suspend fun shutterPressed() {
        if (mode == CameraMode.REC && !isShooting) driver?.shutterPressed()
    }

    suspend fun shutterReleased() {
        driver?.shutterReleased()
    }

    /** Open-ended exposures: first tap starts, second tap stops. */
    suspend fun toggleOpenExposure() {
        val driver = driver ?: return
        if (mode != CameraMode.REC) return
        val starting = !isShooting
        if (!starting) {
            openExposureStopJob?.cancel()
            openExposureStopJob = null
            exposureDuration = null
        }
        driver.toggleOpenExposure()
        if (starting && isShooting && bulbTimer > 0) scheduleOpenExposureStop(bulbTimer)
    }

    suspend fun toggleMovie() {
        if (mode == CameraMode.REC) driver?.toggleMovie()
    }

    /** Grabs a preview of the capture that just finished, for the review thumbnail. */
    suspend fun fetchLastShot() {
        if (mode == CameraMode.REC && capabilities.lastShotReview) driver?.fetchLastShot()
    }

    /** Sets the camera's clock and time zone from the phone. */
    suspend fun syncClock(): Boolean = capabilities.clockSync && driver?.syncClock() == true

    /** A normalised point in the camera's AF space: the pixels of the frames actually arriving. */
    fun pixelPoint(x: Double, y: Double): Pair<Double, Double> {
        val (w, h) = frameSpace
        return x * (w - 1) to y * (h - 1)
    }

    /** Long or open exposure / movie in progress: anything that switches modes would ruin it. */
    val isBusyExposing: Boolean
        get() = isRecordingMovie || (isShooting && (isOpenEndedShutter || exposureStartedAt != null))

    /** Shows the AF result box around a tapped point (for cameras that only say focused / not). */
    fun showAfResult(focused: Boolean, x: Double, y: Double, size: Double = 0.14) {
        val (w, h) = frameSpace
        val side = minOf(w, h) * size
        liveInfo = liveInfo.copy(afRect = AfRect(x * w - side / 2, y * h - side / 2, side, side), afState = if (focused) 1 else 2)
    }

    /**
     * Repeatedly fetches one live-view frame and hands it over, for cameras that only offer
     * frame-by-frame live view (Nikon, Canon). Stops when live view stops or after repeated failures.
     */
    fun pullLiveView(everyMs: Long = 30, maxFailures: Int = 15, fetch: suspend () -> ByteArray?): Job = scope.launch {
        var failures = 0
        while (isActive && liveViewRunning) {
            try {
                val jpeg = fetch()
                if (jpeg != null) {
                    submitLiveViewJpeg(jpeg)
                    failures = 0
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Throwable) {
                failures++
                debugLog("live view fetch failed ($failures): ${e.message}")
                if (failures >= maxFailures) {
                    liveViewRunning = false
                    report(e)
                    return@launch
                }
                delay(200L * minOf(failures, 5))
            }
            delay(everyMs)
        }
    }

    // MARK: - Card browser

    suspend fun openGallery() {
        val driver = driver ?: return
        galleryLoading = true
        galleryError = null
        try {
            stopLiveView()
            driver.openGallery()
        } finally {
            galleryLoading = false
        }
        // Photos auto-save couldn't fetch during live view (LUMIX).
        savePendingAutoSaves()
    }

    suspend fun closeGallery() {
        enterRecMode()
    }

    suspend fun thumbnail(image: CameraImage): Bitmap? = thumbnailCache.get(image.path)
        ?: runCatching { driver?.thumbnail(image) }.getOrNull()?.also { thumbnailCache.put(image.path, it) }

    private val connectedDriver: CameraDriver get() = driver ?: throw CameraException("Not connected.")

    suspend fun preview(image: CameraImage): Bitmap = connectedDriver.preview(image)

    suspend fun downloadOriginal(image: CameraImage): ByteArray = connectedDriver.downloadOriginal(image)

    /** The original written into [out] as it comes off the camera. */
    suspend fun downloadOriginal(image: CameraImage, out: java.io.OutputStream) = connectedDriver.downloadOriginal(image, out)

    /**
     * Saves the original to the phone's gallery (Pictures/Shutterlink; RAWs to Downloads), streaming it
     * straight into the new file as it comes off the camera.
     */
    suspend fun saveOriginal(image: CameraImage): String = startSavingOriginal(image).await()

    /**
     * `saveOriginal` for a batch: returns once the file is off the camera, so the next download can
     * start while the phone finishes this one; the result completes when it's in the gallery.
     */
    suspend fun startSavingOriginal(image: CameraImage): kotlinx.coroutines.Deferred<String> = startSaving(SaveItem(image, false))

    /**
     * Like `startSavingOriginal`, for the original or (with `item.quick`) the camera's smaller JPEG,
     * which goes to the gallery as a JPEG of the same name.
     */
    suspend fun startSaving(item: SaveItem): kotlinx.coroutines.Deferred<String> = withTransferWifi {
        val target = if (item.quick) item.image.copy(name = item.image.baseName + ".JPG") else item.image
        val counted = transferMeter.get()
        // A JPEG getting a colour look comes in whole first, then goes to the gallery with the look.
        val look = colorLooks.selected != null && (item.quick || target.fileExtension in setOf("JPG", "JPEG"))
        MediaSaver.startSave(context, target) { out ->
            val driver = connectedDriver
            val buffer = if (look) java.io.ByteArrayOutputStream() else null
            val counting = CountingStream(buffer ?: out)
            if (item.quick) driver.downloadQuickCopy(item.image, counting) else driver.downloadOriginal(item.image, counting)
            // Cameras that don't stream (Nikon) count the whole file when it's in.
            if (transferMeter.get() == counted) transferMeter.addAndGet(counting.count)
            if (buffer != null) out.write(withColorLook(buffer.toByteArray(), target.name))
        }
    }

    private class CountingStream(private val out: java.io.OutputStream) : java.io.FilterOutputStream(out) {
        var count = 0L
        override fun write(b: Int) { out.write(b); count++ }
        override fun write(b: ByteArray, off: Int, len: Int) { out.write(b, off, len); count += len }
    }

    /**
     * Android's Wi-Fi power saving can slow a long download to a crawl; this keeps the radio at full
     * speed while files come off the camera (only while the app is in front with the screen on,
     * which is when the card browser is saving).
     */
    private val transferWifiLock: WifiManager.WifiLock by lazy {
        (context.applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager)
            .createWifiLock(WifiManager.WIFI_MODE_FULL_LOW_LATENCY, "Shutterlink:card-download")
            .apply { setReferenceCounted(true) }
    }

    private suspend fun <T> withTransferWifi(block: suspend () -> T): T {
        transferWifiLock.acquire()
        try {
            return block()
        } finally {
            transferWifiLock.release()
        }
    }

    // MARK: - Log & errors

    fun appendLog(entry: LogEntry) {
        log.add(entry)
        while (log.size > 400) log.removeAt(0)
    }

    fun clearLog() = log.clear()

    fun report(error: Throwable) {
        if (error is CancellationException) return
        lastError = describe(error, connectionHost)
    }

    fun showToast(text: String) {
        toast = text
        scope.launch {
            delay(2200)
            if (toast == text) toast = null
        }
    }

    fun describe(error: Throwable, host: String): String {
        if (error !is IOException || error is CameraHttpException) return error.message ?: error.javaClass.simpleName
        val reason = when (error) {
            // Includes SocketTimeoutException.
            is InterruptedIOException -> "No reply from $host (timed out)."
            is ConnectException -> "$host refused the connection."
            is NoRouteToHostException -> "There's no network route to $host."
            is UnknownHostException -> "Can't find $host."
            else -> "The connection to $host dropped (${error.message ?: error.javaClass.simpleName})."
        }
        if (CameraNetwork.isLocalTestHost(host)) {
            return "$reason Is the mock camera running on the Mac? In the emulator the Mac is 10.0.2.2."
        }
        val wifi = CameraNetwork.wifiAddress()
        val subnet = wifi?.let { CameraNetwork.otherNetwork(it, host) }
        val hint = if (subnet != null) {
            val ssid = CameraNetwork.wifiSsid()
            "This phone is on another Wi-Fi network${ssid?.let { " \"$it\"" } ?: ""} ($wifi), not the camera's ($subnet.x). Open Settings ▸ Wi-Fi and join $ssidHint. Android may say the camera's network has no internet: stay connected anyway. " +
                BrandDetector.wrongNetworkAdvice(BrandDetector.isSamsung, lumix = brand == CameraBrand.PANASONIC)
        } else if (wifi != null) {
            val ssid = CameraNetwork.wifiSsid()
            "This phone is on Wi-Fi${ssid?.let { " \"$it\"" } ?: ""} ($wifi), but probably not the camera's network: home routers often use 192.168.0.x too. Open Settings ▸ Wi-Fi and check it's $ssidHint. Android may say the network has no internet: stay connected anyway."
        } else {
            "This phone isn't on Wi-Fi. Join $ssidHint in Settings ▸ Wi-Fi."
        }
        return "$reason $hint"
    }

    // MARK: - Focus loupe and meter

    /** The loupe needs detail: switch to 1280×960 while it's open, then go back. */
    suspend fun setLoupe(on: Boolean) {
        val sharp = "1280x0960"
        if (on && liveViewQuality != sharp && sharp in availableLiveViewSizes) {
            liveViewBeforeLoupe = liveViewQuality
            changeLiveViewQuality(sharp)
            // Some bodies can't send that size quickly (an E-M1 II managed under 2 frames a second, which
            // also held up its focus replies), so while frames crawl the loupe steps down a size.
            var current = sharp
            for (size in listOf("1024x0768", "0800x0600").filter { it in availableLiveViewSizes }) {
                delay(4000)
                val crawling = fps < 3 || (lastFrameAt?.let { System.currentTimeMillis() - it > 1500 } ?: true)
                if (liveViewBeforeLoupe == null || liveViewQuality != current || !liveViewRunning || !crawling) return
                changeLiveViewQuality(size)
                current = size
            }
        } else if (!on) {
            val previous = liveViewBeforeLoupe ?: return
            liveViewBeforeLoupe = null
            changeLiveViewQuality(previous)
        }
    }

    /** Measure sharpness inside this normalised region (the loupe's view); null stops measuring. */
    fun setFocusMeterRegion(region: RectF?) {
        receiver?.meterRegion = region
        focusScore = null
        focusPeak = 0.0
        focusFloor = Double.POSITIVE_INFINITY
    }

    fun updateFocusMeter(value: Double) {
        val smoothed = focusScore?.let { it * 0.55 + value * 0.45 } ?: value
        focusScore = smoothed
        focusPeak = maxOf(focusPeak, smoothed)
        focusFloor = minOf(focusFloor, smoothed)
    }
}
