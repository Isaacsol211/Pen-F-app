package com.apexcommerce.shutterlink.ui

import android.app.Activity
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Check
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.apexcommerce.shutterlink.billing.AppUnlock
import com.apexcommerce.shutterlink.billing.UnlockRules
import com.apexcommerce.shutterlink.billing.UnlockState

private val included = listOf(
    "Every brand, the whole remote" to "Olympus, OM System, LUMIX, Nikon, Canon and Sony: live view, every exposure setting, the shutter, video, Bulb and Live Composite",
    "Your card, on your phone" to "Browse, save and auto-save, with geotags and Wi-Fi joining in one tap",
    "One-tap setups" to "Astro, Moon, Fireworks, Landscape, Action, Macro and Star trails. Undo, and save your own",
    "Time-lapse, bracketing and focus stacks" to "Interval timer with day-to-night ramping, exposure brackets and focus stacks",
    "Exposure tools" to "ND filter calculator, expose to the right and the motion trigger",
)

/**
 * The 30-day free trial and the lifetime unlock (Google Play), with Restore. Opens when connecting is
 * turned away after the trial, or from More. Says how long the trial is and that it ends without a charge.
 */
@Composable
fun UnlockScreen(onDismiss: () -> Unit) {
    val context = LocalContext.current
    val unlock = AppUnlock.get(context)
    LaunchedEffect(Unit) { if (unlock.product == null) unlock.start() }
    val state = unlock.state
    val bought = unlock.isUnlocked && state !is UnlockState.Trial

    FullScreenPage(onDismiss) {
        Column(Modifier.fillMaxSize()) {
            ScreenHeader("Shutterlink", trailing = { HeaderButton("Close", onClick = onDismiss) })
            Column(
                Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(20.dp)
                    .widthIn(max = 560.dp).align(Alignment.CenterHorizontally),
                verticalArrangement = Arrangement.spacedBy(14.dp),
            ) {
                if (state == UnlockState.TrialEnded && !unlock.isUnlocked) {
                    Text("Your free trial has ended", color = Theme.accent, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
                }
                SolidHeadline(
                    when {
                        bought -> "Shutterlink is\nunlocked"
                        state is UnlockState.Trial -> "Enjoying\nthe trial?"
                        else -> "Keep shooting\nwith Shutterlink"
                    },
                    size = if (bought) 72.sp else 48.sp, color = if (bought) Theme.green else Theme.text,
                )
                Text(if (unlock.isUnlocked) unlock.statusText
                     else "${UnlockRules.TRIAL_DAYS} days free, then one purchase. Yours to keep, no subscription.",
                    color = Theme.secondary, fontSize = 15.sp)
                Spacer(Modifier.size(4.dp))
                included.forEach { (title, detail) ->
                    Row(Modifier.fillMaxWidth().hairRow().padding(vertical = 10.dp)) {
                        Icon(Icons.Filled.Check, null, tint = Theme.green, modifier = Modifier.size(18.dp).padding(top = 2.dp))
                        Spacer(Modifier.width(12.dp))
                        Column {
                            Text(title, color = Theme.text, fontSize = 16.sp, fontWeight = FontWeight.Medium)
                            Text(detail, color = Theme.secondary, fontSize = 13.sp, lineHeight = 18.sp)
                        }
                    }
                }
                Text("Nikon, Canon and Sony are in beta: so far tried only on test cameras, not real bodies. Use the free trial to check yours works before you buy.",
                    color = Theme.secondary, fontSize = 13.sp, lineHeight = 18.sp)
            }
            Column(Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 12.dp).widthIn(max = 600.dp)
                .align(Alignment.CenterHorizontally), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                unlock.message?.let { Text(it, color = Theme.secondary, fontSize = 13.sp) }
                if (bought) {
                    AccentButton(onClick = onDismiss, modifier = Modifier.fillMaxWidth()) { Text("Done") }
                } else {
                    AccentButton(onClick = { (context as? Activity)?.let { unlock.buy(it) } },
                        modifier = Modifier.fillMaxWidth(), enabled = !unlock.busy && unlock.product != null) {
                        Text(unlock.price?.let { "Unlock for good · $it" } ?: "Unlock for good")
                    }
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        HeaderButton("Restore purchase", color = Theme.secondary, enabled = !unlock.busy) { unlock.restore() }
                        Spacer(Modifier.weight(1f))
                    }
                    Text(if (unlock.product == null) "Prices load from Google Play."
                         else "The ${UnlockRules.TRIAL_DAYS}-day trial starts when you first open Shutterlink and is free. It isn't a subscription: it ends by itself and nothing is charged. After it, connecting to a camera needs the one-time unlock.",
                        color = Theme.tertiary, fontSize = 12.sp, lineHeight = 16.sp)
                }
            }
        }
    }
}
