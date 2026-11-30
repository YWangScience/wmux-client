package io.github.wmuxandroid.ui.about

import android.os.Build
import android.view.ViewGroup
import android.view.WindowManager
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.runtime.Composable
import androidx.compose.runtime.SideEffect
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.compose.ui.window.DialogWindowProvider
import androidx.core.view.WindowCompat
import io.github.wmuxandroid.ui.theme.LocalLightTheme

/**
 * A dialog window that covers the whole screen edge to edge (content pads itself with
 * WindowInsets.safeDrawing), painted in the app's palette with matching system-bar icons.
 */
@Composable
fun FullScreenDialog(onDismiss: () -> Unit, color: Color = MaterialTheme.colorScheme.background, content: @Composable () -> Unit) {
    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false),
    ) {
        val light = LocalLightTheme.current
        val window = (LocalView.current.parent as? DialogWindowProvider)?.window
        SideEffect {
            val w = window ?: return@SideEffect
            w.setLayout(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
            w.setDimAmount(0f)
            @Suppress("DEPRECATION")
            run {
                w.statusBarColor = Color.Transparent.toArgb()
                w.navigationBarColor = Color.Transparent.toArgb()
            }
            WindowCompat.setDecorFitsSystemWindows(w, false)
            // A dialog window is laid out inside the system bars by default; draw under them instead.
            val a = w.attributes
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                if (a.fitInsetsTypes != 0) {
                    a.fitInsetsTypes = 0
                    w.attributes = a
                }
            } else {
                w.addFlags(WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P &&
                a.layoutInDisplayCutoutMode != WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
            ) {
                a.layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
                w.attributes = a
            }
            WindowCompat.getInsetsController(w, w.decorView).apply {
                isAppearanceLightStatusBars = light
                isAppearanceLightNavigationBars = light
            }
        }
        Surface(Modifier.fillMaxSize(), color = color) {
            Box(Modifier.fillMaxSize()) { content() }
        }
    }
}
