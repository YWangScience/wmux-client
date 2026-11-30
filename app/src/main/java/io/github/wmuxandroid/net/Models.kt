package io.github.wmuxandroid.net

import kotlinx.serialization.Serializable
import kotlinx.serialization.Transient
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject

/** Where a daemon lives and the device credential to present (`deviceId.deviceSecret`). */
data class ServerEndpoint(val baseUrl: String /* e.g. https://mac.tail1234.ts.net */, val token: String?)

/**
 * `GET /api/pair?code=` 200. Store [token] and nothing else; the split fields are informational
 * and the secret is never recoverable (contract §2).
 */
@Serializable
data class PairResult(
    val deviceId: String? = null,
    val deviceSecret: String? = null,
    val token: String,
)

/**
 * `GET /api/config` — the handshake and the feature flags. Every key is optional: a daemon
 * predating a key omits it, and absence means "not known" (read as false / protocol 0).
 * The full body is kept in [raw] for keys not modelled here.
 */
@Serializable
data class ServerConfig(
    val allowInput: Boolean = false,
    val allowUpload: Boolean = false,
    val allowTranscript: Boolean = false,
    val inlineImages: Boolean? = null,
    val inputReceipts: Boolean? = null,
    /** Tools whose calls wait for a remote answer. */
    val gatedTools: List<String> = emptyList(),
    /** Permission gate armed? ABSENT IS NOT FALSE — null means unknown (gate defaults on). */
    val gateEnabled: Boolean? = null,
    /** `GET /api/approvals/<id>/detail` is open (server has `--allow-transcript`). */
    val terminalPromptDetail: Boolean = false,
    /** `POST /api/approvals/<id>/decline` exists for THIS caller (holds input grant). */
    val terminalPromptDecline: Boolean = false,
    /** Decision form kinds the daemon produces now: `permission`, `plan`, `questions`. */
    val decisionForms: List<String> = emptyList(),
    val keepAwake: JsonElement? = null,
    val hostPlatform: String? = null,
    /** Missing → protocol 0 (pre-handshake daemon); carry on. */
    val protocolVersion: Int = 0,
    val minProtocolVersion: Int = 0,
    /** Display only; may be the literal `unknown`. Never compared. */
    val serverVersion: String? = null,
    val chatSend: Boolean? = null,
    val chatCancel: Boolean? = null,
    @Transient val raw: JsonObject = JsonObject(emptyMap()),
) {
    /** True when the daemon no longer serves this app's contract: show "update the app" and stop. */
    val updateRequired: Boolean get() = CLIENT_PROTOCOL_VERSION < minProtocolVersion
}

/** `{state, at}` — last agent state; `state` is an open union (busy/tool/awaiting_permission/awaiting_input/idle). */
@Serializable
data class LivenessInfo(val state: String = "", val at: Long? = null)

/**
 * One row of `GET /api/sessions` (also the 201 body of `POST /api/sessions`).
 * Naming fallback: [agent] → [shell] → [cwdLeaf] — see [displayName].
 */
@Serializable
data class SessionRow(
    val id: String,
    /** Changes when the pane is re-created under the same id; binds durable input receipts. */
    val incarnationId: String? = null,
    val cwd: String? = null,
    val spawnCwd: String? = null,
    val cols: Int = 80,
    val rows: Int = 24,
    /** `attached` / `detached` / … (open set). */
    val state: String? = null,
    /** Null when the pane runs no agent. Sticky label, not presence — use [agentAlive]. */
    val agent: String? = null,
    val lastActivity: String? = null,
    val workspace: String? = null,
    val workspaceId: String? = null,
    val shell: String? = null,
    val lastDetectedAgent: String? = null,
    /** true: agent process live; false: none; null: unknown. */
    val agentAlive: Boolean? = null,
    val cwdLeaf: String? = null,
    val liveness: LivenessInfo? = null,
    val lastFailure: JsonObject? = null,
    val lastAssistantText: String? = null,
    val surfaceTitle: String? = null,
    val paneName: String? = null,
    val paneId: JsonElement? = null,
    val role: JsonElement? = null,
    /** Recovered after a daemon restart, no viewer attached yet. Missing → false. */
    val deferred: Boolean = false,
) {
    /**
     * Best label, as the desktop sidebar leads a row: its tab title ([surfaceTitle], e.g. "✳ app review"),
     * then the pane name ([paneName]: the user's label or the `w1-1` coordinate) → agent → shell →
     * cwdLeaf → id (contract §5 + "Desktop sidebar fields").
     */
    val displayName: String
        get() = surfaceTitle?.takeIf { it.isNotBlank() }
            ?: paneName?.takeIf { it.isNotBlank() }
            ?: agent?.takeIf { it.isNotBlank() }
            ?: shell?.takeIf { it.isNotBlank() }
            ?: cwdLeaf?.takeIf { it.isNotBlank() }
            ?: id
}

@Serializable
internal data class SessionsEnvelope(val sessions: List<SessionRow> = emptyList())

/** `POST /api/stream-ticket` 200: reusable for ~2 min; [expiresAt] is epoch ms. */
@Serializable
data class StreamTicket(val ticket: String, val expiresAt: Long)

@Serializable
internal data class CreateSessionBody(val workspaceId: String? = null, val cwd: String? = null)

@Serializable
internal data class ResizeBody(val cols: Int, val rows: Int)

@Serializable
internal data class ResizeOkBody(val cols: Int? = null, val rows: Int? = null, val owner: String? = null)

/** Outcome of `POST /api/sessions/<id>/resize` (contract §5 "Resizing a pane"). */
sealed interface ResizeResult {
    /** 200: render at THESE numbers (what the daemon stored), not the ones you asked for. */
    data class Ok(val cols: Int, val rows: Int) : ResizeResult
    /** 409 desk-owns-size: the desk is showing the pane; render at its size, do not retry in a loop. */
    data class DeskOwns(val cols: Int, val rows: Int) : ResizeResult
    /** 429 resize-too-often: debounce; current size and when to try again. */
    data class TooOften(val cols: Int?, val rows: Int?, val retryAfterMs: Long) : ResizeResult
    /** 404: daemon predates the route (or the pane is gone) — render at the pane's own size, stop asking this connection. */
    data object Unsupported : ResizeResult
    /** 400 bad-geometry / 409 resize-failed (dead, suspended, still recovering). */
    data class Failed(val detail: String?) : ResizeResult
}

/** Smallest geometry worth asking for (contract: cols 40..1000, rows 8..1000). */
const val MIN_RESIZE_COLS = 40
const val MIN_RESIZE_ROWS = 8
const val MAX_RESIZE_DIM = 1000
