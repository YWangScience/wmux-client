package io.github.wmuxandroid.net

import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.flow.transformWhile
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.KSerializer
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject
import okhttp3.Call
import okhttp3.Callback
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import java.util.concurrent.TimeUnit
import okhttp3.Request
import okhttp3.RequestBody
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import java.io.IOException
import java.util.UUID
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

/** How SSE streams authenticate. */
enum class StreamAuth {
    /**
     * `Authorization: Bearer` on the stream request itself. The daemon accepts the header on
     * `/api/stream` and `/api/events` (it checks the header before `?ticket=`), works for both
     * device tokens and the operator token, and keeps the input grant. Recommended.
     */
    HEADER,

    /**
     * Contract §4 ticket flow: `POST /api/stream-ticket`, then `?ticket=` (reused until ~20 s
     * before expiry, renewed on 401). Falls back to [HEADER] on 403 `tickets-are-for-devices`.
     */
    TICKET,
}

/**
 * Client for one wmux daemon. Stateless apart from the stream-ticket cache and the fleet
 * cursor; cheap to create. All suspend functions are main-safe (OkHttp async calls) and throw
 * [WmuxApiException] for any non-2xx answer (401/403 included) and [IOException] for network errors.
 *
 * @param endpoint base URL (normalised with [WmuxHttp.normalizeBaseUrl]) + device token.
 * @param caps capability tokens sent in `X-Wmux-Client-Caps` on approvals, turns and events.
 */
class WmuxClient(
    endpoint: ServerEndpoint,
    private val okHttp: OkHttpClient = WmuxHttp.default,
    private val streamAuth: StreamAuth = StreamAuth.HEADER,
    private val caps: Set<String> = ClientCaps.DEFAULT,
) {
    val endpoint: ServerEndpoint = endpoint.copy(baseUrl = WmuxHttp.normalizeBaseUrl(endpoint.baseUrl))
    private val base: HttpUrl = this.endpoint.baseUrl.toHttpUrl()
    private val json = WmuxHttp.json

    /** Last `/api/events` cursor (`<epoch>:<n>`) seen by [events]; persist it to resume after a cold start. */
    @Volatile
    var eventsCursor: String? = null
        private set

    // ── pairing / config ────────────────────────────────────────────────────────────────

    /**
     * `GET /api/pair?code=` — the only unauthenticated call. The code is upper-cased and
     * stripped of spaces/dashes. 403 `{error: invalid code, attemptsLeft}` / `expired` /
     * `too many attempts` / `insecure-transport` (show [WmuxApiException.detail] verbatim).
     */
    suspend fun pair(code: String): PairResult {
        val clean = code.uppercase().filter { it.isLetterOrDigit() }
        val req = Request.Builder().url(url("api", "pair") { addQueryParameter("code", clean) }).get().build()
        return decode(PairResult.serializer(), send(req))
    }

    /** `GET /api/config`. Check [ServerConfig.updateRequired] first. */
    suspend fun config(): ServerConfig {
        val body = send(get(url("api", "config")))
        val obj = parseObject(body)
        return json.decodeFromJsonElement(ServerConfig.serializer(), obj).copy(raw = obj)
    }

    // ── panes ───────────────────────────────────────────────────────────────────────────

    /** `GET /api/sessions`. */
    suspend fun sessions(): List<SessionRow> =
        decode(SessionsEnvelope.serializer(), send(get(url("api", "sessions")))).sessions

    /**
     * `GET /api/workspaces` — workspaces with the desktop sidebar's order, names and layout (while the
     * desktop app is attached). Use it to list panes in the same order and under the same names as
     * the computer. Throws [WmuxApiException] (404 on a daemon that predates the route).
     */
    suspend fun workspaces(): WorkspacesReply =
        decode(WorkspacesReply.serializer(), send(get(url("api", "workspaces"))))

    /**
     * `POST /api/input?session=<id>` with raw bytes. 403 without `--allow-input` (hide the
     * keyboard); 409 `terminal-prompt-active` while an answerable dialog is up (answer via approvals).
     * @param launch only for typing a launch line (resume command); `human` when a person tapped it.
     * @param receipt durable input receipt (only when config advertises `inputReceipts`): the same
     *   id with the same bytes may be sent again after a network error and is written at most once.
     *   Then 409 `{status:"uncertain"}` means the write may or may not have happened.
     */
    suspend fun sendInput(sessionId: String, bytes: ByteArray, launch: String? = null, receipt: InputReceipt? = null) {
        val u = url("api", "input") {
            addQueryParameter("session", sessionId)
            if (launch != null) addQueryParameter("launch", launch)
        }
        val b = authed(u).post(bytes.toRequestBody(OCTET))
        if (receipt != null) {
            b.header(INPUT_REQUEST_ID_HEADER, receipt.requestId)
            b.header(PANE_INCARNATION_HEADER, receipt.incarnation)
        }
        // Never let OkHttp silently resend a keystroke (it retries a request whose pooled connection
        // turned out dead, POST included): a doubled key is worse than a dropped one the user sees.
        // With input receipts the caller retries explicitly and the daemon deduplicates.
        val res = inputHttp.newCall(b.build()).await()
        if (res.code !in 200..299) throw WmuxApiException.from(res.code, res.body)
    }

    /**
     * `POST /api/sessions/<id>/resize`. Drive from settled layout only (≥250 ms apart).
     * Never throws for the contract's 400/404/409/429 answers; throws for 401/403/5xx.
     */
    suspend fun resize(sessionId: String, cols: Int, rows: Int): ResizeResult {
        val body = json.encodeToString(ResizeBody.serializer(), ResizeBody(cols, rows)).toRequestBody(JSON)
        val req = authed(url("api", "sessions", sessionId, "resize")).post(body).build()
        val res = execute(req)
        if (res.code in 200..299) {
            val ok = runCatching { json.decodeFromString(ResizeOkBody.serializer(), res.body ?: "{}") }.getOrNull()
            return ResizeResult.Ok(ok?.cols ?: cols, ok?.rows ?: rows)
        }
        val e = WmuxApiException.from(res.code, res.body)
        return when {
            res.code == 409 && e.error == "desk-owns-size" -> ResizeResult.DeskOwns(e.cols ?: cols, e.rows ?: rows)
            res.code == 429 && e.error == "resize-too-often" -> ResizeResult.TooOften(e.cols, e.rows, e.retryAfterMs ?: 250L)
            res.code == 404 -> ResizeResult.Unsupported
            res.code == 409 || res.code == 400 -> ResizeResult.Failed(e.detail ?: e.error)
            else -> throw e
        }
    }

    /**
     * `POST /api/sessions` → the new row (append it to your list). 403 without `--allow-input`;
     * 400 `invalid-workspace-id` / `unknown-workspace-id`; 409 refused (show `detail`).
     * Omit [cwd] for the home directory; prefer a row's `spawnCwd`.
     */
    suspend fun createSession(workspaceId: String? = null, cwd: String? = null): SessionRow {
        val body = json.encodeToString(CreateSessionBody.serializer(), CreateSessionBody(workspaceId, cwd)).toRequestBody(JSON)
        return decode(SessionRow.serializer(), send(authed(url("api", "sessions")).post(body).build()))
    }

    /** `DELETE /api/sessions/<id>`. A 404 (already gone) counts as success. */
    suspend fun closeSession(sessionId: String) {
        val res = execute(authed(url("api", "sessions", sessionId)).delete().build())
        if (res.code in 200..299 || res.code == 404) return
        throw WmuxApiException.from(res.code, res.body)
    }

    /**
     * `GET /api/sessions/<id>/turns` — read-only conversation view (needs `allowTranscript`).
     * `available:false` returns normally; 403 `transcript-disabled:` throws ([WmuxApiException.isTranscriptDisabled]).
     * @param dir `forward` (default, deltas after [cursor]) or `back` (older page).
     */
    suspend fun turns(sessionId: String, cursor: String? = null, dir: String? = null): TurnsPage {
        val u = url("api", "sessions", sessionId, "turns") {
            if (cursor != null) addQueryParameter("cursor", cursor)
            if (dir != null) addQueryParameter("dir", dir)
        }
        return decode(TurnsPage.serializer(), send(get(u, withCaps = true)))
    }

    // ── approvals (contract §6) ─────────────────────────────────────────────────────────

    /** `GET /api/approvals` — pending + recently resolved. Fetch on connect and on every approval event. */
    suspend fun approvalList(): ApprovalList =
        decode(ApprovalList.serializer(), send(get(url("api", "approvals"), withCaps = true)))

    /** Pending approvals only. */
    suspend fun approvals(): List<Approval> = approvalList().pending

    /**
     * Approve. With [choice] (one of [Approval.answerableChoices]) that exact option is pressed;
     * for a `terminal_prompt` the matching decision and `promptFingerprint` are sent automatically
     * (a `No…` choice becomes a deny). Without a choice: a `terminal_prompt` presses its `Yes`
     * choice; other kinds send a bare approve (AskUserQuestion: option 1; permission gate: allow).
     */
    suspend fun approve(approval: Approval, choice: ApprovalChoice? = null): ApprovalResponse {
        if (approval.isTerminalPrompt) {
            val c = choice ?: approval.answerableChoices.firstOrNull { approval.decisionFor(it) == Decision.APPROVE }
                ?: throw IllegalStateException("terminal_prompt ${approval.id} has no answerable Yes choice")
            return resolveApproval(approval.id, approval.decisionFor(c), c.key, approval.promptFingerprint)
        }
        return resolveApproval(approval.id, Decision.APPROVE, choice?.key, null)
    }

    /**
     * Deny. A `terminal_prompt` with a `No` choice presses it; one without (WebSearch, plan,
     * unparsed dialog) is declined with one Esc via [declineApproval]. Other kinds send `deny` (Esc).
     */
    suspend fun deny(approval: Approval): ApprovalResponse {
        if (approval.isTerminalPrompt) {
            val no = approval.answerableChoices.firstOrNull { approval.decisionFor(it) == Decision.DENY }
            return if (no != null && approval.promptFingerprint != null) {
                resolveApproval(approval.id, Decision.DENY, no.key, approval.promptFingerprint)
            } else {
                declineApproval(approval.id, approval.promptFingerprint)
            }
        }
        return resolveApproval(approval.id, Decision.DENY, null, null)
    }

    /** Raw `POST /api/approvals/<id>` `{decision, choiceKey?, promptFingerprint?}`. */
    suspend fun resolveApproval(
        approvalId: String,
        decision: Decision,
        choiceKey: String? = null,
        promptFingerprint: String? = null,
    ): ApprovalResponse {
        val body = ResolveBody(decision.wire, choiceKey, promptFingerprint)
        return postApproval(url("api", "approvals", approvalId), json.encodeToString(ResolveBody.serializer(), body))
    }

    /**
     * `POST /api/approvals/<id>/decline` — one Esc into a `terminal_prompt` (or reject a native
     * decision). Claude treats it as "No, interrupt". 409 `prompt-unverified` when the daemon cannot prove the dialog.
     */
    suspend fun declineApproval(approvalId: String, promptFingerprint: String? = null): ApprovalResponse =
        postApproval(
            url("api", "approvals", approvalId, "decline"),
            json.encodeToString(DeclineBody.serializer(), DeclineBody(promptFingerprint)),
        )

    /** `GET /api/approvals/<id>/detail` — full command / plan text when [Approval.hasDetail]. */
    suspend fun approvalDetail(approvalId: String): ApprovalDetail =
        decode(ApprovalDetail.serializer(), send(get(url("api", "approvals", approvalId, "detail"), withCaps = true)))

    /**
     * `POST /api/approvals/<id>/answer` — answer a decision form (v2).
     * - questions form: [answers] covering every question (single-select: exactly one key or `other`),
     *   [action] null or `submit`; Cancel = `action = "deny"`.
     * - plan form: `action = "approve-manual"`, or `action = "feedback"` with optional [text].
     * - permission form: `action = "approve"` / `"deny"`.
     * Check free text with [DecisionText.problem] first. Keep [clientAnswerId] to retry idempotently
     * or poll [answerReceipt] after a 202 / timeout.
     */
    suspend fun answerForm(
        approval: Approval,
        action: String? = null,
        answers: List<QuestionAnswer>? = null,
        text: String? = null,
        clientAnswerId: String = newClientAnswerId(),
    ): ApprovalResponse {
        val fp = approval.formFingerprint ?: throw IllegalStateException("approval ${approval.id} has no form")
        require(action != null || !answers.isNullOrEmpty()) { "need an action or answers" }
        val body = AnswerBody(fp, clientAnswerId, action, answers, text)
        return postApproval(url("api", "approvals", approval.id, "answer"), json.encodeToString(AnswerBody.serializer(), body))
    }

    /** `GET /api/approvals/<id>/answer/<clientAnswerId>` — this device's answer receipt. */
    suspend fun answerReceipt(approvalId: String, clientAnswerId: String): AnswerReceipt =
        decode(AnswerReceipt.serializer(), send(get(url("api", "approvals", approvalId, "answer", clientAnswerId), withCaps = true)))

    /** A fresh id matching `[A-Za-z0-9-]{16,128}`. */
    fun newClientAnswerId(): String = UUID.randomUUID().toString()

    // ── attention backlog ───────────────────────────────────────────────────────────────

    /** `GET /api/events?since=` as JSON (not SSE): the retained window after [since]. */
    suspend fun eventsBacklog(since: String? = null): EventsBacklog {
        val u = url("api", "events") { if (since != null) addQueryParameter("since", since) }
        val o = parseObject(send(get(u, withCaps = true)))
        val events = (o["events"] as? JsonArray).orEmpty().mapNotNull { el ->
            val e = el as? JsonObject ?: return@mapNotNull null
            EventParsers.fleetFromObject(e.str("kind") ?: "unknown", e)
        }
        return EventsBacklog(o.str("epoch"), o.long("headId"), o.bool("reset") ?: false, events)
    }

    // ── streams ─────────────────────────────────────────────────────────────────────────

    /** `POST /api/stream-ticket` (devices only; 403 `tickets-are-for-devices` for the operator token). */
    suspend fun streamTicket(): StreamTicket =
        decode(StreamTicket.serializer(), send(authed(url("api", "stream-ticket")).post(EMPTY).build()))

    /**
     * Live pane stream (`GET /api/stream?session=`). Cold flow: each collection opens its own
     * connection; cancel the collector to close it. Emits [PaneEvent.Connection] states, then
     * Meta → Snapshot → Data… (Meta+Snapshot again after every reconnect: reset the terminal on
     * Snapshot). Reconnects with exponential backoff (0.5 s … 10 s) on network loss, 5xx, 429 and
     * clean server close. Completes after [PaneEvent.Exit] (pane exited), on 404 (session gone)
     * and on 401 ([ConnState.UNAUTHORIZED] — re-pair).
     */
    fun paneStream(sessionId: String): Flow<PaneEvent> = flow {
        var attempt = 0
        var renewedTicket = false
        emit(PaneEvent.Connection(ConnState.CONNECTING))
        while (true) {
            val req = try {
                streamRequest(url("api", "stream") { addQueryParameter("session", sessionId) }, null, withCaps = false)
            } catch (e: WmuxApiException) {
                if (e.status == 401 || e.status == 403) {
                    emit(PaneEvent.Connection(if (e.status == 401) ConnState.UNAUTHORIZED else ConnState.CLOSED, e.reason ?: e.error))
                    return@flow
                }
                null
            } catch (e: IOException) {
                null
            }
            var exited = false
            var terminal: PaneEvent.Connection? = null
            var retryNow = false
            var why: String? = "network error"
            if (req != null) {
                sseConnect(okHttp, req).transformWhile { emit(it); !(it is SseSignal.Frame && it.event.event == "exit") }
                    .collect { sig ->
                        when (sig) {
                            SseSignal.Open -> {
                                attempt = 0; renewedTicket = false
                                emit(PaneEvent.Connection(ConnState.OPEN))
                            }
                            is SseSignal.Frame -> EventParsers.pane(sig.event)?.let {
                                if (it is PaneEvent.Exit) exited = true
                                emit(it)
                            }
                            is SseSignal.HttpError -> {
                                val e = sig.error
                                when {
                                    e.status == 401 && streamAuth == StreamAuth.TICKET && usingTickets && !renewedTicket -> {
                                        invalidateTicket(); renewedTicket = true; retryNow = true
                                    }
                                    e.status == 401 -> terminal = PaneEvent.Connection(ConnState.UNAUTHORIZED, e.reason ?: e.error)
                                    e.status == 404 -> terminal = PaneEvent.Connection(ConnState.CLOSED, e.error ?: "session not found")
                                    e.status == 403 || e.status == 400 -> terminal = PaneEvent.Connection(ConnState.CLOSED, e.error)
                                    else -> why = e.error ?: "HTTP ${e.status}"
                                }
                            }
                            SseSignal.Ended -> why = "stream closed"
                            is SseSignal.Failed -> why = sig.cause.message ?: "network error"
                        }
                    }
            }
            if (exited) {
                emit(PaneEvent.Connection(ConnState.CLOSED, "exited"))
                return@flow
            }
            terminal?.let { emit(it); return@flow }
            if (retryNow) continue
            emit(PaneEvent.Connection(ConnState.RECONNECTING, why))
            delay(backoffMs(attempt++))
        }
    }

    /**
     * Fleet attention stream (`GET /api/events`, `Accept: text/event-stream`). Tracks the
     * `<epoch>:<n>` cursor ([eventsCursor]) and resumes with `Last-Event-ID` on every reconnect.
     * On [FleetEvent.Reset] drop local state and re-fetch. On every [ConnState.OPEN] re-fetch
     * `/api/approvals` and `/api/config` (live-only events are not replayed). Completes only on 401.
     *
     * @param since cursor persisted from an earlier run (cold start); defaults to [eventsCursor].
     */
    fun events(since: String? = eventsCursor): Flow<FleetEvent> = flow {
        var attempt = 0
        var renewedTicket = false
        if (since != null) eventsCursor = since
        emit(FleetEvent.Connection(ConnState.CONNECTING))
        while (true) {
            val req = try {
                streamRequest(url("api", "events"), eventsCursor, withCaps = true)
            } catch (e: WmuxApiException) {
                if (e.status == 401 || e.status == 403) {
                    emit(FleetEvent.Connection(if (e.status == 401) ConnState.UNAUTHORIZED else ConnState.CLOSED, e.reason ?: e.error))
                    return@flow
                }
                null
            } catch (e: IOException) {
                null
            }
            var terminal: FleetEvent.Connection? = null
            var retryNow = false
            var why: String? = "network error"
            if (req != null) {
                sseConnect(okHttp, req).collect { sig ->
                    when (sig) {
                        SseSignal.Open -> {
                            attempt = 0; renewedTicket = false
                            emit(FleetEvent.Connection(ConnState.OPEN))
                        }
                        is SseSignal.Frame -> {
                            val ev = EventParsers.fleet(sig.event)
                            if (ev is FleetEvent.Reset && ev.epoch.isNotEmpty()) eventsCursor = "${ev.epoch}:${ev.headId}"
                            val id = sig.event.id
                            if (sig.event.hasOwnId && !id.isNullOrEmpty()) eventsCursor = id
                            emit(ev)
                        }
                        is SseSignal.HttpError -> {
                            val e = sig.error
                            when {
                                e.status == 401 && streamAuth == StreamAuth.TICKET && usingTickets && !renewedTicket -> {
                                    invalidateTicket(); renewedTicket = true; retryNow = true
                                }
                                e.status == 401 -> terminal = FleetEvent.Connection(ConnState.UNAUTHORIZED, e.reason ?: e.error)
                                e.status == 403 -> terminal = FleetEvent.Connection(ConnState.CLOSED, e.error)
                                else -> why = e.error ?: "HTTP ${e.status}"
                            }
                        }
                        SseSignal.Ended -> why = "stream closed"
                        is SseSignal.Failed -> why = sig.cause.message ?: "network error"
                    }
                }
            }
            terminal?.let { emit(it); return@flow }
            if (retryNow) continue
            emit(FleetEvent.Connection(ConnState.RECONNECTING, why))
            delay(backoffMs(attempt++))
        }
    }

    // ── stream auth ─────────────────────────────────────────────────────────────────────

    private val ticketLock = Mutex()
    @Volatile private var ticket: StreamTicket? = null
    /** False once the daemon said tickets are for devices: use the header from then on. */
    @Volatile private var usingTickets: Boolean = streamAuth == StreamAuth.TICKET

    private fun invalidateTicket() {
        ticket = null
    }

    private suspend fun currentTicket(): StreamTicket? = ticketLock.withLock {
        if (!usingTickets) return@withLock null
        val held = ticket
        if (held != null && held.expiresAt - System.currentTimeMillis() > TICKET_SLACK_MS) return@withLock held
        try {
            streamTicket().also { ticket = it }
        } catch (e: WmuxApiException) {
            if (e.status == 403 && e.error == "tickets-are-for-devices") {
                usingTickets = false
                null
            } else {
                throw e
            }
        }
    }

    private suspend fun streamRequest(u: HttpUrl, lastEventId: String?, withCaps: Boolean): Request {
        val t = currentTicket()
        val finalUrl = if (t != null) u.newBuilder().addQueryParameter("ticket", t.ticket).build() else u
        val b = Request.Builder().url(finalUrl).get().header("Accept", "text/event-stream").header("Cache-Control", "no-cache")
        if (t == null) endpoint.token?.let { b.header("Authorization", "Bearer $it") }
        if (withCaps && caps.isNotEmpty()) b.header(CLIENT_CAPS_HEADER, caps.joinToString(", "))
        if (lastEventId != null) b.header("Last-Event-ID", lastEventId)
        return b.build()
    }

    // ── plumbing ────────────────────────────────────────────────────────────────────────

    private fun url(vararg segments: String, query: HttpUrl.Builder.() -> Unit = {}): HttpUrl {
        val b = base.newBuilder()
        for (s in segments) b.addPathSegment(s)
        b.query()
        return b.build()
    }

    private fun authed(u: HttpUrl, withCaps: Boolean = false): Request.Builder {
        val b = Request.Builder().url(u)
        endpoint.token?.let { b.header("Authorization", "Bearer $it") }
        if (withCaps && caps.isNotEmpty()) b.header(CLIENT_CAPS_HEADER, caps.joinToString(", "))
        return b
    }

    private fun get(u: HttpUrl, withCaps: Boolean = false): Request = authed(u, withCaps).get().build()

    private suspend fun postApproval(u: HttpUrl, bodyJson: String): ApprovalResponse {
        val res = execute(authed(u, withCaps = true).post(bodyJson.toRequestBody(JSON)).build())
        if (res.code !in 200..299) throw WmuxApiException.from(res.code, res.body)
        val parsed = runCatching { json.decodeFromString(ApprovalResponse.serializer(), res.body ?: "{}") }.getOrNull()
        return (parsed ?: ApprovalResponse()).copy(httpStatus = res.code)
    }

    /** Execute, return the body on 2xx, throw [WmuxApiException] otherwise. */
    private suspend fun send(req: Request): String {
        val res = execute(req)
        if (res.code !in 200..299) throw WmuxApiException.from(res.code, res.body)
        return res.body ?: ""
    }

    private fun <T> decode(s: KSerializer<T>, body: String): T = try {
        json.decodeFromString(s, body)
    } catch (e: Exception) {
        throw IOException("unexpected response: ${e.message}", e)
    }

    private fun parseObject(body: String): JsonObject = try {
        json.parseToJsonElement(body).jsonObject
    } catch (e: Exception) {
        throw IOException("unexpected response: ${e.message}", e)
    }

    internal data class RawResponse(val code: Int, val body: String?)

    /**
     * REST calls (polls, keystrokes, approvals) with an overall deadline: the shared client's 90 s
     * read timeout exists for SSE pings, and a stalled request after sleep/wake must not hang the UI
     * that long. Same connection pool as [okHttp].
     */
    private val restHttp: OkHttpClient by lazy { okHttp.newBuilder().callTimeout(REST_CALL_TIMEOUT_S, TimeUnit.SECONDS).build() }

    private suspend fun execute(req: Request): RawResponse = restHttp.newCall(req).await()

    /** Keystrokes: like [restHttp] but without OkHttp's transparent retry on a failed connection. */
    private val inputHttp: OkHttpClient by lazy { restHttp.newBuilder().retryOnConnectionFailure(false).build() }

    companion object {
        private const val REST_CALL_TIMEOUT_S = 20L
        private val JSON = "application/json; charset=utf-8".toMediaType()
        private val OCTET = "application/octet-stream".toMediaType()
        private val EMPTY: RequestBody = ByteArray(0).toRequestBody(JSON)
        private const val TICKET_SLACK_MS = 20_000L
        const val INPUT_REQUEST_ID_HEADER = "X-Wmux-Input-Request-ID"
        const val PANE_INCARNATION_HEADER = "X-Wmux-Pane-Incarnation"
    }
}

/**
 * Durable input receipt identity (contract "Durable input receipts"): `<13-digit epoch ms>.<UUID>`
 * plus the pane incarnation from its `/api/sessions` row. Mint one per body; reuse it only to
 * resend exactly the same bytes.
 */
data class InputReceipt(val requestId: String, val incarnation: String) {
    companion object {
        fun mint(incarnation: String, nowMs: Long = System.currentTimeMillis()): InputReceipt =
            InputReceipt("${nowMs.toString().padStart(13, '0')}.${UUID.randomUUID()}", incarnation)
    }
}

/** Suspend on an OkHttp call; cancelling the coroutine cancels the call. */
internal suspend fun Call.await(): WmuxClient.RawResponse = suspendCancellableCoroutine { cont ->
    cont.invokeOnCancellation { runCatching { cancel() } }
    enqueue(object : Callback {
        override fun onFailure(call: Call, e: IOException) {
            if (cont.isActive) cont.resumeWithException(e)
        }

        override fun onResponse(call: Call, response: Response) {
            val result = runCatching { response.use { WmuxClient.RawResponse(it.code, it.body?.string()) } }
            if (!cont.isActive) return
            result.fold({ cont.resume(it) }, { cont.resumeWithException(it) })
        }
    })
}
