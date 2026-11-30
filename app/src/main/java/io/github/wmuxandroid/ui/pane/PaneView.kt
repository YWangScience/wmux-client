package io.github.wmuxandroid.ui.pane

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.ui.draw.clip
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.MenuOpen
import androidx.compose.material.icons.filled.Menu
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.ExpandLess
import androidx.compose.material.icons.filled.ExpandMore
import androidx.compose.material.icons.filled.FitScreen
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.TextDecrease
import androidx.compose.material.icons.filled.TextIncrease
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.github.wmuxandroid.R
import io.github.wmuxandroid.net.Approval
import io.github.wmuxandroid.net.ConnState
import io.github.wmuxandroid.net.ServerConfig
import io.github.wmuxandroid.net.SessionRow
import io.github.wmuxandroid.terminal.TerminalPane
import io.github.wmuxandroid.ui.common.LiveState
import io.github.wmuxandroid.ui.common.StatusChip
import io.github.wmuxandroid.ui.common.livenessLabel
import io.github.wmuxandroid.ui.fleet.ApprovalActions
import io.github.wmuxandroid.ui.fleet.ApprovalCard
import io.github.wmuxandroid.ui.fleet.agentChip
import io.github.wmuxandroid.ui.theme.StatusColors

/**
 * One pane: header (name, agent state, connection), banners, inline approvals for this pane, and
 * the terminal. Applies `imePadding` so the bottom rows and the extra-keys bar stay above the IME.
 */
@Composable
fun PaneView(
    session: PaneSession,
    row: SessionRow?,
    config: ServerConfig?,
    fleetLiveness: LiveState?,
    approvals: List<Approval>,
    busyApprovals: Set<String>,
    approvalActions: ApprovalActions,
    onBack: (() -> Unit)?,
    onClosePane: (() -> Unit)?,
    modifier: Modifier = Modifier,
    /** Wide layout only: whether the Fleet list is collapsed, and the toggle for it. */
    listHidden: Boolean = false,
    onToggleList: (() -> Unit)? = null,
    /** Local name the user gave this pane on this device (shown instead of the daemon's name). */
    alias: String? = null,
) {
    val st by session.state.collectAsStateWithLifecycle()
    val showChat by session.showChat.collectAsStateWithLifecycle()
    val fits by session.controller.gridSize.collectAsStateWithLifecycle()
    // The computer's grid is wider than what fits at the user's font: offer a one-shot fit.
    val widerThanView = st.cols != null && fits != null && st.cols!! > fits!!.first
    val allowInput = config?.allowInput == true && !st.inputRefused
    var menu by remember { mutableStateOf(false) }
    var confirmClose by remember { mutableStateOf(false) }
    var approvalsExpanded by remember(session.sessionId) { mutableStateOf(true) }

    // The terminal palette follows the app's scheme (Settings → Terminal palette).
    session.controller.lightTheme = io.github.wmuxandroid.ui.theme.LocalLightTheme.current

    // Keep the screen on while a pane is open.
    val view = LocalView.current
    DisposableEffect(view) {
        view.keepScreenOn = true
        onDispose { view.keepScreenOn = false }
    }
    // Agents (Claude Code, Codex) understand CSI-u modified keys; plain shells may not.
    val agentAlive = row?.agentAlive == true
    LaunchedEffect(session, agentAlive) { session.controller.remoteAcceptsCsiU = agentAlive }

    Column(modifier.fillMaxSize().imePadding()) {
        // ── header ──
        Surface(color = MaterialTheme.colorScheme.surfaceContainerLow) {
            Row(
                Modifier.fillMaxWidth().heightIn(min = io.github.wmuxandroid.ui.fleet.TOP_BAR_HEIGHT_DP.dp).padding(start = if (onBack == null && onToggleList == null) 12.dp else 0.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                if (onBack != null) {
                    IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, stringResource(R.string.back)) }
                }
                if (onToggleList != null) {
                    IconButton(onClick = onToggleList) {
                        Icon(
                            if (listHidden) Icons.Filled.Menu else Icons.AutoMirrored.Filled.MenuOpen,
                            stringResource(if (listHidden) R.string.pane_show_list else R.string.pane_hide_list),
                        )
                    }
                }
                Column(Modifier.weight(1f)) {
                    Text(
                        alias ?: row?.displayName ?: session.sessionId,
                        style = MaterialTheme.typography.titleSmall,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    Row(horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) {
                        row?.agentChip()?.let { StatusChip(it, MaterialTheme.colorScheme.secondary) }
                        val live = newest(st.liveness, fleetLiveness)
                        when {
                            st.ended -> StatusChip(stringResource(R.string.pane_ended_short), StatusColors.Danger)
                            live != null -> {
                                val (label, color) = livenessLabel(live.state, live.tool)
                                StatusChip(label, color)
                            }
                        }
                        if (st.cols != null && st.rows != null) {
                            Text(
                                "${st.cols}×${st.rows}" + if (st.deskOwnsSize) " · " + stringResource(R.string.pane_desk_size) else "",
                                style = MaterialTheme.typography.labelSmall,
                                color = MaterialTheme.colorScheme.outline,
                                maxLines = 1,
                            )
                        }
                    }
                }
                ViewSwitch(showChat, onChange = { session.showChat.value = it })
                ConnDot(st.conn, st.ended)
                if (widerThanView && !showChat) {
                    // The computer dictates the grid; the font never shrinks on its own any more,
                    // so offer fitting the width as an explicit one-shot.
                    IconButton(onClick = { session.controller.fitWidth() }) {
                        Icon(Icons.Filled.FitScreen, stringResource(R.string.pane_fit_width))
                    }
                }
                if (!showChat) {
                    IconButton(onClick = { session.controller.fontSizeSp -= 1f }) {
                        Icon(Icons.Filled.TextDecrease, stringResource(R.string.pane_font_smaller))
                    }
                    IconButton(onClick = { session.controller.fontSizeSp += 1f }) {
                        Icon(Icons.Filled.TextIncrease, stringResource(R.string.pane_font_larger))
                    }
                }
                if (onClosePane != null) {
                    Box {
                        IconButton(onClick = { menu = true }) { Icon(Icons.Filled.MoreVert, stringResource(R.string.more)) }
                        DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                            DropdownMenuItem(
                                text = { Text(stringResource(R.string.pane_close)) },
                                leadingIcon = { Icon(Icons.Filled.Close, null) },
                                onClick = { menu = false; confirmClose = true },
                            )
                        }
                    }
                }
            }
        }

        // ── banners ──
        when {
            st.ended -> PaneBanner(stringResource(R.string.pane_ended), StatusColors.Danger)
            st.conn == ConnState.UNAUTHORIZED -> PaneBanner(stringResource(R.string.err_unknown_device), StatusColors.Danger)
            st.conn == ConnState.CONNECTING -> PaneBanner(stringResource(R.string.pane_connecting), StatusColors.Idle, progress = true)
            st.conn == ConnState.RECONNECTING -> PaneBanner(
                stringResource(R.string.pane_reconnecting) + (st.connMessage?.let { " ($it)" } ?: ""),
                StatusColors.Permission, progress = true,
            )
        }
        if (config != null && !allowInput && !showChat) {
            PaneBanner(stringResource(R.string.pane_read_only), StatusColors.Idle)
        }
        if (!showChat) st.omittedBytes?.let { PaneBanner(stringResource(R.string.pane_history_omitted, formatBytes(it)), StatusColors.Idle) }

        if (approvals.isNotEmpty()) {
            Surface(color = MaterialTheme.colorScheme.surfaceContainer) {
                Column {
                    Row(
                        Modifier.fillMaxWidth().padding(start = 12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(
                            stringResource(R.string.pane_approvals_waiting, approvals.size),
                            style = MaterialTheme.typography.labelLarge,
                            color = StatusColors.Input,
                            modifier = Modifier.weight(1f),
                        )
                        IconButton(onClick = { approvalsExpanded = !approvalsExpanded }) {
                            Icon(if (approvalsExpanded) Icons.Filled.ExpandLess else Icons.Filled.ExpandMore, null)
                        }
                    }
                    if (approvalsExpanded) {
                        Column(
                            Modifier.heightIn(max = 320.dp).verticalScroll(rememberScrollState()).padding(horizontal = 8.dp, vertical = 4.dp),
                            verticalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            approvals.forEach { a ->
                                ApprovalCard(
                                    approval = a,
                                    paneLabel = null,
                                    config = config,
                                    busy = a.id in busyApprovals,
                                    actions = approvalActions,
                                    onOpenPane = null,
                                )
                            }
                        }
                    }
                    HorizontalDivider()
                }
            }
        }

        // ── terminal, or the conversation ──
        if (showChat) {
            ChatView(
                feed = session.chat,
                allowTranscript = config?.allowTranscript == true,
                modifier = Modifier.weight(1f).fillMaxWidth(),
            )
        } else {
            TerminalPane(
                controller = session.controller,
                onInput = session::onInput,
                inputEnabled = allowInput && !st.ended,
                modifier = Modifier.weight(1f).fillMaxWidth(),
            )
        }
    }

    if (confirmClose && onClosePane != null) {
        AlertDialog(
            onDismissRequest = { confirmClose = false },
            title = { Text(stringResource(R.string.pane_close_title, row?.displayName ?: session.sessionId)) },
            text = { Text(stringResource(R.string.pane_close_body)) },
            confirmButton = {
                TextButton(onClick = { confirmClose = false; onClosePane() }) {
                    Text(stringResource(R.string.pane_close), color = MaterialTheme.colorScheme.error)
                }
            },
            dismissButton = { TextButton(onClick = { confirmClose = false }) { Text(stringResource(R.string.cancel)) } },
        )
    }
}

/** "Terminal | Chat" (终端 | 对话) switch in the pane header. */
@Composable
private fun ViewSwitch(showChat: Boolean, onChange: (Boolean) -> Unit) {
    val shape = androidx.compose.foundation.shape.RoundedCornerShape(8.dp)
    Row(
        Modifier
            .padding(horizontal = 4.dp)
            .border(1.dp, MaterialTheme.colorScheme.outlineVariant, shape)
            .clip(shape),
    ) {
        listOf(false to R.string.view_terminal, true to R.string.view_chat).forEach { (chat, label) ->
            val selected = chat == showChat
            Text(
                stringResource(label),
                style = MaterialTheme.typography.labelMedium,
                color = if (selected) MaterialTheme.colorScheme.onSecondaryContainer else MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 1,
                modifier = Modifier
                    .background(if (selected) MaterialTheme.colorScheme.secondaryContainer else Color.Transparent)
                    .clickable(enabled = !selected) { onChange(chat) }
                    .padding(horizontal = 10.dp, vertical = 6.dp),
            )
        }
    }
}

private fun newest(a: LiveState?, b: LiveState?): LiveState? = when {
    a == null -> b
    b == null -> a
    b.at > a.at -> b
    else -> a
}

@Composable
private fun ConnDot(conn: ConnState, ended: Boolean) {
    val color = when {
        ended -> StatusColors.Idle
        conn == ConnState.OPEN -> StatusColors.Ok
        conn == ConnState.UNAUTHORIZED || conn == ConnState.CLOSED -> StatusColors.Danger
        else -> StatusColors.Permission
    }
    Surface(color = color, shape = MaterialTheme.shapes.extraLarge, modifier = Modifier.padding(horizontal = 6.dp).size(8.dp)) {}
}

@Composable
private fun PaneBanner(text: String, color: Color, progress: Boolean = false) {
    Surface(color = color.copy(alpha = 0.16f), modifier = Modifier.fillMaxWidth()) {
        Row(Modifier.padding(horizontal = 12.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
            if (progress) {
                CircularProgressIndicator(Modifier.size(14.dp), strokeWidth = 2.dp, color = color)
                Text("  ", style = MaterialTheme.typography.bodySmall)
            }
            Text(text, style = MaterialTheme.typography.bodySmall)
        }
    }
}

private fun formatBytes(n: Long): String = when {
    n >= 1_048_576 -> String.format("%.1f MB", n / 1_048_576.0)
    n >= 1024 -> String.format("%.1f KB", n / 1024.0)
    else -> "$n B"
}
