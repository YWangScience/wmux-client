package io.github.wmuxandroid.ui.fleet

import android.app.Application
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.SavedStateHandle
import androidx.lifecycle.viewModelScope
import io.github.wmuxandroid.R
import io.github.wmuxandroid.WmuxApp
import io.github.wmuxandroid.data.Computer
import io.github.wmuxandroid.data.ConnectionRepository
import io.github.wmuxandroid.data.PaneOrder
import io.github.wmuxandroid.ssh.HostKeyMismatchException
import io.github.wmuxandroid.ssh.HostKeyUnknownException
import io.github.wmuxandroid.ssh.SshAuthException
import io.github.wmuxandroid.ssh.TunnelState
import io.github.wmuxandroid.net.Approval
import io.github.wmuxandroid.net.ApprovalChoice
import io.github.wmuxandroid.net.ApprovalFailure
import io.github.wmuxandroid.net.ApprovalResponse
import io.github.wmuxandroid.net.CLIENT_PROTOCOL_VERSION
import io.github.wmuxandroid.net.ConnState
import io.github.wmuxandroid.net.FleetEvent
import io.github.wmuxandroid.net.QuestionAnswer
import io.github.wmuxandroid.net.ServerConfig
import io.github.wmuxandroid.net.SessionRow
import io.github.wmuxandroid.net.WmuxApiException
import io.github.wmuxandroid.net.WorkspacesReply
import io.github.wmuxandroid.net.WmuxClient
import io.github.wmuxandroid.ui.common.LiveState
import io.github.wmuxandroid.ui.common.UiText
import io.github.wmuxandroid.ui.common.toUiText
import io.github.wmuxandroid.ui.common.awaitAppForeground
import io.github.wmuxandroid.ui.common.whileAppForeground
import io.github.wmuxandroid.ui.OpenRequests
import io.github.wmuxandroid.ui.pane.PaneLru
import io.github.wmuxandroid.ui.pane.PaneSession
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.receiveAsFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

sealed interface FleetPhase {
    data object Loading : FleetPhase
    data object Ready : FleetPhase
    /** No stored token — pair first. */
    data object NeedsPairing : FleetPhase
    /** Our protocol is below the daemon's floor (contract §1): update the app, do not retry. */
    data class UpdateRequired(val minProtocol: Int, val ours: Int, val serverVersion: String?) : FleetPhase
    /** 401: `revoked` / `unknown` — re-pair. */
    data class Unauthorized(val reason: String?) : FleetPhase
    /** Handshake failed (unreachable etc.); retrying in the background unless [retrying] is false. */
    data class Unreachable(val message: UiText, val retrying: Boolean = true) : FleetPhase
    /** SSH: first contact with a host key we have not seen — ask the user to confirm the fingerprint. */
    data class HostKeyUnknown(val error: HostKeyUnknownException) : FleetPhase
}

/** [selected] if [rows] lists it, else null (a restored pane that has since closed). */
internal fun validSelection(selected: String?, rows: List<SessionRow>): String? =
    selected?.takeIf { id -> rows.any { it.id == id } }

/** Alias-map key prefix for workspace (group) aliases; session ids never start with it. */
const val GROUP_ALIAS_PREFIX = "group:"

data class FleetState(
    val phase: FleetPhase = FleetPhase.Loading,
    val config: ServerConfig? = null,
    val sessions: List<SessionRow> = emptyList(),
    /** `/api/workspaces`: the computer's sidebar order and names (null = unavailable, e.g. old daemon). */
    val workspaces: WorkspacesReply? = null,
    /** Latest liveness per session from `/api/events` (fresher than the polled row). */
    val liveOverride: Map<String, LiveState> = emptyMap(),
    val approvals: List<Approval> = emptyList(),
    val refreshing: Boolean = false,
    val eventsConn: ConnState? = null,
    /** Last poll failed (shown as a thin banner; the list keeps its last good contents). */
    val pollError: UiText? = null,
    val busyApprovals: Set<String> = emptySet(),
    val creatingPane: Boolean = false,
    /** Local (this device) Fleet order and pane names for this computer — the daemon has neither. */
    val paneOrder: PaneOrder = PaneOrder(),
    val aliases: Map<String, String> = emptyMap(),
) {
    /** The local alias, else the daemon's name. */
    fun nameOf(row: SessionRow): String = aliases[row.id] ?: row.displayName

    /** A workspace's name as shown: this device's alias, else the computer's name. */
    fun groupNameOf(g: WorkspaceGroup): String? = aliases[GROUP_ALIAS_PREFIX + g.key] ?: g.name

    fun liveness(row: SessionRow): LiveState? {
        val fromRow = row.liveness?.takeIf { it.state.isNotEmpty() }?.let { LiveState(it.state, null, null, it.at ?: 0L) }
        val ev = liveOverride[row.id]
        return when {
            ev == null -> fromRow
            fromRow == null -> ev
            ev.at >= fromRow.at -> ev
            else -> fromRow
        }
    }

    fun approvalsFor(sessionId: String) = approvals.filter { it.sessionId == sessionId }
}

/**
 * Everything about one computer: handshake, the Fleet list (polled every ~4 s while visible),
 * the attention stream, pending approvals, and the currently open [PaneSession].
 * Scoped to the `fleet/{computerId}` navigation entry, so it survives rotation and layout changes.
 */
class FleetViewModel(app: Application, private val savedState: SavedStateHandle) : AndroidViewModel(app) {
    val computerId: String = checkNotNull(savedState["computerId"]) { "computerId missing" }
    private val store = (app as WmuxApp).computers

    val computer: StateFlow<Computer?> = MutableStateFlow(store.get(computerId)).also { f ->
        viewModelScope.launch { store.computers.collect { list -> f.value = list.firstOrNull { it.id == computerId } } }
    }

    private val _state = MutableStateFlow(
        FleetState(paneOrder = store.paneOrder(computerId), aliases = store.paneAliases(computerId)),
    )
    val state: StateFlow<FleetState> = _state.asStateFlow()

    private val _messages = Channel<UiText>(Channel.BUFFERED)
    val messages: Flow<UiText> = _messages.receiveAsFlow()

    val selectedSessionId: StateFlow<String?> = savedState.getStateFlow(KEY_SELECTED, store.get(computerId)?.lastSessionId)

    private val _pane = MutableStateFlow<PaneSession?>(null)
    val pane: StateFlow<PaneSession?> = _pane.asStateFlow()

    /**
     * The open pane plus the last few the user had open, kept alive (stream, emulator, retained
     * WebView) so switching back is instant. Streams run only while the app is in the foreground.
     */
    private val panes = PaneLru<String, PaneSession>(PANE_CACHE_SIZE) { it.close() }
    private var cachedFor: WmuxClient? = null

    private val connections = (app as WmuxApp).connections
    private val hostKeys = (app as WmuxApp).hostKeys

    /** SSH tunnel state for the header; null for a direct computer. */
    val tunnel: StateFlow<TunnelState>? = connections.tunnelState(computerId)

    /** The user confirmed the SSH host key fingerprint: remember it and connect again. */
    fun trustHostKey(e: HostKeyUnknownException) {
        hostKeys.trust(e.host, e.port, e.keyType, e.fingerprintSha256)
        connect()
    }

    private val client = MutableStateFlow<WmuxClient?>(null)
    private var connectJob: Job? = null
    private val listVisible = MutableStateFlow(0)
    private val refreshLock = Mutex()
    /** Set once the first `/api/sessions` of the current connection has been checked against the selection. */
    @Volatile private var selectionValidated = false

    init {
        store.lastOpenedId = computerId
        connect()
        // A tapped notification for this computer: open its pane.
        viewModelScope.launch {
            OpenRequests.pending.collect { r ->
                if (r == null || r.computerId != computerId) return@collect
                OpenRequests.pending.value = null
                if (r.sessionId != null) select(r.sessionId)
            }
        }
        viewModelScope.launch {
            combine(selectedSessionId, client) { s, c -> s to c }.collect { (sid, c) ->
                // A new connection (reconnect, re-pair) starts every pane over.
                if (c !== cachedFor) {
                    panes.clear()
                    cachedFor = c
                }
                _pane.value = if (sid != null && c != null) {
                    panes.getOrPut(sid, stale = { it.state.value.ended }) { newPane(sid, c) }
                } else {
                    null
                }
            }
        }
    }

    // ── connection ──────────────────────────────────────────────────────────────────────

    fun connect() {
        connectJob?.cancel()
        client.value = null
        selectionValidated = false
        connectJob = viewModelScope.launch {
            if (!store.hasToken(computerId)) {
                _state.update { it.copy(phase = FleetPhase.NeedsPairing) }
                return@launch
            }
            _state.update { it.copy(phase = FleetPhase.Loading) }
            var backoff = 2_000L
            var made: WmuxClient? = null
            var cfg: ServerConfig? = null
            while (cfg == null) {
                awaitAppForeground()
                try {
                    // SSH computers open their tunnel here (the URL is stable for the process).
                    val cl = made ?: WmuxClient(connections.endpoint(computerId)).also { made = it }
                    cfg = cl.config()
                } catch (e: CancellationException) {
                    throw e
                } catch (e: ConnectionRepository.MissingCredentialsException) {
                    _state.update { it.copy(phase = FleetPhase.NeedsPairing) }
                    return@launch
                } catch (e: HostKeyUnknownException) {
                    _state.update { it.copy(phase = FleetPhase.HostKeyUnknown(e)) }
                    return@launch
                } catch (e: HostKeyMismatchException) {
                    _state.update { it.copy(phase = FleetPhase.Unreachable(e.toUiText(), retrying = false)) }
                    return@launch
                } catch (e: SshAuthException) {
                    _state.update { it.copy(phase = FleetPhase.Unreachable(e.toUiText(), retrying = false)) }
                    return@launch
                } catch (e: WmuxApiException) {
                    if (e.status == 401) {
                        setUnauthorized(e.reason)
                        return@launch
                    }
                    _state.update { it.copy(phase = FleetPhase.Unreachable(e.toUiText())) }
                } catch (e: Exception) {
                    _state.update { it.copy(phase = FleetPhase.Unreachable(e.toUiText())) }
                }
                if (cfg == null) {
                    delay(backoff)
                    backoff = (backoff * 2).coerceAtMost(30_000L)
                }
            }
            val config = cfg ?: return@launch
            val c = made ?: return@launch
            if (config.updateRequired) {
                _state.update {
                    it.copy(phase = FleetPhase.UpdateRequired(config.minProtocolVersion, CLIENT_PROTOCOL_VERSION, config.serverVersion), config = config)
                }
                return@launch
            }
            _state.update { it.copy(phase = FleetPhase.Ready, config = config) }
            client.value = c
            launch { refreshAll(c) }
            launch { pollLoop(c) }
            launch { eventsLoop(c) }
        }
    }

    private suspend fun pollLoop(c: WmuxClient) {
        whileAppForeground {
            listVisible.map { it > 0 }.collectLatest { visible ->
                while (visible) {
                    delay(POLL_MS)
                    refreshSessions(c, quiet = true)
                }
            }
        }
    }

    private suspend fun eventsLoop(c: WmuxClient) {
        whileAppForeground {
            c.events().collect { ev ->
                when (ev) {
                    is FleetEvent.Connection -> {
                        _state.update { it.copy(eventsConn = ev.state) }
                        when (ev.state) {
                            ConnState.OPEN -> {
                                launch { refreshApprovals(c); refreshConfig(c) }
                                // Nudges are dropped while the stream is down: catch open turn views up once.
                                panes.values.forEach { it.chat.onNudge() }
                            }
                            ConnState.UNAUTHORIZED -> setUnauthorized(ev.message)
                            else -> Unit
                        }
                    }
                    is FleetEvent.Reset -> launch { refreshAll(c) }
                    is FleetEvent.Approval -> launch { refreshApprovals(c) }
                    is FleetEvent.Liveness -> _state.update {
                        it.copy(liveOverride = it.liveOverride + (ev.sessionId to LiveState(ev.state, ev.agent, ev.tool, ev.at)))
                    }
                    is FleetEvent.GateState -> launch { refreshConfig(c) }
                    is FleetEvent.TranscriptNudge -> panes[ev.sessionId]?.chat?.onNudge()
                    else -> Unit
                }
            }
        }
    }

    private fun setUnauthorized(reason: String?) {
        _state.update { it.copy(phase = FleetPhase.Unauthorized(reason)) }
        client.value = null
        connectJob?.cancel()
    }

    /** The Fleet list is on screen: poll sessions every ~4 s. Call [listHidden] when it leaves. */
    fun listShown() { listVisible.update { it + 1 } }
    fun listHidden() { listVisible.update { (it - 1).coerceAtLeast(0) } }

    fun refresh() {
        val c = client.value
        if (c == null) {
            connect()
            return
        }
        viewModelScope.launch {
            _state.update { it.copy(refreshing = true) }
            try { refreshAll(c, quiet = false) } finally { _state.update { it.copy(refreshing = false) } }
        }
    }

    private suspend fun refreshAll(c: WmuxClient, quiet: Boolean = true) {
        refreshSessions(c, quiet)
        refreshApprovals(c)
    }

    private suspend fun refreshConfig(c: WmuxClient) {
        try {
            val cfg = c.config()
            _state.update { it.copy(config = cfg) }
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
        }
    }

    private suspend fun refreshSessions(c: WmuxClient, quiet: Boolean) = refreshLock.withLock {
        try {
            val rows = c.sessions()
            // The desktop's order and names. Optional: a daemon without the route (404) or a
            // failed poll keeps the last good copy / falls back to grouping by workspace.
            val ws = try {
                c.workspaces()
            } catch (e: CancellationException) {
                throw e
            } catch (e: WmuxApiException) {
                if (e.status == 404) null else _state.value.workspaces
            } catch (e: Exception) {
                _state.value.workspaces
            }
            _state.update { it.copy(sessions = rows, workspaces = ws, pollError = null) }
            // The pane restored from the last run (or saved state) may have closed meanwhile:
            // on the first good list of this connection, drop a selection that is not in it.
            if (!selectionValidated) {
                selectionValidated = true
                val sel = selectedSessionId.value
                if (sel != null && validSelection(sel, rows) == null) select(null)
            }
            // Background panes that closed on the computer: stop their streams.
            val live = rows.mapTo(HashSet()) { it.id }
            val open = selectedSessionId.value
            withContext(Dispatchers.Main.immediate) { panes.retainAll { it in live || it == open } }
        } catch (e: CancellationException) {
            throw e
        } catch (e: WmuxApiException) {
            if (e.status == 401) setUnauthorized(e.reason) else _state.update { it.copy(pollError = e.toUiText()) }
            if (!quiet) _messages.trySend(e.toUiText())
        } catch (e: Exception) {
            _state.update { it.copy(pollError = e.toUiText()) }
            if (!quiet) _messages.trySend(e.toUiText())
        }
    }

    private suspend fun refreshApprovals(c: WmuxClient) {
        try {
            val list = c.approvalList().pending
            _state.update { it.copy(approvals = list) }
        } catch (e: CancellationException) {
            throw e
        } catch (e: WmuxApiException) {
            if (e.status == 401) setUnauthorized(e.reason)
        } catch (_: Exception) {
        }
    }

    // ── panes ───────────────────────────────────────────────────────────────────────────

    fun select(sessionId: String?) {
        savedState[KEY_SELECTED] = sessionId
        store.setLastSession(computerId, sessionId)
    }

    private fun newPane(sessionId: String, c: WmuxClient) = PaneSession(
        sessionId = sessionId,
        client = c,
        parent = viewModelScope,
        inputAllowed = { _state.value.config?.allowInput == true },
        onMessage = { _messages.trySend(it) },
        onUnauthorized = { setUnauthorized(it) },
        initialFontSp = store.terminalFontSp.takeIf { it > 0f },
        onFontChange = { store.terminalFontSp = it },
        receiptIncarnation = {
            val s = _state.value
            if (s.config?.inputReceipts == true) s.sessions.firstOrNull { it.id == sessionId }?.incarnationId else null
        },
    )

    fun createPane(workspaceId: String?, cwd: String?) {
        val c = client.value ?: return
        viewModelScope.launch {
            _state.update { it.copy(creatingPane = true) }
            try {
                val row = c.createSession(workspaceId, cwd)
                _state.update { s -> s.copy(sessions = s.sessions.filterNot { it.id == row.id } + row) }
                select(row.id)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                _messages.trySend(UiText.res(R.string.pane_create_failed, e.toUiText()))
            } finally {
                _state.update { it.copy(creatingPane = false) }
            }
        }
    }

    fun closePane(sessionId: String) {
        val c = client.value ?: return
        viewModelScope.launch {
            try {
                c.closeSession(sessionId)
                _state.update { s -> s.copy(sessions = s.sessions.filterNot { it.id == sessionId }) }
                if (selectedSessionId.value == sessionId) select(null)
                panes.remove(sessionId)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                _messages.trySend(UiText.res(R.string.pane_close_failed, e.toUiText()))
            }
        }
    }

    // ── local order & names ─────────────────────────────────────────────────────────────

    /** Save the Fleet order as displayed (ids that vanished are pruned here). */
    fun savePaneOrder(order: PaneOrder) {
        if (order == _state.value.paneOrder) return
        _state.update { it.copy(paneOrder = order) }
        store.setPaneOrder(computerId, order)
    }

    /** Group header menu: move a workspace group up (-1) or down (+1). */
    fun moveGroup(key: String, delta: Int) {
        val s = _state.value
        val shown = applyOrder(groupForFleet(s.sessions, s.workspaces), s.paneOrder)
        moveGroupBy(shown, key, delta)?.let { savePaneOrder(it.toPaneOrder()) }
    }

    /**
     * Set (or, when [name] is blank or the daemon's own name, clear) the local alias of [row].
     * With [alsoClaude], also types `/rename <name>` + Enter into the pane so Claude Code names
     * its session (contract: there is no rename route).
     */
    /** Local alias for a whole workspace group (the daemon has no rename route); blank clears it. */
    fun renameGroup(group: WorkspaceGroup, name: String) {
        val clean = sanitizePaneName(name)
        val key = GROUP_ALIAS_PREFIX + group.key
        val aliases = _state.value.aliases.toMutableMap()
        if (clean.isEmpty() || clean == group.name) aliases.remove(key) else aliases[key] = clean
        _state.update { it.copy(aliases = aliases) }
        store.setPaneAliases(computerId, aliases)
    }

    fun renamePane(row: SessionRow, name: String, alsoClaude: Boolean) {
        val clean = sanitizePaneName(name)
        val live = _state.value.sessions.mapTo(HashSet()) { it.id }
        val aliases = _state.value.aliases
            // prune vanished panes lazily; workspace aliases ("group:<key>") are kept
            .filterKeys { it == row.id || it.startsWith(GROUP_ALIAS_PREFIX) || live.isEmpty() || it in live }
            .toMutableMap()
        if (clean.isEmpty() || clean == row.displayName) aliases.remove(row.id) else aliases[row.id] = clean
        _state.update { it.copy(aliases = aliases) }
        store.setPaneAliases(computerId, aliases)

        if (!alsoClaude || clean.isEmpty() || !row.runsClaude() || _state.value.config?.allowInput != true) return
        val c = client.value ?: return
        viewModelScope.launch {
            try {
                c.sendInput(row.id, "/rename $clean".toByteArray(Charsets.UTF_8))
                delay(RENAME_ENTER_DELAY_MS) // a separate Enter so the TUI never takes it as part of a paste
                c.sendInput(row.id, "\r".toByteArray(Charsets.UTF_8))
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                _messages.trySend(UiText.res(R.string.pane_rename_failed, e.toUiText()))
            }
        }
    }

    // ── approvals ───────────────────────────────────────────────────────────────────────

    fun approve(a: Approval, choice: ApprovalChoice? = null) = approvalAction(a) { it.approve(a, choice) }
    fun deny(a: Approval) = approvalAction(a) { it.deny(a) }
    fun decline(a: Approval) = approvalAction(a) { it.declineApproval(a.id, a.promptFingerprint) }
    fun answerForm(a: Approval, action: String?, answers: List<QuestionAnswer>?, text: String?) =
        approvalAction(a) { it.answerForm(a, action, answers, text) }

    private fun approvalAction(a: Approval, block: suspend (WmuxClient) -> ApprovalResponse) {
        val c = client.value ?: return
        if (a.id in _state.value.busyApprovals) return
        viewModelScope.launch {
            _state.update { it.copy(busyApprovals = it.busyApprovals + a.id) }
            try {
                block(c)
                // Optimistically drop the card; the refetch below brings it back if still pending.
                _state.update { s -> s.copy(approvals = s.approvals.filterNot { it.id == a.id }) }
            } catch (e: CancellationException) {
                throw e
            } catch (e: WmuxApiException) {
                if (e.status == 401) setUnauthorized(e.reason)
                _messages.trySend(approvalErrorText(e))
            } catch (e: Exception) {
                _messages.trySend(e.toUiText())
            } finally {
                _state.update { it.copy(busyApprovals = it.busyApprovals - a.id) }
                refreshApprovals(c)
            }
        }
    }

    private fun approvalErrorText(e: WmuxApiException): UiText = when (e.error) {
        "already-resolved" -> UiText.res(R.string.approval_err_already_resolved)
        "prompt-changed" -> UiText.res(R.string.approval_err_prompt_changed)
        "prompt-unverified" -> UiText.res(R.string.approval_err_unverified)
        "answer-uncertain" -> UiText.res(R.string.approval_err_uncertain)
        "agent-unavailable" -> UiText.res(R.string.approval_err_agent_unavailable)
        else -> when {
            e.isReadOnly -> UiText.res(R.string.err_read_only)
            e.status == 404 || e.status == 410 -> UiText.res(R.string.approval_err_gone)
            else -> ApprovalFailure.from(e).toUiText()
        }
    }

    override fun onCleared() {
        _pane.value = null
        panes.clear()
        super.onCleared()
    }

    companion object {
        /** Panes kept alive: the open one and the two before it. */
        private const val PANE_CACHE_SIZE = 3
        private const val KEY_SELECTED = "selected"
        private const val POLL_MS = 4_000L
        private const val RENAME_ENTER_DELAY_MS = 150L
    }
}
