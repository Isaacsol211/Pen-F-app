package com.apexcommerce.shutterlink

import android.content.Intent
import android.graphics.Color
import android.os.Build
import android.os.Bundle
import android.view.KeyEvent
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalView
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.ProcessLifecycleOwner
import com.apexcommerce.shutterlink.billing.AppUnlock
import com.apexcommerce.shutterlink.camera.CameraBrand
import com.apexcommerce.shutterlink.camera.CameraModel
import com.apexcommerce.shutterlink.camera.CameraNetwork
import com.apexcommerce.shutterlink.camera.ConnectionPhase
import com.apexcommerce.shutterlink.camera.DriverSelfTest
import com.apexcommerce.shutterlink.camera.connectFromScannedCode
import com.apexcommerce.shutterlink.camera.volumeKey
import com.apexcommerce.shutterlink.ui.ConnectScreen
import com.apexcommerce.shutterlink.ui.RemoteScreen
import com.apexcommerce.shutterlink.ui.ShutterlinkTheme
import com.apexcommerce.shutterlink.ui.Theme
import kotlinx.coroutines.launch

/** The single activity: the connect screen while disconnected, the remote while connected. */
class MainActivity : ComponentActivity() {
    private lateinit var camera: CameraModel

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Android 12+ fades its splash icon out before the app shows; the app's opening (LaunchHandoff)
        // starts with the same mark in the same place, so the splash goes at once instead of dipping to black.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) splashScreen.setOnExitAnimationListener { it.remove() }
        enableEdgeToEdge(SystemBarStyle.dark(0xFF0A0A0A.toInt()), SystemBarStyle.dark(0xFF0A0A0A.toInt()))
        camera = CameraModel.get(this)
        AppUnlock.get(this).start()

        // Live view stops while the app is in the background and resumes when it's back.
        ProcessLifecycleOwner.get().lifecycle.addObserver(object : DefaultLifecycleObserver {
            override fun onStart(owner: LifecycleOwner) = camera.appBackgrounded(false)
            override fun onStop(owner: LifecycleOwner) = camera.appBackgrounded(true)
        })

        setContent {
            ShutterlinkTheme { App(camera) }
        }
        if (savedInstanceState == null) handleDebugIntent(intent)
    }

    /** More ▸ "Volume buttons take a picture": the volume keys are the shutter on the camera screen. */
    override fun dispatchKeyEvent(event: KeyEvent): Boolean =
        camera.volumeKey(event, window.decorView) || super.dispatchKeyEvent(event)

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleDebugIntent(intent)
    }

    /**
     * Debug builds: `--es selfTest <brand|auto> --es host 10.0.2.2:<port>` runs the driver self-test,
     * `--es connect <brand|auto> --es host …` just connects, `--es qr <code> --es host …` scans a code.
     * All only accept the Mac running the mocks.
     */
    private fun handleDebugIntent(intent: Intent?) {
        if (!BuildConfig.DEBUG || intent == null) return
        // `--es unlock locked|store` tries the unlock screen or the real trial rules; `--es unlock off` clears it.
        intent.getStringExtra("unlock")?.let { AppUnlock.get(this).debugOverride = it.takeIf { v -> v != "off" } }
        val host = intent.getStringExtra("host") ?: return
        if (!CameraNetwork.isLocalTestHost(host)) return
        camera.forceWifiBinding = intent.getBooleanExtra("bindWifi", false)
        // "night_sky:0.97,sky:0.9" stands in for ML Kit's labels, to try the scene suggestions.
        camera.sceneLabelOverride = intent.getStringExtra("sceneLabels")?.split(",")?.mapNotNull { pair ->
            val parts = pair.split(":")
            parts.getOrNull(1)?.toFloatOrNull()?.let { parts[0] to it }
        }?.toMap()
        // `--es qr "<code text>"` acts like scanning that QR code on the home screen.
        intent.getStringExtra("qr")?.let { code ->
            if (camera.phase != ConnectionPhase.DISCONNECTED) return
            camera.host = host
            if (!camera.connectFromScannedCode(code)) camera.lastError = "Shutterlink can't read this camera's code yet."
            return
        }
        intent.getStringExtra("selfTest")?.let { brand ->
            camera.scope.launch { DriverSelfTest.run(camera, brand, host) }
            return
        }
        intent.getStringExtra("connect")?.let { brand ->
            if (camera.phase != ConnectionPhase.DISCONNECTED) return
            camera.selectBrand(CameraBrand.fromId(if (brand == "lumix") "panasonic" else brand))
            camera.host = host
            camera.connectInBackground()
        }
    }
}

@Composable
fun App(camera: CameraModel) {
    // The phone stays awake while connected (live view, long exposures, interval runs).
    val view = LocalView.current
    val connected = camera.phase == ConnectionPhase.CONNECTED
    DisposableEffect(connected) {
        view.keepScreenOn = connected
        onDispose { view.keepScreenOn = false }
    }
    // Haptics and sounds for what the camera does (connected, lost contact, exposures, series…).
    com.apexcommerce.shutterlink.ui.FeedbackObserver(camera)
    // The remote "develops" in when the camera connects (Motion.develop on iOS), and back out on disconnect.
    Box(Modifier.fillMaxSize().background(Theme.background)) {
        androidx.compose.animation.Crossfade(connected, Modifier.fillMaxSize(),
            animationSpec = androidx.compose.animation.core.tween(450), label = "screen") { isConnected ->
            if (isConnected) RemoteScreen(camera) else ConnectScreen(camera)
        }
        // Connecting needs the free trial or the unlock (CameraModel.mayConnect); More ▸ Shutterlink opens it too.
        if (camera.showUnlock) com.apexcommerce.shutterlink.ui.UnlockScreen(onDismiss = { camera.showUnlock = false })
        // The launch (101): the mark on black, handing over to the first screen.
        com.apexcommerce.shutterlink.ui.LaunchHandoff()
    }
}
