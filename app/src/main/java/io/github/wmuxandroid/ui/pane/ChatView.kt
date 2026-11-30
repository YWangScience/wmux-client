package io.github.wmuxandroid.ui.pane

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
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
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ArrowDownward
import androidx.compose.material.icons.filled.Build
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Image
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SmallFloatingActionButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.github.wmuxandroid.R
import io.github.wmuxandroid.ui.common.asString
import io.github.wmuxandroid.ui.theme.StatusColors
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.filter
import kotlinx.coroutines.launch

/** Max width of the conversation column, so lines stay readable on a landscape tablet. */
private val CONTENT_MAX = 760.dp

/**
 * The pane's conversation (read-only): user / agent messages, one line per tool call, code in
 * monospace. Follows the newest message while the reader is at the bottom; "load earlier" (and
 * reaching the top) pages back with the contract's cursor.
 */
@Composable
fun ChatView(feed: ChatFeed, allowTranscript: Boolean, modifier: Modifier = Modifier) {
    if (!allowTranscript) {
        ChatNotice(Icons.Filled.Lock, stringResource(R.string.chat_disabled_title), stringResource(R.string.chat_disabled_body), modifier)
        return
    }
    LaunchedEffect(feed) { feed.open() }
    val st by feed.state.collectAsStateWithLifecycle()
    if (st.disabled) {
        ChatNotice(Icons.Filled.Lock, stringResource(R.string.chat_disabled_title), stringResource(R.string.chat_disabled_body), modifier)
        return
    }
    val items = st.items
    if (!st.loaded) {
        Box(modifier.fillMaxSize(), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
        return
    }
    if (items.isEmpty()) {
        val msg = when (st.unavailable) {
            null -> st.error?.asString() ?: stringResource(R.string.chat_empty)
            "no-hook" -> stringResource(R.string.chat_unavailable_no_hook)
            "stale-session", "no-transcript-path" -> stringResource(R.string.chat_unavailable_pending)
            "not-claude", "unsupported-agent" -> stringResource(R.string.chat_unavailable_not_claude)
            else -> stringResource(R.string.chat_unavailable)
        }
        ChatNotice(null, msg, null, modifier)
        return
    }

    val list = rememberLazyListState()
    val scope = androidx.compose.runtime.rememberCoroutineScope()
    // Index 0 is the "earlier" header; messages follow.
    val lastIndex = items.size
    val atBottom by remember {
        derivedStateOf {
            val info = list.layoutInfo
            val last = info.visibleItemsInfo.lastOrNull()
            last == null || last.index >= info.totalItemsCount - 1
        }
    }
    var followed by rememberSaveable(feed) { mutableStateOf(false) }
    // First paint: start at the newest message. Afterwards follow new messages only while at the bottom.
    LaunchedEffect(feed) {
        if (!followed) {
            list.scrollToItem(lastIndex)
            followed = true
        }
    }
    var lastKey by remember { mutableStateOf(items.lastOrNull()?.key) }
    LaunchedEffect(items.lastOrNull()?.key) {
        val newest = items.lastOrNull()?.key
        if (newest != lastKey) {
            val wasAtBottom = run {
                val info = list.layoutInfo
                val last = info.visibleItemsInfo.lastOrNull()
                last == null || last.index >= info.totalItemsCount - 3
            }
            lastKey = newest
            if (wasAtBottom) list.animateScrollToItem(lastIndex)
        }
    }
    // An older page was prepended: keep the message that was on top where the reader left it.
    var firstKey by remember { mutableStateOf(items.firstOrNull()?.key) }
    LaunchedEffect(items.firstOrNull()?.key) {
        val prev = firstKey
        firstKey = items.firstOrNull()?.key
        val at = items.indexOfFirst { it.key == prev }
        if (prev != null && at > 0 && list.firstVisibleItemIndex == 0) list.scrollToItem(at)
    }
    // Reaching the top pages back.
    LaunchedEffect(list, st.buffer.hasMore) {
        snapshotFlow { list.firstVisibleItemIndex == 0 }
            .distinctUntilChanged()
            .filter { it }
            .collect { if (followed) feed.loadOlder() }
    }

    Box(modifier.fillMaxSize().background(MaterialTheme.colorScheme.background)) {
        SelectionContainer {
            LazyColumn(
                state = list,
                modifier = Modifier.fillMaxSize(),
                contentPadding = PaddingValues(vertical = 12.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                item(key = "__head") {
                    Box(Modifier.widthIn(max = CONTENT_MAX).fillMaxWidth().padding(8.dp), contentAlignment = Alignment.Center) {
                        when {
                            st.loadingOlder -> CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                            st.buffer.hasMore -> TextButton(onClick = feed::loadOlder) { Text(stringResource(R.string.chat_load_older)) }
                            else -> Text(
                                stringResource(R.string.chat_history_start),
                                style = MaterialTheme.typography.labelSmall,
                                color = MaterialTheme.colorScheme.outline,
                            )
                        }
                    }
                }
                items(items, key = { it.key }) { item ->
                    Box(Modifier.widthIn(max = CONTENT_MAX).fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp)) {
                        ChatRow(item)
                    }
                }
            }
        }
        st.error?.let { err ->
            Surface(
                color = StatusColors.Danger.copy(alpha = 0.16f),
                modifier = Modifier.align(Alignment.TopCenter).fillMaxWidth(),
            ) { Text(err.asString(), Modifier.padding(horizontal = 12.dp, vertical = 6.dp), style = MaterialTheme.typography.bodySmall) }
        }
        if (!atBottom) {
            SmallFloatingActionButton(
                onClick = { scope.launch { list.animateScrollToItem(lastIndex) } },
                modifier = Modifier.align(Alignment.BottomEnd).padding(16.dp),
            ) { Icon(Icons.Filled.ArrowDownward, stringResource(R.string.chat_jump_newest)) }
        }
    }
}

@Composable
private fun ChatRow(item: ChatItem) {
    when (item) {
        is ChatItem.User -> Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
            Surface(
                color = MaterialTheme.colorScheme.secondaryContainer,
                contentColor = MaterialTheme.colorScheme.onSecondaryContainer,
                shape = RoundedCornerShape(16.dp, 16.dp, 4.dp, 16.dp),
                modifier = Modifier.widthIn(max = 600.dp).padding(start = 48.dp, top = 8.dp),
            ) {
                Column(Modifier.padding(horizontal = 14.dp, vertical = 10.dp)) {
                    if (item.hasImage) Icon(Icons.Filled.Image, null, Modifier.size(16.dp))
                    Text(item.text, style = MaterialTheme.typography.bodyLarge)
                }
            }
        }
        is ChatItem.Assistant -> Column(Modifier.fillMaxWidth().padding(top = 4.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            if (item.thinking && item.segments.isEmpty()) {
                Text(
                    stringResource(R.string.chat_thinking),
                    style = MaterialTheme.typography.bodyMedium.copy(fontStyle = FontStyle.Italic),
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            item.segments.forEach { seg ->
                when (seg) {
                    is Segment.Text -> Text(
                        inlineMarkdown(seg.text, MaterialTheme.colorScheme.surfaceContainerHigh),
                        style = MaterialTheme.typography.bodyLarge.copy(lineHeight = 24.sp),
                        color = if (item.thinking) MaterialTheme.colorScheme.onSurfaceVariant else MaterialTheme.colorScheme.onSurface,
                    )
                    is Segment.Code -> CodeBlock(seg)
                }
            }
        }
        is ChatItem.Tool -> ToolLine(item)
        is ChatItem.Meta -> Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.Center) {
            Text(
                item.label,
                style = MaterialTheme.typography.labelMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier
                    .background(MaterialTheme.colorScheme.surfaceContainer, RoundedCornerShape(8.dp))
                    .padding(horizontal = 10.dp, vertical = 3.dp),
            )
        }
        is ChatItem.Omitted -> Text(
            "— " + stringResource(R.string.chat_omitted) + " —",
            style = MaterialTheme.typography.labelMedium,
            color = MaterialTheme.colorScheme.outline,
            modifier = Modifier.fillMaxWidth().padding(vertical = 4.dp),
        )
    }
}

@Composable
private fun ToolLine(item: ChatItem.Tool) {
    var expanded by remember(item.key) { mutableStateOf(false) }
    Row(
        Modifier
            .fillMaxWidth()
            .background(MaterialTheme.colorScheme.surfaceContainerLow, RoundedCornerShape(8.dp))
            .clickable { expanded = !expanded }
            .padding(horizontal = 10.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Icon(Icons.Filled.Build, null, Modifier.size(14.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
        Text(
            buildAnnotatedString {
                withStyle(SpanStyle(fontWeight = FontWeight.SemiBold)) { append(item.name) }
                item.summary?.takeIf { it.isNotBlank() }?.let {
                    append("  ")
                    withStyle(SpanStyle(fontFamily = FontFamily.Monospace)) { append(it) }
                }
            },
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            maxLines = if (expanded) Int.MAX_VALUE else 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f),
        )
        when {
            !item.done -> CircularProgressIndicator(Modifier.size(12.dp), strokeWidth = 1.5.dp)
            item.ok == false -> Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Filled.Close, null, Modifier.size(14.dp), tint = StatusColors.Danger)
                Text(stringResource(R.string.chat_tool_failed), style = MaterialTheme.typography.labelSmall, color = StatusColors.Danger)
            }
            else -> Icon(Icons.Filled.Check, null, Modifier.size(14.dp), tint = StatusColors.Ok)
        }
    }
}

@Composable
private fun CodeBlock(seg: Segment.Code) {
    Surface(
        color = MaterialTheme.colorScheme.surfaceContainerHigh,
        shape = RoundedCornerShape(8.dp),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(Modifier.padding(vertical = 8.dp)) {
            seg.lang?.let {
                Text(
                    it,
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.outline,
                    modifier = Modifier.padding(horizontal = 12.dp),
                )
            }
            Text(
                seg.code,
                fontFamily = FontFamily.Monospace,
                fontSize = 13.sp,
                lineHeight = 19.sp,
                softWrap = false,
                modifier = Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp, vertical = 2.dp),
            )
        }
    }
}

/** `**bold**` and `` `code` `` inside a paragraph; `#` headings in bold. Everything else as typed. */
private fun inlineMarkdown(text: String, codeBg: androidx.compose.ui.graphics.Color): AnnotatedString = buildAnnotatedString {
    val lines = text.split('\n')
    lines.forEachIndexed { li, raw ->
        var line = raw
        val heading = line.trimStart().startsWith("#")
        if (heading) line = line.trimStart().trimStart('#').trimStart()
        val start = length
        var i = 0
        while (i < line.length) {
            when {
                line.startsWith("**", i) -> {
                    val end = line.indexOf("**", i + 2)
                    if (end > i + 2) {
                        withStyle(SpanStyle(fontWeight = FontWeight.Bold)) { append(line.substring(i + 2, end)) }
                        i = end + 2
                    } else {
                        append("**"); i += 2
                    }
                }
                line[i] == '`' -> {
                    val end = line.indexOf('`', i + 1)
                    if (end > i + 1) {
                        withStyle(SpanStyle(fontFamily = FontFamily.Monospace, background = codeBg)) { append(line.substring(i + 1, end)) }
                        i = end + 1
                    } else {
                        append('`'); i++
                    }
                }
                else -> { append(line[i]); i++ }
            }
        }
        if (heading) addStyle(SpanStyle(fontWeight = FontWeight.Bold), start, length)
        if (li < lines.lastIndex) append('\n')
    }
}

@Composable
private fun ChatNotice(icon: androidx.compose.ui.graphics.vector.ImageVector?, title: String, body: String?, modifier: Modifier) {
    Box(modifier.fillMaxSize().background(MaterialTheme.colorScheme.background), contentAlignment = Alignment.Center) {
        Column(
            Modifier.widthIn(max = 520.dp).padding(24.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            if (icon != null) Icon(icon, null, tint = MaterialTheme.colorScheme.tertiary, modifier = Modifier.size(40.dp))
            Text(title, style = MaterialTheme.typography.titleMedium, textAlign = androidx.compose.ui.text.style.TextAlign.Center)
            body?.let {
                Text(
                    it,
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    textAlign = androidx.compose.ui.text.style.TextAlign.Center,
                )
            }
        }
    }
}
