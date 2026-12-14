package com.apexcommerce.shutterlink.camera

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.Request
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.SocketTimeoutException
import java.net.URI

/**
 * Finds a LUMIX that isn't the phone's access point: one set to "Via Network" (it joins the same
 * Wi-Fi router as the phone and gets an address from it, e.g. 192.168.18.40), so it is never at
 * 192.168.54.1. LUMIX bodies answer UPnP SSDP searches as a MediaServer whose description, on port
 * 60606, names Panasonic as the manufacturer; cam.cgi is on port 80 of the same host.
 *
 * Only tried when the phone's Wi-Fi address is outside the LUMIX access point's 192.168.54.0/24 and
 * the usual addresses didn't answer. Nothing here pairs, shoots or changes a setting.
 */
object LumixDiscovery {
    /** The subnet a LUMIX access point gives its phone. */
    const val ACCESS_POINT_SUBNET = "192.168.54"

    /** Whether the phone is on Wi-Fi but not on a LUMIX access point, so the camera may be elsewhere. */
    fun shouldDiscover(wifi: String?): Boolean = wifi != null && !Ssdp.inSubnet(wifi, ACCESS_POINT_SUBNET)

    /**
     * Searches the phone's Wi-Fi for LUMIX cameras for about [timeoutMs]; returns their addresses (and
     * reported model) in the order they answered. Empty when none answered or the search couldn't run.
     */
    suspend fun discover(timeoutMs: Int = 2500): List<Ssdp.Device> = withContext(Dispatchers.IO) {
        val locations = runCatching { search(timeoutMs) }
            .onFailure { debugLog("SSDP search failed: $it") }
            .getOrDefault(emptyList())
        locations.mapNotNull { (location, server) ->
            val host = Ssdp.hostOf(location) ?: return@mapNotNull null
            val description = fetch(location)
            val device = description?.let { Ssdp.parseDescription(it, host) }
            when {
                device != null && device.isPanasonic -> device
                // No description, but the reply itself says Panasonic: take the address anyway.
                description == null && server?.contains("panasonic", ignoreCase = true) == true -> Ssdp.Device(host, "Panasonic", null, null)
                else -> null
            }
        }.distinctBy { it.host }.also { found -> debugLog("SSDP: LUMIX at ${found.map { it.host }}") }
    }

    /** Sends the M-SEARCHes and collects (LOCATION, SERVER) of each distinct answer. */
    private fun search(timeoutMs: Int): List<Pair<String, String?>> = CameraNetwork.withMulticastLock {
        DatagramSocket().use { socket ->
            // Send and receive on the phone's Wi-Fi even if Android's default network is mobile data.
            CameraNetwork.bindSocket(socket)
            val group = InetAddress.getByName(Ssdp.ADDRESS)
            val deadline = System.currentTimeMillis() + timeoutMs
            // Twice each: UDP to a busy camera gets lost.
            repeat(2) {
                for (target in Ssdp.SEARCH_TARGETS) {
                    val bytes = Ssdp.mSearch(target).toByteArray(Charsets.US_ASCII)
                    socket.send(DatagramPacket(bytes, bytes.size, group, Ssdp.PORT))
                }
            }
            val seen = LinkedHashMap<String, String?>()
            val buffer = ByteArray(2048)
            while (true) {
                val left = deadline - System.currentTimeMillis()
                if (left <= 0) break
                socket.soTimeout = left.toInt().coerceAtLeast(1)
                val packet = DatagramPacket(buffer, buffer.size)
                try {
                    socket.receive(packet)
                } catch (_: SocketTimeoutException) {
                    break
                }
                val reply = Ssdp.parseResponse(String(packet.data, 0, packet.length, Charsets.US_ASCII)) ?: continue
                if (reply.location !in seen) seen[reply.location] = reply.server
            }
            seen.toList()
        }
    }

    private fun fetch(location: String): String? = runCatching {
        Http.probe.newCall(Request.Builder().url(location).header("User-Agent", "LUMIX Sync").build()).execute().use { r ->
            if (r.isSuccessful) r.body?.string()?.take(16_000) else null
        }
    }.onFailure { debugLog("SSDP description $location: $it") }.getOrNull()
}

/** The plain-text side of SSDP, kept free of Android so it can be unit tested. */
object Ssdp {
    const val ADDRESS = "239.255.255.250"
    const val PORT = 1900

    /** LUMIX bodies answer as a UPnP MediaServer; ssdp:all catches those that only answer a wildcard. */
    val SEARCH_TARGETS = listOf("urn:schemas-upnp-org:device:MediaServer:1", "ssdp:all")

    fun mSearch(target: String, waitSeconds: Int = 2): String =
        "M-SEARCH * HTTP/1.1\r\n" +
            "HOST: $ADDRESS:$PORT\r\n" +
            "MAN: \"ssdp:discover\"\r\n" +
            "MX: $waitSeconds\r\n" +
            "ST: $target\r\n" +
            "\r\n"

    data class Response(val location: String, val server: String?, val st: String?, val usn: String?)

    /** A search reply ("HTTP/1.1 200 OK") or announcement ("NOTIFY * HTTP/1.1") with a LOCATION; else null. */
    fun parseResponse(text: String): Response? {
        val lines = text.split("\r\n", "\n")
        val first = lines.firstOrNull()?.trim()?.uppercase() ?: return null
        if (!(first.startsWith("HTTP/1.1 200") || first.startsWith("HTTP/1.0 200") || first.startsWith("NOTIFY "))) return null
        val headers = HashMap<String, String>()
        for (line in lines.drop(1)) {
            val colon = line.indexOf(':')
            if (colon <= 0) continue
            headers.putIfAbsent(line.substring(0, colon).trim().uppercase(), line.substring(colon + 1).trim())
        }
        val location = headers["LOCATION"]?.takeIf { it.isNotEmpty() } ?: return null
        return Response(location, headers["SERVER"], headers["ST"] ?: headers["NT"], headers["USN"])
    }

    /**
     * The host of a LOCATION URL, when it's a plain-HTTP address on the local network (the only kind the
     * app may talk to); else null. "http://192.168.18.40:60606/Server0/ddd" → "192.168.18.40".
     */
    fun hostOf(location: String): String? = runCatching {
        val uri = URI(location.trim())
        if (uri.scheme?.lowercase() != "http") return null
        uri.host?.takeIf { isLocalHost(it) }
    }.getOrNull()

    data class Device(val host: String, val manufacturer: String?, val modelName: String?, val modelNumber: String?) {
        val isPanasonic: Boolean get() = manufacturer?.contains("panasonic", ignoreCase = true) == true
        /** "DMC-LX100", else the model name, for the log and the model table. */
        val model: String? get() = modelNumber?.takeIf { it.isNotBlank() } ?: modelName
    }

    /** The UPnP device description's manufacturer and model (first device, the root one). */
    fun parseDescription(xml: String, host: String): Device? {
        if (!xml.contains("<device", ignoreCase = true)) return null
        return Device(host, element(xml, "manufacturer"), element(xml, "modelName"), element(xml, "modelNumber"))
    }

    private fun element(xml: String, name: String): String? =
        Regex("<(?:\\w+:)?$name(?:\\s[^>]*)?>([^<]*)</(?:\\w+:)?$name>", RegexOption.IGNORE_CASE)
            .find(xml)?.groupValues?.get(1)?.trim()?.let(::unescape)?.takeIf { it.isNotEmpty() }

    private fun unescape(s: String) =
        s.replace("&lt;", "<").replace("&gt;", ">").replace("&quot;", "\"").replace("&apos;", "'").replace("&amp;", "&")

    /** Whether IPv4 [address] is in the /24 [subnet] ("192.168.54"). */
    fun inSubnet(address: String, subnet: String): Boolean = address.startsWith("$subnet.")
}
