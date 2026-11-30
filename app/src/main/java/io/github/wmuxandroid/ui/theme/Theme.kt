package io.github.wmuxandroid.ui.theme

import android.os.Build
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.material3.dynamicDarkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext

/** Status colours used by chips and headers (same in every scheme so states stay recognisable). */
object StatusColors {
    val Busy = Color(0xFF58A6FF)
    val Tool = Color(0xFFA371F7)
    val Permission = Color(0xFFF0883E)
    val Input = Color(0xFFE3B341)
    val Idle = Color(0xFF7D8590)
    val Ok = Color(0xFF3FB950)
    val Danger = Color(0xFFF85149)
}

private val WmuxDark = darkColorScheme(
    primary = Color(0xFF7EE787),
    onPrimary = Color(0xFF00390F),
    primaryContainer = Color(0xFF1F3B26),
    onPrimaryContainer = Color(0xFFB8F5BF),
    secondary = Color(0xFF79C0FF),
    onSecondary = Color(0xFF002E55),
    secondaryContainer = Color(0xFF1B2F45),
    onSecondaryContainer = Color(0xFFCAE4FF),
    tertiary = Color(0xFFE3B341),
    tertiaryContainer = Color(0xFF3D3015),
    onTertiaryContainer = Color(0xFFFFE6A8),
    background = Color(0xFF0F1115),
    onBackground = Color(0xFFE6EDF3),
    surface = Color(0xFF0F1115),
    onSurface = Color(0xFFE6EDF3),
    surfaceVariant = Color(0xFF1C2128),
    onSurfaceVariant = Color(0xFF9DA7B3),
    surfaceContainerLowest = Color(0xFF0B0D10),
    surfaceContainerLow = Color(0xFF14171C),
    surfaceContainer = Color(0xFF181B21),
    surfaceContainerHigh = Color(0xFF1F232A),
    surfaceContainerHighest = Color(0xFF262B33),
    outline = Color(0xFF3D444D),
    outlineVariant = Color(0xFF2A3038),
    error = Color(0xFFFF7B72),
    errorContainer = Color(0xFF4A1C1A),
    onErrorContainer = Color(0xFFFFDAD6),
)

/** Light scheme: same hues as [WmuxDark], on the terminal's light page colour (#FAFAFA). */
private val WmuxLight = lightColorScheme(
    primary = Color(0xFF1A7F37),
    onPrimary = Color(0xFFFFFFFF),
    primaryContainer = Color(0xFFD3F5DA),
    onPrimaryContainer = Color(0xFF0A3618),
    secondary = Color(0xFF0969DA),
    onSecondary = Color(0xFFFFFFFF),
    secondaryContainer = Color(0xFFDDEBFF),
    onSecondaryContainer = Color(0xFF0A3069),
    tertiary = Color(0xFF9A6700),
    tertiaryContainer = Color(0xFFFFF1C7),
    onTertiaryContainer = Color(0xFF4D2D00),
    background = Color(0xFFFAFAFA),
    onBackground = Color(0xFF1F2328),
    surface = Color(0xFFFAFAFA),
    onSurface = Color(0xFF1F2328),
    surfaceVariant = Color(0xFFEAEEF2),
    onSurfaceVariant = Color(0xFF59636E),
    surfaceContainerLowest = Color(0xFFFFFFFF),
    surfaceContainerLow = Color(0xFFF3F4F6),
    surfaceContainer = Color(0xFFEEF0F3),
    surfaceContainerHigh = Color(0xFFE6E9ED),
    surfaceContainerHighest = Color(0xFFDDE1E6),
    outline = Color(0xFF8C959F),
    outlineVariant = Color(0xFFD0D7DE),
    error = Color(0xFFCF222E),
    errorContainer = Color(0xFFFFEBE9),
    onErrorContainer = Color(0xFF82071E),
)

/** True while the app paints its light scheme (the terminal palette setting, resolved). */
val LocalLightTheme = staticCompositionLocalOf { false }

@Composable
fun WmuxTheme(light: Boolean = false, dynamicColor: Boolean = false, content: @Composable () -> Unit) {
    val base = if (light) WmuxLight else WmuxDark
    val scheme = if (dynamicColor && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
        dynamicDarkColorScheme(LocalContext.current).copy(background = base.background, surface = base.surface)
    } else {
        base
    }
    androidx.compose.runtime.CompositionLocalProvider(LocalLightTheme provides light) {
        MaterialTheme(colorScheme = scheme, content = content)
    }
}
