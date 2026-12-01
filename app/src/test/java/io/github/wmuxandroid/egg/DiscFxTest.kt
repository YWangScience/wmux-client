package io.github.wmuxandroid.egg

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs

class DiscFxTest {
    private val p = DiscPose()

    @Test fun heldDiscFloats() {
        DiscFx.pose(p, true, -1f, -1f, 0f)
        assertEquals(1f, p.height, 0f)
        assertEquals(DiscFx.HELD_SCALE, p.scale, 1e-6f)
        assertEquals(0f, p.tilt, 0f)
        assertFalse(p.settled)
        DiscFx.pose(p, false, -1f, -1f, 0f)
        assertEquals(0f, p.height, 0f)
        assertEquals(1f, p.scale, 0f)
    }

    @Test fun fallIsAGravityEaseIn() {
        var last = 2f
        var t = 0f
        while (t < DiscFx.FALL_TIME) {
            DiscFx.pose(p, false, t, 0f, 0f)
            assertTrue(p.height < last && p.height >= 0f)
            assertTrue(p.scale in 1f..DiscFx.HELD_SCALE)
            assertEquals(0f, p.tilt, 0f) // no wobble before landing
            last = p.height
            t += 0.01f
        }
        // Slow at first, fast at the end (ease-in): the first half loses only a quarter of the height.
        DiscFx.pose(p, false, DiscFx.FALL_TIME / 2, 0f, 0f)
        assertEquals(0.75f, p.height, 1e-5f)
    }

    @Test fun impactUndershoots() {
        var min = 2f
        var t = 0f
        while (t < DiscFx.BOUNCE_TIME + 0.05f) {
            DiscFx.pose(p, false, DiscFx.FALL_TIME + t, -1f, 0f)
            assertEquals(0f, p.height, 0f)
            min = minOf(min, p.scale)
            t += 0.002f
        }
        assertEquals(DiscFx.BOUNCE_SCALE, min, 1e-3f)
        DiscFx.pose(p, false, DiscFx.FALL_TIME + DiscFx.BOUNCE_TIME + 0.01f, -1f, 0f)
        assertEquals(1f, p.scale, 0f)
    }

    @Test fun wobblesThreeToFiveTimesThenSettles() {
        val land = DiscFx.FALL_TIME
        var signChanges = 0
        var lastSign = 0
        var maxTilt = 0f
        var visibleAfter = 0f
        var t = 0f
        while (t < DiscFx.WOBBLE_TIME) {
            DiscFx.pose(p, false, land + t, 0.5f + t, 1f)
            assertFalse(p.settled)
            maxTilt = maxOf(maxTilt, abs(p.tilt))
            if (abs(p.tilt) > 0.004f) visibleAfter = t
            val s = if (p.tilt > 0f) 1 else if (p.tilt < 0f) -1 else 0
            if (s != 0 && lastSign != 0 && s != lastSign) signChanges++
            if (s != 0) lastSign = s
            t += 0.002f
        }
        assertTrue(maxTilt <= DiscFx.WOBBLE_TILT + 1e-6f && maxTilt > 0.8f * DiscFx.WOBBLE_TILT)
        // A full wobble is two sign changes.
        assertTrue("sign changes $signChanges", signChanges / 2 in 3..5)
        assertTrue("visible until $visibleAfter s", visibleAfter in 0.6f..1.2f)
        DiscFx.pose(p, false, land + DiscFx.WOBBLE_TIME + 0.01f, 5f, 1f)
        assertTrue(p.settled)
        assertEquals(0f, p.tilt, 0f)
    }

    @Test fun axisPrecesses() {
        DiscFx.pose(p, false, DiscFx.FALL_TIME + 0.1f, 1f, 0.5f)
        val a0 = p.axis
        DiscFx.pose(p, false, DiscFx.FALL_TIME + 0.3f, 1f, 0.5f)
        assertEquals(0.2f * DiscFx.WOBBLE_PRECESS, p.axis - a0, 1e-4f)
    }

    @Test fun slidingDiscWobblesOnlyAfterItStops() {
        // Landed long ago but still sliding: flat, not settled.
        DiscFx.pose(p, false, 3f, -1f, 0f)
        assertEquals(0f, p.tilt, 0f)
        assertFalse(p.settled)
        // Just stopped: the wobble starts from the top.
        DiscFx.pose(p, false, 3f, 0f, 0f)
        assertEquals(DiscFx.WOBBLE_TILT, p.tilt, 1e-6f)
        assertFalse(p.settled)
    }

    @Test fun placedDiscWobblesFromImpact() {
        // Placed (resting from the start): wobble age counts from landing, not from the release.
        DiscFx.pose(p, false, DiscFx.FALL_TIME, DiscFx.FALL_TIME, 0f)
        assertEquals(DiscFx.WOBBLE_TILT, p.tilt, 1e-6f)
    }
}
