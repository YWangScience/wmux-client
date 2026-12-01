package io.github.wmuxandroid.egg

import kotlin.math.exp
import kotlin.math.hypot
import kotlin.math.min

/** A thrown disc in screen pixels (pure Kotlin so the feel can be unit-tested). */
class Body(var x: Float, var y: Float, var r: Float) {
    var vx = 0f
    var vy = 0f
    var resting = true
    val speed: Float get() = hypot(vx, vy)

    // Look only (see DiscFx): seconds since release (< 0 while in the hand), seconds since the
    // slide stopped (< 0 while sliding), and the initial wobble axis.
    var releaseAge = -1f
    var restAge = -1f
    var seed = 0f
}

/** Play-field bounds the discs bounce off (their edge, not their centre). */
data class Bounds(val left: Float, val top: Float, val right: Float, val bottom: Float) {
    val shortSide: Float get() = min(right - left, bottom - top)
}

/**
 * Slide physics for a released disc:
 * - exponential friction ([FRICTION] per second) plus a small constant drag ([DRAG] × short side per
 *   second²) so a slide ends crisply instead of creeping: a typical flick stops in ~0.6–1.2 s;
 * - a launch speed cap of [MAX_SPEED] × short side per second (≈ one field of travel at most);
 * - soft edges: crossing a field edge reflects the outward velocity with [RESTITUTION] and eases the
 *   disc back inside at [SOFTNESS] per second (no hard snap);
 * - the disc rests when slower than [STOP_SPEED] × short side per second and fully inside.
 */
object DiscPhysics {
    const val FRICTION = 4.2f
    const val DRAG = 0.25f
    const val MAX_SPEED = 5.0f
    const val RESTITUTION = 0.45f
    const val SOFTNESS = 14f
    const val STOP_SPEED = 0.02f

    /** Fixed sub-step for stable integration whatever the display refresh rate. */
    const val STEP = 1f / 240f

    fun launch(b: Body, vx: Float, vy: Float, bounds: Bounds) {
        val cap = MAX_SPEED * bounds.shortSide
        val s = hypot(vx, vy)
        val k = if (s > cap && s > 0f) cap / s else 1f
        b.vx = vx * k
        b.vy = vy * k
        b.resting = false
    }

    /** Advance [b] by [dt] seconds (internally sub-stepped). Returns true while it still moves. */
    fun advance(b: Body, dt: Float, bounds: Bounds): Boolean {
        if (b.resting) return false
        var left = dt.coerceAtMost(0.1f)
        while (left > 0f && !b.resting) {
            val h = min(STEP, left)
            step(b, h, bounds)
            left -= h
        }
        return !b.resting
    }

    private fun step(b: Body, h: Float, bounds: Bounds) {
        val short = bounds.shortSide
        // Friction: exponential decay, then a constant drag opposite to the motion.
        val decay = exp(-FRICTION * h)
        b.vx *= decay
        b.vy *= decay
        val s = b.speed
        if (s > 0f) {
            val drop = DRAG * short * h
            val k = if (s > drop) (s - drop) / s else 0f
            b.vx *= k
            b.vy *= k
        }
        b.x += b.vx * h
        b.y += b.vy * h

        // Soft edges.
        val ease = min(1f, SOFTNESS * h)
        var outside = false
        val penL = bounds.left - (b.x - b.r)
        val penR = (b.x + b.r) - bounds.right
        val penT = bounds.top - (b.y - b.r)
        val penB = (b.y + b.r) - bounds.bottom
        if (penL > 0f) { if (b.vx < 0f) b.vx = -b.vx * RESTITUTION; b.x += penL * ease; outside = true }
        if (penR > 0f) { if (b.vx > 0f) b.vx = -b.vx * RESTITUTION; b.x -= penR * ease; outside = true }
        if (penT > 0f) { if (b.vy < 0f) b.vy = -b.vy * RESTITUTION; b.y += penT * ease; outside = true }
        if (penB > 0f) { if (b.vy > 0f) b.vy = -b.vy * RESTITUTION; b.y -= penB * ease; outside = true }
        // Inside (within half a pixel) and slow: rest.
        val slack = 0.5f
        if (b.speed < STOP_SPEED * short && (!outside || maxOf(penL, penR, penT, penB) < slack)) {
            b.vx = 0f
            b.vy = 0f
            b.resting = true
        }
    }
}
