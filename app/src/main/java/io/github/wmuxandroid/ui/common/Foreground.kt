package io.github.wmuxandroid.ui.common

import androidx.lifecycle.Lifecycle
import androidx.lifecycle.ProcessLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withContext

/**
 * Run [block] while the app is in the foreground (any activity started), cancelling it when the
 * app goes to the background and restarting it on return. Unlike a composable-scoped effect this
 * survives rotation and list/detail ⇄ single-pane switches, so streams are not dropped by layout.
 * Never returns normally (like [repeatOnLifecycle] on a lifecycle that is never destroyed).
 */
suspend fun whileAppForeground(block: suspend CoroutineScope.() -> Unit) {
    withContext(Dispatchers.Main.immediate) {
        ProcessLifecycleOwner.get().lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED, block)
    }
}

/** Suspend until the app is in the foreground. */
suspend fun awaitAppForeground() {
    ProcessLifecycleOwner.get().lifecycle.currentStateFlow.first { it.isAtLeast(Lifecycle.State.STARTED) }
}
