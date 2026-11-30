package io.github.wmuxandroid.data

import kotlinx.serialization.Serializable

/**
 * The user's local ordering of one computer's Fleet list (the daemon has no reorder API).
 * [groups] are workspace group keys (`workspaceId ?: workspace ?: ""`), [panes] are session ids
 * (stable per the contract). Anything not listed goes after the listed ones, in server order;
 * ids that no longer exist are dropped the next time the order is saved.
 */
@Serializable
data class PaneOrder(
    val groups: List<String> = emptyList(),
    val panes: List<String> = emptyList(),
)
