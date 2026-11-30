package io.github.wmuxandroid.terminal

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import io.github.wmuxandroid.R

/**
 * A live terminal: xterm.js in a WebView, plus the extra-keys bar while [inputEnabled].
 *
 * - [onInput] receives every byte the user produces (soft keyboard, hardware keyboard, extra
 *   keys, paste, wheel reports from swipes). Nothing is sent while [inputEnabled] is false.
 * - Tap raises the soft keyboard (only when input is enabled); long-press selects text, drag
 *   extends it, and a Copy bar appears; pinch changes [TerminalController.fontSizeSp].
 * - Vertical swipes scroll local scrollback in the normal buffer; on the alternate screen they
 *   become wheel events (only when the TUI negotiated mouse reporting, in its encoding) or a
 *   PgUp/PgDn per completed swipe, and nothing at all while input is disabled.
 *
 * The pane does not consume window insets: give it `Modifier.imePadding()` (or equivalent) so
 * the extra-keys bar sits above the soft keyboard.
 */
@Composable
fun TerminalPane(
    controller: TerminalController,
    onInput: (ByteArray) -> Unit,
    inputEnabled: Boolean,
    modifier: Modifier = Modifier,
    showExtraKeys: Boolean = true,
) {
    val currentOnInput by rememberUpdatedState(onInput)
    var generation by remember { mutableIntStateOf(0) }
    var selection by remember { mutableStateOf<String?>(null) }
    val ref = remember { ViewRef() }

    val colors = TerminalColors.of(controller.lightTheme)
    androidx.compose.runtime.CompositionLocalProvider(LocalTerminalColors provides colors) {
    Column(modifier = modifier.background(colors.Background)) {
        Box(
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth(),
        ) {
            // A renderer crash re-creates the WebView; the controller replays its output.
            key(controller, generation) {
                AndroidView(
                    modifier = Modifier.fillMaxSize(),
                    factory = { ctx ->
                        val callbacks = object : TerminalWebView.Callbacks {
                            override fun onInput(bytes: ByteArray) = currentOnInput(bytes)
                            override fun onSelection(text: String?) {
                                selection = text
                            }
                            override fun onRendererGone() {
                                selection = null
                                generation++
                            }
                        }
                        // A view kept alive while off screen comes back as it was (scroll position too).
                        val view = controller.unstash(ctx)?.also { it.callbacks = callbacks }
                            ?: TerminalWebView(ctx, controller, callbacks)
                        view.also {
                            it.setInputEnabled(inputEnabled)
                            ref.view = it
                        }
                    },
                    update = { it.setInputEnabled(inputEnabled) },
                    onRelease = {
                        if (ref.view === it) ref.view = null
                        it.clearSelection()
                        if (!controller.stash(it)) it.release()
                    },
                )
            }

            val sel = selection
            if (sel != null) {
                SelectionBar(
                    canPaste = inputEnabled,
                    onCopy = {
                        ref.view?.copyToClipboard(sel)
                        ref.view?.clearSelection()
                        selection = null
                    },
                    onSelectAll = { ref.view?.selectAll() },
                    onPaste = {
                        ref.view?.clearSelection()
                        selection = null
                        ref.view?.pasteFromClipboard()
                    },
                    onDismiss = {
                        ref.view?.clearSelection()
                        selection = null
                    },
                    modifier = Modifier
                        .align(Alignment.TopCenter)
                        .padding(top = 8.dp),
                )
            }
        }

        if (inputEnabled && showExtraKeys) {
            ExtraKeysBar(
                controller = controller,
                onKey = { name, mods -> ref.view?.sendKey(name, mods) },
                onText = { text, mods -> ref.view?.sendText(text, mods) },
                onPaste = { ref.view?.pasteFromClipboard() },
            )
        }
    }
    }

    DisposableEffect(controller) {
        onDispose {
            controller.ctrlLatch = TerminalController.Latch.OFF
            controller.altLatch = TerminalController.Latch.OFF
        }
    }
}

/** Plain holder: the callbacks read the current view at call time, no recomposition needed. */
private class ViewRef {
    var view: TerminalWebView? = null
}

@Composable
private fun SelectionBar(
    canPaste: Boolean,
    onCopy: () -> Unit,
    onSelectAll: () -> Unit,
    onPaste: () -> Unit,
    onDismiss: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val shape = RoundedCornerShape(10.dp)
    val tc = LocalTerminalColors.current
    Row(
        modifier = modifier
            .shadow(6.dp, shape)
            .background(tc.Key, shape)
            .padding(horizontal = 4.dp),
        horizontalArrangement = Arrangement.spacedBy(0.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        BarButton(stringResource(R.string.term_copy), onCopy)
        BarButton(stringResource(R.string.term_select_all), onSelectAll)
        if (canPaste) BarButton(stringResource(R.string.term_paste), onPaste)
        BarButton("✕", onDismiss)
    }
}

@Composable
private fun BarButton(label: String, onClick: () -> Unit) {
    TextButton(onClick = onClick) {
        Text(label, color = LocalTerminalColors.current.Text)
    }
}
