package io.github.wmuxandroid.ui.pane

/**
 * Builds one `POST /api/input` body from the typed chunks queued while the previous POST was in
 * flight, so fast typing over a slow link costs one round trip per burst instead of one per key.
 *
 * Rules (pure, unit-tested):
 *  - order is kept; chunks are concatenated front to back;
 *  - a chunk that is exactly one Esc (`\x1b`) or one Ctrl-C (`\x03`) always goes alone: the daemon
 *    lets exactly those two bodies through while a plan dialog holds the pane (contract §6), and
 *    glued to other keys they would be refused with them;
 *  - a body never grows past [maxBytes] (the daemon's input limit), unless one chunk alone is bigger.
 */
internal object InputCoalescer {
    /** The daemon's request limit for `/api/input` (64 KiB). */
    const val MAX_BODY_BYTES = 64 * 1024

    /** Remove and return the next body from the head of [queue]; null when it is empty. */
    fun takeBatch(queue: ArrayDeque<ByteArray>, maxBytes: Int = MAX_BODY_BYTES): ByteArray? {
        val first = queue.removeFirstOrNull() ?: return null
        if (isLoneCancel(first)) return first
        var total = first.size
        var more = 0   // how many of the following chunks join this body
        while (more < queue.size) {
            val next = queue[more]
            if (isLoneCancel(next) || total + next.size > maxBytes) break
            total += next.size
            more++
        }
        if (more == 0) return first
        val out = ByteArray(total)
        System.arraycopy(first, 0, out, 0, first.size)
        var at = first.size
        repeat(more) {
            val c = queue.removeFirst()
            System.arraycopy(c, 0, out, at, c.size)
            at += c.size
        }
        return out
    }

    fun isLoneCancel(b: ByteArray): Boolean = b.size == 1 && (b[0] == ESC || b[0] == CTRL_C)

    private const val ESC: Byte = 0x1b
    private const val CTRL_C: Byte = 0x03
}
