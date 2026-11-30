package io.github.wmuxandroid.net

import androidx.annotation.StringRes
import io.github.wmuxandroid.R
import kotlinx.serialization.EncodeDefault
import kotlinx.serialization.ExperimentalSerializationApi
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonElement

/*
 * Approvals — contract §6. The model in one paragraph:
 *
 * `GET /api/approvals` → {pending, recentlyResolved}. Each record has a `kind` (open set):
 *   - `awaiting_input`      Claude AskUserQuestion: `question` + `choices` (one single-select
 *                           question) or, with decision-v2, a `form` of kind `questions`.
 *   - `awaiting_permission` a gated tool call (permission gate): `toolName` + `toolInputSummary`,
 *                           answered with plain approve / deny.
 *   - `terminal_prompt`     the agent's own dialog ("Do you want to proceed?"): `toolName` + `summary`;
 *                           answerable only when it carries `choices` + `promptFingerprint`
 *                           (Yes → approve, No → deny); `/decline` sends one Esc; ExitPlanMode
 *                           comes with a `plan` form.
 *   - anything else         show as a card that cannot be answered.
 * Use [Approval.answerMode] to pick the UI; send answers through [WmuxClient.approve],
 * [WmuxClient.deny], [WmuxClient.declineApproval] or [WmuxClient.answerForm].
 * The SSE `approval` event is only a nudge: re-fetch the list on it and on every (re)connect.
 */

/** One structured option: [key] is the TUI digit ('1', '2', …), [label] the sanitized text. */
@Serializable
data class ApprovalChoice(val key: String, val label: String = "")

/** A package an install command names that the project lacks — one quiet informational line. */
@Serializable
data class NewPackageNote(
    val ecosystem: String? = null,
    val name: String = "",
    val checked: String? = null,
    /** `install` | `run` */
    val via: String? = null,
)

/** Decision form (v2). Every string is agent-authored: render as plain text. */
@Serializable
data class DecisionForm(
    val v: Int = 1,
    /** `permission` | `plan` | `questions` (open set). */
    val kind: String = "",
    val questions: List<FormQuestion> = emptyList(),
    val actions: List<FormAction> = emptyList(),
    /** Widest `other` text the pane can take now, in terminal cells (wide char = 2). */
    val otherMaxCells: Int? = null,
)

@Serializable
data class FormQuestion(
    /** `q0`, `q1`, … — echo back as [QuestionAnswer.questionId]. */
    val id: String,
    val header: String? = null,
    val text: String = "",
    val multiSelect: Boolean = false,
    /** Offer a free-text "Other" field ([QuestionAnswer.other]). */
    val allowOther: Boolean = false,
    /** Claude preview layout: single-select, no free text. */
    val preview: Boolean = false,
    val options: List<FormOption> = emptyList(),
)

@Serializable
data class FormOption(val key: String, val label: String = "", val description: String? = null)

/** `approve`, `deny`, `submit`, `approve-manual`, `feedback`, … [needsText]: show a text field. */
@Serializable
data class FormAction(val id: String, val label: String = "", val needsText: Boolean = false)

/** Progress of a multi-key (stepwise) answer. status: `running` | `partial` | `done`. */
@Serializable
data class DecisionStep(val index: Int = 0, val total: Int = 0, val status: String = "")

/** One approval record from `GET /api/approvals`. All but the identity fields are optional. */
@Serializable
data class Approval(
    val id: String,
    val sessionId: String = "",
    val agent: String? = null,
    /** `awaiting_input` | `awaiting_permission` | `terminal_prompt` | unknown (open set). */
    val kind: String = "",
    /** `pending` | `resolved` | `expired` | `superseded` (open set). */
    val state: String = "",
    val createdAt: Long = 0,
    val workspaceId: String? = null,
    /** Agent's own question text — render it; a blind Approve is not an informed answer. */
    val question: String? = null,
    /** Legacy label list (AskUserQuestion). Prefer [choices]. */
    val options: List<String>? = null,
    val choices: List<ApprovalChoice>? = null,
    /** Only `critical` today: step UP (confirm tap, red colour). Absence is NOT "safe". */
    val risk: String? = null,
    /** Last rows of the pane for context (raw text). */
    val screenTail: String? = null,
    val toolName: String? = null,
    /** awaiting_permission: what the gated tool will do. */
    val toolInputSummary: String? = null,
    /** terminal_prompt: the command / path / URL, ≤200 chars. Full text via [WmuxClient.approvalDetail] when [hasDetail]. */
    val summary: String? = null,
    /** terminal_prompt: the dialog's reason row(s). */
    val reason: String? = null,
    val newPackages: List<NewPackageNote>? = null,
    /** ISO-8601: when Claude auto-denies the dialog. Show a countdown; display only. */
    val autoDenyAt: String? = null,
    /** terminal_prompt: 32-hex dialog hash; must accompany a terminal_prompt answer. */
    val promptFingerprint: String? = null,
    val hasDetail: Boolean = false,
    /** A phone already pressed a key; waiting for the dialog to close. */
    val pressedAt: Long? = null,
    /** v2 form (only with the `decision-v2` capability). */
    val form: DecisionForm? = null,
    val formFingerprint: String? = null,
    val step: DecisionStep? = null,
    /** `approve` | `deny` once settled. */
    val decision: String? = null,
    val selectedChoiceKey: String? = null,
    val resolvedBy: String? = null,
    val resolvedAt: Long? = null,
) {
    val isPending: Boolean get() = state == "pending"
    val isCritical: Boolean get() = risk == "critical"
    val isTerminalPrompt: Boolean get() = kind == KIND_TERMINAL_PROMPT
    val isPlan: Boolean get() = toolName == "ExitPlanMode" || form?.kind == "plan"

    /** Best one-line title: question, else `toolName — summary`, else tool input. */
    val title: String
        get() = question?.takeIf { it.isNotBlank() }
            ?: listOfNotNull(toolName, summary ?: toolInputSummary).joinToString(" — ").ifBlank { kind }

    /** Choices only make sense while pending and nobody pressed yet. */
    val answerableChoices: List<ApprovalChoice>
        get() = if (isPending && pressedAt == null && step == null) choices.orEmpty() else emptyList()

    /**
     * Which UI to show for this record.
     * @param config the server's `/api/config` (gates `decisionForms` and `/decline`); null = unknown.
     */
    fun answerMode(config: ServerConfig?): AnswerMode {
        if (!isPending) return AnswerMode.SETTLED
        if (pressedAt != null || step != null) return AnswerMode.WAITING
        val f = form
        if (f != null && formFingerprint != null &&
            (config == null || f.kind in config.decisionForms)
        ) return AnswerMode.FORM
        return when (kind) {
            KIND_AWAITING_INPUT -> if (answerableChoices.isNotEmpty()) AnswerMode.CHOICES else AnswerMode.DENY_ONLY
            KIND_AWAITING_PERMISSION -> AnswerMode.APPROVE_DENY
            KIND_TERMINAL_PROMPT ->
                if (answerableChoices.isNotEmpty() && promptFingerprint != null) AnswerMode.CHOICES
                else AnswerMode.INFO
            else -> AnswerMode.INFO
        }
    }

    /**
     * terminal_prompt / native permissions only: may a "Decline (Esc)" button be offered?
     * The daemon may still refuse (409 prompt-unverified) when it cannot prove the dialog.
     */
    fun canDecline(config: ServerConfig?): Boolean =
        isPending && pressedAt == null && step == null && isTerminalPrompt &&
            (config?.terminalPromptDecline == true)

    /**
     * The decision that goes with a choice. For `terminal_prompt` the plain `No…` option is a
     * deny (the contract requires `decision` to agree with `choiceKey`); everything else approves.
     */
    fun decisionFor(choice: ApprovalChoice): Decision =
        if (isTerminalPrompt && choice.label.trim().let { it.equals("No", true) || it.startsWith("No,", true) || it.startsWith("No ", true) })
            Decision.DENY else Decision.APPROVE

    companion object {
        const val KIND_AWAITING_INPUT = "awaiting_input"
        const val KIND_AWAITING_PERMISSION = "awaiting_permission"
        const val KIND_TERMINAL_PROMPT = "terminal_prompt"
    }
}

/** How the UI should present an [Approval]. */
enum class AnswerMode {
    /** Render [Approval.form]; submit with [WmuxClient.answerForm]. */
    FORM,
    /** One button per [Approval.answerableChoices]; submit with [WmuxClient.approve] (choice). Also offer Deny. */
    CHOICES,
    /** Plain Approve / Deny ([WmuxClient.approve] without a choice, [WmuxClient.deny]). */
    APPROVE_DENY,
    /** Cannot be answered with one key (multi-question etc.) — offer Deny (Esc) and "answer at the computer". */
    DENY_ONLY,
    /** Informational: "answer on the computer" (plus Decline if [Approval.canDecline]). */
    INFO,
    /** A phone answer is in flight / was pressed; show a spinner until the record settles. */
    WAITING,
    /** No longer pending (history row). */
    SETTLED,
}

enum class Decision(val wire: String) { APPROVE("approve"), DENY("deny") }

/** `GET /api/approvals`. [recentlyResolved] is newest-first. */
@Serializable
data class ApprovalList(
    val pending: List<Approval> = emptyList(),
    val recentlyResolved: List<Approval> = emptyList(),
)

/**
 * 2xx body of the approval write routes (`POST /api/approvals/<id>`, `/decline`, `/answer`).
 * `durable:false` means the key landed but history will not show it — do NOT retry.
 */
@Serializable
data class ApprovalResponse(
    val state: String? = null,
    val durable: Boolean? = null,
    val pressedAt: Long? = null,
    /** `/decline`: `escape` or `native`. */
    val via: String? = null,
    /** `/answer`: `complete`. */
    val effect: String? = null,
    /** `/answer` 202 / receipt replay. */
    val replayed: Boolean? = null,
    val step: DecisionStep? = null,
    /** HTTP status it came with (200 / 202). */
    val httpStatus: Int = 200,
)

/** `GET /api/approvals/<id>/detail` — the full command / path / URL (or plan). */
@Serializable
data class ApprovalDetail(
    val id: String = "",
    val toolName: String? = null,
    val command: String = "",
    val commandHash: String? = null,
    val commandBytes: Long? = null,
    val truncated: Boolean = false,
)

/** One answer inside a `questions` form. A single-select question takes exactly one key or [other]. */
@OptIn(ExperimentalSerializationApi::class)
@Serializable
data class QuestionAnswer(
    val questionId: String,
    /** Always sent (the daemon requires the array, empty when only [other] is given). */
    @EncodeDefault val keys: List<String> = emptyList(),
    val other: String? = null,
)

@Serializable
internal data class ResolveBody(
    val decision: String,
    val choiceKey: String? = null,
    val promptFingerprint: String? = null,
)

@Serializable
internal data class DeclineBody(val promptFingerprint: String? = null)

@Serializable
internal data class AnswerBody(
    val formFingerprint: String,
    val clientAnswerId: String,
    val action: String? = null,
    val answers: List<QuestionAnswer>? = null,
    val text: String? = null,
)

/** `GET /api/approvals/<id>/answer/<clientAnswerId>` — state: inFlight|done|partial|refused|uncertain. */
@Serializable
data class AnswerReceipt(
    val clientAnswerId: String = "",
    val approvalId: String = "",
    val state: String = "",
    val effect: String? = null,
    val status: Int? = null,
    val result: JsonElement? = null,
)

/** Local checks mirroring the daemon's free-text rules for `text` / `other` (contract §6 /answer). */
object DecisionText {
    const val MAX_UTF16_UNITS = 2000

    /** Null when acceptable, else the daemon's `invalid-text` reason it would hit (`unsafe-text`, `too-wide`). */
    fun problem(text: String, maxCells: Int? = null): String? {
        if (text.isBlank()) return "unsafe-text"
        if (text.length > MAX_UTF16_UNITS) return "too-wide"
        for (c in text) {
            val code = c.code
            if (code < 0x20 || code == 0x7f || code in 0x80..0x9f || code == 0x2028 || code == 0x2029) return "unsafe-text"
        }
        if (maxCells != null && cellWidth(text) > maxCells) return "too-wide"
        return null
    }

    /** Approximate terminal width: East-Asian wide / fullwidth / emoji count two cells. */
    fun cellWidth(text: String): Int {
        var w = 0
        var i = 0
        while (i < text.length) {
            val cp = text.codePointAt(i)
            w += if (isWide(cp)) 2 else 1
            i += Character.charCount(cp)
        }
        return w
    }

    private fun isWide(cp: Int): Boolean =
        (cp in 0x1100..0x115F) || (cp in 0x2E80..0xA4CF) || (cp in 0xAC00..0xD7A3) ||
            (cp in 0xF900..0xFAFF) || (cp in 0xFE30..0xFE4F) || (cp in 0xFF00..0xFF60) ||
            (cp in 0xFFE0..0xFFE6) || (cp in 0x1F300..0x1F64F) || (cp in 0x1F900..0x1F9FF) ||
            (cp in 0x20000..0x3FFFD)
}

/**
 * User-facing interpretation of a refused approval write. Use with the [WmuxApiException]
 * thrown by [WmuxClient.approve] / [WmuxClient.deny] / [WmuxClient.declineApproval] / [WmuxClient.answerForm].
 *
 * @property stillPending the record is still waiting — keep the card (and re-fetch the list).
 * @property refresh re-fetch `/api/approvals` (a fresh record may have replaced this one).
 * @property retryable the same request may be sent again shortly (425, 503, 429 busy).
 * @property message short English copy (logs, tests; shown as-is only when [res] is null).
 * @property res localized copy for a snackbar / notification, formatted with [args]; null = show [message].
 */
data class ApprovalFailure(
    val stillPending: Boolean,
    val refresh: Boolean,
    val retryable: Boolean,
    val message: String,
    @StringRes val res: Int? = null,
    val args: List<Any> = emptyList(),
) {
    companion object {
        fun from(e: WmuxApiException): ApprovalFailure {
            val err = e.error ?: ""
            return when {
                e.status == 401 -> ApprovalFailure(true, false, false, "Not authorized — re-pair this device.", R.string.approval_err_unauthorized)
                e.isReadOnly -> ApprovalFailure(true, false, false, "This device is view-only; answer at the computer.", R.string.approval_err_read_only)
                e.status == 404 -> ApprovalFailure(false, true, false, "This request no longer exists.", R.string.approval_err_gone)
                e.status == 410 -> ApprovalFailure(false, true, false, "The prompt is gone.", R.string.approval_err_prompt_gone)
                err == "already-resolved" -> e.resolvedBy.let { by ->
                    if (by != null) ApprovalFailure(false, true, false, "Already answered by $by.", R.string.approval_err_already_resolved_by, listOf(by))
                    else ApprovalFailure(false, true, false, "Already answered.", R.string.approval_err_already_resolved)
                }
                err == "already-answered" -> ApprovalFailure(true, true, false, "An answer is already in progress.", R.string.approval_err_in_progress)
                err == "prompt-changed" ->
                    if (e.effect == "partial") ApprovalFailure(true, true, false, "Answer stopped part-way; finish it at the computer.", R.string.approval_err_partial)
                    else ApprovalFailure(true, true, false, "The prompt changed on screen. Check it and answer again.", R.string.approval_err_prompt_changed)
                err == "prompt-unverified" -> ApprovalFailure(true, false, false, "Cannot verify the dialog remotely; answer at the computer.", R.string.approval_err_unverified)
                err == "answer-uncertain" -> ApprovalFailure(true, true, false, "The answer may or may not have landed. Check the pane.", R.string.approval_err_uncertain)
                err == "answer-too-soon" -> ApprovalFailure(true, false, true, "Too soon — try again in a moment.", R.string.approval_err_too_soon)
                err == "invalid-choice-key" || err == "invalid-choice" -> ApprovalFailure(true, true, false, "That option is no longer valid.", R.string.approval_err_invalid_choice)
                err == "invalid-text" -> when (e.reason) {
                    "too-wide" -> ApprovalFailure(true, false, false, "Text is too long for the pane.", R.string.approval_err_text_too_long)
                    "matches-placeholder" -> ApprovalFailure(true, false, false, "Text reads like the placeholder; rephrase it.", R.string.approval_err_text_placeholder)
                    else -> ApprovalFailure(true, false, false, "Text contains characters that cannot be typed.", R.string.approval_err_text_unsafe)
                }
                err == "agent-unavailable" || e.status == 503 -> ApprovalFailure(true, false, true, "The agent could not be reached. Retry.", R.string.approval_err_agent_unavailable)
                e.status == 501 -> when (e.reason) {
                    "needs-v2" -> ApprovalFailure(true, false, false, "This question needs more than one key; answer it at the computer or cancel it.", R.string.approval_err_needs_v2)
                    "screen-unreadable" -> ApprovalFailure(true, false, false, "The pane cannot be read right now; answer at the computer.", R.string.approval_err_screen_unreadable)
                    else -> ApprovalFailure(true, false, false, "wmux cannot answer this agent remotely. Open the pane on the computer.", R.string.approval_err_unsupported_agent)
                }
                else -> (e.detail ?: e.message).let { raw ->
                    if (raw != null) ApprovalFailure(true, true, e.status >= 500, raw)
                    else ApprovalFailure(true, true, e.status >= 500, "Request failed.", R.string.approval_err_request_failed)
                }
            }
        }
    }
}
