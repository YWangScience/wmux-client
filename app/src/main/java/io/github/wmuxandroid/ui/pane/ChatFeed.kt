package io.github.wmuxandroid.ui.pane

import io.github.wmuxandroid.R
import io.github.wmuxandroid.net.WmuxApiException
import io.github.wmuxandroid.net.WmuxClient
import io.github.wmuxandroid.ui.common.UiText
import io.github.wmuxandroid.ui.common.toUiText
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/**
 * One pane's turn view (`GET /api/sessions/<id>/turns`): the rows read so far and their cursor.
 * Reads happen when the view opens, on a `transcript.nudge` for the pane, once per (re)connect,
 * and on "load earlier". Nothing is read before the user first opens the view (the daemon only
 * nudges watchers that have read the pane, and the transcript is wide reading).
 */
class ChatFeed(
    private val sessionId: String,
    private val client: WmuxClient,
    private val scope: CoroutineScope,
    private val onUnauthorized: (String?) -> Unit,
) {
    data class State(
        val buffer: TurnsBuffer = TurnsBuffer(),
        val loaded: Boolean = false,
        val loading: Boolean = false,
        val loadingOlder: Boolean = false,
        /** `available:false` reason (open set). */
        val unavailable: String? = null,
        /** 403 `transcript-disabled:` — the computer runs without `--allow-transcript`. */
        val disabled: Boolean = false,
        val error: UiText? = null,
    ) {
        val items: List<ChatItem> by lazy { ChatItems.from(buffer.events) }
    }

    private val _state = MutableStateFlow(State())
    val state: StateFlow<State> = _state.asStateFlow()
    private val lock = Mutex()

    /** The user has opened the view at least once: nudges and reconnects refresh it. */
    @Volatile var active = false
        private set

    /** The view is shown: start (or catch up). */
    fun open() {
        active = true
        refresh()
    }

    /** `transcript.nudge` for this pane, or the events stream (re)connected. */
    fun onNudge() {
        if (active) refresh()
    }

    fun refresh() {
        scope.launch { lock.withLock { read(older = false) } }
    }

    fun loadOlder() {
        val s = _state.value
        if (!s.buffer.hasMore || s.loadingOlder || s.buffer.cursor == null) return
        scope.launch { lock.withLock { read(older = true) } }
    }

    private suspend fun read(older: Boolean) {
        val buf = _state.value.buffer
        val cursor = buf.cursor
        if (older && (cursor == null || !buf.hasMore)) return
        _state.update { if (older) it.copy(loadingOlder = true) else it.copy(loading = true) }
        try {
            val page = client.turns(sessionId, cursor, if (older) "back" else null)
            _state.update {
                val merged = TurnsMerge.apply(it.buffer, page, cursor, older)
                it.copy(
                    buffer = merged,
                    loaded = true,
                    unavailable = if (page.available) null else (page.reason ?: ""),
                    disabled = false,
                    error = null,
                )
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: WmuxApiException) {
            when {
                e.isTranscriptDisabled -> _state.update { it.copy(disabled = true, loaded = true) }
                e.status == 401 -> onUnauthorized(e.reason)
                else -> _state.update { it.copy(error = UiText.res(R.string.chat_load_failed, e.toUiText()), loaded = true) }
            }
        } catch (e: Exception) {
            _state.update { it.copy(error = UiText.res(R.string.chat_load_failed, e.toUiText()), loaded = true) }
        } finally {
            _state.update { it.copy(loading = false, loadingOlder = false) }
        }
    }
}
