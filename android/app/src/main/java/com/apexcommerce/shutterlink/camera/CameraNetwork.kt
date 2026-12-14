package com.apexcommerce.shutterlink.camera

import android.annotation.SuppressLint
import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.wifi.WifiInfo
import android.net.wifi.WifiManager
import android.net.wifi.WifiNetworkSpecifier
import android.os.Build
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withTimeoutOrNull
import java.net.Inet4Address
import kotlin.coroutines.resume

/**
 * Android's side of "talk to the camera over its own Wi-Fi".
 *
 * A camera's access point has no internet, so Android keeps mobile data as the default network and
 * would send the app's requests there, where 192.168.0.10 doesn't exist. The app therefore asks for
 * the Wi-Fi network explicitly (requestNetwork without the INTERNET capability, which also stops
 * Android from dropping a Wi-Fi it considers useless) and binds the whole process to it with
 * bindProcessToNetwork, so HTTP, TCP (PTP/IP) and the UDP live-view socket all use the camera's Wi-Fi.
 *
 * It can also join a camera's network itself with WifiNetworkSpecifier (Android shows its own
 * "Connect to this device?" dialog); that network exists only while the app holds the request.
 */
@SuppressLint("MissingPermission")
object CameraNetwork {
    private lateinit var cm: ConnectivityManager
    private lateinit var wifi: WifiManager

    private var wifiCallback: ConnectivityManager.NetworkCallback? = null
    private var joinCallback: ConnectivityManager.NetworkCallback? = null
    @Volatile private var boundNetwork: Network? = null
    /** The network the app joined itself (WifiNetworkSpecifier), while it holds it. */
    @Volatile private var joinedSsid: String? = null
    @Volatile private var joinedNetwork: Network? = null

    fun init(context: Context) {
        cm = context.getSystemService(ConnectivityManager::class.java)
        wifi = context.applicationContext.getSystemService(WifiManager::class.java)
    }

    /** The phone's current Wi-Fi network, internet or not. */
    @Suppress("DEPRECATION")
    fun wifiNetwork(): Network? {
        boundNetwork?.let { n -> if (cm.getNetworkCapabilities(n) != null) return n }
        return cm.allNetworks.firstOrNull { cm.getNetworkCapabilities(it)?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true }
    }

    /** IPv4 address of this phone on Wi-Fi, or null when it isn't on Wi-Fi. */
    fun wifiAddress(): String? = wifiNetwork()?.let { ipv4(it) }?.hostAddress

    private fun ipv4(network: Network) =
        cm.getLinkProperties(network)?.linkAddresses?.firstOrNull { it.address is Inet4Address }?.address

    /**
     * The Wi-Fi network's name. Android only reveals it with location permission and location on;
     * otherwise null.
     */
    @Suppress("DEPRECATION")
    fun wifiSsid(): String? {
        joinedSsid?.let { return it }
        val ssid = runCatching { wifi.connectionInfo?.ssid }.getOrNull() ?: return null
        if (ssid == WifiManager.UNKNOWN_SSID || ssid.isBlank()) return null
        return ssid.removeSurrounding("\"")
    }

    /**
     * Whether the Wi-Fi network `wifiSsid` names has no password: true or false where Android says
     * (Android 12 and later, for a network joined in Settings), else null.
     */
    @Suppress("DEPRECATION")
    fun wifiIsOpen(): Boolean? {
        if (joinedSsid != null) return null
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val type = runCatching { wifi.connectionInfo?.currentSecurityType }.getOrNull() ?: return null
            if (type == WifiInfo.SECURITY_TYPE_UNKNOWN) return null
            return type == WifiInfo.SECURITY_TYPE_OPEN
        }
        return null
    }

    /**
     * Holds on to the Wi-Fi network and binds the app to it. Returns false when the phone isn't on
     * Wi-Fi (the app then uses whatever network Android picks, e.g. the emulator's).
     */
    suspend fun acquireWifi(timeoutMs: Long = 4000): Boolean {
        boundNetwork?.let { if (cm.getNetworkCapabilities(it) != null) return true }
        // The camera network the app joined itself: bind to it again (e.g. after a failed attempt).
        joinedNetwork?.let { joined ->
            if (cm.getNetworkCapabilities(joined) != null) {
                bind(joined)
                return true
            }
        }
        val request = NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
            .removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            .build()
        val network = withTimeoutOrNull(timeoutMs) {
            suspendCancellableCoroutine { cont ->
                val callback = object : ConnectivityManager.NetworkCallback() {
                    override fun onAvailable(network: Network) {
                        if (cont.isActive) cont.resume(network)
                    }

                    override fun onLost(network: Network) {
                        if (network == boundNetwork) {
                            debugLog("Wi-Fi network lost")
                            unbind()
                        }
                    }
                }
                releaseWifiCallback()
                wifiCallback = callback
                runCatching { cm.requestNetwork(request, callback) }.onFailure {
                    debugLog("requestNetwork failed: $it")
                    if (cont.isActive) cont.resume(null)
                }
            }
        }
        if (network == null) {
            releaseWifiCallback()
            return false
        }
        bind(network)
        return true
    }

    private fun bind(network: Network) {
        val ok = cm.bindProcessToNetwork(network)
        boundNetwork = if (ok) network else null
        debugLog("bindProcessToNetwork($network) → $ok")
    }

    fun unbind() {
        cm.bindProcessToNetwork(null)
        boundNetwork = null
    }

    private fun releaseWifiCallback() {
        wifiCallback?.let { runCatching { cm.unregisterNetworkCallback(it) } }
        wifiCallback = null
    }

    /** Lets go of the camera's network when the app disconnects (the joined one too). */
    fun release() {
        unbind()
        releaseWifiCallback()
    }

    /**
     * Joins a camera's Wi-Fi from the app (Android 10+). Android asks the user to confirm; the network
     * stays up while the app holds the request, and the app is bound to it. Returns an error message,
     * or null on success.
     */
    suspend fun join(ssid: String, passphrase: String?, timeoutMs: Long = 45_000): String? {
        leaveJoined()
        val specifier = WifiNetworkSpecifier.Builder().setSsid(ssid).apply {
            if (!passphrase.isNullOrEmpty()) setWpa2Passphrase(passphrase)
        }.build()
        val request = NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
            .removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            .setNetworkSpecifier(specifier)
            .build()
        val result = withTimeoutOrNull(timeoutMs) {
            suspendCancellableCoroutine<Network?> { cont ->
                val callback = object : ConnectivityManager.NetworkCallback() {
                    override fun onAvailable(network: Network) {
                        if (cont.isActive) cont.resume(network)
                    }

                    override fun onUnavailable() {
                        if (cont.isActive) cont.resume(null)
                    }

                    override fun onLost(network: Network) {
                        if (network == boundNetwork) unbind()
                        joinedSsid = null
                        joinedNetwork = null
                    }
                }
                joinCallback = callback
                runCatching { cm.requestNetwork(request, callback) }.onFailure {
                    debugLog("join requestNetwork failed: $it")
                    if (cont.isActive) cont.resume(null)
                }
            }
        }
        if (result == null) {
            leaveJoined()
            // Android doesn't tell the app why a join failed; with a password given, a wrong one is the likeliest
            // cause. Newer LUMIX firmware (S9 1.3+, GH5 II 1.4+) always sets one, so an empty one can't join.
            return if (passphrase.isNullOrEmpty()) {
                "Couldn't join $ssid. Check the camera's Wi-Fi is on. If the camera shows a password, type it in too."
            } else {
                "Couldn't join $ssid. The password may be wrong: check it against the one the camera shows (it can change after a firmware update or a Wi-Fi reset on the camera) and that the camera's Wi-Fi is on, then try again."
            }
        }
        joinedSsid = ssid
        joinedNetwork = result
        releaseWifiCallback()
        bind(result)
        // Android only reports the specifier's network once it's on that SSID, but the address can
        // come a moment later. Wait for it, so the first request goes to the camera (iOS was seen to
        // report success while staying on a home Wi-Fi with the same 192.168.0.x range).
        val deadline = System.currentTimeMillis() + 10_000
        while (System.currentTimeMillis() < deadline) {
            val address = ipv4(result)
            if (address != null) {
                debugLog("wifi: on $ssid at ${address.hostAddress}")
                break
            }
            kotlinx.coroutines.delay(300)
        }
        // A moment for the camera to see the new client before the first request.
        kotlinx.coroutines.delay(1000)
        return null
    }

    /**
     * Ties a UDP socket to the phone's Wi-Fi (the bound network, else any Wi-Fi), so an SSDP search goes
     * out on Wi-Fi even when Android's default network is mobile data.
     */
    fun bindSocket(socket: java.net.DatagramSocket) {
        val network = wifiNetwork() ?: return
        runCatching { network.bindSocket(socket) }.onFailure { debugLog("bindSocket: $it") }
    }

    /**
     * Runs [block] while holding a Wi-Fi multicast lock, so replies to an SSDP search (and multicast
     * announcements) aren't filtered out by the Wi-Fi chip's power saving.
     */
    fun <T> withMulticastLock(block: () -> T): T {
        val lock = runCatching { wifi.createMulticastLock("Shutterlink SSDP").apply { setReferenceCounted(false); acquire() } }
            .onFailure { debugLog("multicast lock: $it") }.getOrNull()
        try {
            return block()
        } finally {
            runCatching { lock?.release() }
        }
    }

    fun leaveJoined() {
        joinCallback?.let { runCatching { cm.unregisterNetworkCallback(it) } }
        joinCallback = null
        joinedSsid = null
        joinedNetwork = null
    }

    /**
     * The camera's subnet ("192.168.54") when the Wi-Fi address [wifi] can't be on the network of the
     * camera at [host] (camera access points use /24 networks); null when it may be. Names, IPv6 and the
     * emulator's test hosts aren't judged.
     */
    fun otherNetwork(wifi: String, host: String): String? {
        if (isLocalTestHost(host)) return null
        val octets = host.substringBefore(':').split(".")
        if (octets.size != 4 || octets.any { it.toIntOrNull() !in 0..255 }) return null
        val subnet = octets.take(3).joinToString(".")
        return if (wifi.startsWith("$subnet.")) null else subnet
    }

    /** Emulator or loopback addresses: the Mac running the mock cameras. */
    fun isLocalTestHost(host: String): Boolean {
        val ip = host.substringBefore(':')
        return ip.startsWith("127.") || ip == "10.0.2.2" || ip == "localhost"
    }
}
