package io.github.wmuxandroid.net

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonObject

/*
 * Read-only turn view — contract §5 "What did this agent say?" and "Native chat / Reading".
 * `GET /api/sessions/<id>/turns[?cursor=][&dir=forward|back]`. Gate on ServerConfig.allowTranscript.
 * Merge by [TurnsPage.mode]: `snapshot` replace, `delta` upsert by id + append, `older` prepend.
 * `reset:true` → replace. The cursor is opaque: store it, send it back verbatim.
 */

/** Collapsed code block / tool body handle (bodies are fetched via `/turns/block`, not modelled here). */
@Serializable
data class TurnBlockRef(
    val n: Int = 0,
    val lang: String? = null,
    val lines: Int? = null,
    val path: String? = null,
    val bytes: Long? = null,
    val inline: String? = null,
    val truncated: Boolean = false,
    val srcOffset: Long? = null,
)

/**
 * One conversation row, flattened over all kinds. `kind`: user_text / assistant_text / tool_use /
 * tool_result / meta (open set — render unknown as a neutral meta row).
 */
@Serializable
data class TurnEvent(
    val id: String = "",
    val kind: String = "",
    val turnId: String? = null,
    val ts: Long? = null,
    val truncated: Boolean = false,
    val folded: Boolean = false,
    // user_text / assistant_text
    val text: String? = null,
    val hasImage: Boolean = false,
    val images: List<String>? = null,
    val pasted: Boolean = false,
    val codeBlocks: List<TurnBlockRef>? = null,
    val thinking: Boolean = false,
    val turnComplete: Boolean = false,
    // tool_use / tool_result
    val toolUseId: String? = null,
    val name: String? = null,
    val argSummary: String? = null,
    val input: TurnBlockRef? = null,
    val ok: Boolean? = null,
    val bytes: Long? = null,
    val output: TurnBlockRef? = null,
    val diffLike: Boolean = false,
    // meta
    val subtype: String? = null,
    val label: String? = null,
    val url: String? = null,
    val number: Int? = null,
    val repo: String? = null,
)

/** The `chat` object (native chat binding). Decide by capability, never by agent name. */
@Serializable
data class ChatInfo(
    /** terminal | managed | none (open set). */
    val binding: String? = null,
    val agent: String? = null,
    val agentSessionId: String? = null,
    val historyEpoch: String? = null,
    val historyTruncated: Boolean = false,
    val agentStatus: String? = null,
    val agentAlive: Boolean? = null,
    val capabilities: JsonObject? = null,
    /** Present only while blocked: `{by: "approval"|"terminal", approvalId?}`. */
    val blocked: JsonObject? = null,
)

/** `GET /api/sessions/<id>/turns` 200 body. `available:false` is a normal answer — see [reason]. */
@Serializable
data class TurnsPage(
    val available: Boolean = false,
    /** When unavailable: no-hook / stale-session / no-transcript-path / not-claude / unsupported-agent / … (open set). */
    val reason: String? = null,
    val events: List<TurnEvent> = emptyList(),
    val cursor: String? = null,
    val hasMore: Boolean = false,
    val truncatedHead: Boolean = false,
    /** Present only on answers to a read that carried a cursor. */
    val reset: Boolean = false,
    /** One oversized row was skipped on purpose — render a "content omitted" seam. */
    val budgetDropped: Boolean = false,
    /** snapshot | delta | older. */
    val mode: String? = null,
    val chat: ChatInfo? = null,
)
