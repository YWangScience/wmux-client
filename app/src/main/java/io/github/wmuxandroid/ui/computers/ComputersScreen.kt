package io.github.wmuxandroid.ui.computers

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Computer
import androidx.compose.material.icons.filled.Lan
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material.icons.filled.WarningAmber
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ExtendedFloatingActionButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.github.wmuxandroid.R
import io.github.wmuxandroid.WmuxApp
import io.github.wmuxandroid.data.Computer
import io.github.wmuxandroid.ui.common.SetupHelp
import io.github.wmuxandroid.ui.settings.SettingsDialog
import io.github.wmuxandroid.ui.theme.StatusColors

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ComputersScreen(
    onOpen: (Computer) -> Unit,
    onAdd: () -> Unit,
    onRepair: (Computer) -> Unit,
) {
    val app = LocalContext.current.applicationContext as WmuxApp
    val store = app.computers
    val computers by store.computers.collectAsStateWithLifecycle()
    var renaming by remember { mutableStateOf<Computer?>(null) }
    var removing by remember { mutableStateOf<Computer?>(null) }
    var forgettingKey by remember { mutableStateOf<Computer?>(null) }
    var showSettings by remember { mutableStateOf(false) }
    if (showSettings) SettingsDialog(onDismiss = { showSettings = false })

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(stringResource(R.string.computers_title)) },
                actions = {
                    IconButton(onClick = { showSettings = true }) {
                        Icon(Icons.Filled.Settings, stringResource(R.string.settings))
                    }
                },
            )
        },
        floatingActionButton = {
            ExtendedFloatingActionButton(
                onClick = onAdd,
                icon = { Icon(Icons.Filled.Add, null) },
                text = { Text(stringResource(R.string.computers_add)) },
            )
        },
    ) { inner ->
        Box(Modifier.fillMaxSize().padding(inner), contentAlignment = Alignment.TopCenter) {
            LazyColumn(
                modifier = Modifier.widthIn(max = 720.dp).fillMaxWidth(),
                contentPadding = PaddingValues(16.dp, 8.dp, 16.dp, 96.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                if (computers.isEmpty()) {
                    item {
                        Text(
                            stringResource(R.string.computers_empty),
                            style = MaterialTheme.typography.bodyLarge,
                            modifier = Modifier.padding(vertical = 12.dp),
                        )
                    }
                    item { SetupHelp() }
                }
                items(computers, key = { it.id }) { c ->
                    ComputerCard(
                        computer = c,
                        paired = store.hasToken(c.id),
                        onClick = { if (store.hasToken(c.id)) onOpen(c) else onRepair(c) },
                        onRename = { renaming = c },
                        onRepair = { onRepair(c) },
                        onRemove = { removing = c },
                        onForgetHostKey = if (c.ssh != null) ({ forgettingKey = c }) else null,
                    )
                }
            }
        }
    }

    renaming?.let { c ->
        var name by remember(c.id) { mutableStateOf(c.name) }
        AlertDialog(
            onDismissRequest = { renaming = null },
            title = { Text(stringResource(R.string.computer_rename)) },
            text = { OutlinedTextField(name, { name = it }, singleLine = true) },
            confirmButton = { TextButton(onClick = { store.rename(c.id, name); renaming = null }) { Text(stringResource(R.string.ok)) } },
            dismissButton = { TextButton(onClick = { renaming = null }) { Text(stringResource(R.string.cancel)) } },
        )
    }
    forgettingKey?.let { c ->
        val s = c.ssh
        AlertDialog(
            onDismissRequest = { forgettingKey = null },
            title = { Text(stringResource(R.string.computer_forget_host_key)) },
            text = { Text(stringResource(R.string.computer_forget_host_key_body, c.name)) },
            confirmButton = {
                TextButton(onClick = {
                    if (s != null) {
                        app.connections.close(c.id)
                        app.hostKeys.forget(s.host, s.port)
                    }
                    forgettingKey = null
                }) { Text(stringResource(R.string.ok)) }
            },
            dismissButton = { TextButton(onClick = { forgettingKey = null }) { Text(stringResource(R.string.cancel)) } },
        )
    }
    removing?.let { c ->
        AlertDialog(
            onDismissRequest = { removing = null },
            title = { Text(stringResource(R.string.computer_remove_title, c.name)) },
            text = { Text(stringResource(R.string.computer_remove_body)) },
            confirmButton = {
                TextButton(onClick = { app.connections.close(c.id); store.remove(c.id); removing = null }) {
                    Text(stringResource(R.string.computer_remove))
                }
            },
            dismissButton = { TextButton(onClick = { removing = null }) { Text(stringResource(R.string.cancel)) } },
        )
    }
}

@Composable
private fun ComputerCard(
    computer: Computer,
    paired: Boolean,
    onClick: () -> Unit,
    onRename: () -> Unit,
    onRepair: () -> Unit,
    onRemove: () -> Unit,
    onForgetHostKey: (() -> Unit)?,
) {
    var menu by remember { mutableStateOf(false) }
    Card(
        modifier = Modifier.fillMaxWidth().clickable(onClick = onClick),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainer),
    ) {
        Row(Modifier.padding(start = 16.dp, top = 12.dp, bottom = 12.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            Icon(
                if (computer.ssh != null) Icons.Filled.Lan else Icons.Filled.Computer,
                null,
                tint = MaterialTheme.colorScheme.primary,
                modifier = Modifier.size(28.dp),
            )
            Column(Modifier.weight(1f).padding(horizontal = 14.dp)) {
                Text(computer.name, style = MaterialTheme.typography.titleMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(
                    computer.baseUrl,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                if (!paired) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Icon(Icons.Filled.WarningAmber, null, tint = StatusColors.Permission, modifier = Modifier.size(14.dp))
                        Text(
                            " " + stringResource(R.string.computer_needs_pairing),
                            style = MaterialTheme.typography.labelSmall,
                            color = StatusColors.Permission,
                        )
                    }
                }
            }
            Box {
                IconButton(onClick = { menu = true }) { Icon(Icons.Filled.MoreVert, stringResource(R.string.more)) }
                DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                    DropdownMenuItem(text = { Text(stringResource(R.string.computer_rename)) }, onClick = { menu = false; onRename() })
                    DropdownMenuItem(text = { Text(stringResource(R.string.computer_repair)) }, onClick = { menu = false; onRepair() })
                    if (onForgetHostKey != null) {
                        DropdownMenuItem(
                            text = { Text(stringResource(R.string.computer_forget_host_key)) },
                            onClick = { menu = false; onForgetHostKey() },
                        )
                    }
                    DropdownMenuItem(text = { Text(stringResource(R.string.computer_remove)) }, onClick = { menu = false; onRemove() })
                }
            }
        }
    }
}
