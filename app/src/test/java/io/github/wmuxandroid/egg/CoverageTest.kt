package io.github.wmuxandroid.egg

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.acos
import kotlin.math.sqrt

class CoverageTest {
    private val r = 100.0

    @Test fun noDiscsIsZero() {
        assertEquals(0.0, Coverage.percent(r, emptyList()), 0.0)
    }

    @Test fun hugeCentredDiscIsFull() {
        assertEquals(100.0, Coverage.percent(r, listOf(Disc(0.0, 0.0, 2 * r))), 1e-9)
        // Off-centre but still containing the whole target.
        assertEquals(100.0, Coverage.percent(r, listOf(Disc(30.0, -40.0, 2 * r))), 1e-9)
    }

    @Test fun centredDiscOf089RIs7921() {
        assertEquals(79.21, Coverage.percent(r, listOf(Disc(0.0, 0.0, 0.89 * r))), 1e-6)
    }

    @Test fun optimalThreeDiscsCoverEverything() {
        val discs = Coverage.optimalThree(r, sqrt(3.0) / 2 * r + 1e-6)
        assertTrue(Coverage.percent(r, discs) >= 99.99)
        assertTrue(Coverage.isPerfect(Coverage.percent(r, discs)))
        // The game's r = 0.89 R has real slack.
        assertEquals(100.0, Coverage.percent(r, Coverage.optimalThree(r, 0.89 * r)), 1e-9)
    }

    @Test fun threeDiscsJustTooSmallMissSomething() {
        val discs = Coverage.optimalThree(r, 0.84 * r)
        val p = Coverage.percent(r, discs)
        assertTrue("got $p", p < 99.9)
        assertFalse(Coverage.isPerfect(p))
    }

    @Test fun offCentreDiscMatchesLensArea() {
        // Disc of radius r at distance d: lens area with the target, closed form.
        val rr = 0.89 * r
        val d = 60.0
        val lens = rr * rr * acos((d * d + rr * rr - r * r) / (2 * d * rr)) +
            r * r * acos((d * d + r * r - rr * rr) / (2 * d * r)) -
            0.5 * sqrt((-d + rr + r) * (d + rr - r) * (d - rr + r) * (d + rr + r))
        val expected = lens / (PI * r * r) * 100
        val got = Coverage.percent(r, listOf(Disc(d, 0.0, rr)), angles = 8192)
        assertTrue("got $got expected $expected", abs(got - expected) < 0.01)
    }

    @Test fun overlapIsNotCountedTwice() {
        val one = Coverage.percent(r, listOf(Disc(20.0, 10.0, 50.0)))
        val twice = Coverage.percent(r, listOf(Disc(20.0, 10.0, 50.0), Disc(20.0, 10.0, 50.0)))
        assertEquals(one, twice, 1e-9)
        assertEquals(25.0, one, 0.01)
    }

    @Test fun discOutsideTargetCoversNothing() {
        assertEquals(0.0, Coverage.percent(r, listOf(Disc(300.0, 0.0, 89.0))), 0.0)
    }

    @Test fun displayRoundsUpToNextTenth() {
        assertEquals(100.0, Coverage.displayPercent(99.91), 1e-12)
        assertEquals(42.1, Coverage.displayPercent(42.01), 1e-12)
        assertEquals(42.0, Coverage.displayPercent(42.0), 1e-12)
        assertEquals(42.0, Coverage.displayPercent(41.95), 1e-12)
        assertEquals(0.0, Coverage.displayPercent(0.0), 1e-12)
        // Never negative zero (would format as "-0.0").
        assertTrue(1.0 / Coverage.displayPercent(0.0) > 0)
        assertEquals(0.1, Coverage.displayPercent(0.0001), 1e-12)
        assertEquals(100.0, Coverage.displayPercent(100.0), 1e-12)
        // Floating-point noise just above an exact tenth does not bump it.
        assertEquals(42.0, Coverage.displayPercent(42.0 + 1e-12), 1e-12)
        assertTrue(Coverage.isPerfect(99.91))
        assertFalse(Coverage.isPerfect(99.9))
    }
}
