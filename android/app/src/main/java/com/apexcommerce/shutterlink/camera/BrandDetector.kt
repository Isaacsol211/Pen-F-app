package com.apexcommerce.shutterlink.camera

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONArray
import org.json.JSONObject
import java.net.InetSocketAddress
import java.net.Socket

/**
 * Works out which brand of camera is on the other end, so friends don't have to pick (port of
 * BrandDetector.swift). Each brand's access point uses its own subnet, so the phone's Wi-Fi address
 * narrows it down; then the app asks each candidate a harmless read-only question in its own
 * protocol. Nothing here takes a picture or changes a setting.
 */
object BrandDetector {
    /** The brands whose camera networks use this phone address's subnet, most likely first. */
    fun candidates(wifi: String?): List<CameraBrand> = when {
        wifi == null -> CameraBrand.entries
        wifi.startsWith("192.168.0.") -> listOf(CameraBrand.OLYMPUS, CameraBrand.PANASONIC)   // LUMIX: the GH3
        wifi.startsWith("192.168.54.") -> listOf(CameraBrand.PANASONIC)
        wifi.startsWith("192.168.122.") -> listOf(CameraBrand.SONY)
        wifi.startsWith("192.168.1.") -> listOf(CameraBrand.NIKON, CameraBrand.CANON)
        else -> CameraBrand.entries
    }

    /** A short hint for the Connect screen ("Looks like a Nikon network"). */
    fun hint(wifi: String?): String? {
        val brands = candidates(wifi)
        if (brands.size >= CameraBrand.entries.size) return null
        return brands.joinToString(" or ") { it.shortTitle }
    }

    /**
     * With `host` empty: probe each candidate brand at its usual address. With a host (a mock, or a
     * camera on another network): ask that address in every protocol.
     */
    suspend fun detect(host: String): Pair<CameraBrand, String>? {
        detectOnce(host)?.let { return it }
        delay(1500)
        return detectOnce(host)
    }

    private suspend fun detectOnce(host: String): Pair<CameraBrand, String>? = coroutineScope {
        val trimmed = host.trim()
        val targets = if (trimmed.isEmpty()) {
            val wifi = CameraNetwork.wifiAddress()
            candidates(wifi).flatMap { brand -> brand.likelyHosts(wifi).map { brand to it } }
        } else {
            CameraBrand.entries.map { it to trimmed }
        }
        // Ask everyone at once; prefer the HTTP brands' specific answers over Nikon's bare
        // "something listens on the PTP/IP port".
        val results = targets.mapIndexed { index, target ->
            async(Dispatchers.IO) { if (probe(target.first, target.second)) index to target else null }
        }.awaitAll().filterNotNull()
        results.sortedWith(compareBy({ it.second.first == CameraBrand.NIKON }, { it.first })).firstOrNull()?.second
    }

    /**
     * With a brand picked and no address typed: the brand's camera at another of its usual addresses,
     * when that one is on the phone's network and the default isn't, and it answers. A GH3's access
     * point is 192.168.0.1, while later LUMIX bodies use 192.168.54.1.
     */
    suspend fun nearbyHost(brand: CameraBrand): String? {
        val nearby = brand.host(CameraNetwork.wifiAddress())
        if (nearby == brand.defaultHost) return null
        repeat(2) { attempt ->
            if (probe(brand, nearby)) return nearby
            if (attempt == 0) delay(1500)
        }
        return null
    }

    /**
     * Why auto-detect found nothing. [ssid] is the Wi-Fi's name when Android reveals it; [samsung] adds
     * the One UI settings that move a phone off a camera network that has no internet.
     */
    fun notFoundMessage(wifi: String?, ssid: String? = null, samsung: Boolean = false): String = when {
        wifi == null -> "This phone isn't on Wi-Fi. Turn on the camera's smartphone Wi-Fi, join its network in Settings ▸ Wi-Fi (or with Join camera Wi-Fi below), then tap Connect."
        // On an address no camera access point hands out: almost certainly a home or office router.
        candidates(wifi).size >= CameraBrand.entries.size ->
            "No camera answered. This phone is on another Wi-Fi network${ssid?.let { " \"$it\"" } ?: ""} ($wifi), not a camera's own network " +
                "(a LUMIX gives phones 192.168.54.x). Join the camera's Wi-Fi in Settings ▸ Wi-Fi and stay connected even though it has no internet. " +
                wrongNetworkAdvice(samsung)
        else -> "No camera answered (this phone is at $wifi). Check that Settings ▸ Wi-Fi shows the camera's network, or pick your brand above."
    }

    /** What else to try when the phone is on a network other than the camera's. */
    fun wrongNetworkAdvice(samsung: Boolean, lumix: Boolean = true): String = listOfNotNull(
        if (samsung) "On Samsung: in Settings ▸ Connections ▸ Wi-Fi ▸ Intelligent Wi-Fi, turn off Switch to mobile data, and tap Keep Wi-Fi connection if the phone asks." else null,
        if (lumix) "If the camera joined this network itself (LUMIX Via Network), type the IP address the camera shows into Advanced ▸ Camera address."
        else "Or type the camera's IP address into Advanced ▸ Camera address.",
    ).joinToString(" ")

    /** Whether this phone runs Samsung's One UI (for its Wi-Fi switching advice). */
    val isSamsung: Boolean
        get() = runCatching { android.os.Build.MANUFACTURER }.getOrNull()?.equals("samsung", ignoreCase = true) == true

    // MARK: - Probes

    suspend fun probe(brand: CameraBrand, host: String): Boolean = withContext(Dispatchers.IO) {
        when (brand) {
            CameraBrand.OLYMPUS -> {
                val body = get("http://$host/get_caminfo.cgi", "OI.Share v2")
                body?.contains("<model>") == true || body?.contains("<caminfo>") == true
            }
            CameraBrand.PANASONIC -> {
                val body = get("http://$host/cam.cgi?mode=getinfo&type=capability", "LUMIX Sync")
                body != null && (body.contains("camrply") || body.startsWith("ok,") || body.startsWith("err_"))
            }
            CameraBrand.CANON -> get("http://$host/ccapi", "Shutterlink")?.contains("\"ver100\"") == true
            CameraBrand.SONY -> {
                val json = JSONObject().put("method", "getVersions").put("params", JSONArray()).put("id", 1).put("version", "1.0")
                post("http://$host/sony/camera", json.toString())?.contains("\"result\"") == true
            }
            CameraBrand.NIKON -> {
                val (name, port) = splitHost(host, 15740)
                tcpOpens(name, port)
            }
        }
    }

    private fun get(url: String, userAgent: String): String? = runCatching {
        val request = Request.Builder().url(url).header("User-Agent", userAgent).build()
        Http.probe.newCall(request).execute().use { r ->
            if (r.code >= 500) null else r.body?.string()?.take(4000)
        }
    }.onFailure { noAnswer(url, it) }.getOrNull()

    private fun post(url: String, json: String): String? = runCatching {
        val request = Request.Builder().url(url).post(json.toRequestBody("application/json".toMediaType())).build()
        Http.probe.newCall(request).execute().use { r -> r.body?.string()?.take(4000) }
    }.onFailure { noAnswer(url, it) }.getOrNull()

    /** Whether a TCP connection opens within 3 s (and then closes it again without sending anything). */
    fun tcpOpens(host: String, port: Int): Boolean = runCatching {
        if (!isLocalHost(host)) return false
        Socket().use { it.connect(InetSocketAddress(host, port), 3000) }
        true
    }.onFailure { noAnswer("tcp://$host:$port", it) }.getOrDefault(false)

    /** Why a camera didn't answer a probe (no route, refused, timed out…), for logcat. */
    private fun noAnswer(address: String, error: Throwable) = debugLog("probe $address: $error")
}

/** "192.168.1.1" → (host, default), "127.0.0.1:15741" → (127.0.0.1, 15741). */
fun splitHost(address: String, defaultPort: Int): Pair<String, Int> {
    val parts = address.split(":")
    if (parts.size == 2) parts[1].toIntOrNull()?.let { return parts[0] to it }
    return address to defaultPort
}
