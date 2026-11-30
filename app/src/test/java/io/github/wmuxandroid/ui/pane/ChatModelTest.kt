package io.github.wmuxandroid.ui.pane

import io.github.wmuxandroid.net.ChatInfo
import io.github.wmuxandroid.net.TurnEvent
import io.github.wmuxandroid.net.TurnsPage
import io.github.wmuxandroid.net.WmuxHttp
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ChatModelTest {
    private fun ev(id: String, kind: String = "user_text", text: String? = "t$id") = TurnEvent(id = id, kind = kind, text = text)
    private fun page(mode: String?, vararg events: TurnEvent, cursor: String = "c", hasMore: Boolean = false, reset: Boolean = false) =
        TurnsPage(available = true, events = events.toList(), cursor = cursor, hasMore = hasMore, reset = reset, mode = mode)

    @Test fun parsesContractPage() {
        val body = """{"available":true,"mode":"snapshot","cursor":"abc","hasMore":true,"truncatedHead":false,
            "events":[{"id":"e1","kind":"user_text","text":"hi","pasted":true},
                      {"id":"e2","kind":"tool_use","toolUseId":"t1","name":"Bash","argSummary":"ls","input":{"n":0,"lines":1}},
                      {"id":"e3","kind":"tool_result","toolUseId":"t1","ok":true,"bytes":12},
                      {"id":"e4","kind":"meta","subtype":"pr_link","label":"https://x/pull/1","url":"https://x/pull/1","number":1},
                      {"id":"e5","kind":"future_kind","whatever":1}],
            "chat":{"binding":"terminal","agent":"claude","agentSessionId":"s","historyEpoch":"h1:x","capabilities":{"history":true}}}"""
        val p = WmuxHttp.json.decodeFromString(TurnsPage.serializer(), body)
        assertEquals(5, p.events.size)
        assertTrue(p.events[0].pasted)
        assertEquals("abc", p.cursor)
        assertEquals("h1:x", p.chat?.historyEpoch)
        val items = ChatItems.from(p.events)
        assertEquals(4, items.size) // tool_result folded into its call; unknown kind kept as meta
        val tool = items[1] as ChatItem.Tool
        assertEquals("Bash", tool.name)
        assertEquals(true, tool.ok)
        assertTrue(tool.done)
        assertTrue(items[3] is ChatItem.Meta)
    }

    @Test fun snapshotReplaces() {
        val b = TurnsMerge.apply(TurnsBuffer(listOf(ev("old"))), page("snapshot", ev("a"), ev("b"), cursor = "c1", hasMore = true), sentCursor = null)
        assertEquals(listOf("a", "b"), b.events.map { it.id })
        assertEquals("c1", b.cursor)
        assertTrue(b.hasMore)
    }

    @Test fun deltaUpsertsAndAppends() {
        val start = TurnsBuffer(listOf(ev("a"), ev("b", text = "partial")), cursor = "c1", hasMore = true)
        val b = TurnsMerge.apply(start, page("delta", ev("b", text = "full"), ev("c"), cursor = "c2"), sentCursor = "c1")
        assertEquals(listOf("a", "b", "c"), b.events.map { it.id })
        assertEquals("full", b.events[1].text)
        assertEquals("c2", b.cursor)
        assertTrue("delta keeps the head's hasMore", b.hasMore)
    }

    @Test fun olderPrependsUnknownIds() {
        val start = TurnsBuffer(listOf(ev("c"), ev("d")), cursor = "c1", hasMore = true)
        val b = TurnsMerge.apply(start, page("older", ev("a"), ev("b"), ev("c"), cursor = "c0", hasMore = false), sentCursor = "c1", older = true)
        assertEquals(listOf("a", "b", "c", "d"), b.events.map { it.id })
        assertFalse(b.hasMore)
        assertEquals("c0", b.cursor)
    }

    @Test fun resetReplaces() {
        val start = TurnsBuffer(listOf(ev("a")), cursor = "c1")
        val b = TurnsMerge.apply(start, page("snapshot", ev("x"), reset = true, cursor = "n"), sentCursor = "c1")
        assertEquals(listOf("x"), b.events.map { it.id })
    }

    @Test fun conversationChangeReplaces() {
        val start = TurnsBuffer(listOf(ev("a")), cursor = "c1", chat = ChatInfo(binding = "terminal", agentSessionId = "s1", historyEpoch = "h1:a"))
        val p = page("delta", ev("z")).copy(chat = ChatInfo(binding = "terminal", agentSessionId = "s2", historyEpoch = "h1:b"))
        assertEquals(listOf("z"), TurnsMerge.apply(start, p, sentCursor = "c1").events.map { it.id })
    }

    @Test fun unavailableWithResetDropsRowsAndCursor() {
        val start = TurnsBuffer(listOf(ev("a")), cursor = "c1")
        val b = TurnsMerge.apply(start, TurnsPage(available = false, reason = "no-hook", reset = true), sentCursor = "c1")
        assertTrue(b.events.isEmpty())
        assertEquals(null, b.cursor)
    }

    @Test fun budgetDroppedAddsSeam() {
        val b = TurnsMerge.apply(TurnsBuffer(), page("snapshot", ev("a")).copy(budgetDropped = true), sentCursor = null)
        assertEquals(TurnsMerge.KIND_OMITTED, b.events.last().kind)
        assertTrue(ChatItems.from(b.events).last() is ChatItem.Omitted)
    }

    @Test fun repeatedPrLinksFold() {
        val pr = TurnEvent(id = "p1", kind = "meta", subtype = "pr_link", label = "u", url = "https://x/pull/1")
        val items = ChatItems.from(listOf(pr, pr.copy(id = "p2")))
        assertEquals(1, items.size)
    }

    @Test fun unmatchedResultAndRunningCall() {
        val items = ChatItems.from(listOf(
            TurnEvent(id = "u", kind = "tool_use", toolUseId = "t9", name = "Read", argSummary = "a.kt"),
            TurnEvent(id = "r", kind = "tool_result", toolUseId = "other", ok = false),
        ))
        val call = items[0] as ChatItem.Tool
        assertFalse(call.done)
        val orphan = items[1] as ChatItem.Tool
        assertEquals(false, orphan.ok)
    }

    @Test fun segmentsSplitCodeFences() {
        val s = ChatItems.segments("Intro **bold**\n\n```kotlin\nval x = 1\n  y()\n```\nAfter")
        assertEquals(3, s.size)
        assertEquals(Segment.Text("Intro **bold**"), s[0])
        assertEquals(Segment.Code("kotlin", "val x = 1\n  y()"), s[1])
        assertEquals(Segment.Text("After"), s[2])
    }

    @Test fun unclosedFenceRunsToEnd() {
        val s = ChatItems.segments("Look:\n```\nstill typing")
        assertEquals(Segment.Code(null, "still typing"), s.last())
    }
}
