package io.github.wmuxandroid.ui.about

import android.os.Build
import android.view.HapticFeedbackConstants
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.spring
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.slideInVertically
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.EmojiEvents
import androidx.compose.material.icons.filled.Palette
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material3.Button
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.PathOperation
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.drawscope.withTransform
import androidx.compose.ui.graphics.drawscope.rotate
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.input.pointer.changedToUp
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.github.wmuxandroid.BuildConfig
import io.github.wmuxandroid.R
import io.github.wmuxandroid.WmuxApp
import io.github.wmuxandroid.egg.Body
import io.github.wmuxandroid.egg.Bounds
import io.github.wmuxandroid.egg.Coverage
import io.github.wmuxandroid.egg.Disc
import io.github.wmuxandroid.egg.DiscFx
import io.github.wmuxandroid.egg.DiscPhysics
import io.github.wmuxandroid.egg.DiscPose
import io.github.wmuxandroid.ui.theme.LocalLightTheme
import java.math.RoundingMode
import java.text.NumberFormat
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.random.Random

/** Disc radius relative to the target's (see [Coverage.DISC_RATIO]: 100.0 % is only just reachable). */
private val DISC_RATIO = Coverage.DISC_RATIO.toFloat()
private const val DISC_COUNT = 3
/** Target diameter as a share of the play field's short side. */
private const val TARGET_SHARE = 0.60f

/** Coverage as shown: ceil to 0.1 %, localized ("42.1%", "42,1 %"). */
@Composable
fun formatPercent(percent: Double): String {
    val locale = LocalConfiguration.current.locales[0]
    val nf = remember(locale) {
        NumberFormat.getNumberInstance(locale).apply {
            minimumFractionDigits = 1
            maximumFractionDigits = 1
            roundingMode = RoundingMode.HALF_EVEN
        }
    }
    return stringResource(R.string.game_percent, nf.format(Coverage.displayPercent(percent)))
}

/** Where things go for a given window: target, disc size, the "hand" (next disc), bounce bounds. */
private data class FieldLayout(
    val bounds: Bounds,
    val cx: Float,
    val cy: Float,
    val bigR: Float,
    val handX: Float,
    val handY: Float,
    val landscape: Boolean,
) {
    val r: Float get() = bigR * DISC_RATIO
}

private fun fieldLayout(w: Float, h: Float, l: Float, t: Float, rr: Float, b: Float, margin: Float): FieldLayout {
    val bounds = Bounds(l + margin, t + margin, w - rr - margin, h - b - margin)
    val fw = bounds.right - bounds.left
    val fh = bounds.bottom - bounds.top
    val landscape = fw > fh * 1.15f
    return if (landscape) {
        val bigR = TARGET_SHARE / 2 * fh
        val r = bigR * DISC_RATIO
        FieldLayout(
            bounds, bounds.left + 0.40f * fw, bounds.top + 0.5f * fh, bigR,
            bounds.left + 0.80f * fw, bounds.bottom - 0.5f * r, true,
        )
    } else {
        // Leave room under the target for the hand, which peeks ~¾ of itself over the bottom edge.
        val bigR = min(TARGET_SHARE / 2 * fw, (0.56f * fh - margin * 3) / (1f + 1.5f * DISC_RATIO))
        val r = bigR * DISC_RATIO
        FieldLayout(
            bounds, bounds.left + 0.5f * fw, bounds.top + 0.44f * fh, bigR,
            bounds.left + 0.5f * fw, bounds.bottom - 0.5f * r, false,
        )
    }
}

private class Confetto(
    var x: Float, var y: Float, var vx: Float, var vy: Float,
    var rot: Float, val vr: Float, val w: Float, val h: Float, val color: Color, var flip: Float, val vflip: Float,
)

/** Mutable game model; [tick] invalidates the canvas every frame, the rest is plain fields. */
private class GameState {
    var layout: FieldLayout? = null
    var density = 1f
    val thrown = ArrayList<Body>()
    var hand: Body? = null
    var spawnT = 1f
    var dragging = false
    var grabDx = 0f
    var grabDy = 0f
    var dragStartX = 0f
    var dragStartY = 0f
    val trail = ArrayDeque<Offset>()
    val confetti = ArrayList<Confetto>()
    var ringT = -1f
    var time = 0f
    /** Debug builds only (setprop debug.wmux.eggslow N): run the game N× slower, for screenshots. */
    var timeScale = 1f
    /** Scratch pose for drawing (no per-frame allocation). */
    val pose = DiscPose()
    /** Cached brushes for the current disc size and palette. */
    var skin: DiscSkin? = null
    var targetSkin: TargetSkin? = null
    /** Reusable paths for the "still uncovered" overlay. */
    val gapPath = Path()
    val gapDisc = Path()

    var tick by mutableLongStateOf(0L)
    var coverage by mutableDoubleStateOf(0.0)
    var finished by mutableStateOf(false)
    var started by mutableStateOf(false)
    var thrownCount by mutableStateOf(0)

    /** A disc lands on the board (end of its fall). */
    var onImpact: () -> Unit = {}
    var onFinish: () -> Unit = {}

    fun relayout(new: FieldLayout) {
        val old = layout
        layout = new
        if (old == null) {
            reset()
            return
        }
        if (old == new) return
        // Rotation / resize mid-game: keep every disc where it was relative to the target.
        val k = new.bigR / old.bigR
        for (b in thrown) {
            b.x = new.cx + (b.x - old.cx) * k
            b.y = new.cy + (b.y - old.cy) * k
            b.r = new.r
        }
        hand?.let { if (!dragging) { it.x = new.handX; it.y = new.handY }; it.r = new.r }
        recompute()
    }

    fun reset() {
        val l = layout ?: return
        thrown.clear()
        trail.clear()
        confetti.clear()
        ringT = -1f
        dragging = false
        hand = Body(l.handX, l.handY, l.r)
        spawnT = 0f
        finished = false
        started = false
        thrownCount = 0
        coverage = 0.0
        timeScale = debugTimeScale()
    }

    fun colorIndexOfHand() = thrown.size

    fun hitsHand(p: Offset): Boolean {
        val h = hand ?: return false
        if (finished || spawnT < 0.5f) return false
        return hypot(p.x - h.x, p.y - h.y) <= h.r * 1.08f
    }

    fun startDrag(p: Offset) {
        val h = hand ?: return
        dragging = true
        grabDx = h.x - p.x
        grabDy = h.y - p.y
        dragStartX = h.x
        dragStartY = h.y
        trail.clear()
    }

    fun dragTo(p: Offset) {
        val h = hand ?: return
        val b = layout?.bounds ?: return
        h.x = (p.x + grabDx).coerceIn(b.left, b.right)
        h.y = (p.y + grabDy).coerceIn(b.top, b.bottom + h.r * 0.5f)
        trail.addLast(Offset(h.x, h.y))
        while (trail.size > 14) trail.removeFirst()
        recompute()
    }

    /**
     * Let go: the disc drops onto the board where it is and slides with the release velocity (a
     * slow release simply places it; a flick throws it). A drag shorter than [slop] puts it back in
     * the hand.
     */
    fun release(vx: Float, vy: Float, slop: Float) {
        val h = hand ?: return
        val l = layout ?: return
        dragging = false
        if (hypot(h.x - dragStartX, h.y - dragStartY) < slop) {
            h.x = l.handX
            h.y = l.handY
            trail.clear()
            recompute()
            return
        }
        DiscPhysics.launch(h, vx, vy, l.bounds)
        h.releaseAge = 0f
        h.restAge = -1f
        h.seed = Random.nextFloat() * 2 * PI.toFloat()
        thrown.add(h)
        thrownCount = thrown.size
        hand = null
        started = true
    }

    /** Debug builds only: flick the waiting disc upwards at 2 short sides/s, ±25° off vertical. */
    fun debugThrow() {
        val l = layout ?: return
        if (finished || dragging || hand == null || spawnT < 0.5f) return
        val s = 2f * l.bounds.shortSide
        val a = (-PI / 2 + Random.nextDouble(-0.44, 0.44)).toFloat()
        release(cos(a) * s, sin(a) * s, 0f)
    }

    /** Debug builds only: drop all three discs on the best symmetric arrangement ([Coverage.optimalThree]). */
    fun debugSolve() {
        val l = layout ?: return
        if (finished) return
        thrown.clear()
        val rot = Random.nextDouble(0.0, 2 * PI)
        for (d in Coverage.optimalThree(l.bigR.toDouble(), l.r.toDouble(), rot)) {
            // Dropped from the hand's height: they fall, land and settle like placed discs.
            thrown.add(
                Body(l.cx + d.x.toFloat(), l.cy + d.y.toFloat(), l.r).apply {
                    releaseAge = 0f
                    seed = Random.nextFloat() * 2 * PI.toFloat()
                },
            )
        }
        thrownCount = thrown.size
        hand = null
        dragging = false
        started = true
        recompute()
    }

    fun recompute() {
        val l = layout ?: return
        val discs = ArrayList<Disc>(4)
        for (b in thrown) discs.add(Disc((b.x - l.cx).toDouble(), (b.y - l.cy).toDouble(), b.r.toDouble()))
        // Only discs that are down count: the held disc gives no live readout (as on the Mac), so the
        // best spot can't be found by watching the number while dragging.
        coverage = Coverage.percent(l.bigR.toDouble(), discs)
    }

    fun step(frameDt: Float) {
        val l = layout ?: return
        val dt = frameDt * timeScale
        time += dt
        var moved = false
        var landed = true
        var settled = true
        for (b in thrown) {
            if (b.releaseAge >= 0f) {
                val before = b.releaseAge
                b.releaseAge += dt
                if (before < DiscFx.FALL_TIME && b.releaseAge >= DiscFx.FALL_TIME) onImpact()
            }
            if (!b.resting) {
                DiscPhysics.advance(b, dt, l.bounds)
                moved = true
            }
            if (b.resting) b.restAge = if (b.restAge < 0f) 0f else b.restAge + dt
            if (!b.resting || b.releaseAge < DiscFx.FALL_TIME) landed = false
            if (!DiscFx.pose(pose, false, b.releaseAge, b.restAge, b.seed).settled) settled = false
        }
        if (moved) recompute()
        // The next disc comes as soon as the last one has landed and stopped; the round is scored
        // only once every disc has finished wobbling.
        if (!finished && hand == null && !dragging && thrown.isNotEmpty() && landed) {
            if (thrown.size < DISC_COUNT) {
                hand = Body(l.handX, l.handY, l.r)
                spawnT = 0f
            } else if (settled) {
                recompute()
                finished = true
                onFinish()
            }
        }
        if (spawnT < 1f) spawnT = min(1f, spawnT + dt / 0.32f)
        if (ringT >= 0f) {
            ringT += dt / 1.1f
            if (ringT > 1f) ringT = -1f
        }
        if (confetti.isNotEmpty()) stepConfetti(dt, l)
        tick++
    }

    fun celebrate(colors: List<Color>) {
        val l = layout ?: return
        val d = density
        val w = l.bounds.right + l.bounds.left
        ringT = 0f
        repeat(150) {
            confetti.add(
                Confetto(
                    x = Random.nextFloat() * w, y = -Random.nextFloat() * 160 * d,
                    vx = (Random.nextFloat() - 0.5f) * 260 * d, vy = (120 + Random.nextFloat() * 260) * d,
                    rot = Random.nextFloat() * 360, vr = (Random.nextFloat() - 0.5f) * 720,
                    w = (5 + Random.nextFloat() * 4) * d, h = (9 + Random.nextFloat() * 6) * d,
                    color = colors[it % colors.size], flip = Random.nextFloat() * 6f, vflip = 4f + Random.nextFloat() * 8f,
                ),
            )
        }
        repeat(90) {
            val a = Random.nextFloat() * 2 * PI.toFloat()
            val s = (380 + Random.nextFloat() * 620) * d
            confetti.add(
                Confetto(
                    x = l.cx, y = l.cy, vx = cos(a) * s, vy = sin(a) * s - 260 * d,
                    rot = Random.nextFloat() * 360, vr = (Random.nextFloat() - 0.5f) * 900,
                    w = (5 + Random.nextFloat() * 4) * d, h = (8 + Random.nextFloat() * 6) * d,
                    color = colors[(it + 2) % colors.size], flip = Random.nextFloat() * 6f, vflip = 4f + Random.nextFloat() * 8f,
                ),
            )
        }
    }

    private fun stepConfetti(dt: Float, l: FieldLayout) {
        val g = 900f * density
        val drag = exp(-1.6f * dt)
        val floor = l.bounds.bottom + 400 * density
        val it = confetti.iterator()
        while (it.hasNext()) {
            val c = it.next()
            c.vx *= drag
            c.vy = c.vy * drag + g * dt
            c.x += c.vx * dt
            c.y += c.vy * dt
            c.rot += c.vr * dt
            c.flip += c.vflip * dt
            if (c.y > floor) it.remove()
        }
    }
}

private fun discColors(light: Boolean): List<Color> = if (light) {
    listOf(Color(0xFFE5534B), Color(0xFF2F81F7), Color(0xFF2DA44E))
} else {
    listOf(Color(0xFFFF7B72), Color(0xFF58A6FF), Color(0xFF7EE787))
}

/** "Cover the circle": the easter-egg game, full screen. */
@Composable
fun DiscGameDialog(onDismiss: () -> Unit) {
    var showPicker by remember { mutableStateOf(false) }
    FullScreenDialog(onDismiss = onDismiss, color = MaterialTheme.colorScheme.surfaceContainerLowest) {
        DiscGame(onClose = onDismiss, onChooseIcon = { showPicker = true })
    }
    if (showPicker) IconPickerDialog(onDismiss = { showPicker = false })
}

@Composable
private fun DiscGame(onClose: () -> Unit, onChooseIcon: () -> Unit) {
    val ctx = LocalContext.current
    val settings = (ctx.applicationContext as WmuxApp).settings
    val best by settings.bestCoverage.collectAsStateWithLifecycle()
    val light = LocalLightTheme.current
    val colors = remember(light) { discColors(light) }
    val view = LocalView.current
    val density = LocalDensity.current
    val state = remember { GameState() }
    val testHook = remember { testSolveHook() }
    var result by remember { mutableStateOf<GameResult?>(null) }

    state.density = density.density
    state.onImpact = { view.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK) }
    state.onFinish = {
        val p = state.coverage
        val perfect = Coverage.isPerfect(p)
        val prev = settings.bestCoverage.value
        settings.recordGame(p, perfect)
        // "New best" only when the shown value improves (100.0 % twice is not a new best).
        result = GameResult(p, perfect, newBest = prev != null && Coverage.displayPercent(p) > Coverage.displayPercent(prev))
        if (perfect) {
            state.celebrate(colors + listOf(Color(0xFFFFC53D), Color(0xFFFF8CC6), Color(0xFFB38CFF)))
            val confirm = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) HapticFeedbackConstants.CONFIRM else HapticFeedbackConstants.LONG_PRESS
            view.performHapticFeedback(confirm)
            view.postDelayed({ view.performHapticFeedback(HapticFeedbackConstants.LONG_PRESS) }, 160)
        }
    }

    LaunchedEffect(state) {
        var last = -1L
        while (true) {
            androidx.compose.runtime.withFrameNanos { now ->
                val dt = if (last < 0) 0f else ((now - last) / 1e9f).coerceAtMost(1f / 20f)
                last = now
                state.step(dt)
            }
        }
    }

    BoxWithConstraints(Modifier.fillMaxSize()) {
        val insets = WindowInsets.safeDrawing
        val dir = LocalLayoutDirection.current
        val layout = with(density) {
            fieldLayout(
                constraints.maxWidth.toFloat(), constraints.maxHeight.toFloat(),
                insets.getLeft(this, dir).toFloat(), insets.getTop(this).toFloat() + 48.dp.toPx(),
                insets.getRight(this, dir).toFloat(), insets.getBottom(this).toFloat(), 8.dp.toPx(),
            )
        }
        SideEffect { state.relayout(layout) }

        PlayField(state, colors, light, Modifier.fillMaxSize())

        // Top bar: close, title, restart.
        Row(
            Modifier.fillMaxWidth().windowInsetsPadding(insets).padding(4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            IconButton(onClick = onClose) { Icon(Icons.Filled.Close, contentDescription = stringResource(R.string.game_close)) }
            Text(
                stringResource(R.string.game_title),
                style = MaterialTheme.typography.titleMedium,
                modifier = Modifier.weight(1f),
            )
            IconButton(onClick = { result = null; state.reset() }) {
                Icon(Icons.Filled.Refresh, contentDescription = stringResource(R.string.game_again))
            }
        }

        // Live readout.
        Box(
            Modifier.fillMaxWidth().windowInsetsPadding(insets).padding(top = 52.dp, start = 16.dp, end = 16.dp),
            contentAlignment = if (layout.landscape) Alignment.TopEnd else Alignment.TopCenter,
        ) {
            Readout(
                state,
                colors,
                Modifier
                    .widthIn(max = 360.dp)
                    .then(
                        testHook?.let { hook ->
                            Modifier.pointerInput(state, hook) {
                                detectTapGestures(onLongPress = { if (hook == "throw") state.debugThrow() else state.debugSolve() })
                            }
                        } ?: Modifier,
                    ),
            )
        }

        // Result card.
        val r = result
        Box(
            Modifier.fillMaxSize().windowInsetsPadding(insets).padding(16.dp),
            contentAlignment = if (layout.landscape) Alignment.BottomEnd else Alignment.BottomCenter,
        ) {
            AnimatedVisibility(
                visible = state.finished && r != null,
                enter = fadeIn() + slideInVertically(spring(dampingRatio = Spring.DampingRatioLowBouncy)) { it / 2 } +
                    scaleIn(initialScale = 0.92f),
                exit = fadeOut(),
            ) {
                if (r != null) {
                    ResultCard(
                        r,
                        best,
                        onAgain = { result = null; state.reset() },
                        onClose = onClose,
                        onChooseIcon = onChooseIcon,
                        modifier = Modifier.widthIn(max = 420.dp).then(
                            if (layout.landscape) Modifier.width(with(density) { (layout.bounds.right - layout.bounds.left).toDp() } * 0.38f) else Modifier.fillMaxWidth(),
                        ),
                    )
                }
            }
        }
    }
}

private data class GameResult(val percent: Double, val perfect: Boolean, val newBest: Boolean)

@Composable
private fun Readout(state: GameState, colors: List<Color>, modifier: Modifier = Modifier) {
    val perfect = Coverage.isPerfect(state.coverage)
    val numberColor by animateColorAsState(
        if (perfect) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface,
        label = "coverage",
    )
    Column(modifier, horizontalAlignment = Alignment.CenterHorizontally) {
        Text(
            formatPercent(state.coverage),
            style = TextStyle(
                fontSize = 44.sp,
                fontWeight = FontWeight.SemiBold,
                fontFeatureSettings = "tnum",
                letterSpacing = (-0.5).sp,
            ),
            color = numberColor,
        )
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(
                stringResource(R.string.game_coverage),
                style = MaterialTheme.typography.labelLarge,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            // Discs left: filled = still to throw.
            Row(horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                for (i in 0 until DISC_COUNT) {
                    val used = i < state.thrownCount
                    Box(
                        Modifier.size(10.dp).drawBehind {
                            val c = colors[i % colors.size]
                            if (used) {
                                drawCircle(c.copy(alpha = 0.9f), radius = size.minDimension / 2 - 1.dp.toPx(), style = Stroke(1.5.dp.toPx()))
                            } else {
                                drawCircle(c, radius = size.minDimension / 2)
                            }
                        },
                    )
                }
            }
        }
        AnimatedVisibility(visible = !state.started) {
            Text(
                stringResource(R.string.game_hint),
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                textAlign = TextAlign.Center,
                modifier = Modifier.padding(top = 6.dp),
            )
        }
    }
}

@Composable
private fun ResultCard(
    r: GameResult,
    best: Double?,
    onAgain: () -> Unit,
    onClose: () -> Unit,
    onChooseIcon: () -> Unit,
    modifier: Modifier = Modifier,
) {
    Surface(
        modifier = modifier,
        shape = RoundedCornerShape(24.dp),
        color = MaterialTheme.colorScheme.surfaceContainerHigh,
        tonalElevation = 2.dp,
        shadowElevation = 12.dp,
    ) {
        Column(Modifier.padding(20.dp), horizontalAlignment = Alignment.CenterHorizontally) {
            if (r.perfect) {
                Text(
                    stringResource(R.string.game_perfect),
                    style = MaterialTheme.typography.headlineSmall,
                    fontWeight = FontWeight.Bold,
                    color = MaterialTheme.colorScheme.primary,
                )
                Spacer(Modifier.height(2.dp))
                Text(stringResource(R.string.game_unlocked), style = MaterialTheme.typography.titleMedium, textAlign = TextAlign.Center)
                Spacer(Modifier.height(12.dp))
            }
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceEvenly) {
                Stat(stringResource(R.string.game_score), formatPercent(r.percent), emphasized = true)
                Stat(stringResource(R.string.game_best), best?.let { formatPercent(it) } ?: "–")
            }
            if (r.newBest) {
                Spacer(Modifier.height(8.dp))
                Surface(shape = RoundedCornerShape(50), color = MaterialTheme.colorScheme.tertiaryContainer) {
                    Row(Modifier.padding(horizontal = 12.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                        Icon(Icons.Filled.EmojiEvents, null, Modifier.size(16.dp), tint = MaterialTheme.colorScheme.onTertiaryContainer)
                        Spacer(Modifier.size(6.dp))
                        Text(
                            stringResource(R.string.game_new_best),
                            style = MaterialTheme.typography.labelLarge,
                            color = MaterialTheme.colorScheme.onTertiaryContainer,
                        )
                    }
                }
            }
            Spacer(Modifier.height(16.dp))
            if (r.perfect) {
                Button(onClick = onChooseIcon, modifier = Modifier.fillMaxWidth()) {
                    Icon(Icons.Filled.Palette, null, Modifier.size(18.dp))
                    Spacer(Modifier.size(8.dp))
                    Text(stringResource(R.string.game_choose_icon))
                }
                Spacer(Modifier.height(4.dp))
            }
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                TextButton(onClick = onClose, modifier = Modifier.weight(1f)) { Text(stringResource(R.string.game_close)) }
                FilledTonalButton(onClick = onAgain, modifier = Modifier.weight(1f)) { Text(stringResource(R.string.game_again)) }
            }
        }
    }
}

@Composable
private fun Stat(label: String, value: String, emphasized: Boolean = false) {
    Column(horizontalAlignment = Alignment.CenterHorizontally) {
        Text(label, style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        Text(
            value,
            style = TextStyle(
                fontSize = if (emphasized) 30.sp else 22.sp,
                fontWeight = if (emphasized) FontWeight.Bold else FontWeight.Medium,
                fontFeatureSettings = "tnum",
            ),
            color = if (emphasized) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

@Composable
private fun PlayField(state: GameState, colors: List<Color>, light: Boolean, modifier: Modifier) {
    val scheme = MaterialTheme.colorScheme
    val dotColor = scheme.outlineVariant.copy(alpha = if (light) 0.9f else 0.7f)
    val targetFill = if (light) Color(0xFFE3E8EE) else Color(0xFF232933)
    val targetRing = scheme.onSurfaceVariant.copy(alpha = 0.55f)
    val gap = if (light) Color(0xFFF0A020) else Color(0xFFE3B341)
    val gold = Color(0xFFFFC53D)
    val shadowAlpha = if (light) 0.22f else 0.50f
    val slop = with(LocalDensity.current) { 6.dp.toPx() }

    // A faint dot grid: the "table". In its own cached layer, so the field's per-frame redraw does
    // not repaint ~1000 dots.
    Box(
        modifier
            .graphicsLayer { compositingStrategy = CompositingStrategy.Offscreen }
            .drawBehind {
                val step = 24.dp.toPx()
                val rad = 1.dp.toPx()
                var y = step / 2
                while (y < size.height) {
                    var x = step / 2
                    while (x < size.width) {
                        drawCircle(dotColor, rad, Offset(x, y))
                        x += step
                    }
                    y += step
                }
            },
    )
    Canvas(
        modifier
            .pointerInput(state) {
                awaitEachGesture {
                    val down = awaitFirstDown()
                    if (!state.hitsHand(down.position)) return@awaitEachGesture
                    down.consume()
                    state.startDrag(down.position)
                    val tracker = VelocityTracker()
                    tracker.addPosition(down.uptimeMillis, down.position)
                    while (true) {
                        val ev = awaitPointerEvent()
                        val ch = ev.changes.firstOrNull { it.id == down.id }
                        if (ch == null) {
                            state.release(0f, 0f, slop)
                            break
                        }
                        tracker.addPosition(ch.uptimeMillis, ch.position)
                        if (ch.changedToUp() || !ch.pressed) {
                            ch.consume()
                            // A quick flick can arrive as one batch ending in the lift: move there first.
                            if (ch.previousPosition != ch.position) state.dragTo(ch.position)
                            val v = tracker.calculateVelocity()
                            state.release(v.x, v.y, slop)
                            break
                        }
                        state.dragTo(ch.position)
                        ch.consume()
                    }
                }
            },
    ) {
        state.tick // redraw every frame
        val l = state.layout ?: return@Canvas
        val center = Offset(l.cx, l.cy)
        val skin = state.skin?.takeIf { it.matches(l.r, colors, light) }
            ?: DiscSkin(l.r, colors, light, density).also { state.skin = it }
        val ts = state.targetSkin?.takeIf { it.matches(l, light) }
            ?: TargetSkin(l, light, targetFill, density).also { state.targetSkin = it }

        // Target: printed on the board (soft fill, faint print rings, a little inner shadow).
        drawCircle(ts.fill, l.bigR, center)
        drawCircle(targetRing, l.bigR * (2f / 3f), center, alpha = 0.22f, style = ts.printStroke)
        drawCircle(targetRing, l.bigR / 3f, center, alpha = 0.22f, style = ts.printStroke)
        drawCircle(ts.inner, l.bigR, center)
        // The part still uncovered, in amber, once a disc is in play (true geometry, not the wobble).
        val held = state.hand?.takeIf { state.dragging }
        if ((state.thrown.isNotEmpty() || held != null) && !Coverage.isPerfect(state.coverage)) {
            val rest = state.gapPath
            val cut = state.gapDisc
            rest.reset()
            rest.addOval(Rect(center, l.bigR))
            for (i in state.thrown.indices) {
                val b = state.thrown[i]
                cut.reset()
                cut.addOval(Rect(Offset(b.x, b.y), b.r))
                rest.op(rest, cut, PathOperation.Difference)
            }
            if (held != null) {
                cut.reset()
                cut.addOval(Rect(Offset(held.x, held.y), held.r))
                rest.op(rest, cut, PathOperation.Difference)
            }
            val pulse = 0.20f + 0.08f * sin(state.time * 4f)
            drawPath(rest, gap, alpha = pulse)
        }
        drawCircle(targetRing, l.bigR, center, style = ts.ringStroke)
        drawLine(targetRing, center - Offset(ts.cross, 0f), center + Offset(ts.cross, 0f), ts.hair, StrokeCap.Round)
        drawLine(targetRing, center - Offset(0f, ts.cross), center + Offset(0f, ts.cross), ts.hair, StrokeCap.Round)

        // Thrown discs: shadows first (they follow each disc's height and tilt), then the discs.
        val short = l.bounds.shortSide
        val pose = state.pose
        for (i in state.thrown.indices) {
            val b = state.thrown[i]
            DiscFx.pose(pose, false, b.releaseAge, b.restAge, b.seed)
            drawDiscShadow(skin, b.x, b.y, pose, shadowAlpha)
        }
        for (i in state.thrown.indices) {
            val b = state.thrown[i]
            DiscFx.pose(pose, false, b.releaseAge, b.restAge, b.seed)
            drawDiscBody(skin, i % colors.size, b.x, b.y, pose, b.vx / short, b.vy / short)
        }

        // The hand: floats above the board while dragged, with an aim trail.
        val h = state.hand
        if (h != null) {
            val ci = state.colorIndexOfHand() % colors.size
            val c = colors[ci]
            if (state.dragging) {
                val n = state.trail.size
                for (i in 0 until n) {
                    val t = (i + 1f) / n
                    drawCircle(c, radius = (3f + 5f * t) * density, center = state.trail[i], alpha = 0.28f * t)
                }
            }
            DiscFx.pose(pose, state.dragging, -1f, -1f, 0f)
            scale(easeOutBack(state.spawnT), Offset(h.x, h.y)) {
                drawDiscShadow(skin, h.x, h.y, pose, shadowAlpha)
                drawDiscBody(skin, ci, h.x, h.y, pose, 0f, 0f)
            }
            if (!state.dragging && state.spawnT >= 1f && !state.started) {
                // Bobbing chevrons: drag me up.
                val bob = sin(state.time * 3.2f) * 4.dp.toPx()
                val top = h.y - h.r - 18.dp.toPx() + bob
                val w = 12.dp.toPx()
                for (k in 0..1) {
                    val y = top - k * 9.dp.toPx()
                    val p = Path().apply {
                        moveTo(h.x - w, y + w * 0.55f)
                        lineTo(h.x, y)
                        lineTo(h.x + w, y + w * 0.55f)
                    }
                    drawPath(p, c.copy(alpha = 0.85f - 0.35f * k), style = Stroke(3.dp.toPx(), cap = StrokeCap.Round))
                }
            }
        }

        // Celebration: a golden ring and confetti.
        if (state.ringT >= 0f) {
            val t = state.ringT
            drawCircle(gold.copy(alpha = (1f - t) * 0.9f), l.bigR * (1f + 0.6f * t), center, style = Stroke((6f * (1f - t) + 1f) * density))
            drawCircle(scheme.primary.copy(alpha = (1f - t) * 0.6f), l.bigR, center, style = Stroke(4.dp.toPx()))
        }
        for (c in state.confetti) {
            rotate(c.rot, Offset(c.x, c.y)) {
                val fw = c.w * kotlin.math.abs(cos(c.flip))
                drawRect(c.color, Offset(c.x - fw / 2, c.y - c.h / 2), Size(max(fw, 1f), c.h))
            }
        }
    }
}

private fun easeOutBack(t: Float): Float {
    val c1 = 1.70158f
    val c3 = c1 + 1f
    val u = t - 1f
    return 1f + c3 * u * u * u + c1 * u * u
}

private fun lerp(a: Float, b: Float, t: Float) = a + (b - a) * t

private fun mix(a: Color, b: Color, t: Float) =
    Color(lerp(a.red, b.red, t), lerp(a.green, b.green, t), lerp(a.blue, b.blue, t), lerp(a.alpha, b.alpha, t))

/**
 * Everything a disc of radius [r] is drawn with, built once per size and palette (no per-frame
 * allocation). All brushes are centred on the origin: discs are drawn in their own frame.
 */
private class DiscSkin(val r: Float, val colors: List<Color>, val light: Boolean, density: Float) {
    fun matches(r: Float, colors: List<Color>, light: Boolean) = this.r == r && this.colors == colors && this.light == light

    /** Body: lit from the top left, darker towards the bottom right. */
    val base: List<Brush> = colors.map { c ->
        Brush.radialGradient(
            0f to mix(c, Color.White, if (light) 0.34f else 0.26f),
            0.5f to c,
            1f to mix(c, Color.Black, if (light) 0.22f else 0.34f),
            center = Offset(-0.35f * r, -0.45f * r),
            radius = 1.5f * r,
        )
    }
    /** A subtle inner shadow at the rim. */
    val inner = Brush.radialGradient(
        0f to Color.Transparent,
        0.78f to Color.Transparent,
        1f to Color.Black.copy(alpha = if (light) 0.16f else 0.30f),
        center = Offset.Zero,
        radius = r,
    )
    /** A thin rim light, brightest towards the light. */
    val rimLight = Brush.linearGradient(
        0f to Color.White.copy(alpha = if (light) 0.85f else 0.55f),
        0.45f to Color.Transparent,
        1f to Color.White.copy(alpha = if (light) 0.12f else 0.08f),
        start = Offset(-0.7f * r, -0.7f * r),
        end = Offset(0.7f * r, 0.7f * r),
    )
    val glintR = DiscFx.GLINT_R * r
    /** The specular glint: a soft spot, stretched along the motion when the disc moves. */
    val glint = Brush.radialGradient(
        0f to Color.White.copy(alpha = if (light) 0.62f else 0.42f),
        0.4f to Color.White.copy(alpha = if (light) 0.22f else 0.14f),
        1f to Color.Transparent,
        center = Offset.Zero,
        radius = glintR,
    )
    val sharpR = r * (1f + DiscFx.SHADOW_REST_BLUR)
    val softR = r * (1f + DiscFx.SHADOW_HELD_BLUR)
    /** Drop shadow on the board (tight) and from height (wide); cross-faded by height. */
    val shadowSharp = Brush.radialGradient(
        0f to Color.Black,
        (1f - 0.3f * DiscFx.SHADOW_REST_BLUR) / (1f + DiscFx.SHADOW_REST_BLUR) to Color.Black,
        1f to Color.Transparent,
        center = Offset.Zero,
        radius = sharpR,
    )
    val shadowSoft = Brush.radialGradient(
        0f to Color.Black,
        (1f - 0.3f * DiscFx.SHADOW_HELD_BLUR) / (1f + DiscFx.SHADOW_HELD_BLUR) to Color.Black,
        1f to Color.Transparent,
        center = Offset.Zero,
        radius = softR,
    )
    val edgeInset = 0.75f * density
    val edgeStroke = Stroke(1.5f * density)
    val rimInset = 1.6f * density
    val rimStroke = Stroke(1.1f * density)
    /** Clip for the glint (it may lean past the edge while the disc tilts). */
    val clip = Path().apply { addOval(Rect(Offset.Zero, r)) }
}

/** The target's brushes and strokes, built once per layout and palette. */
private class TargetSkin(val layout: FieldLayout, val light: Boolean, fillColor: Color, density: Float) {
    fun matches(l: FieldLayout, light: Boolean) = layout == l && this.light == light

    val fill = Brush.radialGradient(
        0f to mix(fillColor, Color.White, if (light) 0.45f else 0.06f),
        1f to fillColor,
        center = Offset(layout.cx - 0.25f * layout.bigR, layout.cy - 0.3f * layout.bigR),
        radius = 1.35f * layout.bigR,
    )
    val inner = Brush.radialGradient(
        0f to Color.Transparent,
        0.84f to Color.Transparent,
        1f to Color.Black.copy(alpha = if (light) 0.10f else 0.28f),
        center = Offset(layout.cx, layout.cy),
        radius = layout.bigR,
    )
    val printStroke = Stroke(1f * density)
    val ringStroke = Stroke(1.5f * density, pathEffect = PathEffect.dashPathEffect(floatArrayOf(6f * density, 5f * density)))
    val cross = 6f * density
    val hair = 1f * density
}

private const val RAD_TO_DEG = (180.0 / PI).toFloat()

/** A disc's drop shadow: offset away from the light by its height, leaning with its tilt. */
private fun DrawScope.drawDiscShadow(skin: DiscSkin, x: Float, y: Float, pose: DiscPose, baseAlpha: Float) {
    val r = skin.r
    val hgt = pose.height
    val off = r * lerp(DiscFx.SHADOW_REST_OFFSET, DiscFx.SHADOW_HELD_OFFSET, hgt)
    val lean = pose.tilt * r * DiscFx.SHADOW_TILT_SHIFT
    val sx = x - DiscFx.LIGHT_X * off + cos(pose.axis) * lean
    val sy = y - DiscFx.LIGHT_Y * off + sin(pose.axis) * lean
    val a = baseAlpha * lerp(1f, DiscFx.SHADOW_HELD_ALPHA, hgt)
    val deg = pose.axis * RAD_TO_DEG
    val squash = 1f - kotlin.math.abs(pose.tilt)
    withTransform({
        translate(sx, sy)
        rotate(deg, Offset.Zero)
        scale(pose.scale * squash, pose.scale, Offset.Zero)
        rotate(-deg, Offset.Zero)
    }) {
        if (hgt < 1f) drawCircle(skin.shadowSharp, skin.sharpR, Offset.Zero, alpha = a * (1f - hgt))
        if (hgt > 0f) drawCircle(skin.shadowSoft, skin.softR, Offset.Zero, alpha = a * hgt)
    }
}

/**
 * A disc: translucent lit body, inner rim shadow, coloured edge, rim light and a specular glint
 * that swings with the tilt and streaks along the motion ([vxN], [vyN]: velocity in short sides
 * per second). The wobble squashes it along the pose's axis; its true centre never moves.
 */
private fun DrawScope.drawDiscBody(skin: DiscSkin, ci: Int, x: Float, y: Float, pose: DiscPose, vxN: Float, vyN: Float) {
    val r = skin.r
    val deg = pose.axis * RAD_TO_DEG
    val squash = 1f - kotlin.math.abs(pose.tilt)
    withTransform({
        translate(x, y)
        rotate(deg, Offset.Zero)
        scale(pose.scale * squash, pose.scale, Offset.Zero)
        rotate(-deg, Offset.Zero)
    }) {
        drawCircle(skin.base[ci], r, Offset.Zero, alpha = DiscFx.DISC_ALPHA)
        drawCircle(skin.inner, r, Offset.Zero)
        drawCircle(skin.colors[ci], r - skin.edgeInset, Offset.Zero, alpha = 0.95f, style = skin.edgeStroke)
        drawCircle(skin.rimLight, r - skin.rimInset, Offset.Zero, style = skin.rimStroke)
        val speed = hypot(vxN, vyN)
        val streak = min(1f, speed / DiscFx.GLINT_STREAK_SPEED)
        val shift = pose.tilt * DiscFx.GLINT_TILT_SHIFT * r
        var gx = DiscFx.GLINT_X * r + cos(pose.axis) * shift
        var gy = DiscFx.GLINT_Y * r + sin(pose.axis) * shift
        var angle = 0f
        if (speed > 1e-4f) {
            gx += vxN / speed * DiscFx.GLINT_LEAD * r * streak
            gy += vyN / speed * DiscFx.GLINT_LEAD * r * streak
            angle = kotlin.math.atan2(vyN, vxN) * RAD_TO_DEG
        }
        // Clip only when the glint could reach past the edge (tilting / streaking): clipping costs.
        if (hypot(gx, gy) + skin.glintR * (1f + DiscFx.GLINT_STREAK * streak) > 0.97f * r) {
            clipPath(skin.clip) { drawGlint(skin, gx, gy, angle, streak) }
        } else {
            drawGlint(skin, gx, gy, angle, streak)
        }
    }
}

private fun DrawScope.drawGlint(skin: DiscSkin, gx: Float, gy: Float, angle: Float, streak: Float) {
    withTransform({
        translate(gx, gy)
        rotate(angle, Offset.Zero)
        scale(1f + DiscFx.GLINT_STREAK * streak, 1f - 0.35f * streak, Offset.Zero)
    }) {
        drawCircle(skin.glint, skin.glintR, Offset.Zero)
    }
}

/**
 * Test hook for the readout long-press: off in every build the user runs (the shipped APK is a
 * debug build, so BuildConfig.DEBUG alone would let anyone skip the game). Only
 * `adb shell setprop debug.wmux.eggsolve 1` on a debuggable build turns it on ("1": drop the best
 * layout; "throw": flick the waiting disc upwards, for emulators whose injected swipes are too
 * sparse to give a release velocity). Read when the game opens.
 */
private fun testSolveHook(): String? {
    if (!BuildConfig.DEBUG) return null
    return try {
        val c = Class.forName("android.os.SystemProperties")
        val v = c.getMethod("get", String::class.java, String::class.java).invoke(null, "debug.wmux.eggsolve", "0") as String
        v.takeIf { it == "1" || it == "throw" }
    } catch (_: Throwable) {
        null
    }
}

/**
 * Test hook for screenshots of the fall / wobble: `adb shell setprop debug.wmux.eggslow 10` on a
 * debuggable build runs the game 10× slower (read when a round starts). 1 everywhere else.
 */
private fun debugTimeScale(): Float {
    if (!BuildConfig.DEBUG) return 1f
    return try {
        val c = Class.forName("android.os.SystemProperties")
        val v = c.getMethod("get", String::class.java, String::class.java).invoke(null, "debug.wmux.eggslow", "1") as String
        val k = v.toFloatOrNull() ?: 1f
        if (k in 1f..100f) 1f / k else 1f
    } catch (_: Throwable) {
        1f
    }
}
