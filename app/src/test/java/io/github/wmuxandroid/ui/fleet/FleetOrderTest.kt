package io.github.wmuxandroid.ui.fleet

import io.github.wmuxandroid.data.PaneOrder
import io.github.wmuxandroid.net.SessionRow
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class FleetOrderTest {
    private fun row(id: String, ws: String) = SessionRow(id = id, workspace = ws, workspaceId = ws)

    private fun ids(groups: List<WorkspaceGroup>) = groups.map { g -> g.key + ":" + g.rows.joinToString(",") { it.id } }

    private val server = groupByWorkspace(
        listOf(row("a1", "A"), row("b1", "B"), row("a2", "A"), row("a3", "A"), row("c1", "C")),
    )

    @Test
    fun emptyOrderKeepsServerOrder() {
        assertEquals(listOf("A:a1,a2,a3", "B:b1", "C:c1"), ids(applyOrder(server, PaneOrder())))
    }

    @Test
    fun knownOrderAppliesAndNewIdsGoToTheEndOfTheirGroup() {
        // a3 and group C are unknown (new); x9 / Z vanished from the daemon.
        val order = PaneOrder(groups = listOf("Z", "B", "A"), panes = listOf("x9", "a2", "a1", "b1"))
        assertEquals(listOf("B:b1", "A:a2,a1,a3", "C:c1"), ids(applyOrder(server, order)))
    }

    @Test
    fun savingPrunesVanishedIds() {
        val order = PaneOrder(groups = listOf("Z", "B", "A"), panes = listOf("x9", "a2", "a1", "b1"))
        val saved = applyOrder(server, order).toPaneOrder()
        assertEquals(listOf("B", "A", "C"), saved.groups)
        assertEquals(listOf("b1", "a2", "a1", "a3", "c1"), saved.panes)
        // Round trip is stable.
        assertEquals(ids(applyOrder(server, order)), ids(applyOrder(server, saved)))
    }

    @Test
    fun movePaneStaysWithinItsGroup() {
        assertEquals(listOf("A:a2,a3,a1", "B:b1", "C:c1"), ids(movePane(server, "a1", "a3")!!))
        assertEquals(listOf("A:a3,a1,a2", "B:b1", "C:c1"), ids(movePane(server, "a3", "a1")!!))
        assertNull(movePane(server, "a1", "b1"))
        assertNull(movePane(server, "a1", "a1"))
    }

    @Test
    fun moveGroups() {
        assertEquals(listOf("B:b1", "C:c1", "A:a1,a2,a3"), ids(moveGroup(server, "A", "C")!!))
        assertEquals(listOf("A:a1,a2,a3", "C:c1", "B:b1"), ids(moveGroupBy(server, "C", -1)!!))
        assertNull(moveGroupBy(server, "A", -1))
        assertNull(moveGroupBy(server, "C", 1))
    }

    @Test
    fun sanitizeName() {
        assertEquals("fix login bug", sanitizePaneName("  fix\nlogin\t\tbug \r"))
        assertEquals("", sanitizePaneName(" \n "))
        assertEquals(PANE_NAME_MAX, sanitizePaneName("x".repeat(200)).length)
        assertEquals("修复登录", sanitizePaneName("修复\u0007登录").replace(" ", ""))
    }

    @Test
    fun claudeDetection() {
        assertTrue(SessionRow(id = "1", agent = "claude", agentAlive = true).runsClaude())
        assertTrue(SessionRow(id = "1", lastDetectedAgent = "claude", agentAlive = true).runsClaude())
        assertFalse(SessionRow(id = "1", agent = "claude", agentAlive = false).runsClaude())
        assertFalse(SessionRow(id = "1", agent = "codex", agentAlive = true).runsClaude())
    }
}
