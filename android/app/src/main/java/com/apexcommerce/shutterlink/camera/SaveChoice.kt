package com.apexcommerce.shutterlink.camera

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.Locale
import kotlin.math.max
import kotlin.math.roundToInt

// What a save from the card brings over (port of SaveChoice.swift): the camera's smaller JPEG (quick,
// for sharing), the full-size JPEG, or the RAW (slowest, for editing). The card browser and the photo
// viewer ask.

enum class SaveKind(val title: String, val purpose: String) {
    QUICK("Quick", "For sharing · about 2,000 px"),
    JPEG("Full-size JPEG", "Every pixel the camera saved"),
    RAW("RAW", "For editing · the slowest"),
}

/** One file to fetch: the original, or with [quick] the camera's smaller JPEG of it. */
data class SaveItem(val image: CameraImage, val quick: Boolean)

/** A save worked out for one kind: what to fetch, what's left out and why, and how much it is. */
data class SavePlan(
    val kind: SaveKind,
    val items: List<SaveItem>,
    /** Photos this kind can't bring (no RAW, no JPEG, no smaller copy). */
    val left: Int,
    /** Why, when some are left (or why the choice can't be used at all). */
    val note: String?,
    /** Bytes to download, null when the camera doesn't list sizes. */
    val bytes: Long?,
) {
    val available: Boolean get() = items.isNotEmpty()
}

/** How a save went. */
data class SaveOutcome(val saved: Int, val failed: Int, val where: String?)

private val photoExtensions = setOf("JPG", "JPEG", "HIF", "HEIF", "HEIC")

/** About what one quick copy weighs (a 2,000 px JPEG; 0.4–0.7 MB from the PEN-F), for estimates. */
private const val QUICK_COPY_BYTES = 650_000L

/** A RAW file's JPEG (or HEIF) twin from RAW+JPEG shooting, or the photo itself. */
fun CameraModel.jpegCompanion(image: CameraImage): CameraImage? {
    if (image.fileExtension in photoExtensions) return image
    return images.firstOrNull { it.directory == image.directory && it.fileExtension in photoExtensions && it.baseName == image.baseName }
}

/**
 * What saving [selection] as [kind] would fetch. A RAW+JPEG pair counts once, whichever of the two was
 * picked; videos come full size (Quick and JPEG) or not at all (RAW).
 */
fun CameraModel.planSave(selection: List<CameraImage>, kind: SaveKind): SavePlan {
    val shots = selection.distinctBy { it.directory + "/" + it.baseName + if (it.isVideo) "#video" else "" }
    val items = mutableListOf<SaveItem>()
    var left = 0
    var noSmall = 0
    var bytes = 0L
    var sized = true
    fun add(item: SaveItem) {
        if (items.any { it.image.path == item.image.path && it.quick == item.quick }) return
        items += item
        when {
            item.quick -> bytes += if (item.image.size > 0) minOf(item.image.size, QUICK_COPY_BYTES) else QUICK_COPY_BYTES
            item.image.size > 0 -> bytes += item.image.size
            else -> sized = false
        }
    }
    for (image in shots) {
        if (image.isVideo) {
            if (kind == SaveKind.RAW) left++ else add(SaveItem(image, false))
            continue
        }
        when (kind) {
            SaveKind.QUICK -> {
                val source = jpegCompanion(image) ?: image
                if (driver?.canMakeQuickCopy(source) == true) add(SaveItem(source, true))
                else { left++; if (jpegCompanion(image) != null) noSmall++ }
            }
            SaveKind.JPEG -> jpegCompanion(image)?.let { add(SaveItem(it, false)) } ?: left++
            SaveKind.RAW -> rawCompanion(image)?.let { add(SaveItem(it, false)) } ?: left++
        }
    }
    val note = if (left == 0) null else {
        val all = items.isEmpty()
        when (kind) {
            SaveKind.QUICK -> when {
                !all -> "$left of ${shots.size} can't be made smaller and are left out."
                noSmall > 0 -> "This camera only sends full-size files."
                else -> "Shot as RAW only: this camera can't make a smaller copy of a RAW."
            }
            SaveKind.JPEG -> if (all) "Shot as RAW only: there's no JPEG." else "$left of ${shots.size} have no JPEG and are left out."
            SaveKind.RAW -> when {
                !all -> "$left of ${shots.size} have no RAW file and are left out."
                shots.size == 1 -> "This photo has no RAW file. Shoot RAW+JPEG to have one."
                else -> "None of these has a RAW file. Shoot RAW+JPEG to have one."
            }
        }
    }
    return SavePlan(kind, items, left, note, if (sized) bytes else null)
}

/**
 * Bytes per second to plan with: this camera's last measured speed (kept between launches), what this
 * model was measured at, or a typical 2.4 GHz camera link.
 */
val CameraModel.plannedTransferRate: Double
    get() = measuredTransferRate ?: rememberedTransferRate ?: profile?.transferRate ?: 2_500_000.0

private val CameraModel.transferRateKey: String get() = "transferRate." + (cameraName ?: brand.name)

/** The speed this camera managed last time, from an earlier launch. */
val CameraModel.rememberedTransferRate: Double?
    get() = context.getSharedPreferences("shutterlink.save", android.content.Context.MODE_PRIVATE)
        .getFloat(transferRateKey, 0f).takeIf { it > 0f }?.toDouble()

private fun CameraModel.rememberTransferRate(rate: Double) {
    context.getSharedPreferences("shutterlink.save", android.content.Context.MODE_PRIVATE)
        .edit().putFloat(transferRateKey, rate.toFloat()).apply()
}

/** "about 5 s", "about 2 min". */
fun CameraModel.estimatedTime(plan: SavePlan): String? {
    val bytes = plan.bytes ?: return null
    if (!plan.available) return null
    // Each file also costs a moment to ask for, and a quick copy longer while the camera makes it
    // (0.6–0.8 s on the PEN-F).
    val seconds = bytes / plannedTransferRate + plan.items.sumOf { if (it.quick) 0.7 else 0.3 }
    return when {
        seconds < 10 -> "about ${max(1, seconds.roundToInt())} s"
        seconds < 60 -> "about ${(seconds / 5).roundToInt() * 5} s"
        else -> "about ${(seconds / 60).roundToInt()} min"
    }
}

fun sizeText(bytes: Long): String = when {
    bytes >= 1_000_000_000 -> String.format(Locale.US, "%.1f GB", bytes / 1e9)
    bytes >= 1_000_000 -> String.format(Locale.US, "%.1f MB", bytes / 1e6)
    bytes >= 1_000 -> "${(bytes / 1e3).roundToInt()} KB"
    else -> "$bytes bytes"
}

/** "2.4 MB/s" */
fun rateText(bytesPerSecond: Double): String =
    String.format(Locale.US, if (bytesPerSecond >= 10_000_000) "%.0f MB/s" else "%.1f MB/s", bytesPerSecond / 1e6)

/**
 * Saves a plan to the phone: photos to Pictures/Shutterlink, RAWs to Download/Shutterlink/RAW. Each
 * file finishes going in while the next one comes off the camera. While it runs, `liveTransferRate`
 * follows the download speed; afterwards `measuredTransferRate` holds the average for estimates.
 */
suspend fun CameraModel.save(plan: SavePlan, willStart: (Int) -> Unit = {}): SaveOutcome {
    val startBytes = transferMeter.get()
    val started = System.currentTimeMillis()
    val sampler = scope.launch {
        // Speed over the last two seconds, updated twice a second.
        val samples = ArrayDeque<Pair<Long, Long>>()
        while (isActive) {
            val now = System.currentTimeMillis()
            samples.addLast(now to transferMeter.get())
            while (samples.size > 1 && now - samples.first().first > 2_200) samples.removeFirst()
            val (t0, b0) = samples.first()
            if (now - t0 > 400) liveTransferRate = (transferMeter.get() - b0) * 1000.0 / (now - t0)
            delay(500)
        }
    }
    var saved = 0
    var failed = 0
    var where: String? = null
    try {
        val finishing = mutableListOf<Pair<SaveItem, Deferred<String>>>()
        for ((index, item) in plan.items.withIndex()) {
            willStart(index)
            try {
                finishing += item to startSaving(item)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                debugLog("save ${item.image.name}${if (item.quick) " (quick)" else ""}: ${e.message}")
                failed++
            }
        }
        // Files already off the camera are finished even after Stop.
        withContext(NonCancellable) {
            for ((item, file) in finishing) {
                try {
                    where = file.await()
                    saved++
                } catch (e: Exception) {
                    debugLog("save ${item.image.name}: ${e.message}")
                    failed++
                }
            }
        }
    } finally {
        sampler.cancel()
        liveTransferRate = null
        val bytes = transferMeter.get() - startBytes
        val seconds = (System.currentTimeMillis() - started) / 1000.0
        // Quick copies don't count: the camera pauses to make each one, which says nothing about how
        // fast full-size files come.
        if (bytes > 2_000_000 && seconds > 0.5 && plan.items.none { it.quick }) {
            measuredTransferRate = bytes / seconds
            rememberTransferRate(bytes / seconds)
        }
    }
    return SaveOutcome(saved, failed, where)
}

/** What to say after a save: "Saved 12 quick copies to the gallery." and what didn't make it. */
fun saveSummary(outcome: SaveOutcome, plan: SavePlan): String {
    val n = outcome.saved
    val what = when (plan.kind) {
        SaveKind.QUICK -> if (n == 1) "a quick copy" else "$n quick copies"
        SaveKind.JPEG -> if (n == 1) "the full-size photo" else "$n full-size photos"
        SaveKind.RAW -> if (n == 1) "the RAW file" else "$n RAW files"
    }
    val place = if (plan.kind == SaveKind.RAW) outcome.where ?: "Download ▸ Shutterlink ▸ RAW" else "the gallery"
    var message = if (n == 0) "Nothing was saved." else "Saved $what to $place."
    if (outcome.failed > 0) message += " ${outcome.failed} couldn't be downloaded."
    if (plan.left > 0 && plan.note != null) message += " ${plan.note}"
    return message
}
