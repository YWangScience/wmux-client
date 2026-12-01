package io.github.wmuxandroid.ui.about

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.AdaptiveIconDrawable
import android.os.SystemClock
import android.widget.Toast
import androidx.annotation.StringRes
import androidx.compose.foundation.Image
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.OpenInNew
import androidx.compose.material.icons.filled.EmojiEvents
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.foundation.border
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import androidx.core.graphics.drawable.toBitmap
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.github.wmuxandroid.BuildConfig
import io.github.wmuxandroid.R
import io.github.wmuxandroid.WmuxApp
import io.github.wmuxandroid.egg.AppIcon
import io.github.wmuxandroid.egg.AppIcons

/** This app's source repository (the About page's "Source code" link). */
const val SOURCE_URL = "https://github.com/YWangScience/wmux-client"

/** wmux itself, credited in the licenses list. */
const val WMUX_URL = "https://github.com/openwong2kim/wmux"

/** Taps on the version that start the game, and the longest pause between two of them. */
private const val TAPS_TO_PLAY = 5
private const val TAP_WINDOW_MS = 3_000L

private data class Credit(val name: String, @StringRes val license: Int, val file: String, val url: String? = null)

private val CREDITS = listOf(
    Credit("xterm.js", R.string.about_license_mit, "xterm.js-LICENSE.txt"),
    Credit("JetBrains Mono", R.string.about_license_ofl, "JetBrainsMono-OFL.txt"),
    Credit("Noto Sans Symbols / Math", R.string.about_license_ofl, "NotoSans-Symbols-Math-OFL.txt"),
    Credit("DejaVu Sans Mono", R.string.about_license_dejavu, "DejaVu-LICENSE.txt"),
    Credit("Symbols Nerd Font", R.string.about_license_mit, "SymbolsNerdFont-LICENSE.txt"),
    Credit("wmux", R.string.about_license_mit, "wmux-LICENSE.txt", WMUX_URL),
)

/** The launcher icon [icon] as a bitmap (adaptive default icon included), for previews. */
fun appIconBitmap(context: Context, icon: AppIcon, px: Int): ImageBitmap? {
    val d = ContextCompat.getDrawable(context, icon.icon) ?: return null
    if (d !is AdaptiveIconDrawable) return d.toBitmap(px, px).asImageBitmap()
    // The adaptive default: draw its layers unmasked (inner 72 of 108 dp), so every preview gets the
    // same rounded-square clip in the UI instead of the device's mask shape.
    val bmp = Bitmap.createBitmap(px, px, Bitmap.Config.ARGB_8888)
    val canvas = Canvas(bmp)
    val pad = px / 4
    for (layer in listOfNotNull(d.background, d.foreground)) {
        layer.setBounds(-pad, -pad, px + pad, px + pad)
        layer.draw(canvas)
    }
    return bmp.asImageBitmap()
}

/** The rounded-square clip all icon previews share. */
val IconPreviewShape = RoundedCornerShape(23)

/** "About wmux Remote": icon, version (tap it 5× to play), source link, open-source credits. */
@Composable
fun AboutDialog(onDismiss: () -> Unit) {
    val ctx = LocalContext.current
    val settings = (ctx.applicationContext as WmuxApp).settings
    val best by settings.bestCoverage.collectAsStateWithLifecycle()
    val uri = LocalUriHandler.current
    var showGame by remember { mutableStateOf(false) }
    var license by remember { mutableStateOf<Credit?>(null) }
    var taps by remember { mutableIntStateOf(0) }
    var lastTap by remember { mutableLongStateOf(0L) }
    var toast by remember { mutableStateOf<Toast?>(null) }
    // Re-read after the game (an icon may have been picked from its result card).
    val icon = remember(showGame) { AppIcons.current(ctx) }
    val density = androidx.compose.ui.platform.LocalDensity.current
    val iconBitmap = remember(icon) { appIconBitmap(ctx, icon, with(density) { 96.dp.roundToPx() }) }

    fun onVersionTap() {
        val now = SystemClock.uptimeMillis()
        if (now - lastTap > TAP_WINDOW_MS) taps = 0
        lastTap = now
        taps++
        toast?.cancel()
        toast = null
        if (taps >= TAPS_TO_PLAY) {
            taps = 0
            showGame = true
        } else if (taps >= 2) {
            val left = TAPS_TO_PLAY - taps
            toast = Toast.makeText(ctx, ctx.resources.getQuantityString(R.plurals.about_taps_left, left, left), Toast.LENGTH_SHORT)
                .also { it.show() }
        }
    }

    FullScreenDialog(onDismiss = onDismiss) {
        Column(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing)) {
            Row(Modifier.fillMaxWidth().padding(4.dp), verticalAlignment = Alignment.CenterVertically) {
                IconButton(onClick = onDismiss) {
                    Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = stringResource(R.string.back))
                }
                Text(stringResource(R.string.about_title), style = MaterialTheme.typography.titleLarge)
            }
            Column(
                Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 20.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Column(
                    Modifier.widthIn(max = 560.dp).fillMaxWidth(),
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    Spacer(Modifier.height(16.dp))
                    if (iconBitmap != null) {
                        Image(
                            iconBitmap,
                            contentDescription = null,
                            modifier = Modifier
                                .size(96.dp)
                                .shadow(10.dp, IconPreviewShape)
                                .border(1.dp, MaterialTheme.colorScheme.outlineVariant, IconPreviewShape),
                        )
                    }
                    Spacer(Modifier.height(16.dp))
                    Text(stringResource(R.string.app_name), style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.SemiBold)
                    // The easter egg: no ripple, like Android's "Build number".
                    Text(
                        stringResource(R.string.about_version, BuildConfig.VERSION_NAME, BuildConfig.VERSION_CODE),
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier
                            .clip(RoundedCornerShape(8.dp))
                            .clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) { onVersionTap() }
                            .padding(horizontal = 12.dp, vertical = 8.dp),
                    )
                    Text(
                        stringResource(R.string.about_tagline),
                        style = MaterialTheme.typography.bodyLarge,
                        textAlign = TextAlign.Center,
                    )
                    Spacer(Modifier.height(8.dp))
                    TextButton(onClick = { runCatching { uri.openUri(SOURCE_URL) } }) {
                        Text(stringResource(R.string.about_source_code))
                        Spacer(Modifier.size(6.dp))
                        Icon(Icons.AutoMirrored.Filled.OpenInNew, contentDescription = null, modifier = Modifier.size(16.dp))
                    }
                    Text(
                        SOURCE_URL.removePrefix("https://"),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    best?.let { b ->
                        Spacer(Modifier.height(8.dp))
                        Surface(shape = RoundedCornerShape(50), color = MaterialTheme.colorScheme.tertiaryContainer) {
                            Row(Modifier.padding(horizontal = 14.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                                Icon(
                                    Icons.Filled.EmojiEvents,
                                    contentDescription = null,
                                    tint = MaterialTheme.colorScheme.onTertiaryContainer,
                                    modifier = Modifier.size(18.dp),
                                )
                                Spacer(Modifier.size(8.dp))
                                Text(
                                    stringResource(R.string.about_best_score, formatPercent(b)),
                                    style = MaterialTheme.typography.labelLarge,
                                    color = MaterialTheme.colorScheme.onTertiaryContainer,
                                )
                            }
                        }
                    }
                    Spacer(Modifier.height(28.dp))
                    Text(
                        stringResource(R.string.about_licenses),
                        style = MaterialTheme.typography.titleSmall,
                        color = MaterialTheme.colorScheme.primary,
                        modifier = Modifier.fillMaxWidth().padding(bottom = 4.dp),
                    )
                    Surface(
                        shape = RoundedCornerShape(16.dp),
                        color = MaterialTheme.colorScheme.surfaceContainerLow,
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Column {
                            CREDITS.forEachIndexed { i, c ->
                                if (i > 0) HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                                Column(
                                    Modifier.fillMaxWidth().clickable { license = c }.padding(horizontal = 16.dp, vertical = 12.dp),
                                    verticalArrangement = Arrangement.spacedBy(2.dp),
                                ) {
                                    Text(c.name, style = MaterialTheme.typography.bodyLarge)
                                    Text(
                                        stringResource(c.license),
                                        style = MaterialTheme.typography.bodySmall,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                    c.url?.let { link ->
                                        Text(
                                            link.removePrefix("https://"),
                                            style = MaterialTheme.typography.bodySmall,
                                            color = MaterialTheme.colorScheme.primary,
                                            modifier = Modifier.clickable { runCatching { uri.openUri(link) } },
                                        )
                                    }
                                }
                            }
                        }
                    }
                    Spacer(Modifier.height(32.dp))
                }
            }
        }
    }

    license?.let { c ->
        val text = remember(c) {
            runCatching { ctx.assets.open("terminal/licenses/${c.file}").bufferedReader().use { it.readText() } }.getOrDefault("")
        }
        AlertDialog(
            onDismissRequest = { license = null },
            title = { Text(c.name) },
            text = {
                SelectionContainer {
                    Text(
                        text,
                        fontFamily = FontFamily.Monospace,
                        fontSize = 11.sp,
                        lineHeight = 15.sp,
                        modifier = Modifier.verticalScroll(rememberScrollState()),
                    )
                }
            },
            confirmButton = { TextButton(onClick = { license = null }) { Text(stringResource(R.string.done)) } },
        )
    }

    if (showGame) {
        DiscGameDialog(onDismiss = {
            showGame = false
            taps = 0
        })
    }
}
