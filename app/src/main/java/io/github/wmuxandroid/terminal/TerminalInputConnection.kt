package io.github.wmuxandroid.terminal

import android.view.KeyEvent
import android.view.View
import android.view.inputmethod.BaseInputConnection

/**
 * Soft-keyboard input for the terminal, owned by Kotlin instead of Chromium.
 *
 * Chromium's own IME path into xterm's hidden textarea is fragile on Android (Gboard composes
 * whole words, reports keyCode 229 for everything, and backspace depends on textarea diffs).
 * Like Termux, we keep a tiny editable that only ever holds the text being composed:
 *  - committed text (commitText / finishComposingText) is sent at once and the editable cleared;
 *  - composing text (pinyin, kana, Gboard word composition) is shown as a preview over the
 *    cursor and sent only when the IME commits it, so CJK conversion works;
 *  - deletes with nothing composed become DEL keystrokes.
 * Key events the IME sends (Enter, Backspace, arrows from some keyboards) go to [sink] first;
 * anything it does not consume continues to the WebView, i.e. to xterm's key handling.
 */
internal class TerminalInputConnection(
    view: View,
    private val sink: Sink,
) : BaseInputConnection(view, true) {

    interface Sink {
        /** Committed text from the IME (apply the Ctrl/Alt latch to it). */
        fun onImeText(text: String)
        /** Current composition ("" = none). */
        fun onImeComposing(text: String)
        /** Named special key, e.g. "bs", "enter", "del". */
        fun onImeKey(name: String)
        /** A raw key event from the IME; return true when consumed. */
        fun onImeKeyEvent(event: KeyEvent): Boolean
    }

    override fun commitText(text: CharSequence?, newCursorPosition: Int): Boolean {
        super.commitText(text, newCursorPosition)
        flushEditable()
        return true
    }

    override fun setComposingText(text: CharSequence?, newCursorPosition: Int): Boolean {
        super.setComposingText(text, newCursorPosition)
        sink.onImeComposing(editable?.toString().orEmpty())
        return true
    }

    override fun setComposingRegion(start: Int, end: Int): Boolean {
        // Our editable never holds committed text, so there is nothing to re-open for
        // composition; keep IMEs from building a region over text the terminal already owns.
        return true
    }

    override fun finishComposingText(): Boolean {
        super.finishComposingText()
        flushEditable()
        return true
    }

    override fun deleteSurroundingText(beforeLength: Int, afterLength: Int): Boolean {
        val e = editable
        if (e != null && e.isNotEmpty()) {
            val r = super.deleteSurroundingText(beforeLength, afterLength)
            sink.onImeComposing(e.toString())
            return r
        }
        repeat(beforeLength.coerceIn(0, MAX_DELETES)) { sink.onImeKey("bs") }
        repeat(afterLength.coerceIn(0, MAX_DELETES)) { sink.onImeKey("del") }
        return true
    }

    override fun deleteSurroundingTextInCodePoints(beforeLength: Int, afterLength: Int): Boolean =
        deleteSurroundingText(beforeLength, afterLength)

    override fun sendKeyEvent(event: KeyEvent): Boolean {
        // A key (Enter, arrows…) sent while a word is still composing: the word goes first.
        if (event.action == KeyEvent.ACTION_DOWN && editable?.isNotEmpty() == true) flushEditable()
        if (sink.onImeKeyEvent(event)) return true
        return super.sendKeyEvent(event)
    }

    override fun performEditorAction(actionCode: Int): Boolean {
        flushEditable()
        sink.onImeKey("enter")
        return true
    }

    override fun getTextBeforeCursor(n: Int, flags: Int): CharSequence =
        super.getTextBeforeCursor(n, flags) ?: ""

    override fun getTextAfterCursor(n: Int, flags: Int): CharSequence =
        super.getTextAfterCursor(n, flags) ?: ""

    private fun flushEditable() {
        val e = editable
        if (e != null && e.isNotEmpty()) {
            val s = e.toString()
            e.clear()
            sink.onImeText(s)
        }
        sink.onImeComposing("")
    }

    private companion object {
        const val MAX_DELETES = 256
    }
}
