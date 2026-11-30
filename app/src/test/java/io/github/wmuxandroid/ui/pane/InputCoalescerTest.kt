package io.github.wmuxandroid.ui.pane

import io.github.wmuxandroid.net.InputReceipt
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class InputCoalescerTest {
    private fun q(vararg s: String) = ArrayDeque(s.map { it.toByteArray() })
    private fun drain(queue: ArrayDeque<ByteArray>, max: Int = InputCoalescer.MAX_BODY_BYTES): List<String> {
        val out = ArrayList<String>()
        while (true) out += String(InputCoalescer.takeBatch(queue, max) ?: break)
        return out
    }

    @Test fun emptyQueueGivesNothing() = assertNull(InputCoalescer.takeBatch(ArrayDeque()))

    @Test fun mergesInOrder() = assertEquals(listOf("hello world"), drain(q("hel", "lo", " ", "world")))

    @Test fun singleChunkUnchanged() {
        val only = "x".toByteArray()
        val queue = ArrayDeque(listOf(only))
        assertTrue(InputCoalescer.takeBatch(queue) === only)
        assertTrue(queue.isEmpty())
    }

    @Test fun loneEscAndCtrlCGoAlone() {
        assertEquals(listOf("ab", "\u001b", "cd", "\u0003", "e"), drain(q("a", "b", "\u001b", "c", "d", "\u0003", "e")))
    }

    @Test fun escapeSequencesStillMerge() {
        // An arrow key is "\u001b[A": not a lone Esc, so it joins the burst.
        assertEquals(listOf("x\u001b[A\u001b[B"), drain(q("x", "\u001b[A", "\u001b[B")))
    }

    @Test fun respectsSizeCap() {
        assertEquals(listOf("aaab", "bbcc", "dddddd"), drain(q("aaa", "b", "bb", "cc", "dddddd"), max = 4))
    }

    @Test fun receiptIdShape() {
        val r = InputReceipt.mint("inc-1", nowMs = 1_700_000_000_000L)
        assertTrue(r.requestId.matches(Regex("""\d{13}\.[0-9a-f-]{36}""")))
        assertTrue(r.requestId.length <= 64)
        assertEquals("inc-1", r.incarnation)
    }
}
