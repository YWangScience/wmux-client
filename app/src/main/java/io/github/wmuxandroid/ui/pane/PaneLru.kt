package io.github.wmuxandroid.ui.pane

/**
 * The most recently used open panes, so switching back to one is instant (its stream, emulator
 * state, scrollback and scroll position are still there). Least recently used beyond [capacity]
 * is handed to [onEvict] (which closes it). Not thread-safe: use from the main thread.
 */
class PaneLru<K, V>(private val capacity: Int, private val onEvict: (V) -> Unit) {
    private val map = LinkedHashMap<K, V>(capacity + 1, 0.75f, true)

    val size: Int get() = map.size
    val keys: List<K> get() = map.keys.toList()
    val values: List<V> get() = map.values.toList()

    /** Look up without making [key] the most recent (a nudge is not a use). */
    operator fun get(key: K): V? = map.entries.firstOrNull { it.key == key }?.value

    /** The entry for [key] (now the most recent), creating it when missing or [stale]. */
    fun getOrPut(key: K, stale: (V) -> Boolean = { false }, create: () -> V): V {
        val have = map[key]
        if (have != null && !stale(have)) return have
        if (have != null) {
            map.remove(key)
            onEvict(have)
        }
        val v = create()
        map[key] = v
        while (map.size > capacity) {
            val eldest = map.entries.iterator().next()
            map.remove(eldest.key)
            onEvict(eldest.value)
        }
        return v
    }

    /** Close and forget [key]. */
    fun remove(key: K) {
        map.remove(key)?.let(onEvict)
    }

    /** Close and forget every entry whose key fails [keep]. */
    fun retainAll(keep: (K) -> Boolean) {
        val drop = map.keys.filterNot(keep)
        drop.forEach { remove(it) }
    }

    fun clear() {
        val all = map.values.toList()
        map.clear()
        all.forEach(onEvict)
    }
}
