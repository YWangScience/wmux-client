package io.github.wmuxandroid.net

import kotlinx.serialization.json.Json
import okhttp3.OkHttpClient
import java.util.concurrent.TimeUnit

/**
 * The phone contract this client speaks (daemon `src/daemon/web/protocolVersion.ts`,
 * `PHONE_PROTOCOL_VERSION`). Compare against [ServerConfig.minProtocolVersion]: when ours is
 * lower, show "update the app" and stop. A higher [ServerConfig.protocolVersion] is normal.
 */
const val CLIENT_PROTOCOL_VERSION: Int = 1

/** Header carrying the client capability tokens (contract §6). */
const val CLIENT_CAPS_HEADER: String = "X-Wmux-Client-Caps"

/** Capability tokens this client understands (contract §6 / Decision forms v2). */
object ClientCaps {
    const val TERMINAL_PROMPT_ANSWER = "terminal-prompt-answer"
    const val TERMINAL_PROMPT_DECLINE = "terminal-prompt-decline"
    const val DECISION_V2 = "decision-v2"

    /** What [WmuxClient] sends by default: it can render and answer every approval shape. */
    val DEFAULT: Set<String> = linkedSetOf(TERMINAL_PROMPT_ANSWER, TERMINAL_PROMPT_DECLINE, DECISION_V2)
}

/** Shared HTTP plumbing for the `net` package. Pure JVM — no Android imports. */
object WmuxHttp {
    /**
     * Default client. The read timeout must outlast the SSE `: ping` comment the daemon writes
     * every 25 s; 90 s tolerates two lost pings before the stream is declared dead and reopened.
     */
    val default: OkHttpClient by lazy {
        OkHttpClient.Builder()
            .connectTimeout(10, TimeUnit.SECONDS)
            .readTimeout(90, TimeUnit.SECONDS)
            .writeTimeout(30, TimeUnit.SECONDS)
            .retryOnConnectionFailure(true)
            .build()
    }

    /** Lenient JSON: the protocol is additive, so unknown keys and odd values must never crash. */
    val json: Json = Json {
        ignoreUnknownKeys = true
        explicitNulls = false
        isLenient = true
        coerceInputValues = true
        encodeDefaults = false
    }

    /**
     * Normalise what a user typed or a QR code carried into a base URL:
     * trim, add `https://` when there is no scheme (Tailscale serve terminates HTTPS),
     * drop any path / query / fragment (e.g. a pasted `https://host/pair?code=…`), and
     * drop the trailing slash. Returns e.g. `https://mac.tail1234.ts.net` or `http://10.0.0.2:7681`.
     *
     * @throws IllegalArgumentException when no host can be found.
     */
    fun normalizeBaseUrl(input: String): String {
        var s = input.trim()
        require(s.isNotEmpty()) { "empty server address" }
        val schemeMatch = Regex("^([A-Za-z][A-Za-z0-9+.-]*)://").find(s)
        val scheme: String
        if (schemeMatch != null) {
            scheme = schemeMatch.groupValues[1].lowercase()
            s = s.substring(schemeMatch.range.last + 1)
        } else {
            scheme = "https"
        }
        require(scheme == "http" || scheme == "https") { "unsupported scheme: $scheme" }
        // Authority ends at the first '/', '?' or '#'.
        val end = s.indexOfFirst { it == '/' || it == '?' || it == '#' }
        var authority = if (end >= 0) s.substring(0, end) else s
        // Strip userinfo — credentials never belong in the URL.
        val at = authority.lastIndexOf('@')
        if (at >= 0) authority = authority.substring(at + 1)
        require(authority.isNotEmpty()) { "no host in server address" }
        return "$scheme://${authority.lowercase()}"
    }
}
