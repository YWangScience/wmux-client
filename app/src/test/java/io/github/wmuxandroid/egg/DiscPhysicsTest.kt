package io.github.wmuxandroid.egg

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class DiscPhysicsTest {
    private val field = Bounds(0f, 0f, 1000f, 1800f)

    /** Seconds until a disc launched at [speed] px/s rests (simulated at 60 fps). */
    private fun stopTime(speed: Float): Float {
        val b = Body(500f, 1200f, 100f)
        DiscPhysics.launch(b, 0f, -speed, field)
        var t = 0f
        while (DiscPhysics.advance(b, 1f / 60f, field)) {
            t += 1f / 60f
            check(t < 10f)
        }
        return t
    }

    @Test fun flicksStopWithinAboutASecond() {
        for (v in listOf(800f, 1500f, 3000f, 5000f)) {
            val t = stopTime(v)
            assertTrue("v=$v stopped after $t s", t in 0.5f..1.5f)
        }
    }

    @Test fun staysInsideAfterBouncing() {
        val b = Body(500f, 900f, 100f)
        DiscPhysics.launch(b, 9000f, -7000f, field)
        while (DiscPhysics.advance(b, 1f / 60f, field)) Unit
        assertTrue(b.x - b.r >= field.left - 0.5f && b.x + b.r <= field.right + 0.5f)
        assertTrue(b.y - b.r >= field.top - 0.5f && b.y + b.r <= field.bottom + 0.5f)
    }

    @Test fun releasedHalfOffScreenEasesBackIn() {
        val b = Body(500f, 1780f, 100f)
        DiscPhysics.launch(b, 0f, 0f, field)
        while (DiscPhysics.advance(b, 1f / 60f, field)) Unit
        assertTrue(b.y + b.r <= field.bottom + 0.5f)
        assertFalse(DiscPhysics.advance(b, 1f / 60f, field))
    }
}
