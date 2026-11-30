package io.github.wmuxandroid.data

import android.content.Context
import android.content.SharedPreferences
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/**
 * The terminal palette (and with it the whole app's light/dark scheme): follow the system, or
 * force dark / light — like the Mac app's `TerminalTheme`. A pane whose agent picked a light theme
 * on its computer (Claude Code `theme: auto` on a light desktop) paints light panels that glare on
 * a dark terminal, so the default follows the device.
 */
enum class ThemePref(val wire: String) {
    SYSTEM("auto"), DARK("dark"), LIGHT("light");

    /** True when this preference paints light under a system that is [systemDark] or not. */
    fun isLight(systemDark: Boolean): Boolean = when (this) {
        LIGHT -> true
        DARK -> false
        SYSTEM -> !systemDark
    }

    companion object {
        fun from(wire: String?): ThemePref = entries.firstOrNull { it.wire == wire } ?: SYSTEM
    }
}

/** App-wide preferences that are not about one computer (plain prefs, observable). */
class AppSettings(context: Context) {
    private val prefs: SharedPreferences =
        context.applicationContext.getSharedPreferences("settings", Context.MODE_PRIVATE)

    private val _theme = MutableStateFlow(ThemePref.from(prefs.getString(KEY_THEME, null)))
    val theme: StateFlow<ThemePref> = _theme.asStateFlow()

    fun setTheme(pref: ThemePref) {
        prefs.edit().putString(KEY_THEME, pref.wire).apply()
        _theme.value = pref
    }

    private val _backgroundApprovals = MutableStateFlow(prefs.getBoolean(KEY_BG_APPROVALS, false))

    /** Opt-in: keep `/api/events` open while the app is in the background and notify approvals. */
    val backgroundApprovals: StateFlow<Boolean> = _backgroundApprovals.asStateFlow()

    fun setBackgroundApprovals(on: Boolean) {
        prefs.edit().putBoolean(KEY_BG_APPROVALS, on).apply()
        _backgroundApprovals.value = on
    }

    private val _bestCoverage = MutableStateFlow(
        if (prefs.contains(KEY_BEST)) java.lang.Double.longBitsToDouble(prefs.getLong(KEY_BEST, 0L)) else null,
    )

    /** Easter egg: best "Cover the circle" coverage in percent (raw, not rounded), null before the first game. */
    val bestCoverage: StateFlow<Double?> = _bestCoverage.asStateFlow()

    private val _iconsUnlocked = MutableStateFlow(prefs.getBoolean(KEY_ICONS_UNLOCKED, false))

    /** Easter egg: alternate app icons unlocked by a 100.0 % game (forever). */
    val iconsUnlocked: StateFlow<Boolean> = _iconsUnlocked.asStateFlow()

    /** Records a finished game; returns true when it beat the previous best. */
    fun recordGame(percent: Double, perfect: Boolean): Boolean {
        val prev = _bestCoverage.value
        val better = prev == null || percent > prev
        val edit = prefs.edit()
        if (better) {
            edit.putLong(KEY_BEST, java.lang.Double.doubleToRawLongBits(percent))
            _bestCoverage.value = percent
        }
        if (perfect && !_iconsUnlocked.value) {
            edit.putBoolean(KEY_ICONS_UNLOCKED, true)
            _iconsUnlocked.value = true
        }
        edit.apply()
        return better
    }

    private companion object {
        const val KEY_THEME = "terminalTheme"
        const val KEY_BG_APPROVALS = "backgroundApprovals"
        const val KEY_BEST = "eggBestCoverage"
        const val KEY_ICONS_UNLOCKED = "eggIconsUnlocked"
    }
}
