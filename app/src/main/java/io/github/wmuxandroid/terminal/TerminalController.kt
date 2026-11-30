package io.github.wmuxandroid.terminal

import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/**
 * Drives one terminal emulator (xterm.js in a WebView hosted by [TerminalPane]).
 *
 * Create with `remember { TerminalController() }`. Every method is safe to call from any
 * thread and before the page has loaded: output is queued, coalesced and handed to the page
 * at most once per frame. The controller also keeps the output since the last [reset] (capped),
 * so a [TerminalPane] that is re-created for the same controller repaints without a new snapshot.
 */
class TerminalController(initialFontSizeSp: Float = DEFAULT_FONT_SIZE_SP) {

    // ── public API ───────────────────────────────────────────────────────────

    /** Feed PTY output. Queued until the WebView is ready. */
    fun write(bytes: ByteArray) {
        if (bytes.isEmpty()) return
        synchronized(lock) {
            appendReplay(bytes)
            if (viewReady) outbox.addLast(Out.Data(bytes))
        }
        scheduleFlush()
    }

    /** Clear the emulator (scrollback, modes, screen) before painting a fresh snapshot. */
    fun reset() {
        synchronized(lock) {
            replay.clear()
            replayBytes = 0
            if (viewReady) {
                outbox.removeAll { it is Out.Data }
                outbox.addLast(Out.Reset)
            }
        }
        scheduleFlush()
    }

    /**
     * Force the emulator grid to exactly [cols]×[rows] (e.g. the desk owns the size → 409).
     * The font stays the user's size; a grid larger than the view pans (horizontal swipe), and
     * typing scrolls the cursor into view. [fitWidth] adjusts the font on request.
     * [gridSize] keeps reporting what the view would fit at the user's font size.
     */
    fun resizeTo(cols: Int, rows: Int) {
        if (cols <= 0 || rows <= 0) return
        synchronized(lock) {
            fixedGrid = cols to rows
            if (viewReady) outbox.addLast(Out.Geometry(cols, rows))
        }
        scheduleFlush()
    }

    /**
     * One-shot: set the font size so the current grid's width fits the view (the page reports the
     * new size back through [fontSize]). Only meaningful while a [resizeTo] grid is wider than
     * the view; the font never changes on its own otherwise.
     */
    fun fitWidth() {
        synchronized(lock) { if (viewReady) outbox.addLast(Out.Cmd("W")) }
        scheduleFlush()
    }

    /** Leave [resizeTo] mode: the view decides the grid again (fit-to-view). */
    fun fitToView() {
        synchronized(lock) {
            if (fixedGrid == null) return
            fixedGrid = null
            if (viewReady) outbox.addLast(Out.Geometry(0, 0))
        }
        scheduleFlush()
    }

    /**
     * Contract §4: after painting a snapshot whose meta says `commandRunning == false` (or
     * `resumeAgent` without `commandRunning: true`), clear the mouse and focus reporting the
     * replay re-armed. Written terminal-side only, in order with the output; bracketed paste
     * (?2004) is deliberately left alone because the live shell owns it.
     */
    fun disarmMouseAndFocus() = write(DISARM_BYTES)

    /** Font size in sp. Pinch-to-zoom updates it; observe [fontSize] to persist it. */
    var fontSizeSp: Float
        get() = _fontSize.value
        set(value) {
            val v = value.coerceIn(MIN_FONT_SIZE_SP, MAX_FONT_SIZE_SP)
            if (v == _fontSize.value) return
            _fontSize.value = v
            synchronized(lock) { if (viewReady) outbox.addLast(Out.Font(v)) }
            scheduleFlush()
        }

    private val _fontSize = MutableStateFlow(initialFontSizeSp.coerceIn(MIN_FONT_SIZE_SP, MAX_FONT_SIZE_SP))

    /** Observable [fontSizeSp] (changes from pinch and from the setter). */
    val fontSize: StateFlow<Float> = _fontSize.asStateFlow()

    private val _gridSize = MutableStateFlow<Pair<Int, Int>?>(null)

    /** cols/rows the view fits at its current size and the user's font size (settled, ~150 ms). */
    val gridSize: StateFlow<Pair<Int, Int>?> = _gridSize.asStateFlow()

    /**
     * Whether the pane understands the kitty CSI-u Shift+Enter byte (`ESC[13;2u`) without having
     * negotiated it — true for agent panes such as Claude Code (as upstream's web client does).
     * Shells decide by the negotiation seen in the output.
     */
    var remoteAcceptsCsiU: Boolean
        get() = _csiU
        set(value) {
            if (value == _csiU) return
            _csiU = value
            synchronized(lock) { if (viewReady) outbox.addLast(Out.CsiU(value)) }
            scheduleFlush()
        }

    @Volatile private var _csiU = false

    /**
     * Light palette (`#FAFAFA`) instead of the dark one (`#151517`). A view created while this is
     * set loads the page with `theme=light` (no dark flash); a change is sent live (`T<name>`).
     * Compose-observable so the key bar and the view background follow.
     */
    var lightTheme: Boolean
        get() = _light
        set(value) {
            if (value == _light) return
            _light = value
            synchronized(lock) { if (viewReady) outbox.addLast(Out.Theme(value)) }
            scheduleFlush()
        }

    private var _light by mutableStateOf(false)

    // ── extra-keys modifier latches (shared by the key bar and the soft keyboard) ──

    internal enum class Latch { OFF, ARMED, LOCKED }

    internal var ctrlLatch by mutableStateOf(Latch.OFF)
    internal var altLatch by mutableStateOf(Latch.OFF)

    /** Modifier bits for the next key (1 = Ctrl, 2 = Alt); one-shot latches are consumed. */
    internal fun consumeModifiers(): Int {
        var bits = 0
        if (ctrlLatch != Latch.OFF) bits = bits or MOD_CTRL
        if (altLatch != Latch.OFF) bits = bits or MOD_ALT
        if (ctrlLatch == Latch.ARMED) ctrlLatch = Latch.OFF
        if (altLatch == Latch.ARMED) altLatch = Latch.OFF
        return bits
    }

    internal fun hasModifiers(): Boolean = ctrlLatch != Latch.OFF || altLatch != Latch.OFF

    // ── view attachment (main thread) ────────────────────────────────────────

    private sealed interface Out {
        class Data(val bytes: ByteArray) : Out
        data object Reset : Out
        data class Geometry(val cols: Int, val rows: Int) : Out   // 0,0 = fit to view
        data class Font(val sp: Float) : Out
        data class CsiU(val on: Boolean) : Out
        data class Cmd(val text: String) : Out
        data class Theme(val light: Boolean) : Out
    }

    private val lock = Any()
    private val outbox = ArrayDeque<Out>()
    private val replay = ArrayDeque<ByteArray>()
    private var replayBytes = 0L
    private var fixedGrid: Pair<Int, Int>? = null
    private var view: TerminalWebView? = null
    private var viewReady = false

    private val main = Handler(Looper.getMainLooper())
    @Volatile private var flushScheduled = false
    private var lastFlushAt = 0L
    private val flushRunnable = Runnable { flush() }

    // ── retained view (pane kept alive off screen) ───────────────────────────

    /**
     * Keep the WebView alive while this terminal is off screen, so showing it again is instant and
     * keeps the scroll position (the owner keeps a few panes open). Call [releaseView] when done.
     */
    var retainView: Boolean = false

    private var retained: TerminalWebView? = null

    /** A [TerminalPane] let go of [v]: keep it for the next one. False → the caller destroys it. Main thread. */
    internal fun stash(v: TerminalWebView): Boolean {
        if (!retainView || !v.reusable) return false
        val old = retained
        if (old != null && old !== v) old.release()
        retained = v
        return true
    }

    /** The retained view, if it can be shown in [ctx]'s window; otherwise it is destroyed. Main thread. */
    internal fun unstash(ctx: android.content.Context): TerminalWebView? {
        val v = retained ?: return null
        retained = null
        if (v.context !== ctx || !v.reusable) {
            v.release()
            return null
        }
        (v.parent as? android.view.ViewGroup)?.removeView(v)
        return v
    }

    /** Destroy the retained WebView (the pane was closed). Main thread. */
    fun releaseView() {
        retained?.release()
        retained = null
    }

    internal fun attach(v: TerminalWebView) {
        synchronized(lock) {
            view = v
            viewReady = false
            outbox.clear()
        }
    }

    internal fun detach(v: TerminalWebView) {
        synchronized(lock) {
            if (view !== v) return
            view = null
            viewReady = false
            outbox.clear()
        }
    }

    /** The page finished booting: replay the whole state in order. */
    internal fun onViewReady(v: TerminalWebView) {
        synchronized(lock) {
            if (view !== v) return
            viewReady = true
            outbox.clear()
            outbox.addLast(Out.Font(_fontSize.value))
            outbox.addLast(Out.CsiU(_csiU))
            if (v.loadedLight != _light) outbox.addLast(Out.Theme(_light))
            fixedGrid?.let { outbox.addLast(Out.Geometry(it.first, it.second)) }
            outbox.addLast(Out.Reset)
            replay.forEach { outbox.addLast(Out.Data(it)) }
        }
        scheduleFlush()
    }

    internal fun onGridSize(cols: Int, rows: Int) {
        _gridSize.value = cols to rows
    }

    /** Pinch changed the font page-side: record it without echoing it back. */
    internal fun onFontFromView(sp: Float) {
        _fontSize.value = sp.coerceIn(MIN_FONT_SIZE_SP, MAX_FONT_SIZE_SP)
    }

    private fun appendReplay(bytes: ByteArray) {
        replay.addLast(bytes)
        replayBytes += bytes.size
        while (replayBytes > REPLAY_CAP && replay.size > 1) {
            replayBytes -= replay.removeFirst().size
        }
    }

    private fun scheduleFlush() {
        if (flushScheduled) return
        flushScheduled = true
        val wait = (lastFlushAt + FRAME_MS - SystemClock.uptimeMillis()).coerceIn(0L, FRAME_MS)
        main.postDelayed(flushRunnable, wait)
    }

    private fun flush() {
        flushScheduled = false
        lastFlushAt = SystemClock.uptimeMillis()
        var budget = FRAME_BUDGET_BYTES
        while (true) {
            val v: TerminalWebView
            val out: Out
            synchronized(lock) {
                val target = view
                if (target == null || !viewReady || outbox.isEmpty()) return
                v = target
                out = if (outbox.first() is Out.Data) {
                    if (budget <= 0) {
                        scheduleFlush()
                        return
                    }
                    takeData(minOf(MAX_MESSAGE_BYTES, budget))
                } else {
                    outbox.removeFirst()
                }
            }
            when (out) {
                is Out.Data -> {
                    budget -= out.bytes.size
                    v.postOutput(out.bytes)
                }
                Out.Reset -> v.postCommand("r")
                is Out.Geometry -> v.postCommand(if (out.cols > 0) "z${out.cols},${out.rows}" else "z")
                is Out.Font -> v.postFont(out.sp)
                is Out.CsiU -> v.postCommand(if (out.on) "u1" else "u0")
                is Out.Cmd -> v.postCommand(out.text)
                is Out.Theme -> v.applyTheme(out.light)
            }
        }
    }

    /** Coalesce consecutive queued output into one message of at most [limit] bytes. Holds [lock]. */
    private fun takeData(limit: Int): Out.Data {
        val first = (outbox.removeFirst() as Out.Data).bytes
        if (first.size >= limit) {
            if (first.size > limit) outbox.addFirst(Out.Data(first.copyOfRange(limit, first.size)))
            return Out.Data(if (first.size == limit) first else first.copyOf(limit))
        }
        val next = outbox.firstOrNull()
        if (next !is Out.Data) return Out.Data(first)
        var total = first.size
        val parts = ArrayList<ByteArray>()
        parts.add(first)
        while (total < limit) {
            val head = outbox.firstOrNull() as? Out.Data ?: break
            outbox.removeFirst()
            val room = limit - total
            if (head.bytes.size > room) {
                parts.add(head.bytes.copyOf(room))
                outbox.addFirst(Out.Data(head.bytes.copyOfRange(room, head.bytes.size)))
                total += room
                break
            }
            parts.add(head.bytes)
            total += head.bytes.size
        }
        val merged = ByteArray(total)
        var at = 0
        for (p in parts) {
            System.arraycopy(p, 0, merged, at, p.size)
            at += p.size
        }
        return Out.Data(merged)
    }

    companion object {
        const val DEFAULT_FONT_SIZE_SP = 13f
        const val MIN_FONT_SIZE_SP = 6f
        const val MAX_FONT_SIZE_SP = 36f

        internal const val MOD_CTRL = 1
        internal const val MOD_ALT = 2
        internal const val MOD_SHIFT = 4

        private const val FRAME_MS = 16L
        private const val MAX_MESSAGE_BYTES = 256 * 1024
        private const val FRAME_BUDGET_BYTES = 1024 * 1024
        private const val REPLAY_CAP = 8L * 1024 * 1024

        // Upstream src/shared/terminal/staleReplayModeReset.ts (MIT, (c) 2025 openwong2kim):
        // STALE_REPLAY_ALIVE_SHELL_RESETS + STALE_REPLAY_DISPLAY_RESETS — never ?2004.
        private val DISARM_BYTES: ByteArray = (
            "\u001b[?9l" + "\u001b[?1000l" + "\u001b[?1002l" + "\u001b[?1003l" + "\u001b[?1006l" +
                "\u001b[?1004l" +
                "\u001b7" + "\u001b[?6l" + "\u001b[r" + "\u001b8"
            ).toByteArray(Charsets.US_ASCII)
    }
}
