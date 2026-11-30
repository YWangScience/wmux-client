package io.github.wmuxandroid

import android.content.Intent
import android.os.Bundle
import io.github.wmuxandroid.notify.ApprovalNotifier
import io.github.wmuxandroid.ui.OpenPaneRequest
import io.github.wmuxandroid.ui.OpenRequests
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.material3.windowsizeclass.ExperimentalMaterial3WindowSizeClassApi
import androidx.compose.material3.windowsizeclass.calculateWindowSizeClass
import android.content.res.Configuration
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import io.github.wmuxandroid.ui.AppRoot
import io.github.wmuxandroid.ui.theme.WmuxTheme

private const val TRANSPARENT = android.graphics.Color.TRANSPARENT

class MainActivity : ComponentActivity() {
    @OptIn(ExperimentalMaterial3WindowSizeClassApi::class)
    override fun onCreate(savedInstanceState: Bundle?) {
        val settings = (application as WmuxApp).settings
        // The app follows the terminal palette setting (system / dark / light); the bars' icons follow.
        fun bars(light: Boolean) = enableEdgeToEdge(
            statusBarStyle = if (light) SystemBarStyle.light(TRANSPARENT, TRANSPARENT) else SystemBarStyle.dark(TRANSPARENT),
            navigationBarStyle = if (light) SystemBarStyle.light(TRANSPARENT, TRANSPARENT) else SystemBarStyle.dark(TRANSPARENT),
        )
        val systemDark = (resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES
        bars(settings.theme.value.isLight(systemDark))
        super.onCreate(savedInstanceState)
        if (savedInstanceState == null) handleOpenIntent(intent)
        setContent {
            val pref by settings.theme.collectAsState()
            val light = pref.isLight(isSystemInDarkTheme())
            DisposableEffect(light) {
                bars(light)
                onDispose {}
            }
            WmuxTheme(light = light) {
                AppRoot(calculateWindowSizeClass(this))
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleOpenIntent(intent)
    }

    /** A tapped approval notification: open that computer and pane. */
    private fun handleOpenIntent(intent: Intent?) {
        if (intent?.action != ApprovalNotifier.ACTION_OPEN) return
        val computerId = intent.getStringExtra(ApprovalNotifier.EXTRA_COMPUTER) ?: return
        val sessionId = intent.getStringExtra(ApprovalNotifier.EXTRA_SESSION)
        val store = (application as WmuxApp).computers
        if (store.get(computerId) == null) return
        // A cold start restores the last computer and pane: make that this one.
        store.lastOpenedId = computerId
        if (sessionId != null) store.setLastSession(computerId, sessionId)
        OpenRequests.pending.value = OpenPaneRequest(computerId, sessionId)
    }
}
