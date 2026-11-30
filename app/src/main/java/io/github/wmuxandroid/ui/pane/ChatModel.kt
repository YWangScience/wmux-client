package io.github.wmuxandroid.ui.pane

import io.github.wmuxandroid.net.ChatInfo
import io.github.wmuxandroid.net.TurnEvent
import io.github.wmuxandroid.net.TurnsPage

/*
 * Pure logic of the turn ("对话") view: merging `/turns` pages (contract "What did this agent say?"
 * and "Native chat / Reading") and turning rows into what the screen draws. Unit-tested.
 */

/** The rows held for one pane, plus what the next read needs. */
data class TurnsBuffer(
    val events: List<TurnEvent> = emptyList(),
    /** Opaque; sent back verbatim (never parsed). */
    val cursor: String? = null,
    /** Older rows exist behind the first one (snapshot / older page `hasMore` or `truncatedHead`). */
    val hasMore: Boolean = false,
    val chat: ChatInfo? = null,
)

object TurnsMerge {
    /** Synthetic row kind for a `budgetDropped` seam ("content omitted"). */
    const val KIND_OMITTED = "__omitted"

    /**
     * Fold [page] (the answer to a read made with [sentCursor], in direction `back` when [older])
     * into [buf]. `snapshot` or `reset` → replace; `delta` → upsert by id, append new ids;
     * `older` → prepend the ids not held yet. A changed conversation identity
     * (binding / agentSessionId / historyEpoch) replaces as well.
     */
    fun apply(buf: TurnsBuffer, page: TurnsPage, sentCursor: String?, older: Boolean = false): TurnsBuffer {
        if (!page.available) {
            // With a cursor, `reset` means the conversation is gone: drop it and read afresh next time.
            return if (page.reset || sentCursor == null) TurnsBuffer(chat = page.chat) else buf.copy(chat = page.chat ?: buf.chat)
        }
        val mode = page.mode ?: when {
            sentCursor == null -> "snapshot"
            older -> "older"
            else -> "delta"
        }
        val incoming = if (page.budgetDropped) {
            page.events + TurnEvent(id = "$KIND_OMITTED:${page.cursor ?: sentCursor ?: ""}:${page.events.lastOrNull()?.id ?: ""}", kind = KIND_OMITTED)
        } else {
            page.events
        }
        val conversationChanged = buf.chat != null && page.chat != null && (
            buf.chat.binding != page.chat.binding ||
                buf.chat.agentSessionId != page.chat.agentSessionId ||
                buf.chat.historyEpoch != page.chat.historyEpoch
            )
        val cursor = page.cursor ?: buf.cursor
        val headMore = page.hasMore || page.truncatedHead
        return when {
            page.reset || mode == "snapshot" || conversationChanged ->
                TurnsBuffer(incoming, page.cursor, headMore, page.chat ?: buf.chat)
            mode == "older" -> {
                val have = buf.events.mapTo(HashSet()) { it.id }
                TurnsBuffer(incoming.filter { it.id !in have } + buf.events, cursor, headMore, page.chat ?: buf.chat)
            }
            else -> { // delta
                val index = HashMap<String, Int>()
                val rows = buf.events.toMutableList()
                rows.forEachIndexed { i, e -> index[e.id] = i }
                for (e in incoming) {
                    val at = index[e.id]
                    if (at != null) rows[at] = e else {
                        index[e.id] = rows.size
                        rows += e
                    }
                }
                TurnsBuffer(rows, cursor, buf.hasMore, page.chat ?: buf.chat)
            }
        }
    }
}

/** One thing the chat list draws. */
sealed interface ChatItem {
    val key: String

    data class User(override val key: String, val text: String, val hasImage: Boolean) : ChatItem
    data class Assistant(override val key: String, val segments: List<Segment>, val thinking: Boolean) : ChatItem
    /** A tool call and (when it arrived) its result, as one line. ok == null: still running / unknown. */
    data class Tool(override val key: String, val name: String, val summary: String?, val ok: Boolean?, val done: Boolean) : ChatItem
    data class Meta(override val key: String, val label: String, val url: String?) : ChatItem
    data class Omitted(override val key: String) : ChatItem
}

/** Assistant text split at fenced code blocks. */
sealed interface Segment {
    data class Text(val text: String) : Segment
    data class Code(val lang: String?, val code: String) : Segment
}

object ChatItems {
    fun from(events: List<TurnEvent>): List<ChatItem> {
        val results = HashMap<String, TurnEvent>()
        val calls = HashSet<String>()
        for (e in events) {
            if (e.kind == "tool_result" && e.toolUseId != null) results[e.toolUseId] = e
            if (e.kind == "tool_use" && e.toolUseId != null) calls += e.toolUseId
        }
        val seenPr = HashSet<String>()
        val out = ArrayList<ChatItem>(events.size)
        for (e in events) {
            when (e.kind) {
                "user_text" -> out += ChatItem.User(e.id, e.text.orEmpty(), e.hasImage)
                "assistant_text" -> {
                    val text = e.text.orEmpty()
                    if (text.isNotBlank() || e.thinking) out += ChatItem.Assistant(e.id, segments(text), e.thinking)
                }
                "tool_use" -> {
                    val r = e.toolUseId?.let { results[it] }
                    out += ChatItem.Tool(e.id, e.name ?: "tool", e.argSummary, r?.ok, r != null)
                }
                // A result whose call we hold is folded into the call's line.
                "tool_result" -> if (e.toolUseId == null || e.toolUseId !in calls) {
                    out += ChatItem.Tool(e.id, e.name ?: "result", e.argSummary, e.ok, true)
                }
                TurnsMerge.KIND_OMITTED -> out += ChatItem.Omitted(e.id)
                else -> {
                    // meta and unknown kinds: a neutral row. Repeated PR links fold on url.
                    if (e.subtype == "pr_link" && e.url != null && !seenPr.add(e.url)) continue
                    val label = e.label ?: e.text ?: e.subtype ?: e.kind
                    if (label.isNotBlank()) out += ChatItem.Meta(e.id, label, e.url)
                }
            }
        }
        return out
    }

    /** Split at ``` fences; an unclosed fence runs to the end (a reply still being written). */
    fun segments(text: String): List<Segment> {
        val out = ArrayList<Segment>()
        val lines = text.split('\n')
        val buf = StringBuilder()
        var inCode = false
        var lang: String? = null
        fun flushText() {
            val t = buf.toString().trim('\n')
            if (t.isNotBlank()) out += Segment.Text(t)
            buf.clear()
        }
        for (line in lines) {
            val fence = line.trimStart().startsWith("```")
            when {
                fence && !inCode -> {
                    flushText()
                    inCode = true
                    lang = line.trimStart().removePrefix("```").trim().ifEmpty { null }
                }
                fence && inCode -> {
                    out += Segment.Code(lang, buf.toString().removeSuffix("\n"))
                    buf.clear()
                    inCode = false
                    lang = null
                }
                else -> buf.append(line).append('\n')
            }
        }
        if (inCode) out += Segment.Code(lang, buf.toString().removeSuffix("\n")) else flushText()
        return out
    }
}
