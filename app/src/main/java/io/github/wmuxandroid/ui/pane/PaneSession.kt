package io.github.wmuxandroid.ui.pane

import android.os.SystemClock
import io.github.wmuxandroid.R
import io.github.wmuxandroid.net.ConnState
import io.github.wmuxandroid.net.InputReceipt
import io.github.wmuxandroid.net.MAX_RESIZE_DIM
import io.github.wmuxandroid.net.MIN_RESIZE_COLS
import io.github.wmuxandroid.net.MIN_RESIZE_ROWS
import io.github.wmuxandroid.net.PaneEvent
import io.github.wmuxandroid.net.ResizeResult
import io.github.wmuxandroid.net.WmuxApiException
import io.github.wmuxandroid.net.WmuxClient
import io.github.wmuxandroid.terminal.TerminalController
import io.github.wmuxandroid.ui.common.LiveState
import io.github.wmuxandroid.ui.common.UiText
import io.github.wmuxandroid.ui.common.toUiText
import io.github.wmuxandroid.ui.common.whileAppForeground
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.FlowPreview
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.debounce
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.flow.filter
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import java.io.IOException

/**
 * One open pane: its SSE stream, its terminal emulator state, its strictly-ordered input queue
 * and its resize negotiation. Owned by the fleet ViewModel (not by a composable), so rotating or
 * switching between list-detail and single-pane layouts never drops the stream — the WebView is
 * recreated and the [TerminalController] replays what it already received.
 */
class PaneSession(
    val sessionId: String,
    val client: WmuxClient,
    parent: CoroutineScope,
    private val inputAllowed: () -> Boolean,
    private val onMessage: (UiText) -> Unit,
    private val onUnauthorized: (String?) -> Unit,
    initialFontSp: Float? = null,
    private val onFontChange: (Float) -> Unit = {},
    /** The pane's incarnation when the daemon offers durable input receipts (`inputReceipts`), else null. */
    private val receiptIncarnation: () -> String? = { null },
) {
    data class State(
        val conn: ConnState = ConnState.CONNECTING,
        val connMessage: String? = null,
        val ended: Boolean = false,
        val liveness: LiveState? = null,
        /** Bytes of earlier history the snapshot left out (meta `truncated`). */
        val omittedBytes: Long? = null,
        /** PTY geometry we render at. */
        val cols: Int? = null,
        val rows: Int? = null,
        /** The desk is showing this pane and owns its size (409 desk-owns-size). */
        val deskOwnsSize: Boolean = false,
        /** The daemon refused input with 403 (read-only) even though config said otherwise. */
        val inputRefused: Boolean = false,
    )

    private val job = SupervisorJob(parent.coroutineContext[Job])
    private val scope = CoroutineScope(parent.coroutineContext + job)

    /** Its WebView is kept while the pane is off screen (the fleet keeps a few panes open). */
    val controller = TerminalController().apply { retainView = true }

    private val _state = MutableStateFlow(State())
    val state: StateFlow<State> = _state.asStateFlow()

    /** The turn ("对话") view of this pane; reads nothing until first shown. */
    val chat = ChatFeed(sessionId, client, scope, onUnauthorized)

    /** Terminal or the turn view, per pane (kept while the pane stays open). */
    val showChat = MutableStateFlow(false)

    private val input = Channel<ByteArray>(Channel.UNLIMITED)
    /** Bumped on every stream (re)open: a reconnect is "something changed", worth one fresh resize. */
    private val streamEpoch = MutableStateFlow(0)
    private var resizeRouteMissing = false
    private var disarmAfterSnapshot = false
    private val lastToast = HashMap<Int, Long>()

    init {
        scope.launch {
            whileAppForeground {
                if (_state.value.ended) return@whileAppForeground
                client.paneStream(sessionId).collect { onEvent(it) }
            }
        }
        scope.launch {
            // One POST at a time, in order. Whatever was typed while a POST was in flight goes as
            // one body next (InputCoalescer), so a burst costs one round trip, not one per key.
            val pending = ArrayDeque<ByteArray>()
            while (true) {
                if (pending.isEmpty()) pending.addLast(input.receiveCatching().getOrNull() ?: break)
                while (true) pending.addLast(input.tryReceive().getOrNull() ?: break)
                val body = InputCoalescer.takeBatch(pending) ?: continue
                deliver(body)
            }
        }
        scope.launch { resizeLoop() }
        initialFontSp?.let { controller.fontSizeSp = it }
        scope.launch { controller.fontSize.drop(1).collect { onFontChange(it) } }
    }

    /** Typed bytes from the terminal. Queued and sent one at a time, in order. */
    fun onInput(bytes: ByteArray) {
        if (bytes.isEmpty() || _state.value.ended) return
        if (!inputAllowed() || _state.value.inputRefused) {
            toast(R.string.input_disabled_short)
            return
        }
        input.trySend(bytes)
    }

    /** Stop the stream and input, and destroy the terminal's retained WebView. Main thread. */
    fun close() {
        input.close()
        scope.cancel()
        controller.retainView = false
        controller.releaseView()
    }

    private fun onEvent(ev: PaneEvent) {
        when (ev) {
            is PaneEvent.Meta -> {
                controller.resizeTo(ev.cols, ev.rows)
                _state.update {
                    it.copy(
                        cols = ev.cols, rows = ev.rows,
                        omittedBytes = if (ev.resize) it.omittedBytes else ev.omittedBytes.takeIf { ev.truncated && it > 0 },
                    )
                }
                if (!ev.resize) disarmAfterSnapshot = ev.shouldDisarmMouse
            }
            is PaneEvent.Snapshot -> {
                controller.reset()
                controller.write(ev.bytes)
                if (disarmAfterSnapshot) controller.disarmMouseAndFocus()
                disarmAfterSnapshot = false
            }
            is PaneEvent.Data -> controller.write(ev.bytes)
            PaneEvent.Exit -> _state.update { it.copy(ended = true) }
            is PaneEvent.Liveness -> _state.update { it.copy(liveness = LiveState(ev.state, ev.agent, null, ev.at)) }
            is PaneEvent.Connection -> {
                _state.update { it.copy(conn = ev.state, connMessage = ev.message) }
                when (ev.state) {
                    ConnState.OPEN -> streamEpoch.value += 1
                    ConnState.UNAUTHORIZED -> onUnauthorized(ev.message)
                    ConnState.CLOSED -> _state.update { it.copy(ended = true) }
                    else -> Unit
                }
            }
        }
    }

    private suspend fun deliver(bytes: ByteArray) {
        // With durable receipts the daemon writes one request id at most once, so a body whose
        // answer was lost to the network can be sent once more without risking a doubled keystroke.
        val receipt = receiptIncarnation()?.let { InputReceipt.mint(it) }
        var retried = false
        while (true) {
            try {
                client.sendInput(sessionId, bytes, receipt = receipt)
                return
            } catch (e: CancellationException) {
                throw e
            } catch (e: WmuxApiException) {
                onInputRefused(e)
                return
            } catch (e: IOException) {
                if (receipt != null && !retried) {
                    retried = true
                    delay(INPUT_RETRY_DELAY_MS)
                    continue
                }
                // Without a receipt not retried: the request may have reached the daemon, and a
                // doubled keystroke is worse than a dropped one the user can see.
                toast(R.string.input_not_sent)
                return
            }
        }
    }

    private fun onInputRefused(e: WmuxApiException) {
        when {
            // A receipt says the write may or may not have happened: never resent automatically.
            e.status == 409 && e.inputStatus == "uncertain" -> toast(R.string.input_not_sent)
            e.status == 409 && e.error == "pane-incarnation-changed" -> toast(R.string.input_not_sent)
            e.status == 409 && e.error == "terminal-prompt-active" -> toast(R.string.input_prompt_active)
            e.status == 409 && e.error == "folder-trust" -> toast(R.string.input_folder_trust)
            e.status == 403 -> {
                _state.update { it.copy(inputRefused = true) }
                toast(R.string.input_disabled_short)
            }
            e.status == 404 -> {
                _state.update { it.copy(ended = true) }
                toast(R.string.pane_gone)
            }
            e.status == 401 -> onUnauthorized(e.reason)
            else -> onMessage(UiText.res(R.string.input_failed, e.toUiText()))
        }
    }

    @OptIn(FlowPreview::class)
    private suspend fun resizeLoop() {
        combine(controller.gridSize.filterNotNull(), streamEpoch.filter { it > 0 }) { grid, epoch -> grid to epoch }
            .debounce(RESIZE_DEBOUNCE_MS)
            .distinctUntilChanged()
            .collectLatest { (grid, _) ->
                if (resizeRouteMissing || _state.value.ended) return@collectLatest
                // A grid this small means the view is not laid out (or is collapsed), not that the
                // user wants a tiny PTY: never push it to the computer, it hard-wraps the pane there.
                if (grid.first < MIN_SANE_COLS || grid.second < MIN_SANE_ROWS) return@collectLatest
                val cols = grid.first.coerceIn(MIN_RESIZE_COLS, MAX_RESIZE_DIM)
                val rows = grid.second.coerceIn(MIN_RESIZE_ROWS, MAX_RESIZE_DIM)
                val cur = _state.value
                if (cur.cols == cols && cur.rows == rows && !cur.deskOwnsSize) return@collectLatest
                repeat(MAX_RESIZE_TRIES) {
                    val r = try {
                        client.resize(sessionId, cols, rows)
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        if (e is WmuxApiException && e.status == 401) onUnauthorized(e.reason)
                        return@collectLatest
                    }
                    when (r) {
                        is ResizeResult.Ok -> {
                            controller.resizeTo(r.cols, r.rows)
                            _state.update { it.copy(cols = r.cols, rows = r.rows, deskOwnsSize = false) }
                            return@collectLatest
                        }
                        is ResizeResult.DeskOwns -> {
                            // The answer, not an error: render at the desk's size; ask again only when
                            // our viewport changes or the stream reconnects.
                            controller.resizeTo(r.cols, r.rows)
                            _state.update { it.copy(cols = r.cols, rows = r.rows, deskOwnsSize = true) }
                            return@collectLatest
                        }
                        is ResizeResult.TooOften -> {
                            if (r.cols != null && r.rows != null) controller.resizeTo(r.cols!!, r.rows!!)
                            delay(r.retryAfterMs.coerceIn(100L, 5_000L))
                        }
                        ResizeResult.Unsupported -> {
                            // Pre-resize daemon (or pane gone): render at the pane's own size, which the
                            // meta already gave us, and stop asking for this session.
                            resizeRouteMissing = true
                            return@collectLatest
                        }
                        is ResizeResult.Failed -> return@collectLatest
                    }
                }
            }
    }

    private fun toast(id: Int) {
        val now = SystemClock.elapsedRealtime()
        if (now - (lastToast[id] ?: 0L) < TOAST_THROTTLE_MS) return
        lastToast[id] = now
        onMessage(UiText.res(id))
    }

    companion object {
        private const val RESIZE_DEBOUNCE_MS = 400L
        private const val MIN_SANE_COLS = 10
        private const val MIN_SANE_ROWS = 4
        private const val MAX_RESIZE_TRIES = 4
        private const val TOAST_THROTTLE_MS = 3_000L
        private const val INPUT_RETRY_DELAY_MS = 500L
    }
}
