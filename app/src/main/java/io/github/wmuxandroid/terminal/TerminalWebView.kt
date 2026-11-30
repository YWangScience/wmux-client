package io.github.wmuxandroid.terminal

import android.annotation.SuppressLint
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.pm.ApplicationInfo
import android.content.res.Configuration
import android.graphics.Color
import android.net.Uri
import android.os.Build
import android.util.Base64
import android.util.Log
import android.view.HapticFeedbackConstants
import android.view.KeyEvent
import android.view.View
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.view.inputmethod.InputMethodManager
import android.webkit.ConsoleMessage
import android.webkit.JavascriptInterface
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.widget.Toast
import androidx.webkit.JavaScriptReplyProxy
import androidx.webkit.WebMessageCompat
import androidx.webkit.WebViewAssetLoader
import androidx.webkit.WebViewClientCompat
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import org.json.JSONObject
import io.github.wmuxandroid.R

/**
 * The WebView that hosts `assets/terminal/index.html` (xterm.js), plus the native side of the
 * page bridge, the soft-keyboard [TerminalInputConnection], and hardware-key routing.
 *
 * The page is served from https://appassets.androidplatform.net via [WebViewAssetLoader]; file
 * and content access are off, navigation is blocked, and the native bridge object is only
 * injected into frames of that origin (addWebMessageListener).
 */
@SuppressLint("SetJavaScriptEnabled", "ViewConstructor")
internal class TerminalWebView(
    context: Context,
    private val controller: TerminalController,
    /** Swapped when a retained view is shown again by a new composition. */
    internal var callbacks: Callbacks,
) : WebView(context) {

    interface Callbacks {
        fun onInput(bytes: ByteArray)
        fun onSelection(text: String?)
        fun onRendererGone()
    }

    /** Palette the page was loaded with (`theme=light` in the URL); later changes go as `T`. */
    internal val loadedLight: Boolean = controller.lightTheme

    private var replyProxy: JavaScriptReplyProxy? = null
    private val useListener = WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER)
    private val arrayBuffers = useListener &&
        WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_ARRAY_BUFFER)
    private var ready = false
    private var destroyed = false
    private var rendererGone = false

    /** Still usable after leaving the screen (not destroyed, renderer alive). */
    internal val reusable: Boolean get() = !destroyed && !rendererGone
    private var inputEnabled = false
    private val fontScale: Float get() = resources.configuration.fontScale.takeIf { it > 0f } ?: 1f
    private val imm = context.getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager

    private val imeSink = object : TerminalInputConnection.Sink {
        override fun onImeText(text: String) = sendImeText(text)
        override fun onImeComposing(text: String) = postCommand("c$text")
        override fun onImeKey(name: String) = sendKey(name, controller.consumeModifiers())
        override fun onImeKeyEvent(event: KeyEvent): Boolean = handleImeKeyEvent(event)
    }

    init {
        controller.attach(this)
        // Compose's AndroidView gives a view WRAP_CONTENT layout params by default, and a WebView
        // with a WRAP_CONTENT height sizes its layout viewport to the page's content. Our page is
        // all absolutely positioned, so the viewport collapsed to 0 px: xterm was clipped to
        // nothing (black screen) and FitAddon fitted 1 row. MATCH_PARENT keeps the viewport equal
        // to the view.
        layoutParams = android.view.ViewGroup.LayoutParams(
            android.view.ViewGroup.LayoutParams.MATCH_PARENT,
            android.view.ViewGroup.LayoutParams.MATCH_PARENT,
        )
        setBackgroundColor(if (loadedLight) BACKGROUND_LIGHT else BACKGROUND)
        isFocusable = true
        isFocusableInTouchMode = true
        isVerticalScrollBarEnabled = false
        isHorizontalScrollBarEnabled = false
        overScrollMode = OVER_SCROLL_NEVER
        isLongClickable = false
        isHapticFeedbackEnabled = true
        setOnLongClickListener { true }   // no native text-selection action mode

        val debuggable = (context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0
        if (debuggable) setWebContentsDebuggingEnabled(true)

        settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = false
            allowFileAccess = false
            allowContentAccess = false
            @Suppress("DEPRECATION")
            allowFileAccessFromFileURLs = false
            @Suppress("DEPRECATION")
            allowUniversalAccessFromFileURLs = false
            setSupportZoom(false)
            builtInZoomControls = false
            displayZoomControls = false
            textZoom = 100
            loadWithOverviewMode = false
            useWideViewPort = false
            setSupportMultipleWindows(false)
            javaScriptCanOpenWindowsAutomatically = false
            mediaPlaybackRequiresUserGesture = true
            @Suppress("DEPRECATION")
            setGeolocationEnabled(false)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) safeBrowsingEnabled = false
        }

        val assetLoader = WebViewAssetLoader.Builder()
            .addPathHandler("/assets/", WebViewAssetLoader.AssetsPathHandler(context))
            .build()

        webViewClient = object : WebViewClientCompat() {
            override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? =
                assetLoader.shouldInterceptRequest(request.url)
                    ?: if (request.url.host == ASSET_HOST) null else BLOCKED

            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean = true

            override fun onUnhandledKeyEvent(view: WebView?, event: KeyEvent?) {
                // Keys xterm did not consume must not turn into focus navigation or Back.
                if (event != null && !(inputEnabled && isTerminalKey(event.keyCode))) {
                    super.onUnhandledKeyEvent(view, event)
                }
            }

            override fun onRenderProcessGone(view: WebView?, detail: RenderProcessGoneDetail?): Boolean {
                Log.w(TAG, "terminal renderer gone (crash=${detail?.didCrash()})")
                ready = false
                rendererGone = true
                controller.detach(this@TerminalWebView)
                callbacks.onRendererGone()
                return true
            }
        }
        webChromeClient = object : WebChromeClient() {
            override fun onConsoleMessage(consoleMessage: ConsoleMessage): Boolean {
                if (debuggable) Log.d(TAG, "js: ${consoleMessage.message()} @${consoleMessage.lineNumber()}")
                return true
            }
        }

        if (useListener) {
            WebViewCompat.addWebMessageListener(
                this, "wmuxNative", setOf(ORIGIN),
            ) { _, message, sourceOrigin, isMainFrame, proxy ->
                if (isMainFrame && sourceOrigin.toString().trimEnd('/') == ORIGIN &&
                    message.type == WebMessageCompat.TYPE_STRING
                ) {
                    replyProxy = proxy
                    message.data?.let(::onPageMessage)
                }
            }
        } else {
            addJavascriptInterface(FallbackBridge(), "WmuxAndroid")
        }

        val fontPx = controller.fontSizeSp * fontScale
        // No `theme` param in dark: the page's default, exactly as before the light palette existed.
        loadUrl("$ORIGIN/assets/terminal/index.html?font=$fontPx" + if (loadedLight) "&theme=light" else "")
    }

    /** Pre-WEB_MESSAGE_LISTENER WebViews only. Calls arrive on a binder thread. */
    private inner class FallbackBridge {
        @JavascriptInterface
        fun postMessage(msg: String) {
            post {
                if (!destroyed && url?.startsWith("$ORIGIN/") == true) onPageMessage(msg)
            }
        }
    }

    // ── Kotlin → page ────────────────────────────────────────────────────────

    internal fun postCommand(msg: String) {
        if (destroyed || !ready) return
        val proxy = replyProxy
        if (proxy != null) {
            proxy.postMessage(msg)
        } else {
            evaluateJavascript("window.__wmuxRecv&&window.__wmuxRecv(${JSONObject.quote(msg)})", null)
        }
    }

    internal fun postOutput(bytes: ByteArray) {
        if (destroyed || !ready) return
        val proxy = replyProxy
        if (proxy != null && arrayBuffers) {
            proxy.postMessage(bytes)
        } else {
            postCommand("d" + Base64.encodeToString(bytes, Base64.NO_WRAP))
        }
    }

    internal fun postFont(sp: Float) = postCommand("F${sp * fontScale}")

    /** Live palette switch: the view background and the page (`Tdark` / `Tlight`). */
    internal fun applyTheme(light: Boolean) {
        if (destroyed) return
        setBackgroundColor(if (light) BACKGROUND_LIGHT else BACKGROUND)
        postCommand(if (light) "Tlight" else "Tdark")
    }

    // ── page → Kotlin (main thread) ──────────────────────────────────────────

    private fun onPageMessage(msg: String) {
        if (destroyed || msg.isEmpty()) return
        val body = msg.substring(1)
        when (msg[0]) {
            'R' -> {
                ready = true
                controller.onViewReady(this)
                postCommand(if (inputEnabled) "e1" else "e0")
                if (inputEnabled && hasHardwareKeyboard()) {
                    requestFocus()
                    postCommand("o")
                }
            }
            'd' -> if (inputEnabled) callbacks.onInput(body.toByteArray(Charsets.UTF_8))
            'b' -> if (inputEnabled) callbacks.onInput(ByteArray(body.length) { body[it].code.toByte() })
            'g' -> {
                val parts = body.split(',')
                val c = parts.getOrNull(0)?.toIntOrNull()
                val r = parts.getOrNull(1)?.toIntOrNull()
                if (c != null && r != null && c > 0 && r > 0) controller.onGridSize(c, r)
            }
            't' -> showKeyboard()
            'S' -> callbacks.onSelection(body.ifEmpty { null })
            's' -> callbacks.onSelection(null)
            'C' -> copyToClipboard(body)
            'P' -> pasteFromClipboard()
            'f' -> body.toFloatOrNull()?.let { controller.onFontFromView(it / fontScale) }
            'h' -> performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
            'l' -> Log.d(TAG, "page: $body")
        }
    }

    // ── input ────────────────────────────────────────────────────────────────

    fun setInputEnabled(enabled: Boolean) {
        if (enabled == inputEnabled) return
        inputEnabled = enabled
        postCommand(if (enabled) "e1" else "e0")
        if (!enabled) {
            controller.ctrlLatch = TerminalController.Latch.OFF
            controller.altLatch = TerminalController.Latch.OFF
            imm.hideSoftInputFromWindow(windowToken, 0)
        }
        imm.restartInput(this)
    }

    fun showKeyboard() {
        if (!inputEnabled) return
        if (!hasFocus()) requestFocus()
        postCommand("o")
        imm.showSoftInput(this, InputMethodManager.SHOW_IMPLICIT)
    }

    /** Extra-keys bar: a named key with the latched modifiers. */
    fun sendKey(name: String, mods: Int) {
        if (!inputEnabled) return
        postCommand("k$mods$name")
    }

    /** Extra-keys bar / soft keyboard: literal text with the latched modifiers. */
    fun sendText(text: String, mods: Int) {
        if (!inputEnabled || text.isEmpty()) return
        postCommand("i$mods$text")
    }

    fun paste(text: String) {
        if (!inputEnabled || text.isEmpty()) return
        postCommand("p$text")
    }

    fun clearSelection() = postCommand("x")

    fun selectAll() = postCommand("a")

    private fun sendImeText(text: String) {
        if (!inputEnabled || text.isEmpty()) return
        // A multi-line commit is the keyboard's clipboard / suggestion strip pasting: honour
        // bracketed paste. A lone newline is the Enter key.
        if (text.length > 1 && text.contains('\n')) {
            paste(text)
            return
        }
        if (text == "\n") {
            sendKey("enter", controller.consumeModifiers())
            return
        }
        sendText(text, controller.consumeModifiers())
    }

    private fun handleImeKeyEvent(event: KeyEvent): Boolean {
        if (!inputEnabled) return true
        val name = when (event.keyCode) {
            KeyEvent.KEYCODE_DEL -> "bs"
            KeyEvent.KEYCODE_FORWARD_DEL -> "del"
            KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_NUMPAD_ENTER -> "enter"
            KeyEvent.KEYCODE_TAB -> "tab"
            KeyEvent.KEYCODE_ESCAPE -> "esc"
            KeyEvent.KEYCODE_DPAD_UP -> "up"
            KeyEvent.KEYCODE_DPAD_DOWN -> "down"
            KeyEvent.KEYCODE_DPAD_LEFT -> "left"
            KeyEvent.KEYCODE_DPAD_RIGHT -> "right"
            KeyEvent.KEYCODE_MOVE_HOME -> "home"
            KeyEvent.KEYCODE_MOVE_END -> "end"
            KeyEvent.KEYCODE_PAGE_UP -> "pgup"
            KeyEvent.KEYCODE_PAGE_DOWN -> "pgdn"
            else -> null
        }
        if (name != null) {
            if (event.action == KeyEvent.ACTION_DOWN) {
                var mods = controller.consumeModifiers()
                if (event.isCtrlPressed) mods = mods or TerminalController.MOD_CTRL
                if (event.isAltPressed) mods = mods or TerminalController.MOD_ALT
                if (event.isShiftPressed) mods = mods or TerminalController.MOD_SHIFT
                sendKey(name, mods)
            }
            return true
        }
        // Some keyboards send printable characters as key events; the latch must apply to them.
        val ch = event.unicodeChar
        if (ch != 0 && controller.hasModifiers()) {
            if (event.action == KeyEvent.ACTION_DOWN) sendText(String(Character.toChars(ch)), controller.consumeModifiers())
            return true
        }
        return false
    }

    override fun onCheckIsTextEditor(): Boolean = inputEnabled

    override fun onCreateInputConnection(outAttrs: EditorInfo): InputConnection? {
        if (!inputEnabled) return null
        outAttrs.inputType = EditorInfo.TYPE_CLASS_TEXT or EditorInfo.TYPE_TEXT_FLAG_NO_SUGGESTIONS
        outAttrs.imeOptions = EditorInfo.IME_FLAG_NO_FULLSCREEN or EditorInfo.IME_FLAG_NO_EXTRACT_UI or
            EditorInfo.IME_ACTION_NONE or EditorInfo.IME_FLAG_NO_ENTER_ACTION or
            EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING   // terminals see secrets
        outAttrs.initialSelStart = 0
        outAttrs.initialSelEnd = 0
        return TerminalInputConnection(this, imeSink)
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (!inputEnabled) return super.dispatchKeyEvent(event)
        val handled = super.dispatchKeyEvent(event)
        // Tab / Esc / arrows / paging belong to the terminal, never to Android focus
        // navigation (or Esc's Back fallback).
        return handled || isTerminalKey(event.keyCode)
    }

    private fun hasHardwareKeyboard(): Boolean {
        val c = resources.configuration
        return c.keyboard != Configuration.KEYBOARD_NOKEYS &&
            c.hardKeyboardHidden == Configuration.HARDKEYBOARDHIDDEN_NO
    }

    // ── clipboard ────────────────────────────────────────────────────────────

    private val clipboard: ClipboardManager
        get() = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager

    fun copyToClipboard(text: String) {
        if (text.isEmpty()) return
        clipboard.setPrimaryClip(ClipData.newPlainText("terminal", text))
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            Toast.makeText(context, R.string.copied, Toast.LENGTH_SHORT).show()
        }
    }

    fun pasteFromClipboard() {
        if (!inputEnabled) return
        val clip = try { clipboard.primaryClip } catch (_: SecurityException) { null } ?: return
        val sb = StringBuilder()
        for (i in 0 until clip.itemCount) {
            sb.append(clip.getItemAt(i).coerceToText(context) ?: "")
        }
        paste(sb.toString())
    }

    // ── lifecycle ────────────────────────────────────────────────────────────

    fun release() {
        if (destroyed) return
        destroyed = true
        ready = false
        controller.detach(this)
        if (useListener) {
            try {
                WebViewCompat.removeWebMessageListener(this, "wmuxNative")
            } catch (_: Throwable) {
            }
        } else {
            removeJavascriptInterface("WmuxAndroid")
        }
        replyProxy = null
        try {
            imm.hideSoftInputFromWindow(windowToken, 0)
        } catch (_: Throwable) {
        }
        stopLoading()
        loadUrl("about:blank")
        // Compose detaches the view right after onRelease; destroy once it is out of the window.
        android.os.Handler(android.os.Looper.getMainLooper()).post { destroy() }
    }

    companion object {
        private const val TAG = "WmuxTerminal"
        private const val ASSET_HOST = "appassets.androidplatform.net"
        const val ORIGIN = "https://$ASSET_HOST"
        val BACKGROUND: Int = Color.parseColor("#151517")
        val BACKGROUND_LIGHT: Int = Color.parseColor("#FAFAFA")

        private val BLOCKED = WebResourceResponse("text/plain", "utf-8", 403, "Forbidden", emptyMap(), null)

        fun isTerminalKey(code: Int): Boolean = when (code) {
            KeyEvent.KEYCODE_TAB, KeyEvent.KEYCODE_ESCAPE,
            KeyEvent.KEYCODE_DPAD_UP, KeyEvent.KEYCODE_DPAD_DOWN,
            KeyEvent.KEYCODE_DPAD_LEFT, KeyEvent.KEYCODE_DPAD_RIGHT, KeyEvent.KEYCODE_DPAD_CENTER,
            KeyEvent.KEYCODE_PAGE_UP, KeyEvent.KEYCODE_PAGE_DOWN,
            KeyEvent.KEYCODE_MOVE_HOME, KeyEvent.KEYCODE_MOVE_END,
            KeyEvent.KEYCODE_INSERT, KeyEvent.KEYCODE_FORWARD_DEL, KeyEvent.KEYCODE_DEL,
            KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_NUMPAD_ENTER, KeyEvent.KEYCODE_SPACE,
            in KeyEvent.KEYCODE_F1..KeyEvent.KEYCODE_F12 -> true
            else -> false
        }
    }
}
