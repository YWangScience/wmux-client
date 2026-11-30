package io.github.wmuxandroid.net

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull

/**
 * `GET /api/workspaces` — the daemon's live-pane roster per workspace, plus (while the desktop app
 * is attached, `fleetSidebar`) the desktop sidebar's own view: manual workspace order, pinned,
 * colour, and each workspace's split layout. Contract: "Desktop sidebar fields (phone Fleet)" and
 * "Workspace layout tree". Every desktop field is optional — absent means "the desktop did not say".
 */
@Serializable
data class WorkspacesReply(
    val workspaces: List<WorkspaceRow> = emptyList(),
    /** The workspace the desktop is showing, when it is one of the listed rows. */
    val activeWorkspaceId: String? = null,
)

@Serializable
data class WorkspaceRow(
    val id: String,
    val name: String = "",
    val panes: List<WorkspacePane> = emptyList(),
    /** Position in the desktop's manual list (0-based). Sort by it to mirror the sidebar. */
    val order: Int? = null,
    val pinned: Boolean? = null,
    /** Colour tag id (`red`, `blue`, …); unknown ids are treated as untagged. */
    val color: String? = null,
    val gitBranch: String? = null,
    /** A sidebar workspace with no live pane (nothing to open). */
    val empty: Boolean? = null,
    /** Fan-out task drawn indented under [ownerWorkspaceId] (the only nesting signal). */
    val nested: Boolean? = null,
    val ownerWorkspaceId: String? = null,
    /** Desktop split layout; see [sessionOrder]. Kept raw: only the leaf order is needed. */
    val layout: JsonObject? = null,
) {
    /** Name as the desktop shows it (fan-out task workspaces drop their stored `wtask: ` prefix). */
    val displayName: String
        get() = name.removePrefix("wtask: ").trim()

    /**
     * Session ids in the desktop sidebar's order: the layout's leaf panes depth-first (left→right /
     * top→bottom), each pane's terminal tabs in tab order, then `unplaced` (stashed) sessions, then
     * any `panes[]` entry the tree did not mention. Without a layout: `panes[]` order.
     */
    fun sessionOrder(): List<String> {
        val out = LinkedHashSet<String>()
        layout?.let { lay ->
            lay["root"]?.let { collectLeaves(it, out) }
            (lay["unplaced"] as? JsonArray)?.forEach { e -> (e as? JsonPrimitive)?.contentOrNull?.let(out::add) }
        }
        panes.forEach { out += it.sessionId }
        return out.toList()
    }

    private fun collectLeaves(node: JsonElement, out: MutableSet<String>, depth: Int = 0) {
        if (depth > 32) return
        val o = node as? JsonObject ?: return
        when ((o["kind"] as? JsonPrimitive)?.contentOrNull) {
            "split" -> (o["children"] as? JsonArray)?.forEach { collectLeaves(it, out, depth + 1) }
            "leaf" -> (o["surfaces"] as? JsonArray)?.forEach { s ->
                ((s as? JsonObject)?.get("ptyId") as? JsonPrimitive)?.contentOrNull?.let(out::add)
            }
        }
    }
}

@Serializable
data class WorkspacePane(
    val sessionId: String,
    val paneId: String? = null,
    val paneName: String? = null,
    val surfaceTitle: String? = null,
)
