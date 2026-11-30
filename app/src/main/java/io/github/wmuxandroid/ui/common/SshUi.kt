package io.github.wmuxandroid.ui.common

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import io.github.wmuxandroid.R
import io.github.wmuxandroid.ssh.HostKeyUnknownException
import io.github.wmuxandroid.ssh.TunnelState
import io.github.wmuxandroid.ui.theme.StatusColors

/** First contact with an SSH host: show the SHA256 fingerprint and ask before trusting it. */
@Composable
fun HostKeyDialog(e: HostKeyUnknownException, onTrust: () -> Unit, onCancel: () -> Unit) {
    AlertDialog(
        onDismissRequest = onCancel,
        title = { Text(stringResource(R.string.ssh_hostkey_title)) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(stringResource(R.string.ssh_hostkey_body, "${e.host}:${e.port}"))
                SelectionContainer {
                    Column {
                        Text(e.keyType, style = MaterialTheme.typography.labelMedium)
                        Text(e.fingerprintSha256, fontFamily = FontFamily.Monospace, style = MaterialTheme.typography.bodyMedium)
                    }
                }
                Text(
                    stringResource(R.string.ssh_hostkey_verify),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        },
        confirmButton = { TextButton(onClick = onTrust) { Text(stringResource(R.string.ssh_hostkey_trust)) } },
        dismissButton = { TextButton(onClick = onCancel) { Text(stringResource(R.string.cancel)) } },
    )
}

/** Small chip describing an SSH tunnel, for headers. */
@Composable
fun TunnelChip(state: TunnelState) {
    val (text, color) = when (state) {
        is TunnelState.Open -> stringResource(R.string.ssh_tunnel_open) to StatusColors.Ok
        is TunnelState.Connecting -> stringResource(R.string.ssh_tunnel_connecting) to StatusColors.Permission
        is TunnelState.Reconnecting -> stringResource(R.string.ssh_tunnel_reconnecting, state.attempt) to StatusColors.Permission
        is TunnelState.Failed -> stringResource(R.string.ssh_tunnel_failed) to StatusColors.Danger
        else -> stringResource(R.string.ssh_tunnel_idle) to StatusColors.Idle
    }
    StatusChip(text, color)
}
