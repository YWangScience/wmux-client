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
     * The optimal way to cover a circle of radius [targetR] with three equal discs: centres at the
     * midpoints of the sides of the inscribed equilateral triangle (distance R/2), each of radius [r]
     * (√3/2·R is the minimum). Used by tests and by the debug-only "solve" hook.
     */
    fun optimalThree(targetR: Double, r: Double, rotation: Double = PI / 2): List<Disc> =
        (0 until 3).map { i ->
            val a = rotation + i * 2 * PI / 3
            Disc(targetR / 2 * cos(a), targetR / 2 * sin(a), r)
        }
}
