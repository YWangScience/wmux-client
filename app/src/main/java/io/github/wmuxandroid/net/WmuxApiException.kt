package io.github.wmuxandroid.net

import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.longOrNull

/**
 * A non-2xx answer from the daemon. Every refusal in the contract is `{error, …}`;
 * the commonly used extra keys are exposed as typed properties, everything else via [json].
 *
 * 401 and 403 ALWAYS surface as this exception — never as a silent success
 * (the browser client's `fetch` trap, contract §5).
 *
 * @property status HTTP status code.
 * @property error the `error` tag (`unauthorized`, `desk-owns-size`, `read-only: …`, …).
 * @property reason the `reason` tag (`revoked` / `unknown` on 401; 501 reasons on approvals).
 * @property body the raw response body (may be null / non-JSON for proxies).
 */
class WmuxApiException(
    val status: Int,
    val error: String?,
    val reason: String?,
    val body: String?,
) : Exception(buildMessage(status, error, reason, body)) {

    /** Parsed JSON body, or null when the body was not a JSON object. */
    val json: JsonObject? by lazy { parseObject(body) }

    /** Operator-facing prose (`detail`) — show verbatim (e.g. insecure-transport, resize-failed). */
    val detail: String? get() = str("detail")
    /** Pairing: guesses left on a wrong code. */
    val attemptsLeft: Int? get() = num("attemptsLeft")?.toInt()
    val cols: Int? get() = num("cols")?.toInt()
    val rows: Int? get() = num("rows")?.toInt()
    val retryAfterMs: Long? get() = num("retryAfterMs")
    val owner: String? get() = str("owner")
    /** Approvals: `none` | `partial` | `uncertain` — what the refused call did to the pane. */
    val effect: String? get() = str("effect")
    /** Approvals 409 already-resolved: who won (`operator`, `device <name> (<id>)`). */
    val resolvedBy: String? get() = str("resolvedBy")
    /** Durable input: `uncertain` on 409 when a write may or may not have happened. */
    val inputStatus: String? get() = str("status")
    /** Approvals 410: the record's final state, when given. */
    val state: String? get() = str("state")
    /** Approvals v2 partial answers: how far the stepwise answer got. */
    val step: DecisionStep? get() = json?.get("step")?.let {
        runCatching { WmuxHttp.json.decodeFromJsonElement(DecisionStep.serializer(), it) }.getOrNull()
    }

    /** 401: re-pair. `reason` is `revoked` (operator removed this device) or `unknown`. */
    val isUnauthorized: Boolean get() = status == 401
    val isRevoked: Boolean get() = status == 401 && reason == "revoked"
    /** 403 `read-only: …` — this device has no input grant (match by prefix; prose may change). */
    val isReadOnly: Boolean get() = status == 403 && (error?.startsWith("read-only") == true)
    /** 403 `transcript-disabled: …` — server lacks `--allow-transcript`. */
    val isTranscriptDisabled: Boolean get() = status == 403 && (error?.startsWith("transcript-disabled") == true)

    private fun str(key: String): String? = (json?.get(key) as? JsonPrimitive)?.takeIf { it.isString }?.contentOrNull
    private fun num(key: String): Long? = (json?.get(key) as? JsonPrimitive)?.let { it.longOrNull ?: it.doubleOrNull?.toLong() }

    companion object {
        /** Build from a status and a raw body, pulling `error` and `reason` out of a JSON object body. */
        fun from(status: Int, body: String?): WmuxApiException {
            val obj = parseObject(body)
            val error = (obj?.get("error") as? JsonPrimitive)?.contentOrNull
            val reason = (obj?.get("reason") as? JsonPrimitive)?.contentOrNull
            return WmuxApiException(status, error, reason, body)
        }

        internal fun parseObject(body: String?): JsonObject? {
            if (body.isNullOrBlank()) return null
            return runCatching { WmuxHttp.json.parseToJsonElement(body).jsonObject }.getOrNull()
        }

        private fun buildMessage(status: Int, error: String?, reason: String?, body: String?): String {
            val sb = StringBuilder("HTTP $status")
            if (error != null) sb.append(": ").append(error)
            if (reason != null) sb.append(" (").append(reason).append(')')
            if (error == null && !body.isNullOrBlank()) sb.append(": ").append(body.take(200))
            return sb.toString()
        }
    }
}

