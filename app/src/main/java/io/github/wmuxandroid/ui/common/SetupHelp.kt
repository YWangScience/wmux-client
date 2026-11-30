package io.github.wmuxandroid.ui.common

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import io.github.wmuxandroid.R

/** How to prepare a computer: Tailscale + `wmux web --tailscale --allow-input` + "Pair a phone…". */
@Composable
fun SetupHelp(modifier: Modifier = Modifier) {
    Card(
        modifier = modifier.fillMaxWidth(),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerHigh),
    ) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(stringResource(R.string.help_title), style = MaterialTheme.typography.titleSmall)
            Text(stringResource(R.string.help_step1), style = MaterialTheme.typography.bodyMedium)
            Text(stringResource(R.string.help_step2), style = MaterialTheme.typography.bodyMedium)
            CommandLine("wmux web --tailscale --allow-input")
            Text(stringResource(R.string.help_step2_note), style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant)
            Text(stringResource(R.string.help_step3), style = MaterialTheme.typography.bodyMedium)
            Text(stringResource(R.string.help_step4), style = MaterialTheme.typography.bodyMedium)
        }
    }
}

@Composable
fun CommandLine(cmd: String, modifier: Modifier = Modifier) {
    Surface(
        modifier = modifier.fillMaxWidth(),
        color = MaterialTheme.colorScheme.surfaceContainerLowest,
        shape = RoundedCornerShape(8.dp),
    ) {
        SelectionContainer {
            Text(
                "$ $cmd",
                modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp),
                fontFamily = FontFamily.Monospace,
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.primary,
            )
        }
    }
}
