package com.apexcommerce.shutterlink.camera

import android.content.Context
import android.content.SharedPreferences
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.ExifInterface
import android.net.Uri
import android.provider.OpenableColumns
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import java.io.ByteArrayInputStream
import java.io.File
import kotlin.math.min
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.withContext

/**
 * A 3D colour lookup table from a `.cube` file (the Adobe/Resolve format most LUTs come in); port of
 * ColorLook.swift. Photos saved to the gallery get its look; RAW files and videos are left alone.
 * [table] holds r, g, b for each point, red changing fastest, as the file lists them.
 */
class ColorLut(val name: String, val size: Int, private val table: FloatArray) {
    /** For each 8-bit value: the cube point below it and how far towards the next one. */
    private val below = IntArray(256)
    private val toward = FloatArray(256)

    init {
        for (v in 0..255) {
            val x = v * (size - 1) / 255f
            val i = min(x.toInt(), size - 2)
            below[v] = i
            toward[v] = x - i
        }
    }

    /** One pixel through the cube, interpolating between its 8 nearest points. */
    private fun map(argb: Int): Int {
        val r = (argb shr 16) and 255
        val g = (argb shr 8) and 255
        val b = argb and 255
        val fr = toward[r]
        val fg = toward[g]
        val fb = toward[b]
        val dr = 3
        val dg = size * 3
        val db = size * size * 3
        val base = below[b] * db + below[g] * dg + below[r] * dr
        var out = argb and 0xFF000000.toInt()
        for (c in 0..2) {
            val i = base + c
            val c00 = lerp(table[i], table[i + dr], fr)
            val c10 = lerp(table[i + dg], table[i + dg + dr], fr)
            val c01 = lerp(table[i + db], table[i + db + dr], fr)
            val c11 = lerp(table[i + db + dg], table[i + db + dg + dr], fr)
            val v = lerp(lerp(c00, c10, fg), lerp(c01, c11, fg), fb)
            val byte = (v * 255f + 0.5f).toInt().coerceIn(0, 255)
            out = out or (byte shl (16 - 8 * c))
        }
        return out
    }

    private fun lerp(a: Float, b: Float, t: Float) = a + (b - a) * t

    /**
     * The JPEG with this look, keeping the original's EXIF (date, exposure, GPS, orientation). Null when
     * the phone can't decode it. Bands of rows go through the cube on all cores.
     */
    suspend fun apply(jpeg: ByteArray, cacheDir: File, quality: Int = 92): ByteArray? = withContext(Dispatchers.Default) {
        val options = BitmapFactory.Options().apply {
            inMutable = true
            inPreferredConfig = Bitmap.Config.ARGB_8888
        }
        val bitmap = BitmapFactory.decodeByteArray(jpeg, 0, jpeg.size, options) ?: return@withContext null
        try {
            val width = bitmap.width
            val height = bitmap.height
            val band = maxOf(1, 131_072 / width)
            val workers = Runtime.getRuntime().availableProcessors().coerceIn(1, 8)
            coroutineScope {
                (0 until workers).map { worker ->
                    async {
                        val pixels = IntArray(width * band)
                        var y = worker * band
                        while (y < height) {
                            val rows = min(band, height - y)
                            bitmap.getPixels(pixels, 0, width, 0, y, width, rows)
                            for (i in 0 until width * rows) pixels[i] = map(pixels[i])
                            bitmap.setPixels(pixels, 0, width, 0, y, width, rows)
                            y += band * workers
                        }
                    }
                }.awaitAll()
            }
            val temp = File.createTempFile("look", ".jpg", cacheDir)
            try {
                temp.outputStream().use { bitmap.compress(Bitmap.CompressFormat.JPEG, quality, it) }
                copyExif(jpeg, temp)
                temp.readBytes()
            } finally {
                temp.delete()
            }
        } finally {
            bitmap.recycle()
        }
    }

    companion object {
        /**
         * Reads a `.cube` file: `LUT_3D_SIZE n`, optional `TITLE` / `DOMAIN_MIN` / `DOMAIN_MAX`, then n³
         * lines of "r g b". 1D LUTs and domains other than 0…1 aren't supported.
         */
        fun parse(text: String, name: String): ColorLut {
            var size = 0
            var values = FloatArray(0)
            var count = 0
            var domainMin = listOf(0f, 0f, 0f)
            var domainMax = listOf(1f, 1f, 1f)
            for (raw in text.lineSequence()) {
                val line = raw.trim()
                if (line.isEmpty() || line.startsWith("#")) continue
                val parts = line.split(' ', '\t').filter { it.isNotEmpty() }
                val red = parts[0].toFloatOrNull()
                if (red != null) {
                    if (size == 0) throw CameraException("This file has colour values before its LUT_3D_SIZE line.")
                    val green = parts.getOrNull(1)?.toFloatOrNull()
                    val blue = parts.getOrNull(2)?.toFloatOrNull()
                    if (green == null || blue == null) throw CameraException("This .cube file has a line that isn't three numbers: ${line.take(40)}")
                    if (count + 3 > values.size) throw CameraException("This LUT has more colour values than LUT_3D_SIZE $size allows.")
                    values[count] = red; values[count + 1] = green; values[count + 2] = blue
                    count += 3
                    continue
                }
                when (parts[0].uppercase()) {
                    "LUT_3D_SIZE" -> {
                        val n = parts.getOrNull(1)?.toIntOrNull()
                        if (n == null || n !in 2..128) throw CameraException("LUT_3D_SIZE must be between 2 and 128.")
                        size = n
                        values = FloatArray(n * n * n * 3)
                    }
                    "LUT_1D_SIZE" -> throw CameraException("This is a 1D LUT. Shutterlink needs a 3D LUT (a .cube file with LUT_3D_SIZE).")
                    "DOMAIN_MIN" -> domainMin = parts.drop(1).mapNotNull { it.toFloatOrNull() }
                    "DOMAIN_MAX" -> domainMax = parts.drop(1).mapNotNull { it.toFloatOrNull() }
                    // TITLE, LUT_IN_VIDEO_RANGE and other keywords
                }
            }
            if (size == 0) throw CameraException("This isn't a .cube LUT: it has no LUT_3D_SIZE line.")
            if (domainMin != listOf(0f, 0f, 0f) || domainMax != listOf(1f, 1f, 1f)) {
                throw CameraException("This LUT's input range isn't 0 to 1, which Shutterlink can't use yet.")
            }
            if (count != values.size) throw CameraException("This LUT should have ${size * size * size} colour values but has ${count / 3}.")
            return ColorLut(name, size, values)
        }

        /** The EXIF a camera writes that still describes the photo after its colours change. */
        private val exifTags = listOf(
            ExifInterface.TAG_DATETIME, ExifInterface.TAG_DATETIME_ORIGINAL, ExifInterface.TAG_DATETIME_DIGITIZED,
            ExifInterface.TAG_OFFSET_TIME, ExifInterface.TAG_OFFSET_TIME_ORIGINAL, ExifInterface.TAG_OFFSET_TIME_DIGITIZED,
            ExifInterface.TAG_SUBSEC_TIME, ExifInterface.TAG_SUBSEC_TIME_ORIGINAL, ExifInterface.TAG_SUBSEC_TIME_DIGITIZED,
            ExifInterface.TAG_MAKE, ExifInterface.TAG_MODEL, ExifInterface.TAG_ORIENTATION, ExifInterface.TAG_SOFTWARE,
            ExifInterface.TAG_ARTIST, ExifInterface.TAG_COPYRIGHT, ExifInterface.TAG_IMAGE_DESCRIPTION,
            ExifInterface.TAG_EXPOSURE_TIME, ExifInterface.TAG_F_NUMBER, ExifInterface.TAG_APERTURE_VALUE,
            ExifInterface.TAG_SHUTTER_SPEED_VALUE, ExifInterface.TAG_ISO_SPEED_RATINGS,
            ExifInterface.TAG_EXPOSURE_BIAS_VALUE, ExifInterface.TAG_EXPOSURE_PROGRAM,
            ExifInterface.TAG_EXPOSURE_MODE, ExifInterface.TAG_METERING_MODE, ExifInterface.TAG_FLASH,
            ExifInterface.TAG_FOCAL_LENGTH, ExifInterface.TAG_FOCAL_LENGTH_IN_35MM_FILM, ExifInterface.TAG_WHITE_BALANCE,
            ExifInterface.TAG_LIGHT_SOURCE, ExifInterface.TAG_SCENE_CAPTURE_TYPE, ExifInterface.TAG_DIGITAL_ZOOM_RATIO,
            // EXIF 2.3 tags the platform ExifInterface reads but has no constants for.
            "LensMake", "LensModel", "LensSpecification", "BodySerialNumber", "CameraOwnerName", "SensitivityType",
            ExifInterface.TAG_GPS_LATITUDE, ExifInterface.TAG_GPS_LATITUDE_REF, ExifInterface.TAG_GPS_LONGITUDE,
            ExifInterface.TAG_GPS_LONGITUDE_REF, ExifInterface.TAG_GPS_ALTITUDE, ExifInterface.TAG_GPS_ALTITUDE_REF,
            ExifInterface.TAG_GPS_TIMESTAMP, ExifInterface.TAG_GPS_DATESTAMP, ExifInterface.TAG_GPS_IMG_DIRECTION,
            ExifInterface.TAG_GPS_IMG_DIRECTION_REF,
        )

        private fun copyExif(from: ByteArray, to: File) {
            runCatching {
                val source = ExifInterface(ByteArrayInputStream(from))
                val target = ExifInterface(to.absolutePath)
                for (tag in exifTags) source.getAttribute(tag)?.let { target.setAttribute(tag, it) }
                target.saveAttributes()
            }.onFailure { debugLog("color look: couldn't copy EXIF: $it") }
        }
    }
}

/**
 * The LUTs someone has imported (kept as `.cube` files in the app's files/luts) and the one in use,
 * if any. More ▸ Color look picks it; every JPEG saved to the gallery afterwards gets it.
 */
class ColorLooks(private val context: Context, private val prefs: SharedPreferences) {
    var names by mutableStateOf(listOf<String>())
        private set

    /** The look in use, or null for none. */
    var selected by mutableStateOf(prefs.getString(KEY, null))
        private set

    private var cached: ColorLut? = null
    private val folder get() = File(context.filesDir, "luts")
    private fun file(name: String) = File(folder, "$name.cube")

    init {
        reload()
        if (selected != null && selected !in names) select(null)
    }

    private fun reload() {
        names = (folder.listFiles() ?: emptyArray())
            .filter { it.extension.equals("cube", ignoreCase = true) }
            .map { it.nameWithoutExtension }
            .sortedWith(String.CASE_INSENSITIVE_ORDER)
    }

    fun select(name: String?) {
        selected = name
        cached = null
        prefs.edit().putString(KEY, name).apply()
    }

    /** The LUT to apply to the next saved photo, read from its file the first time. */
    val active: ColorLut?
        get() {
            val name = selected ?: return null
            cached?.takeIf { it.name == name }?.let { return it }
            return runCatching { ColorLut.parse(file(name).readText(), name) }.getOrNull()?.also { cached = it }
        }

    /** Copies a `.cube` file in (replacing one of the same name) and selects it. Throws with a readable message. */
    suspend fun import(uri: Uri) = withContext(Dispatchers.IO) {
        val resolver = context.contentResolver
        val displayName = resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
            if (c.moveToFirst()) c.getString(0) else null
        } ?: "LUT"
        val name = displayName.substringBeforeLast('.').ifBlank { "LUT" }.replace('/', '-')
        val text = resolver.openInputStream(uri)?.use { it.readBytes().toString(Charsets.UTF_8) }
            ?: throw CameraException("Couldn't open $displayName.")
        ColorLut.parse(text, name)
        folder.mkdirs()
        file(name).writeText(text)
        withContext(Dispatchers.Main) {
            reload()
            select(name)
        }
    }

    fun remove(name: String) {
        file(name).delete()
        if (selected == name) select(null)
        reload()
    }

    private companion object {
        const val KEY = "colorLook"
    }
}

private fun isJpeg(data: ByteArray) = data.size > 3 && data[0] == 0xFF.toByte() && data[1] == 0xD8.toByte()

/**
 * The photo with More ▸ Color look's LUT when one is chosen and the photo is a JPEG (a RAW's quick
 * copy is a JPEG too); otherwise, or if the phone can't apply it, the photo as it came.
 */
suspend fun CameraModel.withColorLook(data: ByteArray, name: String): ByteArray {
    val lut = colorLooks.active ?: return data
    if (!isJpeg(data)) return data
    val started = System.currentTimeMillis()
    val graded = runCatching { lut.apply(data, context.cacheDir) }.getOrNull()
    if (graded == null) {
        debugLog("color look $name: couldn't apply ${lut.name}, saving the camera's colours")
        return data
    }
    debugLog("color look $name: ${lut.name} applied in ${System.currentTimeMillis() - started} ms")
    return graded
}
