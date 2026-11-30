package io.github.wmuxandroid.ui.keys

import android.app.Application
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.widget.Toast
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.ContentCopy
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewModelScope
import androidx.lifecycle.viewmodel.compose.viewModel
import io.github.wmuxandroid.R
import io.github.wmuxandroid.WmuxApp
import io.github.wmuxandroid.ssh.SshKeyInfo
import io.github.wmuxandroid.ui.common.CommandLine
import io.github.wmuxandroid.ui.common.UiText
import io.github.wmuxandroid.ui.common.asString
import io.github.wmuxandroid.ui.common.toUiText
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

class KeysViewModel(app: Application) : AndroidViewModel(app) {
    private val keys = (app as WmuxApp).sshKeys
    private val _list = MutableStateFlow<List<SshKeyInfo>>(emptyList())
    val list: StateFlow<List<SshKeyInfo>> = _list.asStateFlow()
    private val _error = MutableStateFlow<UiText?>(null)
    val error: StateFlow<UiText?> = _error.asStateFlow()
    private val _busy = MutableStateFlow(false)
    val busy: StateFlow<Boolean> = _busy.asStateFlow()

    fun refresh() = run { keys.list() }

    fun generate(label: String) = run { keys.generateEd25519(label.ifBlank { "wmux-android" }) }

    fun import(label: String, text: String, passphrase: String?) =
        run { keys.import(label.ifBlank { "imported" }, text, passphrase?.takeIf { it.isNotEmpty() }) }

    fun delete(id: String) = run { keys.delete(id) }

    fun clearError() { _error.value = null }

    private fun run(block: suspend () -> Any?) {
        viewModelScope.launch {
            _busy.value = true
            try {
                withContext(Dispatchers.IO) { block() }
                _list.value = withContext(Dispatchers.IO) { keys.list() }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                _error.value = e.toUiText()
            } finally {
                _busy.value = false
            }
        }
    }
}

/** SSH keys owned by this app: generate ed25519, import an existing private key, copy public keys. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun KeysScreen(onBack: () -> Unit, vm: KeysViewModel = viewModel()) {
    val list by vm.list.collectAsStateWithLifecycle()
    val error by vm.error.collectAsStateWithLifecycle()
    val busy by vm.busy.collectAsStateWithLifecycle()
    val ctx = LocalContext.current
    var importing by remember { mutableStateOf(false) }
    var generating by remember { mutableStateOf(false) }
    var deleting by remember { mutableStateOf<SshKeyInfo?>(null) }
    LaunchedEffect(Unit) { vm.refresh() }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(stringResource(R.string.keys_title)) },
                navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, stringResource(R.string.back)) } },
            )
        },
    ) { inner ->
        Box(Modifier.fillMaxSize().padding(inner), contentAlignment = Alignment.TopCenter) {
            LazyColumn(
                Modifier.widthIn(max = 720.dp).fillMaxWidth(),
                contentPadding = PaddingValues(16.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                item {
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Button(onClick = { generating = true }, enabled = !busy) { Text(stringResource(R.string.keys_generate)) }
                        OutlinedButton(onClick = { importing = true }, enabled = !busy) { Text(stringResource(R.string.keys_import)) }
                    }
                }
                item {
                    Text(stringResource(R.string.keys_howto), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                error?.let { e -> item { Text(e.asString(), color = MaterialTheme.colorScheme.error) } }
                if (list.isEmpty()) item { Text(stringResource(R.string.ssh_no_keys), color = MaterialTheme.colorScheme.onSurfaceVariant) }
                items(list, key = { it.id }) { k ->
                    Card(colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainer)) {
                        Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Column(Modifier.weight(1f)) {
                                    Text("${k.label} · ${k.type}", style = MaterialTheme.typography.titleSmall)
                                    Text(k.fingerprintSha256, fontFamily = FontFamily.Monospace, style = MaterialTheme.typography.labelSmall,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant)
                                }
                                IconButton(onClick = { copy(ctx, k.publicKeyOpenSsh) }) {
                                    Icon(Icons.Filled.ContentCopy, stringResource(R.string.keys_copy_public))
                                }
                                IconButton(onClick = { deleting = k }) { Icon(Icons.Filled.Delete, stringResource(R.string.keys_delete)) }
                            }
                            SelectionContainer {
                                Text(k.publicKeyOpenSsh, fontFamily = FontFamily.Monospace, style = MaterialTheme.typography.bodySmall, maxLines = 4)
                            }
                            Text(stringResource(R.string.keys_append_hint), style = MaterialTheme.typography.bodySmall)
                            CommandLine("echo '${k.publicKeyOpenSsh.trim()}' >> ~/.ssh/authorized_keys")
                            TextButton(onClick = { copy(ctx, "echo '${k.publicKeyOpenSsh.trim()}' >> ~/.ssh/authorized_keys") }) {
                                Text(stringResource(R.string.keys_copy_command))
                            }
                        }
                    }
                }
            }
        }
    }

    if (generating) {
        var label by remember { mutableStateOf("wmux-android") }
        AlertDialog(
            onDismissRequest = { generating = false },
            title = { Text(stringResource(R.string.keys_generate)) },
            text = { OutlinedTextField(label, { label = it }, label = { Text(stringResource(R.string.keys_label)) }, singleLine = true) },
            confirmButton = { TextButton(onClick = { generating = false; vm.generate(label) }) { Text(stringResource(R.string.ok)) } },
            dismissButton = { TextButton(onClick = { generating = false }) { Text(stringResource(R.string.cancel)) } },
        )
    }
    if (importing) {
        var label by remember { mutableStateOf("") }
        var text by remember { mutableStateOf("") }
        var pass by remember { mutableStateOf("") }
        AlertDialog(
            onDismissRequest = { importing = false },
            title = { Text(stringResource(R.string.keys_import)) },
            text = {
                Column(Modifier.imePadding(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedTextField(label, { label = it }, label = { Text(stringResource(R.string.keys_label)) }, singleLine = true)
                    OutlinedTextField(
                        text, { text = it },
                        label = { Text(stringResource(R.string.keys_private_text)) },
                        placeholder = { Text("-----BEGIN OPENSSH PRIVATE KEY-----") },
                        minLines = 4, maxLines = 8,
                        textStyle = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace),
                    )
                    OutlinedTextField(pass, { pass = it }, label = { Text(stringResource(R.string.keys_passphrase)) }, singleLine = true)
                }
            },
            confirmButton = {
                TextButton(onClick = { importing = false; vm.import(label, text, pass) }, enabled = text.isNotBlank()) {
                    Text(stringResource(R.string.keys_import))
                }
            },
            dismissButton = { TextButton(onClick = { importing = false }) { Text(stringResource(R.string.cancel)) } },
        )
    }
    deleting?.let { k ->
        AlertDialog(
            onDismissRequest = { deleting = null },
            title = { Text(stringResource(R.string.keys_delete_title, k.label)) },
            text = { Text(stringResource(R.string.keys_delete_body)) },
            confirmButton = { TextButton(onClick = { deleting = null; vm.delete(k.id) }) { Text(stringResource(R.string.keys_delete)) } },
            dismissButton = { TextButton(onClick = { deleting = null }) { Text(stringResource(R.string.cancel)) } },
        )
    }
}

private fun copy(ctx: Context, text: String) {
    val cm = ctx.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
    cm.setPrimaryClip(ClipData.newPlainText("ssh", text))
    Toast.makeText(ctx, R.string.copied, Toast.LENGTH_SHORT).show()
}
