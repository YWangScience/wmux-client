package io.github.wmuxandroid.ui

import kotlinx.coroutines.flow.MutableStateFlow

/** "Show this computer (and pane)" — from a tapped notification. */
data class OpenPaneRequest(val computerId: String, val sessionId: String?)

/**
 * Process-wide hand-off from [io.github.wmuxandroid.MainActivity] (notification intents) to the
 * navigation ([AppRoot] opens the computer) and the computer's Fleet (selects the pane, consumes).
 */
object OpenRequests {
    val pending = MutableStateFlow<OpenPaneRequest?>(null)
}
