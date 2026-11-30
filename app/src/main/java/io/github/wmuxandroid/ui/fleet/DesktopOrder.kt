package io.github.wmuxandroid.ui.fleet

import io.github.wmuxandroid.net.SessionRow
import io.github.wmuxandroid.net.WorkspaceRow
import io.github.wmuxandroid.net.WorkspacesReply

/**
 * The Fleet list's default grouping and order, mirroring the computer's sidebar: workspaces pinned
 * first, then in the desktop's manual order (`order`); a nested fan-out task right after its owner;
 * inside a workspace, panes in the desktop layout's order ([WorkspaceRow.sessionOrder]). Sessions no
 * workspace row lists (a daemon-only pane, or a poll where the two routes disagree) follow, grouped
 * as before. Without `/api/workspaces` data this is exactly [groupByWorkspace].
 *
 * The layout is the app's own (a flat list); only the content and its order follow the computer.
 * A local drag order ([applyOrder]) still wins over this when the user made one.
 */
fun groupForFleet(rows: List<SessionRow>, ws: WorkspacesReply?): List<WorkspaceGroup> {
    val workspaces = ws?.workspaces.orEmpty().filter { it.empty != true }
    if (workspaces.isEmpty()) return groupByWorkspace(rows)
    val byId = rows.associateBy { it.id }
    val used = HashSet<String>()
    val sorted = workspaces.sortedWith(
        compareBy<WorkspaceRow>({ if (it.pinned == true) 0 else 1 }, { it.order ?: Int.MAX_VALUE }),
    )
    val ids = sorted.mapTo(HashSet()) { it.id }
    val out = ArrayList<WorkspaceGroup>()

    fun add(w: WorkspaceRow, nested: Boolean) {
        val list = w.sessionOrder().mapNotNull { byId[it] }.filter { used.add(it.id) }
        if (list.isEmpty()) return
        val name = w.displayName.ifBlank { list.first().workspace?.takeIf { it.isNotBlank() } ?: "" }
        out += WorkspaceGroup(
            key = w.id,
            name = name.ifBlank { null },
            workspaceId = w.id,
            rows = list,
            pinned = w.pinned == true,
            color = w.color,
            nested = nested,
        )
    }

    for (w in sorted) {
        val isChild = w.nested == true && w.ownerWorkspaceId != null && w.ownerWorkspaceId in ids
        if (isChild) continue
        add(w, nested = false)
        sorted.filter { it.nested == true && it.ownerWorkspaceId == w.id }.forEach { add(it, nested = true) }
    }

    val rest = rows.filter { it.id !in used }
    for (g in groupByWorkspace(rest)) {
        val i = out.indexOfFirst { it.key == g.key }
        if (i >= 0) out[i] = out[i].copy(rows = out[i].rows + g.rows) else out += g
    }
    return out
}
