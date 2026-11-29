package com.apexcommerce.shutterlink.ui

import android.provider.Settings
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.LinearOutSlowInEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.wrapContentWidth
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.CanvasDrawScope
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.coroutines.launch
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import androidx.compose.animation.core.FastOutLinearInEasing
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.spring
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.drawscope.withTransform
import kotlin.math.PI
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.sin
import kotlin.math.sqrt

// The brand (port of BrandMark.swift): the aperture mark, the lockup at the top of the Connect
// screen, the opening animation, and the design's dusk picture for screens with no live view.

private val Seam = Color.Black
private val LightBlade = Color(0xFFF2F3F5)
private val DarkBlade = Color(0xFFCCD1D9)
/** The icon's amber, a little deeper than the app's accent, so the mark matches the launcher icon. */
private val Amber = Color(0xFFFFB029)

/**
 * The Shutterlink aperture mark: the app icon's drawing (tools/make_icon.swift), drawn live so it
 * stays sharp at any size. The opening animation moves [opening] (the hole as a fraction of the blade
 * radius, 0.41 on the icon), [twist] (an extra turn of the blades, in radians) and [link] (0 no Wi-Fi
 * arcs, 1 the inner one, 2 both); [monochrome] draws it in one colour (for faint backgrounds).
 */
@Composable
fun ApertureMark(
    modifier: Modifier = Modifier, opening: Float = 0.41f, twist: Float = 0f, link: Float = 2f,
    showsLink: Boolean = true, monochrome: Color? = null,
) {
    Canvas(modifier) { drawApertureMark(opening, twist, link, showsLink, monochrome) }
}

/** The aperture mark in the icon's layout: a 1024 box, the ring centred at 45.5 % (the arcs take the top right). */
fun DrawScope.drawApertureMark(
    opening: Float = 0.41f, twist: Float = 0f, link: Float = 2f, showsLink: Boolean = true,
    monochrome: Color? = null, box: Size = size,
) {
    val side = min(box.width, box.height)
    val k = side / 1024f * 1.12f
    // Drawn y-up, like the icon tool.
    withTransform({
        translate((box.width - side) / 2, (box.height + side) / 2)
        scale(1f, -1f, pivot = Offset.Zero)
    }) {
        val c = Offset(side * 0.455f, side * 0.455f)
        val accent = monochrome ?: Amber
        if (monochrome == null) drawCircle(Seam, 340 * k, c)
        drawCircle(accent, 312 * k, c, style = Stroke((if (monochrome == null) 30f else 10f) * k))

        val outer = 276 * k
        val inner = outer * opening.coerceIn(0.05f, 0.6f)
        val rotation = PI / 12 + twist
        val vertices = List(6) { i ->
            val a = rotation + i * PI / 3
            Offset(c.x + inner * cos(a).toFloat(), c.y + inner * sin(a).toFloat())
        }
        fun rim(i: Int): Offset {
            val a = vertices[(i + 5) % 6]
            val b = vertices[i]
            val len = hypot(b.x - a.x, b.y - a.y)
            val d = Offset((b.x - a.x) / len, (b.y - a.y) / len)
            val p = Offset(b.x - c.x, b.y - c.y)
            val dot = p.x * d.x + p.y * d.y
            val t = -dot + sqrt(max(0f, dot * dot - (p.x * p.x + p.y * p.y - outer * outer)))
            return Offset(b.x + t * d.x, b.y + t * d.y)
        }
        val disc = Rect(c, outer)
        for (i in 0 until 6) {
            val p0 = rim(i)
            val p1 = rim((i + 1) % 6)
            val a0 = Math.toDegrees(atan2((p0.y - c.y).toDouble(), (p0.x - c.x).toDouble()))
            val a1 = Math.toDegrees(atan2((p1.y - c.y).toDouble(), (p1.x - c.x).toDouble()))
            val sweep = ((a1 - a0) % 360 + 360) % 360
            val blade = Path().apply {
                moveTo(vertices[i].x, vertices[i].y)
                lineTo(p0.x, p0.y)
                arcTo(disc, a0.toFloat(), sweep.toFloat(), false)
                lineTo(vertices[(i + 1) % 6].x, vertices[(i + 1) % 6].y)
                close()
            }
            if (monochrome != null) {
                drawPath(blade, monochrome, style = Stroke(6 * k))
                continue
            }
            drawPath(blade, if (i % 2 == 0) LightBlade else DarkBlade)
            drawPath(blade, Seam, style = Stroke(12 * k, join = StrokeJoin.Round))
        }
        if (monochrome == null) {
            val hole = Path().apply {
                moveTo(vertices[0].x, vertices[0].y)
                for (v in vertices.drop(1)) lineTo(v.x, v.y)
                close()
            }
            drawPath(hole, accent)
            drawPath(hole, Seam, style = Stroke(12 * k))
        }
        if (showsLink) {
            val origin = Offset(c.x + 250 * k, c.y + 250 * k)
            listOf(104f, 176f).forEachIndexed { index, r ->
                // Each arc fades in and travels out a little as it arrives.
                val shown = (link - index).coerceIn(0f, 1f)
                if (shown <= 0f) return@forEachIndexed
                val radius = r * (0.82f + 0.18f * shown) * k
                drawArc(accent.copy(alpha = accent.alpha * shown), 0.06f * 180f, 0.38f * 180f, useCenter = false,
                    topLeft = Offset(origin.x - radius, origin.y - radius), size = Size(2 * radius, 2 * radius),
                    style = Stroke(46 * k, cap = StrokeCap.Round))
            }
        }
    }
}

/**
 * Mark + name, as at the top of the Connect screen (the design's lockup: the mark at about 32 dp and
 * the name in 18 sp semibold, a little larger from a 44 dp `markSize` up).
 */
@Composable
fun ApertureLockup(markSize: Dp, modifier: Modifier = Modifier) {
    val scale = max(1f, markSize.value / 44f)
    Row(
        modifier.heightIn(min = Theme.target).clearAndSetSemantics { contentDescription = "Shutterlink"; heading() },
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        ApertureMark(Modifier.size((32 * scale).dp))
        Text("Shutterlink", color = Theme.text, fontSize = (18 * scale).sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
    }
}

/** True when the system's animations are off (Settings ▸ Accessibility ▸ Remove animations). */
@Composable
fun rememberReduceMotion(): Boolean {
    val context = LocalContext.current
    return remember {
        runCatching { Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f }
            .getOrDefault(false)
    }
}

/** Shown once per launch (per process). */
private var launchHandoffShown = false

/**
 * Continues Android's splash screen (the launcher icon on black) with the same mark in the same place
 * and size, then the shutter fires: the blades snap shut and open again, the dusk picture comes in as
 * they close (like the shot being taken), the Wi-Fi arcs link up one after the other, and it all clears
 * to the app. About a second and a half, the same as iOS; a tap skips it. With animations off the mark
 * stays still and everything fades. Put it over everything at the app's root; it shows once per
 * process and then removes itself.
 */
@Composable
fun LaunchHandoff() {
    var visible by remember { mutableStateOf(!launchHandoffShown) }
    if (!visible) return
    val reduceMotion = rememberReduceMotion()
    val scope = rememberCoroutineScope()
    val sceneIn = remember { Animatable(0f) }
    val leaving = remember { Animatable(0f) }
    val opening = remember { Animatable(0.41f) }
    val twist = remember { Animatable(0f) }
    val link = remember { Animatable(2f) }
    var left by remember { mutableStateOf(false) }
    fun leave() {
        if (left) return
        left = true
        scope.launch {
            leaving.animateTo(1f, tween(if (reduceMotion) 200 else 350, easing = LinearOutSlowInEasing))
            visible = false
        }
    }
    LaunchedEffect(Unit) {
        launchHandoffShown = true
        if (reduceMotion) {
            sceneIn.animateTo(1f, tween(300, easing = LinearOutSlowInEasing))
            delay(900)
        } else {
            // The app's first moments are busy and drop frames: wait (showing the still mark, the
            // same as the splash screen) until frames come smoothly, so the shutter doesn't stall
            // half-way. At most 0.6 s.
            withTimeoutOrNull(600) {
                var last = withFrameNanos { it }
                var smooth = 0
                while (smooth < 4) {
                    val now = withFrameNanos { it }
                    smooth = if (now - last < 34_000_000) smooth + 1 else 0
                    last = now
                }
            }
            val reopen = spring<Float>(dampingRatio = 0.85f, stiffness = 400f)
            val fire = tween<Float>(140, easing = FastOutLinearInEasing)
            // The blades reopen from a standstill: carrying the closing speed into the spring would push
            // them further shut first and hold the shutter closed.
            launch { delay(100); opening.animateTo(0.06f, fire); opening.animateTo(0.41f, reopen, initialVelocity = 0f) }
            launch { delay(100); twist.animateTo(-0.35f, fire); twist.animateTo(0f, reopen, initialVelocity = 0f) }
            launch { delay(100); link.animateTo(0f, tween(100)); delay(200); link.animateTo(1f, tween(160)); link.animateTo(2f, tween(160)) }
            launch { delay(240); sceneIn.animateTo(1f, tween(400, easing = FastOutSlowInEasing)) }
            delay(1200)
        }
        leave()
    }
    Box(
        Modifier.fillMaxSize()
            .graphicsLayer { alpha = 1f - leaving.value }
            // The splash screen's black, so the hand-over doesn't flicker.
            .background(Color.Black)
            .clickable(remember { MutableInteractionSource() }, null) { leave() }
            .clearAndSetSemantics {},
        contentAlignment = Alignment.Center,
    ) {
        // Drawn (just about invisibly) from the start, so its first, slowest draw is done before the
        // shutter fires rather than in the middle of it.
        Box(Modifier.fillMaxSize().graphicsLayer { alpha = max(0.01f, sceneIn.value) }) {
            DuskScene(Modifier.fillMaxSize())
            Box(Modifier.fillMaxSize().background(Brush.verticalGradient(listOf(Wash.copy(alpha = 0.25f), Wash.copy(alpha = 0.55f)))))
        }
        // 176 dp puts the ring exactly where the splash screen has it (measured on a Pixel 9a:
        // the same 328 px ring, centres within 3 px).
        Box(Modifier.size(176.dp)) {
            ApertureMark(
                Modifier.fillMaxSize().graphicsLayer {
                    val s = if (reduceMotion) 1f else 1f - 0.12f * leaving.value
                    scaleX = s
                    scaleY = s
                },
                opening = opening.value, twist = twist.value, link = link.value,
            )
            Text("Shutterlink", color = Theme.text, maxLines = 1, softWrap = false,
                style = Theme.num(40.sp).copy(letterSpacing = 0.8.sp),
                modifier = Modifier.align(Alignment.BottomCenter)
                    .offset(y = if (reduceMotion) 46.dp else (54 - 8 * sceneIn.value).dp)
                    .wrapContentWidth(unbounded = true)
                    .graphicsLayer { alpha = sceneIn.value })
        }
    }
}

/**
 * The design's sample picture, dusk over a lake (dkit.py `scene`), for screens with no live view: the
 * first-run cover, and blurred behind the camera list and the connecting screen. Cropped to fill.
 */
@Composable
fun DuskScene(modifier: Modifier = Modifier, night: Boolean = false) {
    Canvas(modifier.clipToBounds()) { drawDusk(night) }
}

/** Draws the dusk picture in the design's 390 × 292 space, scaled to fill this scope and centred (the SVG's `slice`). */
fun DrawScope.drawDusk(night: Boolean = false) {
    val w = 390f
    val h = 292f
    val k = max(size.width / w, size.height / h)
    translate((size.width - w * k) / 2, (size.height - h * k) / 2) {
        scale(k, k, pivot = Offset.Zero) {
            val sky = if (night) arrayOf(0f to Color(0xFF04060F), 0.7f to Color(0xFF0F1530), 1f to Color(0xFF1D2347))
            else arrayOf(0f to Color(0xFF0E1430), 0.42f to Color(0xFF4B4470), 0.7f to Color(0xFFC77F6E), 0.82f to Color(0xFFF3B36F))
            drawRect(Brush.verticalGradient(*sky, startY = 0f, endY = 226f), size = Size(w, 226f))
            val stars = if (night) listOf(
                Triple(22f, 30f, 1.1f), Triple(60f, 70f, 0.8f), Triple(96f, 22f, 1.4f), Triple(130f, 96f, 0.8f), Triple(168f, 48f, 1.1f),
                Triple(204f, 120f, 0.9f), Triple(236f, 30f, 1.3f), Triple(270f, 84f, 0.9f), Triple(306f, 46f, 1.2f), Triple(340f, 110f, 0.8f),
                Triple(368f, 26f, 1f), Triple(44f, 130f, 0.9f), Triple(150f, 150f, 0.7f), Triple(290f, 150f, 0.8f),
            ) else listOf(
                Triple(40f, 30f, 1.1f), Triple(110f, 18f, 1f), Triple(170f, 54f, 1.2f), Triple(250f, 26f, 1f), Triple(330f, 60f, 1.1f),
                Triple(70f, 84f, 0.8f), Triple(300f, 100f, 0.8f),
            )
            stars.forEach { (x, y, r) -> drawCircle(Color.White, r, Offset(x, y)) }
            if (night) {
                drawCircle(Color(0xFFC9D3E8), 9f, Offset(300f, 60f))
                drawCircle(Color(0xFF0A0E20), 8f, Offset(296f, 57f))
            } else {
                drawCircle(Color(0xFFFFE2A6).copy(alpha = 0.22f), 46f, Offset(262f, 190f))
                drawCircle(Color(0xFFFFE2A6), 17f, Offset(262f, 190f))
            }
            fun poly(vararg points: Float) = Path().apply {
                moveTo(points[0], points[1])
                for (i in 2 until points.size step 2) lineTo(points[i], points[i + 1])
                close()
            }
            drawPath(poly(0f, 206f, 50f, 168f, 92f, 192f, 150f, 140f, 204f, 188f, 256f, 160f, 310f, 196f, 390f, 170f, 390f, 226f, 0f, 226f),
                if (night) Color(0xFF141A36) else Color(0xFF3A3460))
            drawPath(poly(0f, 222f, 70f, 200f, 140f, 216f, 210f, 194f, 290f, 218f, 390f, 204f, 390f, 226f, 0f, 226f),
                if (night) Color(0xFF0A0D1C) else Color(0xFF1B1C33))
            drawRect(
                Brush.verticalGradient(if (night) listOf(Color(0xFF141A36), Color(0xFF05070D)) else listOf(Color(0xFFB97C66), Color(0xFF14172B)),
                    startY = 224f, endY = 292f),
                topLeft = Offset(0f, 224f), size = Size(w, 68f),
            )
            if (!night) {
                val glint = Color(0xFFFFE2A6).copy(alpha = 0.6f)
                drawLine(glint, Offset(240f, 234f), Offset(284f, 234f), strokeWidth = 3f, cap = StrokeCap.Round)
                drawLine(glint, Offset(230f, 247f), Offset(294f, 247f), strokeWidth = 3f, cap = StrokeCap.Round)
                drawLine(glint, Offset(246f, 262f), Offset(278f, 262f), strokeWidth = 3f, cap = StrokeCap.Round)
            }
        }
    }
}

/**
 * The design's backdrop with no live view (103, 104): the dusk picture blurred and dimmed, fading to
 * near-black at the bottom.
 */
@Composable
fun DuskBackdrop(modifier: Modifier = Modifier, dim: Float = 0.35f) {
    Box(modifier.fillMaxSize().background(Theme.background).clearAndSetSemantics {}) {
        BlurredDusk(Modifier.fillMaxSize().graphicsLayer { alpha = dim })
        Box(Modifier.fillMaxSize().background(Brush.verticalGradient(0.44f to Wash.copy(alpha = 0f), 0.81f to Wash.copy(alpha = 0.96f))))
    }
}

/**
 * The dusk picture, 1.2× and heavily blurred. The blur is a tiny copy (about one pixel per 30 dp)
 * scaled back up with filtering, like LiveBackdrop: it works on every Android version, unlike Modifier.blur.
 */
@Composable
private fun BlurredDusk(modifier: Modifier) {
    val density = LocalDensity.current
    var area by remember { mutableStateOf(IntSize.Zero) }
    val image = remember(area) {
        if (area.width == 0 || area.height == 0) return@remember null
        val cell = with(density) { 30.dp.toPx() }
        val w = (area.width / cell).roundToInt().coerceAtLeast(2)
        val h = (area.height / cell).roundToInt().coerceAtLeast(2)
        runCatching {
            val bitmap = ImageBitmap(w, h)
            CanvasDrawScope().draw(Density(1f), LayoutDirection.Ltr, androidx.compose.ui.graphics.Canvas(bitmap), Size(w.toFloat(), h.toFloat())) {
                drawRect(Theme.background)
                scale(1.2f) { drawDusk() }
            }
            bitmap
        }.getOrNull()
    }
    Box(modifier.onSizeChanged { area = it }) {
        image?.let {
            Image(it, null, Modifier.fillMaxSize(), contentScale = ContentScale.FillBounds, filterQuality = FilterQuality.High)
        }
    }
}
