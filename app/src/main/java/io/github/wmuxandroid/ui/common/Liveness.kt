package io.github.wmuxandroid.ui.common

import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.github.wmuxandroid.R
import io.github.wmuxandroid.ui.theme.StatusColors

/** Latest agent state for a pane, from `/api/sessions` `liveness` or an SSE liveness frame. */
data class LiveState(val state: String, val agent: String? = null, val tool: String? = null, val at: Long = 0)

/** Liveness `state` → (label, colour). The set is open on the wire: unknown reads as "working". */
@Composable
fun livenessLabel(state: String, tool: String? = null): Pair<String, Color> = when (state) {
    "busy" -> stringResource(R.string.live_busy) to StatusColors.Busy
    "tool" -> (tool?.let { stringResource(R.string.live_tool_named, it) } ?: stringResource(R.string.live_tool)) to StatusColors.Tool
    "awaiting_permission" -> stringResource(R.string.live_awaiting_permission) to StatusColors.Permission
    "awaiting_input" -> stringResource(R.string.live_awaiting_input) to StatusColors.Input
    "idle" -> stringResource(R.string.live_idle) to StatusColors.Idle
    else -> stringResource(R.string.live_busy) to StatusColors.Busy
}

fun livenessNeedsYou(state: String?): Boolean = state == "awaiting_permission" || state == "awaiting_input"

@Composable
fun StatusChip(text: String, color: Color, modifier: Modifier = Modifier) {
    Surface(
        modifier = modifier,
        color = color.copy(alpha = 0.16f),
        contentColor = color,
        shape = RoundedCornerShape(6.dp),
    ) {
        Text(
            text,
            modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp),
            style = MaterialTheme.typography.labelSmall,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}
