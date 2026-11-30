package io.github.wmuxandroid.net

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.callbackFlow
import kotlinx.coroutines.launch
import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.IOException

/**
 * One dispatched Server-Sent Event. [id] is the last-event-ID buffer at dispatch time;
 * [hasOwnId] is true when this event itself carried an `id:` line.
 */
data class SseEvent(val event: String, val data: String, val id: String?, val hasOwnId: Boolean = false)

/**
 * Line-oriented SSE parser (WHATWG EventSource rules). Feed it lines without their terminator;
 * it returns an [SseEvent] on each blank line that completes an event. Comments (`: ping`,
 * `: open`) are ignored. Not thread-safe; one per connection.
 */
class SseParser(initialLastEventId: String? = null) {
    var lastEventId: String? = initialLastEventId
        private set
    /** Server-suggested reconnection delay (`retry:`), if any. */
    var retryMs: Long? = null
        private set

    private var eventType: String? = null
    private val data = StringBuilder()
    private var hasData = false
    private var ownId = false
    private val pending = StringBuilder()

    fun feedLine(rawLine: String): SseEvent? {
        val line = rawLine.removeSuffix("\r")
        if (line.isEmpty()) return dispatch()
        if (line.startsWith(":")) return null
        val colon = line.indexOf(':')
        val field: String
        var value: String
        if (colon < 0) {
            field = line; value = ""
        } else {
            field = line.substring(0, colon)
            value = line.substring(colon + 1)
            if (value.startsWith(" ")) value = value.substring(1)
        }
        when (field) {
            "event" -> eventType = value
            "data" -> {
                if (hasData) data.append('\n')
                data.append(value)
                hasData = true
            }
            "id" -> if ('\u0000' !in value) {
                lastEventId = value
                ownId = true
            }
            "retry" -> value.toLongOrNull()?.let { retryMs = it }
        }
        return null
    }

    /** Feed a chunk of text possibly containing several lines; returns every completed event. */
    fun feed(text: String): List<SseEvent> {
        val out = ArrayList<SseEvent>()
        pending.append(text)
        while (true) {
            val idx = pending.indexOfFirst { it == '\n' || it == '\r' }
            if (idx < 0) break
            // A lone trailing CR may be the first half of a CRLF split across chunks.
            if (pending[idx] == '\r' && idx == pending.length - 1) break
            val line = pending.substring(0, idx)
            var cut = idx + 1
            if (pending[idx] == '\r' && cut < pending.length && pending[cut] == '\n') cut++
            pending.delete(0, cut)
            feedLine(line)?.let(out::add)
        }
        return out
    }

    private fun dispatch(): SseEvent? {
        val type = eventType
        eventType = null
        val hadOwnId = ownId
        ownId = false
        if (!hasData) {
            data.setLength(0)
            return null
        }
        val ev = SseEvent(type?.takeIf { it.isNotEmpty() } ?: "message", data.toString(), lastEventId, hadOwnId)
        data.setLength(0)
        hasData = false
        return ev
    }
}

/** What one SSE connection attempt produced. */
internal sealed interface SseSignal {
    /** 2xx received: the stream is live even before the first event. */
    data object Open : SseSignal
    data class Frame(val event: SseEvent) : SseSignal
    /** Non-2xx: the parsed error. The connection is over. */
    data class HttpError(val error: WmuxApiException) : SseSignal
    /** Server closed the body cleanly. */
    data object Ended : SseSignal
    /** Network failure / read timeout. */
    data class Failed(val cause: IOException) : SseSignal
}

/**
 * Open one SSE connection and stream its signals. Completes after [SseSignal.HttpError],
 * [SseSignal.Ended] or [SseSignal.Failed]. Cancelling the collector cancels the HTTP call.
 */
internal fun sseConnect(client: OkHttpClient, request: Request): Flow<SseSignal> = callbackFlow {
    val call = client.newCall(request)
    launch(Dispatchers.IO) {
        try {
            call.execute().use { resp ->
                if (!resp.isSuccessful) {
                    val body = runCatching { resp.body?.string() }.getOrNull()
                    send(SseSignal.HttpError(WmuxApiException.from(resp.code, body)))
                    return@use
                }
                send(SseSignal.Open)
                val source = resp.body?.source()
                if (source == null) {
                    send(SseSignal.Ended); return@use
                }
                val parser = SseParser()
                while (true) {
                    val line = source.readUtf8Line() ?: break
                    parser.feedLine(line)?.let { send(SseSignal.Frame(it)) }
                }
                send(SseSignal.Ended)
            }
        } catch (e: IOException) {
            if (!call.isCanceled()) runCatching { send(SseSignal.Failed(e)) }
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (e: Exception) {
            // Anything else OkHttp may throw mid-stream is treated like a network loss (reconnect).
            if (!call.isCanceled()) runCatching { send(SseSignal.Failed(IOException(e))) }
        }
        channel.close()
    }
    awaitClose { call.cancel() }
}

/** Exponential backoff with ±20% jitter: 0.5 s, 1 s, 2 s, 4 s, 8 s, capped at [capMs]. */
internal fun backoffMs(attempt: Int, capMs: Long = 10_000L, random: kotlin.random.Random = kotlin.random.Random): Long {
    val base = (500L shl attempt.coerceIn(0, 10)).coerceAtMost(capMs)
    val jitter = (base * 0.2 * (random.nextDouble() * 2 - 1)).toLong()
    return (base + jitter).coerceIn(250L, capMs)
}
