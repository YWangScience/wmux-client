package io.github.wmuxandroid.ui.pair

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ErrorOutline
import androidx.compose.material.icons.filled.Key
import androidx.compose.material.icons.filled.Visibility
import androidx.compose.material.icons.filled.VisibilityOff
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.github.wmuxandroid.R
import io.github.wmuxandroid.ui.common.HostKeyDialog
import io.github.wmuxandroid.ui.common.asString

/** "SSH (IP)" tab: connect to the computer over SSH, run `wmux web pair` there, keep a tunnel. */
@Composable
internal fun SshPairContent(vm: PairViewModel, f: SshForm, onManageKeys: () -> Unit) {
    val keys by vm.keys.collectAsStateWithLifecycle()
    LaunchedEffect(Unit) { vm.refreshKeys() }
    var showPw by remember { mutableStateOf(false) }
    var keyMenu by remember { mutableStateOf(false) }

    Column(
        Modifier
            .widthIn(max = 560.dp)
            .fillMaxWidth()
            .verticalScroll(rememberScrollState())
            .padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Text(
            stringResource(R.string.ssh_intro),
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            OutlinedTextField(
                value = f.host,
                onValueChange = { v -> vm.editSsh { it.copy(host = v) } },
                label = { Text(stringResource(R.string.ssh_host)) },
                placeholder = { Text("192.168.1.20") },
                singleLine = true,
                enabled = !f.busy,
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri, imeAction = ImeAction.Next, autoCorrectEnabled = false),
                modifier = Modifier.weight(1f),
            )
            OutlinedTextField(
                value = f.port,
                onValueChange = { v -> vm.editSsh { it.copy(port = v.filter(Char::isDigit).take(5)) } },
                label = { Text(stringResource(R.string.ssh_port)) },
                singleLine = true,
                enabled = !f.busy,
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number, imeAction = ImeAction.Next),
                modifier = Modifier.widthIn(max = 96.dp),
            )
        }
        OutlinedTextField(
            value = f.username,
            onValueChange = { v -> vm.editSsh { it.copy(username = v.trim()) } },
            label = { Text(stringResource(R.string.ssh_username)) },
            singleLine = true,
            enabled = !f.busy,
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Ascii, imeAction = ImeAction.Next, autoCorrectEnabled = false),
            modifier = Modifier.fillMaxWidth(),
        )

        SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
            SegmentedButton(
                selected = !f.useKey,
                onClick = { vm.editSsh { it.copy(useKey = false) } },
                shape = SegmentedButtonDefaults.itemShape(0, 2),
            ) { Text(stringResource(R.string.ssh_auth_password)) }
            SegmentedButton(
                selected = f.useKey,
                onClick = { vm.editSsh { it.copy(useKey = true) } },
                shape = SegmentedButtonDefaults.itemShape(1, 2),
            ) { Text(stringResource(R.string.ssh_auth_key)) }
        }

        if (!f.useKey) {
            OutlinedTextField(
                value = f.password,
                onValueChange = { v -> vm.editSsh { it.copy(password = v) } },
                label = { Text(stringResource(R.string.ssh_password)) },
                supportingText = { Text(stringResource(R.string.ssh_password_hint)) },
                singleLine = true,
                enabled = !f.busy,
                visualTransformation = if (showPw) VisualTransformation.None else PasswordVisualTransformation(),
                trailingIcon = {
                    IconButton(onClick = { showPw = !showPw }) {
                        Icon(if (showPw) Icons.Filled.VisibilityOff else Icons.Filled.Visibility, null)
                    }
                },
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password, imeAction = ImeAction.Next),
                modifier = Modifier.fillMaxWidth(),
            )
        } else {
            val current = keys.firstOrNull { it.id == f.keyId }
            Box {
                OutlinedButton(onClick = { keyMenu = true }, enabled = !f.busy && keys.isNotEmpty(), modifier = Modifier.fillMaxWidth()) {
                    Icon(Icons.Filled.Key, null, modifier = Modifier.size(18.dp))
                    Text(
                        "  " + (current?.let { "${it.label} (${it.type})" } ?: stringResource(R.string.ssh_no_keys)),
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                DropdownMenu(expanded = keyMenu, onDismissRequest = { keyMenu = false }) {
                    keys.forEach { k ->
                        DropdownMenuItem(
                            text = { Text("${k.label} · ${k.fingerprintSha256.take(20)}…") },
                            onClick = { keyMenu = false; vm.editSsh { it.copy(keyId = k.id) } },
                        )
                    }
                }
            }
            OutlinedButton(onClick = onManageKeys, enabled = !f.busy) { Text(stringResource(R.string.ssh_manage_keys)) }
            Text(
                stringResource(R.string.ssh_key_hint),
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }

        OutlinedTextField(
            value = f.name,
            onValueChange = { v -> vm.editSsh { it.copy(name = v) } },
            label = { Text(stringResource(R.string.pair_name)) },
            supportingText = { Text(stringResource(R.string.pair_name_hint)) },
            singleLine = true,
            enabled = !f.busy,
            modifier = Modifier.fillMaxWidth(),
        )
        OutlinedTextField(
            value = f.deviceName,
            onValueChange = { v -> vm.editSsh { it.copy(deviceName = v) } },
            label = { Text(stringResource(R.string.ssh_device_name)) },
            supportingText = { Text(stringResource(R.string.ssh_device_name_hint)) },
            singleLine = true,
            enabled = !f.busy,
            modifier = Modifier.fillMaxWidth(),
        )
        OutlinedTextField(
            value = f.remoteWebPort,
            onValueChange = { v -> vm.editSsh { it.copy(remoteWebPort = v.filter(Char::isDigit).take(5)) } },
            label = { Text(stringResource(R.string.ssh_remote_port)) },
            supportingText = { Text(stringResource(R.string.ssh_remote_port_hint)) },
            singleLine = true,
            enabled = !f.busy,
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number, imeAction = ImeAction.Done),
            modifier = Modifier.fillMaxWidth(),
        )

        f.error?.let { err ->
            Card(colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.errorContainer)) {
                Row(Modifier.padding(12.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Icon(Icons.Filled.ErrorOutline, null, tint = MaterialTheme.colorScheme.onErrorContainer)
                    Text(err.asString(), color = MaterialTheme.colorScheme.onErrorContainer)
                }
            }
        }

        Button(onClick = vm::pairSsh, enabled = !f.busy, modifier = Modifier.fillMaxWidth().height(52.dp)) {
            if (f.busy) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                    Text("  " + stringResource(R.string.ssh_pairing))
                }
            } else {
                Text(stringResource(R.string.ssh_pair_button))
            }
        }
        Text(
            stringResource(R.string.ssh_requirements),
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }

    f.hostKeyPrompt?.let { e ->
        HostKeyDialog(e, onTrust = vm::trustHostKeyAndRetry, onCancel = vm::dismissHostKey)
    }
}
