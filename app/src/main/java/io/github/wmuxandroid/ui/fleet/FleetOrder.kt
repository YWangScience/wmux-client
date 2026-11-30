package io.github.wmuxandroid.ui.fleet

import io.github.wmuxandroid.data.PaneOrder
import io.github.wmuxandroid.net.SessionRow

// Pure helpers for the local Fleet order and pane aliases (no Android types; unit-tested).

/**
 * Sorts [groups] (and the rows inside each) by the saved [order]. Groups / panes the order does
 * not know keep their server order and go after the known ones; unknown ids in [order] are ignored.
 */
fun applyOrder(groups: List<WorkspaceGroup>, order: PaneOrder): List<WorkspaceGroup> {
    if (order.groups.isEmpty() && order.panes.isEmpty()) return groups
    val gIdx = HashMap<String, Int>().apply { order.groups.forEachIndexed { i, k -> putIfAbsent(k, i) } }
    val pIdx = HashMap<String, Int>().apply { order.panes.forEachIndexed { i, k -> putIfAbsent(k, i) } }
    return groups.withIndex()
        .sortedWith(compareBy({ gIdx[it.value.key] ?: Int.MAX_VALUE }, { it.index }))
        .map { (_, g) ->
            g.copy(
                rows = g.rows.withIndex()
                    .sortedWith(compareBy({ pIdx[it.value.id] ?: Int.MAX_VALUE }, { it.index }))
                    .map { it.value },
            )
        }
}

/** The order exactly as displayed — saving this also prunes ids that no longer exist. */
fun List<WorkspaceGroup>.toPaneOrder(): PaneOrder =
    PaneOrder(groups = map { it.key }, panes = flatMap { g -> g.rows.map { it.id } })

/** Moves pane [fromId] to the slot of [toId]; null unless both are in the same group. */
fun movePane(groups: List<WorkspaceGroup>, fromId: String, toId: String): List<WorkspaceGroup>? {
    val gi = groups.indexOfFirst { g -> g.rows.any { it.id == fromId } }
    if (gi < 0) return null
    val rows = groups[gi].rows
    val from = rows.indexOfFirst { it.id == fromId }
    val to = rows.indexOfFirst { it.id == toId }
    if (to < 0 || from == to) return null
    val moved = rows.toMutableList().apply { add(to, removeAt(from)) }
    return groups.toMutableList().apply { this[gi] = groups[gi].copy(rows = moved) }
}

/** Moves group [fromKey] to the slot of group [toKey]; null if either is missing. */
fun moveGroup(groups: List<WorkspaceGroup>, fromKey: String, toKey: String): List<WorkspaceGroup>? {
    val from = groups.indexOfFirst { it.key == fromKey }
    val to = groups.indexOfFirst { it.key == toKey }
    if (from < 0 || to < 0 || from == to) return null
    return groups.toMutableList().apply { add(to, removeAt(from)) }
}

/** Moves group [key] up (delta < 0) or down (delta > 0) by one; null at either end. */
fun moveGroupBy(groups: List<WorkspaceGroup>, key: String, delta: Int): List<WorkspaceGroup>? {
    val from = groups.indexOfFirst { it.key == key }
    if (from < 0) return null
    val to = from + delta.coerceIn(-1, 1)
    if (to !in groups.indices || to == from) return null
    return moveGroup(groups, key, groups[to].key)
}

const val PANE_NAME_MAX = 64

/** One line, no control characters, collapsed whitespace, trimmed, at most [PANE_NAME_MAX] chars. */
fun sanitizePaneName(raw: String): String {
    val flat = buildString(raw.length) {
        raw.forEach { c -> append(if (c.isISOControl() || c == ' ' || c == ' ') ' ' else c) }
    }
    var s = flat.replace(Regex("\\s+"), " ").trim()
    if (s.length > PANE_NAME_MAX) {
        s = s.take(PANE_NAME_MAX)
        if (s.last().isHighSurrogate()) s = s.dropLast(1)
        s = s.trimEnd()
    }
    return s
}

/** A live Claude Code session runs in this pane (so `/rename` reaches Claude, not a shell). */
fun SessionRow.runsClaude(): Boolean =
    agentAlive == true && listOf(agent, lastDetectedAgent).any { it.equals("claude", ignoreCase = true) }
