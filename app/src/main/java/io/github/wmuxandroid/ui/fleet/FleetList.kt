package io.github.wmuxandroid.ui.fleet

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.ArrowDownward
import androidx.compose.material.icons.filled.ArrowUpward
import androidx.compose.material.icons.filled.Clear
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.CloudOff
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.RestartAlt
import androidx.compose.material.icons.filled.PushPin
import androidx.compose.material.icons.filled.Terminal
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Checkbox
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.github.wmuxandroid.R
import io.github.wmuxandroid.net.SessionRow
import io.github.wmuxandroid.ui.common.StatusChip
import io.github.wmuxandroid.ui.common.asString
import io.github.wmuxandroid.ui.common.livenessLabel
import io.github.wmuxandroid.ui.theme.StatusColors
import sh.calvin.reorderable.ReorderableItem
import sh.calvin.reorderable.rememberReorderableLazyListState

/** A workspace group in the Fleet list, in first-seen order. */
data class WorkspaceGroup(
    val key: String,
    val name: String?,
    val workspaceId: String?,
    val rows: List<SessionRow>,
    /** Desktop sidebar fields (when the computer's desktop app is attached). */
    val pinned: Boolean = false,
    val color: String? = null,
    /** A fan-out task workspace drawn under its owner. */
    val nested: Boolean = false,
)

fun groupByWorkspace(rows: List<SessionRow>): List<WorkspaceGroup> {
    val map = LinkedHashMap<String, MutableList<SessionRow>>()
    rows.forEach { r -> map.getOrPut(r.workspaceId ?: r.workspace ?: "") { mutableListOf() } += r }
    return map.map { (k, list) ->
        val first = list.first()
        WorkspaceGroup(k, first.workspace?.takeIf { it.isNotBlank() }, first.workspaceId, list)
    }
}

/** Agent name to show on a chip, or null when no agent runs there (agentAlive is the presence signal). */
fun SessionRow.agentChip(): String? {
    val name = lastDetectedAgent?.takeIf { it.isNotBlank() } ?: agent?.takeIf { it.isNotBlank() } ?: return null
    return when (agentAlive) {
        true -> name
        false -> null
        null -> agent?.takeIf { it.isNotBlank() }
    }
}

private const val KEY_GROUP = "g:"
private const val KEY_PANE = "s:"
/** [dragKind] while a group header is dragged; a pane drag uses `"p:" + groupKey`. */
private const val DRAG_GROUP = "group"

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun FleetList(
    vm: FleetViewModel,
    state: FleetState,
    selectedId: String?,
    onOpen: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    DisposableEffect(vm) {
        vm.listShown()
        onDispose { vm.listHidden() }
    }
    val allowInput = state.config?.allowInput == true
    // Local copy of the order: a drag must re-sort the list in the same frame (the library waits
    // for the layout to change). It is saved to the ViewModel / disk when the drag ends.
    var order by remember { mutableStateOf(state.paneOrder) }
    LaunchedEffect(state.paneOrder) { order = state.paneOrder }
    val groups = remember(state.sessions, order) { applyOrder(groupForFleet(state.sessions, state.workspaces), order) }
    val labels = remember(state.sessions, state.aliases) { state.sessions.associate { it.id to state.nameOf(it) } }
    val approvalActions = remember(vm) { vm.asApprovalActions() }
    var closing by remember { mutableStateOf<SessionRow?>(null) }
    var renaming by remember { mutableStateOf<SessionRow?>(null) }
    var renamingGroup by remember { mutableStateOf<WorkspaceGroup?>(null) }

    val haptic = LocalHapticFeedback.current
    var dragKind by remember { mutableStateOf<String?>(null) }
    var moves by remember { mutableIntStateOf(0) }
    val listState = rememberLazyListState()
    val reorderState = rememberReorderableLazyListState(listState) { from, to ->
        val f = from.key as? String ?: return@rememberReorderableLazyListState
        val t = to.key as? String ?: return@rememberReorderableLazyListState
        val current = applyOrder(groupForFleet(state.sessions, state.workspaces), order)
        val next = when {
            f.startsWith(KEY_PANE) && t.startsWith(KEY_PANE) -> movePane(current, f.removePrefix(KEY_PANE), t.removePrefix(KEY_PANE))
            f.startsWith(KEY_GROUP) && t.startsWith(KEY_GROUP) -> moveGroup(current, f.removePrefix(KEY_GROUP), t.removePrefix(KEY_GROUP))
            else -> null
        } ?: return@rememberReorderableLazyListState
        order = next.toPaneOrder()
        moves++
        haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
    }
    fun dragEnded() {
        dragKind = null
        vm.savePaneOrder(order)
    }

    // No pull-to-refresh: the list polls every few seconds (and the bar has Refresh), and the
    // pull indicator swallowed the top-edge stretch. Both ends now get the system stretch overscroll.
    Box(modifier = modifier.fillMaxSize()) {
        LazyColumn(
            state = listState,
            modifier = Modifier.fillMaxSize(),
            contentPadding = PaddingValues(start = 12.dp, end = 12.dp, top = 4.dp, bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            state.pollError?.let { err ->
                item(key = "pollError") { Banner(Icons.Filled.CloudOff, err.asString(), StatusColors.Permission) }
            }
            if (state.config != null && !allowInput) {
                item(key = "readOnly") { Banner(Icons.Filled.Lock, stringResource(R.string.fleet_read_only), StatusColors.Idle) }
            }
            if (state.approvals.isNotEmpty()) {
                item(key = "attnHeader") { SectionHeader(stringResource(R.string.fleet_needs_attention, state.approvals.size), StatusColors.Input) }
                items(state.approvals, key = { "a:" + it.id }) { a ->
                    ApprovalCard(
                        approval = a,
                        paneLabel = labels[a.sessionId],
                        config = state.config,
                        busy = a.id in state.busyApprovals,
                        actions = approvalActions,
                        onOpenPane = if (a.sessionId.isNotBlank() && labels.containsKey(a.sessionId)) ({ onOpen(a.sessionId) }) else null,
                    )
                }
            }
            if (state.sessions.isEmpty() && state.config != null) {
                item(key = "empty") {
                    Text(
                        stringResource(R.string.fleet_empty),
                        modifier = Modifier.padding(16.dp),
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
            groups.forEachIndexed { gi, g ->
                val groupKey = KEY_GROUP + g.key
                item(key = groupKey) {
                    // A group header is a drop target only while another header is dragged.
                    ReorderableItem(reorderState, key = groupKey, enabled = dragKind == null || dragKind == DRAG_GROUP) { isDragging ->
                        var menu by remember { mutableStateOf(false) }
                        var movesAtStart by remember { mutableIntStateOf(0) }
                        GroupHeader(
                            group = g,
                            dragging = isDragging,
                            canMoveUp = gi > 0,
                            canMoveDown = gi < groups.lastIndex,
                            allowInput = allowInput,
                            creatingPane = state.creatingPane,
                            menu = menu,
                            onMenu = { menu = it },
                            onNewPane = { vm.createPane(g.workspaceId, g.rows.firstNotNullOfOrNull { it.spawnCwd }) },
                            onMove = { delta -> vm.moveGroup(g.key, delta) },
                            hasLocalOrder = order.groups.isNotEmpty() || order.panes.isNotEmpty(),
                            displayName = state.groupNameOf(g),
                            onRename = { renamingGroup = g },
                            onResetOrder = { vm.savePaneOrder(io.github.wmuxandroid.data.PaneOrder()) },
                            modifier = Modifier.longPressDraggableHandle(
                                onDragStarted = {
                                    dragKind = DRAG_GROUP
                                    movesAtStart = moves
                                    haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                },
                                onDragStopped = {
                                    // A long press that never moved opens the header menu instead.
                                    if (moves == movesAtStart) menu = true
                                    dragEnded()
                                },
                            ),
                        )
                    }
                }
                items(g.rows, key = { KEY_PANE + it.id }) { row ->
                    val paneKey = KEY_PANE + row.id
                    val paneDrag = "p:" + g.key
                    // A pane is a drop target only while a pane of the same group is dragged.
                    ReorderableItem(reorderState, key = paneKey, enabled = dragKind == null || dragKind == paneDrag) { isDragging ->
                        var menu by remember { mutableStateOf(false) }
                        var movesAtStart by remember { mutableIntStateOf(0) }
                        SessionRowItem(
                            row = row,
                            alias = state.aliases[row.id],
                            state = state,
                            selected = row.id == selectedId,
                            dragging = isDragging,
                            pendingApprovals = state.approvals.count { it.sessionId == row.id },
                            canClose = allowInput,
                            menu = menu,
                            onMenu = { menu = it },
                            // Ignore the tap that some long-press releases still deliver.
                            onClick = { if (dragKind == null) onOpen(row.id) },
                            onRename = { renaming = row },
                            onClose = { closing = row },
                            handle = Modifier.longPressDraggableHandle(
                                onDragStarted = {
                                    dragKind = paneDrag
                                    movesAtStart = moves
                                    haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                },
                                onDragStopped = {
                                    // A long press that never moved opens the row menu (Rename / Close).
                                    if (moves == movesAtStart) menu = true
                                    dragEnded()
                                },
                            ),
                        )
                    }
                }
            }
        }
    }

    closing?.let { row ->
        AlertDialog(
            onDismissRequest = { closing = null },
            title = { Text(stringResource(R.string.pane_close_title, state.nameOf(row))) },
            text = { Text(stringResource(R.string.pane_close_body)) },
            confirmButton = {
                TextButton(onClick = { vm.closePane(row.id); closing = null }) {
                    Text(stringResource(R.string.pane_close), color = MaterialTheme.colorScheme.error)
                }
            },
            dismissButton = { TextButton(onClick = { closing = null }) { Text(stringResource(R.string.cancel)) } },
        )
    }

    renamingGroup?.let { g ->
        RenameGroupDialog(
            original = g.name ?: stringResource(R.string.fleet_no_workspace),
            current = state.groupNameOf(g) ?: "",
            onDismiss = { renamingGroup = null },
            onSave = { name ->
                vm.renameGroup(g, name)
                renamingGroup = null
            },
        )
    }

    renaming?.let { row ->
        RenamePaneDialog(
            row = row,
            alias = state.aliases[row.id],
            canRenameClaude = allowInput && row.runsClaude(),
            onDismiss = { renaming = null },
            onSave = { name, alsoClaude ->
                vm.renamePane(row, name, alsoClaude)
                renaming = null
            },
        )
    }
}

@Composable
private fun SectionHeader(text: String, color: androidx.compose.ui.graphics.Color, modifier: Modifier = Modifier) {
    Text(
        text.uppercase(),
        modifier = modifier.padding(start = 4.dp, top = 12.dp, bottom = 4.dp),
        style = MaterialTheme.typography.labelMedium,
        color = color,
        maxLines = 1,
        overflow = TextOverflow.Ellipsis,
    )
}

@Composable
private fun GroupHeader(
    group: WorkspaceGroup,
    dragging: Boolean,
    canMoveUp: Boolean,
    canMoveDown: Boolean,
    allowInput: Boolean,
    creatingPane: Boolean,
    menu: Boolean,
    onMenu: (Boolean) -> Unit,
    onNewPane: () -> Unit,
    onMove: (Int) -> Unit,
    modifier: Modifier = Modifier,
    /** The user dragged a local order: offer going back to the computer's order. */
    hasLocalOrder: Boolean = false,
    onResetOrder: () -> Unit = {},
    /** The name to show (a local alias, else the computer's), and the rename action. */
    displayName: String? = group.name,
    onRename: () -> Unit = {},
) {
    Surface(
        color = if (dragging) MaterialTheme.colorScheme.surfaceContainerHighest else MaterialTheme.colorScheme.surface.copy(alpha = 0f),
        shape = MaterialTheme.shapes.small,
        shadowElevation = if (dragging) 6.dp else 0.dp,
        modifier = modifier.fillMaxWidth(),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            if (group.nested) Text("↳", color = MaterialTheme.colorScheme.outline, modifier = Modifier.padding(start = 8.dp))
            workspaceColor(group.color)?.let { c ->
                Surface(color = c, shape = MaterialTheme.shapes.extraLarge, modifier = Modifier.padding(start = 8.dp).size(8.dp)) {}
            }
            if (group.pinned) {
                Icon(
                    Icons.Filled.PushPin, stringResource(R.string.fleet_pinned),
                    tint = MaterialTheme.colorScheme.outline,
                    modifier = Modifier.padding(start = 6.dp).size(14.dp),
                )
            }
            SectionHeader(displayName ?: stringResource(R.string.fleet_no_workspace), MaterialTheme.colorScheme.onSurfaceVariant, Modifier.weight(1f))
            if (allowInput) {
                IconButton(onClick = onNewPane, enabled = !creatingPane) {
                    Icon(Icons.Filled.Add, stringResource(R.string.fleet_new_pane_here))
                }
            }
            run {
                Box {
                    IconButton(onClick = { onMenu(true) }) {
                        Icon(Icons.Filled.MoreVert, stringResource(R.string.more), tint = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                    DropdownMenu(expanded = menu, onDismissRequest = { onMenu(false) }) {
                        DropdownMenuItem(
                            text = { Text(stringResource(R.string.fleet_group_rename)) },
                            leadingIcon = { Icon(Icons.Filled.Edit, null) },
                            onClick = { onMenu(false); onRename() },
                        )
                        DropdownMenuItem(
                            text = { Text(stringResource(R.string.fleet_group_move_up)) },
                            leadingIcon = { Icon(Icons.Filled.ArrowUpward, null) },
                            enabled = canMoveUp,
                            onClick = { onMenu(false); onMove(-1) },
                        )
                        DropdownMenuItem(
                            text = { Text(stringResource(R.string.fleet_group_move_down)) },
                            leadingIcon = { Icon(Icons.Filled.ArrowDownward, null) },
                            enabled = canMoveDown,
                            onClick = { onMenu(false); onMove(1) },
                        )
                        if (hasLocalOrder) {
                            DropdownMenuItem(
                                text = { Text(stringResource(R.string.fleet_reset_order)) },
                                leadingIcon = { Icon(Icons.Filled.RestartAlt, null) },
                                onClick = { onMenu(false); onResetOrder() },
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun Banner(icon: androidx.compose.ui.graphics.vector.ImageVector, text: String, color: androidx.compose.ui.graphics.Color) {
    Surface(color = color.copy(alpha = 0.14f), shape = MaterialTheme.shapes.small, modifier = Modifier.fillMaxWidth()) {
        Row(Modifier.padding(10.dp), verticalAlignment = Alignment.CenterVertically) {
            Icon(icon, null, tint = color, modifier = Modifier.size(18.dp))
            Text("  $text", style = MaterialTheme.typography.bodySmall)
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun SessionRowItem(
    row: SessionRow,
    alias: String?,
    state: FleetState,
    selected: Boolean,
    dragging: Boolean,
    pendingApprovals: Int,
    canClose: Boolean,
    menu: Boolean,
    onMenu: (Boolean) -> Unit,
    onClick: () -> Unit,
    onRename: () -> Unit,
    onClose: () -> Unit,
    /** Long-press drag handle; applied inside the click so it sees (and consumes) the release first. */
    handle: Modifier,
) {
    val shape = MaterialTheme.shapes.medium
    Surface(
        color = when {
            dragging -> MaterialTheme.colorScheme.surfaceContainerHighest
            selected -> MaterialTheme.colorScheme.secondaryContainer
            else -> MaterialTheme.colorScheme.surfaceContainer
        },
        shape = shape,
        shadowElevation = if (dragging) 8.dp else 0.dp,
        modifier = Modifier
            .fillMaxWidth()
            .clip(shape)
            .clickable(onClick = onClick)
            .then(handle),
    ) {
        Row(Modifier.padding(start = 12.dp, top = 10.dp, bottom = 10.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Filled.Terminal, null, tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.size(20.dp))
            Column(Modifier.weight(1f).padding(start = 10.dp), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Text(alias ?: row.displayName, style = MaterialTheme.typography.titleSmall, maxLines = 1, overflow = TextOverflow.Ellipsis)
                // Like the desktop row's trailer: the pane name (user label or `w1-1`), and under a local
                // alias also the computer's own title, so the pane stays identifiable.
                val secondary = listOfNotNull(
                    row.displayName.takeIf { alias != null },
                    row.paneName?.takeIf { it.isNotBlank() && it != row.displayName && it != alias },
                ).joinToString(" · ")
                if (secondary.isNotEmpty()) {
                    Text(
                        secondary,
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                FlowRow(horizontalArrangement = Arrangement.spacedBy(4.dp), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    row.agentChip()?.let { StatusChip(it, MaterialTheme.colorScheme.secondary) }
                    if (row.deferred) {
                        StatusChip(stringResource(R.string.fleet_recovering), StatusColors.Idle)
                    } else {
                        state.liveness(row)?.let { live ->
                            if (row.agentAlive != false || live.state != "idle") {
                                val (label, color) = livenessLabel(live.state, live.tool)
                                StatusChip(label, color)
                            }
                        }
                    }
                    if (pendingApprovals > 0) StatusChip(stringResource(R.string.fleet_pending, pendingApprovals), StatusColors.Permission)
                    if (row.state == "exited" || row.state == "dead") StatusChip(stringResource(R.string.pane_ended_short), StatusColors.Danger)
                }
                row.lastAssistantText?.takeIf { it.isNotBlank() }?.let {
                    Text(
                        it,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                val sub = listOfNotNull(row.cwdLeaf?.takeIf { it != row.displayName }, "${row.cols}×${row.rows}").joinToString(" · ")
                Text(sub, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.outline, maxLines = 1)
            }
            Box {
                IconButton(onClick = { onMenu(true) }) { Icon(Icons.Filled.MoreVert, stringResource(R.string.more)) }
                DropdownMenu(expanded = menu, onDismissRequest = { onMenu(false) }) {
                    DropdownMenuItem(
                        text = { Text(stringResource(R.string.pane_rename)) },
                        leadingIcon = { Icon(Icons.Filled.Edit, null) },
                        onClick = { onMenu(false); onRename() },
                    )
                    if (canClose) {
                        DropdownMenuItem(
                            text = { Text(stringResource(R.string.pane_close)) },
                            leadingIcon = { Icon(Icons.Filled.Close, null) },
                            onClick = { onMenu(false); onClose() },
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun RenameGroupDialog(
    original: String,
    current: String,
    onDismiss: () -> Unit,
    onSave: (name: String) -> Unit,
) {
    var text by remember(original) { mutableStateOf(TextFieldValue(current, selection = TextRange(0, current.length))) }
    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) { focus.requestFocus() }
    val save = { onSave(text.text) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(R.string.group_rename_title)) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(
                    value = text,
                    onValueChange = { if (it.text.length <= PANE_NAME_MAX) text = it },
                    singleLine = true,
                    placeholder = { Text(original, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                    supportingText = { Text(stringResource(R.string.pane_rename_hint)) },
                    keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done),
                    keyboardActions = KeyboardActions(onDone = { save() }),
                    modifier = Modifier.fillMaxWidth().focusRequester(focus),
                )
                Text(
                    stringResource(R.string.pane_rename_original, original),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        },
        confirmButton = { TextButton(onClick = save) { Text(stringResource(R.string.pane_rename_save)) } },
        dismissButton = { TextButton(onClick = onDismiss) { Text(stringResource(R.string.cancel)) } },
    )
}

@Composable
private fun RenamePaneDialog(
    row: SessionRow,
    alias: String?,
    canRenameClaude: Boolean,
    onDismiss: () -> Unit,
    onSave: (name: String, alsoClaude: Boolean) -> Unit,
) {
    val initial = alias ?: row.displayName
    var text by remember(row.id) { mutableStateOf(TextFieldValue(initial, selection = TextRange(0, initial.length))) }
    var alsoClaude by remember(row.id) { mutableStateOf(false) }
    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) { focus.requestFocus() }
    val clean = sanitizePaneName(text.text)
    val save = { onSave(text.text, alsoClaude && clean.isNotEmpty()) }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(R.string.pane_rename_title)) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(
                    value = text,
                    onValueChange = { if (it.text.length <= PANE_NAME_MAX) text = it },
                    singleLine = true,
                    placeholder = { Text(row.displayName, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                    supportingText = { Text(stringResource(R.string.pane_rename_hint)) },
                    trailingIcon = if (text.text.isNotEmpty()) {
                        { IconButton(onClick = { text = TextFieldValue("") }) { Icon(Icons.Filled.Clear, stringResource(R.string.pane_rename_clear)) } }
                    } else {
                        null
                    },
                    keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done),
                    keyboardActions = KeyboardActions(onDone = { save() }),
                    modifier = Modifier.fillMaxWidth().focusRequester(focus),
                )
                Text(
                    stringResource(R.string.pane_rename_original, row.displayName),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
                if (canRenameClaude) {
                    Row(
                        Modifier
                            .fillMaxWidth()
                            .toggleable(
                                value = alsoClaude && clean.isNotEmpty(),
                                enabled = clean.isNotEmpty(),
                                role = Role.Checkbox,
                                onValueChange = { alsoClaude = it },
                            ),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Checkbox(checked = alsoClaude && clean.isNotEmpty(), onCheckedChange = null, enabled = clean.isNotEmpty())
                        Text(
                            stringResource(R.string.pane_rename_claude),
                            style = MaterialTheme.typography.bodyMedium,
                            modifier = Modifier.padding(start = 8.dp),
                        )
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = save) { Text(stringResource(R.string.pane_rename_save)) } },
        dismissButton = { TextButton(onClick = onDismiss) { Text(stringResource(R.string.cancel)) } },
    )
}

/** The desktop's colour tag ids (contract: Desktop sidebar fields); unknown ids are untagged. */
private fun workspaceColor(id: String?): androidx.compose.ui.graphics.Color? = when (id) {
    "red" -> 0xFFE5484D; "orange" -> 0xFFF76B15; "yellow" -> 0xFFFFC53D; "green" -> 0xFF30A46C
    "teal" -> 0xFF12A594; "blue" -> 0xFF0090FF; "purple" -> 0xFF8E4EC6; "pink" -> 0xFFD6409F
    "amber" -> 0xFFFFB224; "lime" -> 0xFFBDEE63; "mint" -> 0xFF86EAD4; "cyan" -> 0xFF00A2C7
    "indigo" -> 0xFF3E63DD; "magenta" -> 0xFFC83FA6; "rose" -> 0xFFE54666
    else -> null
}?.let { androidx.compose.ui.graphics.Color(it) }
