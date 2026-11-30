package com.apexcommerce.shutterlink.camera

import android.view.KeyEvent
import android.view.View
import com.apexcommerce.shutterlink.ui.Feedback
import kotlinx.coroutines.launch

// More ▸ "Volume buttons take a picture" (port of VolumeShutter.swift): while the camera screen shows,
// either volume button is the shutter, a Bluetooth selfie remote (which sends volume up) too. Unlike iOS,
// Android reports the button going down and up, so it works like the camera's own: held down in
// continuous drive it keeps shooting until let go. In the card browser the buttons change the volume.

fun CameraModel.changeVolumeShutter(on: Boolean) {
    volumeShutter = on
    prefs.edit().putBoolean("volumeShutter", on).apply()
}

/** The press that started on a volume button, so its release ends the same thing. */
private var volumePress: Boolean? = null

/** Handles a volume key while the setting is on and the camera screen shows; returns whether it did. */
fun CameraModel.volumeKey(event: KeyEvent, view: View?): Boolean {
    if (event.keyCode != KeyEvent.KEYCODE_VOLUME_UP && event.keyCode != KeyEvent.KEYCODE_VOLUME_DOWN) return false
    if (!volumeShutter || phase != ConnectionPhase.CONNECTED || mode != CameraMode.REC) {
        volumePress = null
        return false
    }
    when (event.action) {
        KeyEvent.ACTION_DOWN -> {
            if (event.repeatCount > 0) return true  // held: the camera's continuous drive does the repeating
            val ready = !isSwitchingMode && !bracket.running
            if (!ready) {
                Feedback.play(Feedback.Moment.REFUSED, view)
                volumePress = null
                return true
            }
            when {
                isMovieMode -> { volumePress = false; scope.launch { toggleMovie() } }
                isOpenEndedShutter -> { volumePress = false; scope.launch { toggleOpenExposure() } }
                else -> {
                    volumePress = true
                    Feedback.play(Feedback.Moment.PRESS, view)
                    scope.launch { shutterPressed() }
                }
            }
        }
        KeyEvent.ACTION_UP -> {
            if (volumePress == true) {
                Feedback.play(Feedback.Moment.SHUTTER, view)
                scope.launch { shutterReleased() }
            }
            volumePress = null
        }
    }
    return true
}
