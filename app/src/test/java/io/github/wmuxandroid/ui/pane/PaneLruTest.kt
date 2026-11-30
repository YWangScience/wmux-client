package io.github.wmuxandroid.ui.pane

import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Test

class PaneLruTest {
    private class Item(val id: String) {
        var closed = false
        override fun toString() = id
    }

    private val evicted = ArrayList<String>()
    private val lru = PaneLru<String, Item>(3) { it.closed = true; evicted += it.id }

    private fun open(id: String) = lru.getOrPut(id) { Item(id) }

    @Test fun reusesOpenEntry() {
        val a = open("a")
        open("b")
        assertSame(a, open("a"))
        assertEquals(emptyList<String>(), evicted)
    }

    @Test fun evictsLeastRecentlyUsedBeyondCapacity() {
        open("a"); open("b"); open("c")
        open("a")          // a is now the most recent
        open("d")          // evicts b
        assertEquals(listOf("b"), evicted)
        assertEquals(listOf("c", "a", "d"), lru.keys)
    }

    @Test fun staleEntryIsReplaced() {
        val a = open("a")
        a.closed = true
        val again = lru.getOrPut("a", stale = { it.closed }) { Item("a") }
        assertEquals(listOf("a"), evicted)
        assert(again !== a)
    }

    @Test fun retainAllClosesVanished() {
        open("a"); open("b"); open("c")
        lru.retainAll { it != "b" }
        assertEquals(listOf("b"), evicted)
        assertEquals(2, lru.size)
    }

    @Test fun clearClosesEverything() {
        open("a"); open("b")
        lru.clear()
        assertEquals(listOf("a", "b"), evicted)
        assertEquals(0, lru.size)
    }
}
