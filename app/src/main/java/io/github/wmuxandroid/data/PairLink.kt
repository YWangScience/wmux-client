package io.github.wmuxandroid.data

import java.net.URI
import java.net.URLDecoder

/**
 * What the desktop's "Pair a phone…" QR encodes, and what a user may type by hand.
 *
 * Upstream (`src/renderer/components/StatusBar/WebToggle.tsx`, `webQrPayload` / `webPairUrl`):
 * the QR is the plain web pairing URL with the code already in it:
 *
 *     https://my-mac.tail1234.ts.net/pair?code=ABCD2345
 *
 * i.e. `<origin of the first non-loopback daemon URL>/pair?code=<8-char code>`. The phone app keeps
 * the origin as the computer's base URL and redeems the code with `GET /api/pair?code=`.
 *
 * The "connect another computer" link (`/pair#wmux-desktop-code=…`, DESKTOP_PAIR_FRAGMENT_KEY in
 * upstream `src/shared/web.ts`) pairs a *computer*, not a phone; we refuse it rather than register
 * this tablet with a computer's grants.
 */
object PairLink {
    /** Server alphabet: base-32 without the ambiguous 0/O/1/I glyphs (upstream pairQuery.js CODE_RE). */
    val CODE_RE = Regex("^[A-HJ-NP-Z2-9]{8}$")
    const val DESKTOP_FRAGMENT_KEY = "wmux-desktop-code"

    sealed interface Parsed {
        /** [baseUrl] is null when only a bare code was scanned/typed. */
        data class Phone(val baseUrl: String?, val code: String?) : Parsed
        /** A link meant for another wmux desktop app, not for a phone. */
        data object ComputerLink : Parsed
        data object Invalid : Parsed
    }

    /** Normalise a typed code: trim, drop spaces/dashes, uppercase. Returns null if it isn't a valid code. */
    fun normalizeCode(input: String): String? {
        val c = input.trim().replace(" ", "").replace("-", "").uppercase()
        return c.takeIf { CODE_RE.matches(it) }
    }

    /** Filter as-you-type: uppercase, keep only alphabet chars, max 8. */
    fun filterCodeInput(input: String): String =
        input.uppercase().filter { it in 'A'..'Z' || it in '2'..'9' }
            .filter { it != 'O' && it != 'I' }
            .take(8)

    fun parse(raw: String): Parsed {
        val text = raw.trim()
        if (text.isEmpty()) return Parsed.Invalid
        normalizeCode(text)?.let { return Parsed.Phone(null, it) }
        val uri = try {
            URI(if (text.contains("://")) text else "https://$text")
        } catch (_: Exception) {
            return Parsed.Invalid
        }
        val scheme = uri.scheme?.lowercase()
        if (scheme != "http" && scheme != "https") return Parsed.Invalid
        val host = uri.host ?: return Parsed.Invalid
        if (uri.rawFragment?.contains("$DESKTOP_FRAGMENT_KEY=") == true) return Parsed.ComputerLink
        val hostPart = if (host.contains(':') && !host.startsWith("[")) "[$host]" else host
        val origin = buildString {
            append(scheme).append("://").append(hostPart)
            if (uri.port != -1) append(':').append(uri.port)
        }
        val code = queryParam(uri.rawQuery, "code")?.let { normalizeCode(it) }
        return Parsed.Phone(origin, code)
    }

    private fun queryParam(rawQuery: String?, name: String): String? {
        if (rawQuery.isNullOrEmpty()) return null
        for (part in rawQuery.split('&')) {
            val eq = part.indexOf('=')
            val k = if (eq < 0) part else part.substring(0, eq)
            if (k == name) {
                val v = if (eq < 0) "" else part.substring(eq + 1)
                return try { URLDecoder.decode(v, "UTF-8") } catch (_: Exception) { v }
            }
        }
        return null
    }
}
