package io.github.wmuxandroid.ui.fleet

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.expandHorizontally
import androidx.compose.animation.shrinkHorizontally
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Surface
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.widthIn
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.ArrowDropDown
import androidx.compose.material.icons.filled.Computer
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material.icons.filled.SystemUpdate
import androidx.compose.material.icons.filled.Terminal
import androidx.compose.material.icons.filled.WifiOff
import androidx.compose.material.icons.filled.LinkOff
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.VerticalDivider
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import io.github.wmuxandroid.R
import io.github.wmuxandroid.WmuxApp
import io.github.wmuxandroid.ui.common.HostKeyDialog
import io.github.wmuxandroid.ui.common.SetupHelp
import io.github.wmuxandroid.ui.common.TunnelChip
import io.github.wmuxandroid.ui.common.asString
import io.github.wmuxandroid.ui.pane.PaneView

/**
 * The per-computer screen. Wide windows (≥600 dp) show list-detail: the Fleet list (~340 dp) and
 * the open pane side by side. Compact windows show one or the other; Back from the pane returns
 * to the list. Both modes share one [FleetViewModel], so rotating never drops the pane stream.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun FleetRoute(
    wide: Boolean,
    onSwitchComputer: (String) -> Unit,
    onManageComputers: () -> Unit,
    onRepair: (String) -> Unit,
    vm: FleetViewModel = viewModel(),
) {
    val state by vm.state.collectAsStateWithLifecycle()
    val selected by vm.selectedSessionId.collectAsStateWithLifecycle()
    val pane by vm.pane.collectAsStateWithLifecycle()
    val computer by vm.computer.collectAsStateWithLifecycle()
    val snackbar = remember { SnackbarHostState() }
    val ctx = LocalContext.current
    val approvalActions = remember(vm) { vm.asApprovalActions() }

    LaunchedEffect(vm) {
        vm.messages.collect { snackbar.showSnackbar(it.resolve(ctx)) }
    }

    val ready = state.phase == FleetPhase.Ready
    val showPaneOnly = !wide && selected != null && ready
    if (showPaneOnly) BackHandler { vm.select(null) }
    // Wide layout: the Fleet list can be collapsed so the terminal gets the whole screen. On a
    // portrait tablet (< 840 dp) opening a pane collapses it automatically.
    val screenWidthDp = LocalConfiguration.current.screenWidthDp
    var listHidden by rememberSaveable { mutableStateOf(false) }
    val hideList = wide && ready && listHidden && selected != null
    if (hideList) BackHandler { listHidden = false }
    val openPane: (String?) -> Unit = { id ->
        vm.select(id)
        if (wide && id != null && screenWidthDp < AUTO_COLLAPSE_BELOW_DP) listHidden = true
    }

    Scaffold(
        snackbarHost = { SnackbarHost(snackbar) },
        topBar = {
            if (!showPaneOnly && !hideList && !(wide && ready)) {
                TopAppBar(
                    title = {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            ComputerSwitcher(
                                currentName = computer?.name ?: "",
                                currentId = vm.computerId,
                                onSwitch = onSwitchComputer,
                                onManage = onManageComputers,
                            )
                            vm.tunnel?.let { flow ->
                                val t by flow.collectAsStateWithLifecycle()
                                TunnelChip(t)
                            }
                        }
                    },
                    actions = {
                        if (ready && state.config?.allowInput == true) {
                            IconButton(onClick = { vm.createPane(null, null) }, enabled = !state.creatingPane) {
                                Icon(Icons.Filled.Add, stringResource(R.string.fleet_new_pane))
                            }
                        }
                        IconButton(onClick = vm::refresh) { Icon(Icons.Filled.Refresh, stringResource(R.string.refresh)) }
                    },
                )
            }
        },
    ) { inner ->
        Box(Modifier.fillMaxSize().padding(inner).consumeWindowInsets(inner)) {
            when (val phase = state.phase) {
                FleetPhase.Loading -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
                FleetPhase.NeedsPairing -> PhaseMessage(
                    Icons.Filled.LinkOff, stringResource(R.string.phase_needs_pairing), null,
                    stringResource(R.string.computer_repair), onAction = { onRepair(vm.computerId) })
                is FleetPhase.Unauthorized -> PhaseMessage(
                    Icons.Filled.LinkOff,
                    stringResource(if (phase.reason == "revoked") R.string.err_revoked else R.string.err_unknown_device),
                    stringResource(R.string.phase_unauthorized_hint),
                    stringResource(R.string.computer_repair),
                    onAction = { onRepair(vm.computerId) },
                )
                is FleetPhase.UpdateRequired -> PhaseMessage(
                    Icons.Filled.SystemUpdate,
                    stringResource(R.string.phase_update_required),
                    stringResource(R.string.phase_update_required_detail, phase.ours, phase.minProtocol, phase.serverVersion ?: "?"),
                    null, null,
                )
                is FleetPhase.Unreachable -> PhaseMessage(
                    Icons.Filled.WifiOff,
                    stringResource(R.string.phase_unreachable, computer?.baseUrl ?: ""),
                    phase.message.asString() +
                        if (phase.retrying) "\n\n" + stringResource(
                            if (computer?.ssh != null) R.string.phase_unreachable_hint_ssh else R.string.phase_unreachable_hint,
                        ) else "",
                    stringResource(R.string.retry),
                    vm::connect,
                    showHelp = computer?.ssh == null,
                )
                is FleetPhase.HostKeyUnknown -> {
                    PhaseMessage(
                        Icons.Filled.LinkOff,
                        stringResource(R.string.ssh_hostkey_title),
                        null,
                        stringResource(R.string.retry),
                        vm::connect,
                    )
                    HostKeyDialog(phase.error, onTrust = { vm.trustHostKey(phase.error) }, onCancel = onManageComputers)
                }
                FleetPhase.Ready -> {
                    val row = state.sessions.firstOrNull { it.id == selected }
                    val paneContent: @Composable (Modifier, (() -> Unit)?) -> Unit = { mod, back ->
                        val p = pane
                        if (p != null) {
                            PaneView(
                                session = p,
                                row = row,
                                config = state.config,
                                fleetLiveness = row?.let { state.liveness(it) },
                                approvals = state.approvalsFor(p.sessionId),
                                busyApprovals = state.busyApprovals,
                                approvalActions = approvalActions,
                                onBack = back,
                                listHidden = hideList,
                                onToggleList = if (wide) ({ listHidden = !listHidden }) else null,
                                onClosePane = if (state.config?.allowInput == true) ({ vm.closePane(p.sessionId) }) else null,
                                alias = state.aliases[p.sessionId],
                                modifier = mod,
                            )
                        } else {
                            EmptyPane(mod)
                        }
                    }
                    if (wide) {
                        Row(Modifier.fillMaxSize()) {
                            AnimatedVisibility(
                                visible = !hideList,
                                enter = expandHorizontally(),
                                exit = shrinkHorizontally(),
                            ) {
                                Row(Modifier.fillMaxHeight()) {
                                    Column(Modifier.width(LIST_WIDTH_DP.dp).fillMaxHeight()) {
                                        // Same height and colour as the pane header beside it, so the two
                                        // read as one bar across the window.
                                        ListHeader(
                                            computerName = computer?.name ?: "",
                                            computerId = vm.computerId,
                                            tunnel = vm.tunnel,
                                            canCreate = state.config?.allowInput == true && !state.creatingPane,
                                            onCreate = { vm.createPane(null, null) },
                                            onRefresh = vm::refresh,
                                            onSwitch = onSwitchComputer,
                                            onManage = onManageComputers,
                                        )
                                        HorizontalDivider()
                                        FleetList(vm, state, selected, onOpen = openPane, modifier = Modifier.weight(1f).fillMaxWidth())
                                    }
                                    VerticalDivider()
                                }
                            }
                            paneContent(Modifier.weight(1f).fillMaxHeight(), null)
                        }
                    } else if (showPaneOnly) {
                        paneContent(Modifier.fillMaxSize(), { vm.select(null) })
                    } else {
                        FleetList(vm, state, selected, onOpen = vm::select)
                    }
                }
            }
        }
    }
}

private const val LIST_WIDTH_DP = 300

/** Height shared by the list header and the pane header so the wide layout has one top bar. */
const val TOP_BAR_HEIGHT_DP = 56

@Composable
private fun ListHeader(
    computerName: String,
    computerId: String,
    tunnel: kotlinx.coroutines.flow.StateFlow<io.github.wmuxandroid.ssh.TunnelState>?,
    canCreate: Boolean,
    onCreate: () -> Unit,
    onRefresh: () -> Unit,
    onSwitch: (String) -> Unit,
    onManage: () -> Unit,
) {
    Surface(color = MaterialTheme.colorScheme.surfaceContainerLow) {
        Row(
            Modifier.fillMaxWidth().height(TOP_BAR_HEIGHT_DP.dp).padding(start = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Box(Modifier.weight(1f)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    ComputerSwitcher(currentName = computerName, currentId = computerId, onSwitch = onSwitch, onManage = onManage)
                    tunnel?.let { flow ->
                        val t by flow.collectAsStateWithLifecycle()
                        TunnelChip(t)
                    }
                }
            }
            if (canCreate) {
                IconButton(onClick = onCreate) { Icon(Icons.Filled.Add, stringResource(R.string.fleet_new_pane)) }
            }
            IconButton(onClick = onRefresh) { Icon(Icons.Filled.Refresh, stringResource(R.string.refresh)) }
        }
    }
}
private const val AUTO_COLLAPSE_BELOW_DP = 840

@Composable
private fun EmptyPane(modifier: Modifier) {
    Box(modifier, contentAlignment = Alignment.Center) {
        Column(horizontalAlignment = Alignment.CenterHorizontally) {
            Icon(Icons.Filled.Terminal, null, tint = MaterialTheme.colorScheme.outline, modifier = Modifier.size(48.dp))
            Text(stringResource(R.string.pane_select), color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@Composable
private fun PhaseMessage(
    icon: ImageVector,
    title: String,
    detail: String?,
    action: String?,
    onAction: (() -> Unit)?,
    showHelp: Boolean = false,
) {
    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.TopCenter) {
        Column(
            Modifier.widthIn(max = 560.dp).verticalScroll(rememberScrollState()).padding(24.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Icon(icon, null, tint = MaterialTheme.colorScheme.tertiary, modifier = Modifier.size(48.dp))
            Text(title, style = MaterialTheme.typography.titleMedium, textAlign = TextAlign.Center)
            detail?.let { Text(it, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant) }
            if (action != null && onAction != null) Button(onClick = onAction) { Text(action) }
            if (showHelp) SetupHelp()
        }
    }
}

@Composable
private fun ComputerSwitcher(currentName: String, currentId: String, onSwitch: (String) -> Unit, onManage: () -> Unit) {
    val store = (LocalContext.current.applicationContext as WmuxApp).computers
    val computers by store.computers.collectAsStateWithLifecycle()
    var open by remember { mutableStateOf(false) }
    var showSettings by remember { mutableStateOf(false) }
    if (showSettings) io.github.wmuxandroid.ui.settings.SettingsDialog(onDismiss = { showSettings = false })
    Box {
        TextButton(onClick = { open = true }) {
            Icon(Icons.Filled.Computer, null, modifier = Modifier.size(20.dp))
            Text(
                "  $currentName",
                style = MaterialTheme.typography.titleMedium,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                color = MaterialTheme.colorScheme.onSurface,
            )
            Icon(Icons.Filled.ArrowDropDown, stringResource(R.string.switch_computer))
        }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            computers.forEach { c ->
                DropdownMenuItem(
                    text = { Text(c.name, color = if (c.id == currentId) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface) },
                    leadingIcon = { Icon(Icons.Filled.Computer, null) },
                    onClick = { open = false; if (c.id != currentId) onSwitch(c.id) },
                )
            }
            HorizontalDivider()
            DropdownMenuItem(
                text = { Text(stringResource(R.string.computers_manage)) },
                leadingIcon = { Icon(Icons.Filled.Computer, null) },
                onClick = { open = false; onManage() },
            )
            DropdownMenuItem(
                text = { Text(stringResource(R.string.settings)) },
                leadingIcon = { Icon(Icons.Filled.Settings, null) },
                onClick = { open = false; showSettings = true },
            )
        }
    }
}
