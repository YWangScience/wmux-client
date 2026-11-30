package io.github.wmuxandroid.ui.fleet

import io.github.wmuxandroid.net.SessionRow
import io.github.wmuxandroid.net.WorkspacePane
import io.github.wmuxandroid.net.WorkspaceRow
import io.github.wmuxandroid.net.WorkspacesReply
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Test

class DesktopOrderTest {
    private fun row(id: String, ws: String?, title: String? = null, pane: String? = null) =
        SessionRow(id = id, workspaceId = ws, workspace = ws?.uppercase(), surfaceTitle = title, paneName = pane)

    private fun layout(json: String): JsonObject = Json.parseToJsonElement(json).jsonObject

    @Test
    fun noWorkspacesFallsBackToGroupingBySessions() {
        val rows = listOf(row("a", "w1"), row("b", "w2"), row("c", "w1"))
        val g = groupForFleet(rows, null)
        assertEquals(listOf("w1", "w2"), g.map { it.key })
        assertEquals(listOf("a", "c"), g[0].rows.map { it.id })
    }

    @Test
    fun pinnedFirstThenDesktopOrder() {
        val rows = listOf(row("a", "w1"), row("b", "w2"), row("c", "w3"))
        val ws = WorkspacesReply(
            listOf(
                WorkspaceRow("w1", "One", listOf(WorkspacePane("a")), order = 2),
                WorkspaceRow("w2", "Two", listOf(WorkspacePane("b")), order = 0),
                WorkspaceRow("w3", "Three", listOf(WorkspacePane("c")), order = 5, pinned = true),
            ),
        )
        val g = groupForFleet(rows, ws)
        assertEquals(listOf("w3", "w2", "w1"), g.map { it.key })
        assertEquals(listOf("Three", "Two", "One"), g.map { it.name })
        assertEquals(true, g[0].pinned)
    }

    @Test
    fun layoutOrderBeatsPanesOrderAndUnplacedComesLast() {
        val rows = listOf(row("s1", "w1"), row("s2", "w1"), row("s3", "w1"), row("s4", "w1"))
        val w = WorkspaceRow(
            "w1", "W",
            panes = listOf(WorkspacePane("s1"), WorkspacePane("s2"), WorkspacePane("s3"), WorkspacePane("s4")),
            layout = layout(
                """{"root":{"kind":"split","direction":"horizontal","sizes":[50,50],"children":[
                     {"kind":"leaf","paneId":"p2","surfaces":[{"surfaceId":"t3","kind":"terminal","ptyId":"s3"},
                                                              {"surfaceId":"b","kind":"browser","title":"x"}]},
                     {"kind":"leaf","paneId":"p1","surfaces":[{"surfaceId":"t1","kind":"terminal","ptyId":"s1"}]}]},
                    "unplaced":["s4"]}""",
            ),
        )
        assertEquals(listOf("s3", "s1", "s4", "s2"), w.sessionOrder())
        assertEquals(listOf("s3", "s1", "s4", "s2"), groupForFleet(rows, WorkspacesReply(listOf(w)))[0].rows.map { it.id })
    }

    @Test
    fun nestedTaskFollowsOwnerAndPrefixIsDropped() {
        val rows = listOf(row("a", "own"), row("b", "other"), row("t", "task"))
        val ws = WorkspacesReply(
            listOf(
                WorkspaceRow("own", "Owner", listOf(WorkspacePane("a")), order = 0),
                WorkspaceRow("other", "Other", listOf(WorkspacePane("b")), order = 1),
                WorkspaceRow("task", "wtask: fix login", listOf(WorkspacePane("t")), order = 2, nested = true, ownerWorkspaceId = "own"),
            ),
        )
        val g = groupForFleet(rows, ws)
        assertEquals(listOf("own", "task", "other"), g.map { it.key })
        assertEquals("fix login", g[1].name)
        assertEquals(true, g[1].nested)
    }

    @Test
    fun sessionsNoWorkspaceListsAreKeptAtTheEnd() {
        val rows = listOf(row("a", "w1"), row("x", "w1"), row("y", null))
        val ws = WorkspacesReply(listOf(WorkspaceRow("w1", "W", listOf(WorkspacePane("a")))))
        val g = groupForFleet(rows, ws)
        assertEquals(listOf("w1", ""), g.map { it.key })
        assertEquals(listOf("a", "x"), g[0].rows.map { it.id })
        assertEquals(listOf("y"), g[1].rows.map { it.id })
    }

    @Test
    fun titleLeadsWithTheDesktopTabTitle() {
        assertEquals("✳ app review", row("a", "w", title = "✳ app review", pane = "w1-1").displayName)
        assertEquals("w1-1", row("a", "w", pane = "w1-1").displayName)
    }
}
