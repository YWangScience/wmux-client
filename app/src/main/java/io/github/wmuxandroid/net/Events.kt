package io.github.wmuxandroid.net

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.longOrNull
import java.util.Base64

enum class ConnState {
    /** First attempt in progress. */
    CONNECTING,
    /** 200 received — the stream is live (even before any event). */
    OPEN,
    /** Lost; waiting out backoff before the next attempt. `message` says why. */
    RECONNECTING,
    /** 401: device revoked / unknown. `message` is the reason (`revoked` / `unknown`). Re-pair; the flow completes. */
    UNAUTHORIZED,
    /** Terminal: pane exited, session not found, or an unrecoverable refusal. The flow completes. */
    CLOSED,
}

/** Events of `GET /api/stream?session=<id>` (one pane). */
sealed interface PaneEvent {
    /**
     * Geometry + first-paint facts. Precedes every [Snapshot]. A mid-stream meta with
     * [resize] = true (the pane was resized) has no snapshot behind it — just resize the grid.
     */
    data class Meta(
        val cols: Int,
        val rows: Int,
        val truncated: Boolean,
        val omittedBytes: Long,
        val commandRunning: Boolean?,
        val resumeAgent: String?,
        val resize: Boolean = false,
        val inlineImages: Boolean? = null,
    ) : PaneEvent {
        /**
         * Contract §4: after painting the snapshot, disarm mouse + focus reporting when the
         * shell is at its prompt (`commandRunning == false`) or the pane was recovered with a
         * dead agent (`resumeAgent != null` and `commandRunning != true`). Never bracketed paste.
         */
        val shouldDisarmMouse: Boolean get() = commandRunning == false || (resumeAgent != null && commandRunning != true)
    }

    /** Initial paint, already base64-decoded. Reset the terminal before writing it. */
    class Snapshot(val bytes: ByteArray) : PaneEvent {
        override fun toString() = "Snapshot(${bytes.size} bytes)"
    }

    /** Live PTY output, already base64-decoded. */
    class Data(val bytes: ByteArray) : PaneEvent {
        override fun toString() = "Data(${bytes.size} bytes)"
    }

    /** The pane's process exited. The stream ends; no reconnect follows. */
    data object Exit : PaneEvent

    /**
     * Activity header for this pane. `state`: busy / tool / awaiting_permission / awaiting_input / idle
     * (open set — render unknown as "working"). [at] = ms epoch the state was entered.
     */
    data class Liveness(val state: String, val agent: String?, val at: Long) : PaneEvent

    data class Connection(val state: ConnState, val message: String? = null) : PaneEvent
}

/** Fleet-wide attention events from `GET /api/events` (SSE). */
sealed interface FleetEvent {
    /** Gap detected (new daemon process or cursor too old): drop local state and re-fetch. */
    data class Reset(val epoch: String, val headId: Long) : FleetEvent

    /** An approval changed. A nudge only — re-fetch [WmuxClient.approvalList]. */
    data class Approval(val info: ApprovalEvent) : FleetEvent

    /** Destructive-looking output on a pane. Notify-only — never an Approve button. */
    data class Critical(val info: AttentionEvent) : FleetEvent

    /** OSC 9/777 style notification from a pane. */
    data class Notify(val info: AttentionEvent) : FleetEvent

    /** The pane's turn view has new content (only after you read its `/turns`). */
    data class TranscriptNudge(val sessionId: String) : FleetEvent

    data class Liveness(
        val sessionId: String,
        val state: String,
        val tool: String?,
        val agent: String?,
        val at: Long,
        /** Present only on the `idle` frame that ends a failed turn. */
        val failure: JsonObject?,
    ) : FleetEvent

    /** Permission gate armed/disarmed from some device. Re-read `/api/config` on reconnect for truth. */
    data class GateState(val gateEnabled: Boolean) : FleetEvent

    /** Any other kind (`channel.mention`, `moa`, `browser.help`, `chat.*`, future ones). */
    data class Unknown(val kind: String, val json: JsonElement?, val data: String = "") : FleetEvent

    /** Stream lifecycle. On every OPEN, re-fetch approvals (the SSE is a nudge, not the truth). */
    data class Connection(val state: ConnState, val message: String? = null) : FleetEvent
}

/** Payload of an `approval` event (no question / choices — read the list for those). */
@Serializable
data class ApprovalEvent(
    val approvalId: String = "",
    val sessionId: String = "",
    /** create / resolve / expire / supersede / press (open set). */
    val phase: String = "",
    val state: String = "",
    val agent: String? = null,
    /** Only for `awaiting_permission` and `terminal_prompt` (the envelope `kind` on the backlog route is the event kind). */
    val kind: String? = null,
    val createdAt: Long? = null,
    /** `act` (wants a person now) / `info`. */
    val tier: String? = null,
    val risk: String? = null,
    val workspaceId: String? = null,
    val toolName: String? = null,
    val toolInputSummary: String? = null,
    val decision: String? = null,
    val resolvedBy: String? = null,
    val resolvedAt: Long? = null,
    /** Attention log sequence number. */
    val id: Long? = null,
    val epoch: String? = null,
)

/** Payload of `critical` / `notify`. Pane-authored text: render as text, never markup. */
data class AttentionEvent(
    val kind: String,
    val sessionId: String?,
    val tier: String?,
    val id: Long?,
    val epoch: String?,
    /** critical: the matched pattern label (`rm -rf`, …). */
    val action: String?,
    /** critical: `critical` / `review`. */
    val riskLevel: String?,
    /** critical: the ANSI-stripped PTY line that matched (≤80 chars). */
    val matchedLine: String?,
    /** notify: title / body when the pane sent them. */
    val title: String?,
    val body: String?,
    val json: JsonObject,
) {
    /**
     * Server's urgency, with the contract's defaults: a missing/unknown tier is `info` on a
     * notify and `act` on a critical (a destructive action must never arrive quietly).
     */
    val urgent: Boolean
        get() = when (tier) {
            "act" -> true
            "info" -> false
            else -> kind == "critical"
        }
}

/** `GET /api/events?since=` JSON backlog. */
data class EventsBacklog(val epoch: String?, val headId: Long?, val reset: Boolean, val events: List<FleetEvent>)

/** Pure parsing of SSE frames into typed events (unit-tested). */
object EventParsers {

    /** Map one `/api/stream` frame. Returns null for events a pane view does not use. */
    fun pane(ev: SseEvent): PaneEvent? = when (ev.event) {
        "meta" -> {
            val o = obj(ev.data)
            if (o == null) null else PaneEvent.Meta(
                cols = o.int("cols") ?: 80,
                rows = o.int("rows") ?: 24,
                truncated = o.bool("truncated") ?: false,
                omittedBytes = o.long("omittedBytes") ?: 0L,
                commandRunning = o.bool("commandRunning"),
                resumeAgent = o.str("resumeAgent"),
                resize = o.bool("resize") ?: false,
                inlineImages = o.bool("inlineImages"),
            )
        }
        "snapshot" -> PaneEvent.Snapshot(decodeB64(ev.data))
        "data" -> PaneEvent.Data(decodeB64(ev.data))
        "exit" -> PaneEvent.Exit
        "agent.liveness" -> obj(ev.data)?.let {
            PaneEvent.Liveness(it.str("state") ?: "", it.str("agent"), it.long("at") ?: 0L)
        }
        else -> null
    }

    /** Map one `/api/events` frame. Never throws; malformed payloads become [FleetEvent.Unknown]. */
    fun fleet(ev: SseEvent): FleetEvent = fleet(ev.event, ev.data)

    fun fleet(kind: String, data: String): FleetEvent {
        val o = obj(data)
        return fleetFromObject(kind, o, data)
    }

    internal fun fleetFromObject(kind: String, o: JsonObject?, data: String = o?.toString() ?: ""): FleetEvent {
        if (o == null) return FleetEvent.Unknown(kind, null, data)
        return try {
            when (kind) {
                "reset" -> FleetEvent.Reset(o.str("epoch") ?: "", o.long("headId") ?: 0L)
                "approval" -> FleetEvent.Approval(WmuxHttp.json.decodeFromJsonElement(ApprovalEvent.serializer(), o))
                "critical" -> FleetEvent.Critical(attention(kind, o))
                "notify" -> FleetEvent.Notify(attention(kind, o))
                "transcript.nudge" -> FleetEvent.TranscriptNudge(o.str("sessionId") ?: "")
                "agent.liveness" -> FleetEvent.Liveness(
                    sessionId = o.str("sessionId") ?: "",
                    state = o.str("state") ?: "",
                    tool = o.str("tool"),
                    agent = o.str("agent"),
                    at = o.long("at") ?: 0L,
                    failure = o["failure"] as? JsonObject,
                )
                "gate.state" -> o.bool("gateEnabled")?.let { FleetEvent.GateState(it) } ?: FleetEvent.Unknown(kind, o, data)
                else -> FleetEvent.Unknown(kind, o, data)
            }
        } catch (e: Exception) {
            FleetEvent.Unknown(kind, o, data)
        }
    }

    private fun attention(kind: String, o: JsonObject) = AttentionEvent(
        kind = kind,
        sessionId = o.str("sessionId"),
        tier = o.str("tier"),
        id = o.long("id"),
        epoch = o.str("epoch"),
        action = o.str("action"),
        riskLevel = o.str("riskLevel"),
        matchedLine = o.str("matchedLine"),
        title = o.str("title"),
        body = o.str("body") ?: o.str("message"),
        json = o,
    )

    /** Lenient base64: standard alphabet, tolerates missing padding and whitespace. */
    fun decodeB64(s: String): ByteArray {
        val clean = s.filterNot { it.isWhitespace() }
        if (clean.isEmpty()) return ByteArray(0)
        return try {
            Base64.getDecoder().decode(clean)
        } catch (e: IllegalArgumentException) {
            Base64.getMimeDecoder().decode(clean)
        }
    }

    internal fun obj(data: String): JsonObject? =
        runCatching { WmuxHttp.json.parseToJsonElement(data) as? JsonObject }.getOrNull()
}

internal fun JsonObject.prim(key: String): JsonPrimitive? = this[key] as? JsonPrimitive
internal fun JsonObject.str(key: String): String? = prim(key)?.takeIf { it.isString }?.contentOrNull
internal fun JsonObject.long(key: String): Long? = prim(key)?.let { it.longOrNull ?: it.doubleOrNull?.toLong() }
internal fun JsonObject.int(key: String): Int? = long(key)?.toInt()
internal fun JsonObject.bool(key: String): Boolean? = prim(key)?.takeIf { !it.isString }?.booleanOrNull
