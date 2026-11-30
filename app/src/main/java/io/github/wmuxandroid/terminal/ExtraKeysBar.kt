package io.github.wmuxandroid.terminal

import android.view.HapticFeedbackConstants
import io.github.wmuxandroid.R
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.waitForUpOrCancellation
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.ContentPaste
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** Colours around the terminal (page background, key bar), per palette. */
internal class TerminalColors(
    val Background: Color,
    val Bar: Color,
    val Key: Color,
    val KeyPressed: Color,
    val Text: Color,
    val Accent: Color,
) {
    companion object {
        val Dark = TerminalColors(
            Background = Color(0xFF151517),
            Bar = Color(0xFF1C1C20),
            Key = Color(0xFF2A2A31),
            KeyPressed = Color(0xFF3A3A44),
            Text = Color(0xFFEFEEEC),
            Accent = Color(0xFFE8A33D),
        )
        val Light = TerminalColors(
            Background = Color(0xFFFAFAFA),
            Bar = Color(0xFFEDEDF0),
            Key = Color(0xFFFFFFFF),
            KeyPressed = Color(0xFFD8D8DE),
            Text = Color(0xFF1F1F1F),
            Accent = Color(0xFFC77A00),
        )

        fun of(light: Boolean) = if (light) Light else Dark
    }
}

/** What a bar key does when pressed. */
private sealed interface BarKey {
    val label: String
    /** Named key encoded page-side (honours DECCKM and the latched modifiers). */
    data class Named(override val label: String, val name: String, val repeat: Boolean = false) : BarKey
    /** Literal character; the latched modifiers apply. */
    data class Chr(override val label: String, val text: String) : BarKey
    data class Mod(override val label: String, val ctrl: Boolean) : BarKey
    /** Icon key; its content description comes from resources. */
    data object Paste : BarKey { override val label = "" }
}

private val KEYS: List<BarKey> = listOf(
    BarKey.Named("Esc", "esc"),
    BarKey.Named("Tab", "tab"),
    BarKey.Mod("Ctrl", ctrl = true),
    BarKey.Mod("Alt", ctrl = false),
    BarKey.Named("↑", "up", repeat = true),
    BarKey.Named("↓", "down", repeat = true),
    BarKey.Named("←", "left", repeat = true),
    BarKey.Named("→", "right", repeat = true),
    BarKey.Named("PgUp", "pgup", repeat = true),
    BarKey.Named("PgDn", "pgdn", repeat = true),
    BarKey.Named("Home", "home"),
    BarKey.Named("End", "end"),
    BarKey.Chr("|", "|"),
    BarKey.Chr("/", "/"),
    BarKey.Chr("~", "~"),
    BarKey.Chr("-", "-"),
    BarKey.Named("^C", "ctrlc"),
    BarKey.Named("⇧Tab", "stab"),
    BarKey.Paste,
)

/**
 * The scrollable extra-keys row. Ctrl / Alt: tap = one-shot (applies to the next key from this
 * bar, the soft keyboard, or an IME key event), tap again = off, long-press = lock.
 */
@Composable
internal fun ExtraKeysBar(
    controller: TerminalController,
    onKey: (name: String, mods: Int) -> Unit,
    onText: (text: String, mods: Int) -> Unit,
    onPaste: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val view = LocalView.current
    Row(
        modifier = modifier
            .fillMaxWidth()
            .background(TerminalColors.of(controller.lightTheme).Bar)
            .horizontalScroll(rememberScrollState())
            .padding(horizontal = 4.dp, vertical = 4.dp),
        horizontalArrangement = Arrangement.spacedBy(4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        for (key in KEYS) {
            when (key) {
                is BarKey.Mod -> {
                    val latch = if (key.ctrl) controller.ctrlLatch else controller.altLatch
                    KeyCap(
                        label = key.label,
                        armed = latch == TerminalController.Latch.ARMED,
                        locked = latch == TerminalController.Latch.LOCKED,
                        onPress = {
                            view.performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
                            val next = if (latch == TerminalController.Latch.OFF) {
                                TerminalController.Latch.ARMED
                            } else {
                                TerminalController.Latch.OFF
                            }
                            if (key.ctrl) controller.ctrlLatch = next else controller.altLatch = next
                        },
                        onLongPress = {
                            view.performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
                            val next = if (latch == TerminalController.Latch.LOCKED) {
                                TerminalController.Latch.OFF
                            } else {
                                TerminalController.Latch.LOCKED
                            }
                            if (key.ctrl) controller.ctrlLatch = next else controller.altLatch = next
                        },
                    )
                }
                is BarKey.Named -> KeyCap(
                    label = key.label,
                    repeat = key.repeat,
                    onPress = {
                        view.performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
                        onKey(key.name, controller.consumeModifiers())
                    },
                )
                is BarKey.Chr -> KeyCap(
                    label = key.label,
                    onPress = {
                        view.performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
                        onText(key.text, controller.consumeModifiers())
                    },
                )
                BarKey.Paste -> KeyCap(
                    label = stringResource(R.string.term_paste),
                    icon = true,
                    onPress = {
                        view.performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
                        onPaste()
                    },
                )
            }
        }
    }
}

/**
 * One key. Uses raw pointer input (no focus, no ripple) so tapping it never moves focus away
 * from the terminal — the soft keyboard stays up.
 */
@Composable
private fun KeyCap(
    label: String,
    onPress: () -> Unit,
    armed: Boolean = false,
    locked: Boolean = false,
    repeat: Boolean = false,
    icon: Boolean = false,
    onLongPress: (() -> Unit)? = null,
) {
    var pressed by remember { mutableStateOf(false) }
    val press by rememberUpdatedState(onPress)
    val longPress by rememberUpdatedState(onLongPress)
    val shape = RoundedCornerShape(6.dp)
    val tc = LocalTerminalColors.current
    val bg = when {
        locked -> tc.Accent
        pressed -> tc.KeyPressed
        else -> tc.Key
    }
    val fg = if (locked) tc.Background else tc.Text
    Box(
        modifier = Modifier
            .height(38.dp)
            .widthIn(min = 44.dp)
            .background(bg, shape)
            .then(if (armed) Modifier.border(1.5.dp, tc.Accent, shape) else Modifier)
            .pointerInput(repeat) {
                coroutineScope {
                    val scope = this
                    awaitEachGesture {
                        // Keys fire on release (or on hold for repeat / long-press keys) so that a
                        // sideways drag scrolling the bar — which cancels the gesture — types nothing.
                        awaitFirstDown(requireUnconsumed = false)
                        pressed = true
                        var held = false
                        val timer = when {
                            repeat -> scope.launch {
                                delay(REPEAT_DELAY_MS)
                                held = true
                                while (true) {
                                    press()
                                    delay(REPEAT_INTERVAL_MS)
                                }
                            }
                            longPress != null -> scope.launch {
                                delay(viewConfiguration.longPressTimeoutMillis)
                                held = true
                                longPress?.invoke()
                            }
                            else -> null
                        }
                        try {
                            val up = waitForUpOrCancellation()
                            timer?.cancel()
                            if (up != null && !held) press()
                        } finally {
                            timer?.cancel()
                            pressed = false
                        }
                    }
                }
            }
            .padding(horizontal = 10.dp),
        contentAlignment = Alignment.Center,
    ) {
        if (icon) {
            Icon(
                imageVector = Icons.Outlined.ContentPaste,
                contentDescription = label,
                tint = fg,
                modifier = Modifier.size(18.dp),
            )
        } else {
            Text(
                text = label,
                color = fg,
                fontSize = 14.sp,
                fontFamily = FontFamily.Monospace,
                fontWeight = if (armed || locked) FontWeight.Bold else FontWeight.Normal,
            )
        }
    }
}

/** Palette of the enclosing [TerminalPane]. */
internal val LocalTerminalColors = androidx.compose.runtime.staticCompositionLocalOf { TerminalColors.Dark }

private const val REPEAT_DELAY_MS = 400L
private const val REPEAT_INTERVAL_MS = 60L
