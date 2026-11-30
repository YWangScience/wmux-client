package io.github.wmuxandroid.ui.fleet

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.OpenInNew
import androidx.compose.material.icons.filled.WarningAmber
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.github.wmuxandroid.R
import io.github.wmuxandroid.net.AnswerMode
import io.github.wmuxandroid.net.Approval
import io.github.wmuxandroid.net.ApprovalChoice
import io.github.wmuxandroid.net.Decision
import io.github.wmuxandroid.net.DecisionForm
import io.github.wmuxandroid.net.QuestionAnswer
import io.github.wmuxandroid.net.ServerConfig
import io.github.wmuxandroid.ui.common.StatusChip
import io.github.wmuxandroid.ui.theme.StatusColors

/** Callbacks a card needs; implemented by [FleetViewModel]. */
interface ApprovalActions {
    fun approve(a: Approval, choice: ApprovalChoice? = null)
    fun deny(a: Approval)
    fun decline(a: Approval)
    fun answerForm(a: Approval, action: String?, answers: List<QuestionAnswer>?, text: String?)
}

fun FleetViewModel.asApprovalActions() = object : ApprovalActions {
    override fun approve(a: Approval, choice: ApprovalChoice?) = this@asApprovalActions.approve(a, choice)
    override fun deny(a: Approval) = this@asApprovalActions.deny(a)
    override fun decline(a: Approval) = this@asApprovalActions.decline(a)
    override fun answerForm(a: Approval, action: String?, answers: List<QuestionAnswer>?, text: String?) =
        this@asApprovalActions.answerForm(a, action, answers, text)
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun ApprovalCard(
    approval: Approval,
    paneLabel: String?,
    config: ServerConfig?,
    busy: Boolean,
    actions: ApprovalActions,
    onOpenPane: (() -> Unit)?,
    modifier: Modifier = Modifier,
) {
    val critical = approval.isCritical
    // A critical (destructive-looking) request gets a second, explicit confirmation before approving.
    var pendingConfirm by remember(approval.id) { mutableStateOf<(() -> Unit)?>(null) }
    val raw = actions
    @Suppress("NAME_SHADOWING")
    val actions: ApprovalActions = remember(approval.id, raw, critical) {
        if (!critical) raw else object : ApprovalActions by raw {
            override fun approve(a: Approval, choice: ApprovalChoice?) {
                if (choice != null && a.decisionFor(choice) == Decision.DENY) raw.approve(a, choice)
                else pendingConfirm = { raw.approve(a, choice) }
            }
        }
    }
    pendingConfirm?.let { go ->
        AlertDialog(
            onDismissRequest = { pendingConfirm = null },
            title = { Text(stringResource(R.string.approval_confirm_title)) },
            text = { Text(approval.title) },
            confirmButton = {
                TextButton(onClick = { pendingConfirm = null; go() }) {
                    Text(stringResource(R.string.approval_approve), color = MaterialTheme.colorScheme.error)
                }
            },
            dismissButton = { TextButton(onClick = { pendingConfirm = null }) { Text(stringResource(R.string.cancel)) } },
        )
    }
    var showTail by remember(approval.id) { mutableStateOf(false) }
    Card(
        modifier = modifier.fillMaxWidth(),
        colors = CardDefaults.cardColors(
            containerColor = if (critical) MaterialTheme.colorScheme.errorContainer else MaterialTheme.colorScheme.tertiaryContainer,
        ),
    ) {
        Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Icon(Icons.Filled.WarningAmber, null, tint = if (critical) StatusColors.Danger else StatusColors.Input, modifier = Modifier.size(18.dp))
                Text(
                    listOfNotNull(approval.agent, paneLabel).joinToString(" · ").ifBlank { stringResource(R.string.approval_generic) },
                    style = MaterialTheme.typography.labelLarge,
                    modifier = Modifier.weight(1f),
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                if (critical) StatusChip(stringResource(R.string.approval_critical), StatusColors.Danger)
                if (onOpenPane != null) {
                    TextButton(onClick = onOpenPane, contentPadding = ButtonDefaults.TextButtonWithIconContentPadding) {
                        Icon(Icons.AutoMirrored.Filled.OpenInNew, null, modifier = Modifier.size(16.dp))
                        Text(" " + stringResource(R.string.approval_open_pane), style = MaterialTheme.typography.labelMedium)
                    }
                }
            }
            Text(approval.title, style = MaterialTheme.typography.bodyLarge)
            val sub = approval.toolInputSummary?.takeIf { it.isNotBlank() && !approval.title.contains(it) }
            if (sub != null) {
                Surface(color = MaterialTheme.colorScheme.surfaceContainerLowest, shape = RoundedCornerShape(6.dp)) {
                    Text(
                        sub,
                        modifier = Modifier.padding(8.dp).fillMaxWidth(),
                        fontFamily = FontFamily.Monospace,
                        style = MaterialTheme.typography.bodySmall,
                        maxLines = 8,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
            approval.screenTail?.takeIf { it.isNotBlank() }?.let { tail ->
                TextButton(onClick = { showTail = !showTail }, contentPadding = ButtonDefaults.TextButtonContentPadding) {
                    Text(
                        stringResource(if (showTail) R.string.approval_hide_screen else R.string.approval_show_screen),
                        style = MaterialTheme.typography.labelMedium,
                    )
                }
                if (showTail) {
                    Surface(color = MaterialTheme.colorScheme.surfaceContainerLowest, shape = RoundedCornerShape(6.dp)) {
                        Text(
                            tail,
                            modifier = Modifier.padding(8.dp).fillMaxWidth(),
                            fontFamily = FontFamily.Monospace,
                            style = MaterialTheme.typography.bodySmall,
                        )
                    }
                }
            }
            approval.reason?.takeIf { it.isNotBlank() }?.let {
                Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }

            if (busy) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
                    Text("  " + stringResource(R.string.approval_sending), style = MaterialTheme.typography.bodySmall)
                }
                return@Column
            }

            when (approval.answerMode(config)) {
                AnswerMode.FORM -> approval.form?.let { DecisionFormView(approval, it, actions) }
                AnswerMode.CHOICES -> FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    approval.answerableChoices.forEach { ch ->
                        val isNo = approval.isTerminalPrompt && approval.decisionFor(ch) == io.github.wmuxandroid.net.Decision.DENY
                        if (isNo) {
                            OutlinedButton(onClick = { actions.approve(approval, ch) }) { Text(choiceLabel(ch)) }
                        } else {
                            Button(onClick = { actions.approve(approval, ch) }) { Text(choiceLabel(ch)) }
                        }
                    }
                    if (!approval.isTerminalPrompt) {
                        OutlinedButton(onClick = { actions.deny(approval) }) { Text(stringResource(R.string.approval_dismiss)) }
                    } else if (approval.canDecline(config)) {
                        TextButton(onClick = { actions.decline(approval) }) { Text(stringResource(R.string.approval_decline)) }
                    }
                }
                AnswerMode.APPROVE_DENY -> Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Button(onClick = { actions.approve(approval) }) { Text(stringResource(R.string.approval_approve)) }
                    OutlinedButton(
                        onClick = { actions.deny(approval) },
                        colors = ButtonDefaults.outlinedButtonColors(contentColor = MaterialTheme.colorScheme.error),
                    ) { Text(stringResource(R.string.approval_deny)) }
                }
                AnswerMode.DENY_ONLY -> Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(stringResource(R.string.approval_answer_at_computer), style = MaterialTheme.typography.bodySmall)
                    OutlinedButton(onClick = { actions.deny(approval) }) { Text(stringResource(R.string.approval_dismiss)) }
                }
                AnswerMode.INFO -> Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(stringResource(R.string.approval_answer_at_computer), style = MaterialTheme.typography.bodySmall)
                    if (approval.canDecline(config)) {
                        OutlinedButton(onClick = { actions.decline(approval) }) { Text(stringResource(R.string.approval_decline)) }
                    }
                }
                AnswerMode.WAITING -> Row(verticalAlignment = Alignment.CenterVertically) {
                    CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
                    val step = approval.step
                    Text(
                        "  " + if (step != null && step.total > 0) stringResource(R.string.approval_step, step.index, step.total)
                        else stringResource(R.string.approval_waiting),
                        style = MaterialTheme.typography.bodySmall,
                    )
                }
                AnswerMode.SETTLED -> Unit
            }
        }
    }
}

private fun choiceLabel(c: ApprovalChoice) = if (c.label.isBlank()) c.key else "${c.key}. ${c.label}"

/** Decision form (v2): questions with options (+ "other"), or a list of actions (plan / permission). */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun DecisionFormView(approval: Approval, form: DecisionForm, actions: ApprovalActions) {
    val picked = remember(approval.formFingerprint) { mutableStateMapOf<String, Set<String>>() }
    val other = remember(approval.formFingerprint) { mutableStateMapOf<String, String>() }
    var text by remember(approval.formFingerprint) { mutableStateOf("") }

    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        form.questions.forEach { q ->
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                q.header?.takeIf { it.isNotBlank() }?.let { Text(it, style = MaterialTheme.typography.labelMedium) }
                if (q.text.isNotBlank()) Text(q.text, style = MaterialTheme.typography.bodyMedium)
                FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    q.options.forEach { opt ->
                        val sel = picked[q.id].orEmpty()
                        FilterChip(
                            selected = opt.key in sel,
                            onClick = {
                                picked[q.id] = if (q.multiSelect) {
                                    if (opt.key in sel) sel - opt.key else sel + opt.key
                                } else {
                                    other.remove(q.id)
                                    setOf(opt.key)
                                }
                            },
                            label = { Text(opt.label.ifBlank { opt.key }) },
                        )
                    }
                }
                if (q.allowOther) {
                    OutlinedTextField(
                        value = other[q.id].orEmpty(),
                        onValueChange = {
                            other[q.id] = it
                            if (!q.multiSelect && it.isNotEmpty()) picked.remove(q.id)
                        },
                        label = { Text(stringResource(R.string.approval_other)) },
                        modifier = Modifier.fillMaxWidth(),
                    )
                }
            }
        }

        if (form.questions.isNotEmpty()) {
            val complete = form.questions.all { q -> picked[q.id].orEmpty().isNotEmpty() || other[q.id].orEmpty().isNotBlank() }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Button(
                    enabled = complete,
                    onClick = {
                        val answers = form.questions.map { q ->
                            QuestionAnswer(q.id, picked[q.id].orEmpty().toList(), other[q.id]?.takeIf { it.isNotBlank() })
                        }
                        actions.answerForm(approval, if (form.actions.any { it.id == "submit" }) "submit" else null, answers, null)
                    },
                ) { Text(stringResource(R.string.approval_submit)) }
                OutlinedButton(onClick = { actions.answerForm(approval, "deny", null, null) }) {
                    Text(stringResource(R.string.cancel))
                }
            }
        } else {
            if (form.actions.any { it.needsText }) {
                OutlinedTextField(
                    value = text,
                    onValueChange = { text = it },
                    label = { Text(stringResource(R.string.approval_feedback)) },
                    modifier = Modifier.fillMaxWidth(),
                    minLines = 2,
                )
            }
            FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                form.actions.forEach { act ->
                    val deny = act.id == "deny" || act.id == "reject"
                    if (deny) {
                        OutlinedButton(onClick = { actions.answerForm(approval, act.id, null, null) }) { Text(act.label.ifBlank { act.id }) }
                    } else {
                        Button(
                            onClick = { actions.answerForm(approval, act.id, null, if (act.needsText) text.takeIf { it.isNotBlank() } else null) },
                        ) { Text(act.label.ifBlank { act.id }) }
                    }
                }
            }
        }
    }
}
