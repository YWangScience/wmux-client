package io.github.wmuxandroid.egg

import kotlin.math.PI
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt

/** A disc in the target's frame: centre ([x], [y]) relative to the target centre, radius [r]. */
data class Disc(val x: Double, val y: Double, val r: Double)

/**
 * "Cover the circle" maths (pure Kotlin, no Android): how much of a target circle the union of some
 * discs covers, and how that is shown to the player.
 */
object Coverage {
    /**
     * The game's disc radius relative to the target's. Three discs need at least ≈ 0.845 R to be
     * able to reach the shown 100.0 % (≥ 99.9 % exactly, see [displayPercent]); at 0.846 R the best
     * symmetric layout covers ≈ 99.913 %, so a perfect score needs every disc within ~0.5 % of
     * R of its ideal spot (√3/2 ≈ 0.866 R would be needed to cover the circle completely).
     */
    const val DISC_RATIO = 0.846

    /** Angles sampled around the target centre (the spec asks for at least 2048). */
    const val DEFAULT_ANGLES = 2048

    /**
     * Fraction (0…1) of the target circle of radius [targetR] (centred at the origin) covered by the
     * union of [discs]. Exact along each ray, integrated over [angles] rays in polar coordinates:
     * every ray from the centre meets each disc in one chord interval [a, b]; the union of those
     * intervals, clipped to [0, R], contributes ∫ρ dρ = Σ (b² − a²) / 2, and
     * area = Σ_θ Δθ · Σ (b² − a²) / 2 (midpoint rule in θ).
     */
    fun fraction(targetR: Double, discs: List<Disc>, angles: Int = DEFAULT_ANGLES): Double {
        if (targetR <= 0.0 || discs.isEmpty() || angles <= 0) return 0.0
        val n = discs.size
        val lo = DoubleArray(n)
        val hi = DoubleArray(n)
        val order = arrayOfNulls<Int>(n)
        val dTheta = 2 * PI / angles
        var integral = 0.0
        for (k in 0 until angles) {
            val theta = (k + 0.5) * dTheta
            val ux = cos(theta)
            val uy = sin(theta)
            // Chord of the ray p(ρ) = ρ·u (ρ ≥ 0) through each disc: |ρu − c|² ≤ r².
            var m = 0
            for (d in discs) {
                val proj = d.x * ux + d.y * uy
                val dist2 = d.x * d.x + d.y * d.y
                val disc = proj * proj - (dist2 - d.r * d.r)
                if (disc < 0) continue
                val s = sqrt(disc)
                val a = max(0.0, proj - s)
                val b = min(targetR, proj + s)
                if (b <= a) continue
                lo[m] = a
                hi[m] = b
                m++
            }
            if (m == 0) continue
            // Sort the (few) intervals by start, then merge.
            for (i in 0 until m) order[i] = i
            for (i in 1 until m) {
                val cur = order[i]!!
                var j = i - 1
                while (j >= 0 && lo[order[j]!!] > lo[cur]) {
                    order[j + 1] = order[j]; j--
                }
                order[j + 1] = cur
            }
            var sum = 0.0
            var curA = lo[order[0]!!]
            var curB = hi[order[0]!!]
            for (i in 1 until m) {
                val idx = order[i]!!
                if (lo[idx] <= curB) {
                    if (hi[idx] > curB) curB = hi[idx]
                } else {
                    sum += (curB * curB - curA * curA) / 2
                    curA = lo[idx]; curB = hi[idx]
                }
            }
            sum += (curB * curB - curA * curA) / 2
            integral += sum
        }
        val area = integral * dTheta
        return (area / (PI * targetR * targetR)).coerceIn(0.0, 1.0)
    }

    /** Coverage in percent (0…100). */
    fun percent(targetR: Double, discs: List<Disc>, angles: Int = DEFAULT_ANGLES): Double =
        fraction(targetR, discs, angles) * 100.0

    /**
     * The shown value: one decimal, always rounded **up** to the next 0.1 % (99.91 → 100.0,
     * 42.01 → 42.1), with a tiny epsilon so an exact 42.0 stays 42.0 despite floating-point noise.
     */
    fun displayPercent(percent: Double): Double =
        // "+ 0.0" turns ceil's −0.0 (for 0 %) into +0.0 so it never shows as "-0.0".
        (ceil((percent - 1e-9) * 10.0) / 10.0).coerceIn(0.0, 100.0) + 0.0

    /** True when the shown value reads 100.0 %: the unlock condition. */
    fun isPerfect(percent: Double): Boolean = displayPercent(percent) >= 100.0

    /**
     * The best symmetric way to cover a circle of radius [targetR] with three equal discs of radius
     * [r]: centres 120° apart at [distance] from the target centre. For r ≥ √3/2·R the classic
     * layout (distance R/2, the midpoints of the inscribed triangle's sides) covers everything; for
     * the game's smaller discs the best distance is found by [bestDistanceRatio] (≈ 0.511 R for
     * r = 0.846 R). Used by tests and by the debug-only "solve" hook.
     */
    fun optimalThree(
        targetR: Double,
        r: Double,
        rotation: Double = PI / 2,
        distance: Double = targetR * bestDistanceRatio(r / targetR),
    ): List<Disc> =
        (0 until 3).map { i ->
            val a = rotation + i * 2 * PI / 3
            Disc(distance * cos(a), distance * sin(a), r)
        }

    /**
     * The centre distance (in units of R) that maximises the coverage of the symmetric 3-disc
     * layout with discs of radius [ratio]·R: a golden-section search over [0.3, 0.7] using [percent].
     */
    fun bestDistanceRatio(ratio: Double): Double {
        fun f(d: Double) = percent(1.0, threeAt(d, ratio))
        val g = (sqrt(5.0) - 1) / 2
        var lo = 0.3
        var hi = 0.7
        var a = hi - g * (hi - lo)
        var b = lo + g * (hi - lo)
        var fa = f(a)
        var fb = f(b)
        repeat(40) {
            if (fa < fb) {
                lo = a; a = b; fa = fb; b = lo + g * (hi - lo); fb = f(b)
            } else {
                hi = b; b = a; fb = fa; a = hi - g * (hi - lo); fa = f(a)
            }
        }
        return (lo + hi) / 2
    }

    private fun threeAt(d: Double, r: Double): List<Disc> =
        (0 until 3).map { i ->
            val a = PI / 2 + i * 2 * PI / 3
            Disc(d * cos(a), d * sin(a), r)
        }
}

/** A disc's look at one instant (purely cosmetic: coverage always uses the true centre and radius). */
class DiscPose {
    /** 0 = on the board, 1 = held above it. */
    var height = 0f
    /** Drawn size relative to the true radius (held discs float larger, impact undershoots). */
    var scale = 1f
    /** Signed tilt while settling: the disc is squashed by |tilt| along [axis]; the sign says which side dips. */
    var tilt = 0f
    /** Tilt axis direction in radians (precesses while the disc wobbles). */
    var axis = 0f
    /** Released, landed, stopped and done wobbling: only then is the round scored. */
    var settled = false
}

/**
 * "Cover the circle" look and feel, shared constants (same values in the Mac app's
 * WmuxCore/Egg/Coverage.swift `DiscFx`). Lengths are fractions of the disc radius r, times in seconds.
 *
 * A held disc floats above the board ([HELD_SCALE], wide faint shadow). On release it falls for
 * [FALL_TIME] (gravity ease-in, height = 1 − u²), lands with a small undershoot to [BOUNCE_SCALE]
 * over [BOUNCE_TIME], and once it has stopped sliding it wobbles like a settling coin: a damped tilt
 * oscillation at [WOBBLE_FREQ] Hz decaying at [WOBBLE_DECAY]/s and faded out over [WOBBLE_TIME],
 * drawn as a squash along an axis that precesses at [WOBBLE_PRECESS] rad/s.
 */
object DiscFx {
    const val DISC_ALPHA = 0.55f
    const val HELD_SCALE = 1.08f
    const val FALL_TIME = 0.26f
    const val BOUNCE_TIME = 0.16f
    const val BOUNCE_SCALE = 0.97f
    const val WOBBLE_TIME = 1.0f
    const val WOBBLE_FREQ = 4.0f
    const val WOBBLE_TILT = 0.09f
    const val WOBBLE_DECAY = 2.2f
    const val WOBBLE_PRECESS = 7.5f

    /** Light comes from the top left (unit vector towards the light, y down). */
    const val LIGHT_X = -0.6f
    const val LIGHT_Y = -0.8f

    /** Drop shadow: offset away from the light, blur and strength, on the board → held. */
    const val SHADOW_REST_OFFSET = 0.04f
    const val SHADOW_HELD_OFFSET = 0.20f
    const val SHADOW_REST_BLUR = 0.10f
    const val SHADOW_HELD_BLUR = 0.42f
    const val SHADOW_HELD_ALPHA = 0.45f
    /** How far the shadow follows the tilt (× tilt × r). */
    const val SHADOW_TILT_SHIFT = 0.6f

    /** Specular glint: rest position (towards the light), radius, shift with tilt, streak with speed. */
    const val GLINT_X = -0.36f
    const val GLINT_Y = -0.42f
    const val GLINT_R = 0.34f
    const val GLINT_TILT_SHIFT = 2.2f
    /** Glint elongation at full streak; full streak at [GLINT_STREAK_SPEED] × short side per second. */
    const val GLINT_STREAK = 0.9f
    const val GLINT_STREAK_SPEED = 2.0f
    /** How far a moving glint leans into the motion (× r at full streak). */
    const val GLINT_LEAD = 0.12f

    /**
     * The pose of a disc. [held]: being dragged (only while [releaseAge] < 0). [releaseAge]: seconds
     * since it left the hand (< 0 while still in the hand). [restAge]: seconds since its slide
     * stopped (< 0 while sliding). [seed]: initial tilt axis (radians), random per throw.
     */
    fun pose(out: DiscPose, held: Boolean, releaseAge: Float, restAge: Float, seed: Float): DiscPose {
        out.tilt = 0f
        out.axis = seed
        out.settled = false
        if (releaseAge < 0f) {
            out.height = if (held) 1f else 0f
            out.scale = 1f + (HELD_SCALE - 1f) * out.height
            return out
        }
        if (releaseAge < FALL_TIME) {
            val u = releaseAge / FALL_TIME
            out.height = 1f - u * u
            out.scale = 1f + (HELD_SCALE - 1f) * out.height
            return out
        }
        out.height = 0f
        val impact = releaseAge - FALL_TIME
        out.scale = if (impact < BOUNCE_TIME) {
            1f - (1f - BOUNCE_SCALE) * kotlin.math.sin(PI.toFloat() * impact / BOUNCE_TIME)
        } else {
            1f
        }
        if (restAge < 0f) return out
        val w = min(impact, restAge)
        if (w >= WOBBLE_TIME) {
            out.axis = seed + WOBBLE_PRECESS * WOBBLE_TIME
            out.settled = impact >= BOUNCE_TIME
            return out
        }
        val f = w / WOBBLE_TIME
        val env = kotlin.math.exp(-WOBBLE_DECAY * w) * (1f - f * f * f * f)
        out.tilt = WOBBLE_TILT * env * kotlin.math.cos(2f * PI.toFloat() * WOBBLE_FREQ * w)
        out.axis = seed + WOBBLE_PRECESS * w
        return out
    }
}
