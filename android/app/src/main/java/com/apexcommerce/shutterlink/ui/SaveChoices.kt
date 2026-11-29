package com.apexcommerce.shutterlink.ui

import android.content.Context
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.apexcommerce.shutterlink.camera.CameraImage
import com.apexcommerce.shutterlink.camera.CameraModel
import com.apexcommerce.shutterlink.camera.SaveKind
import com.apexcommerce.shutterlink.camera.SavePlan
import com.apexcommerce.shutterlink.camera.estimatedTime
import com.apexcommerce.shutterlink.camera.planSave
import com.apexcommerce.shutterlink.camera.rememberedTransferRate
import com.apexcommerce.shutterlink.camera.sizeText

private const val PREFS = "shutterlink.save"

/**
 * What to save, asked in a bottom panel before photos come off the card (port of SaveChoices.swift):
 * Quick (the camera's smaller JPEG, for sharing), the full-size JPEG, or the RAW (the slowest). Each
 * shows how much it is and about how long it will take at the speed this camera last managed; one that
 * can't be used says why. The last choice is ringed, so saving the same way again is one tap.
 */
@Composable
fun SaveChoices(camera: CameraModel, images: List<CameraImage>, onChoose: (SavePlan) -> Unit) {
    val context = LocalContext.current
    val prefs = remember { context.getSharedPreferences(PREFS, Context.MODE_PRIVATE) }
    var last by remember { mutableStateOf(prefs.getString("kind", SaveKind.QUICK.name)) }
    Column(Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = 4.dp, bottom = 16.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp)) {
        for (kind in SaveKind.entries) {
            val plan = camera.planSave(images, kind)
            ChoiceRow(camera, plan, ringed = kind.name == last) {
                last = kind.name
                prefs.edit().putString("kind", kind.name).apply()
                onChoose(plan)
            }
        }
        if (camera.measuredTransferRate == null && camera.rememberedTransferRate == null) {
            Text("Times are a guess until the first save shows how fast this camera is.",
                fontSize = 12.sp, color = Theme.tertiary, modifier = Modifier.padding(horizontal = 4.dp))
        }
    }
}

@Composable
private fun ChoiceRow(camera: CameraModel, plan: SavePlan, ringed: Boolean, onClick: () -> Unit) {
    val shape = RoundedCornerShape(18.dp)
    val ring = ringed && plan.available
    Row(
        Modifier.fillMaxWidth().heightIn(min = 72.dp)
            .background(Theme.surface, shape)
            .border(if (ring) 1.5.dp else 1.dp, if (ring) Theme.accent else Theme.outline, shape)
            .clickable(enabled = plan.available, role = Role.Button, onClick = onClick)
            .semantics(mergeDescendants = true) { selected = ringed }
            .alpha(if (plan.available) 1f else 0.5f)
            .padding(horizontal = 16.dp, vertical = 14.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
            Text(plan.kind.title, style = Theme.num(24.sp), color = Theme.text)
            Text(plan.kind.purpose, fontSize = 13.sp, color = Theme.secondary)
            plan.note?.let { Text(it, fontSize = 12.sp, color = if (plan.available) Theme.accent else Theme.tertiary) }
        }
        Spacer(Modifier.width(8.dp))
        if (plan.available) {
            Column(horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Text(plan.bytes?.let { (if (plan.kind == SaveKind.QUICK) "~" else "") + sizeText(it) } ?: "${plan.items.size} files",
                    style = Theme.num(20.sp), color = Theme.text, textAlign = TextAlign.End)
                camera.estimatedTime(plan)?.let { Text(it, fontSize = 13.sp, color = Theme.secondary) }
            }
        }
    }
}
