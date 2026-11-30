package io.github.wmuxandroid.ssh

import android.content.Context
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json

/**
 * Pinned SSH host keys, one per `host:port`, stored as the SHA-256 fingerprint (`SHA256:…`).
 * Nothing is ever trusted implicitly: an unpinned host raises [HostKeyUnknownException] and the
 * UI calls [trust] only after the user compared the fingerprint; a different key raises
 * [HostKeyMismatchException].
 */
class HostKeyStore internal constructor(private val store: SecretStore) {

    constructor(context: Context) : this(encryptedSecretStore(context, FILE_NAME))

    @Serializable
    private data class Pin(val keyType: String, val fingerprint: String, val at: Long)

    private val json = Json { ignoreUnknownKeys = true }

    /** The trusted fingerprint (`SHA256:…`), or null when this host was never confirmed. */
    fun trusted(host: String, port: Int): String? = pin(host, port)?.fingerprint

    /** The key algorithm that was confirmed (`ssh-ed25519`, …), or null. */
    fun trustedKeyType(host: String, port: Int): String? = pin(host, port)?.keyType

    fun trust(host: String, port: Int, keyType: String, fingerprintSha256: String) {
        require(fingerprintSha256.startsWith("SHA256:")) { "expected a SHA256: fingerprint" }
        store.put(slot(host, port), json.encodeToString(Pin.serializer(), Pin(keyType, fingerprintSha256, System.currentTimeMillis())))
    }

    fun forget(host: String, port: Int) = store.remove(slot(host, port))

    private fun pin(host: String, port: Int): Pin? =
        store.get(slot(host, port))?.let { runCatching { json.decodeFromString(Pin.serializer(), it) }.getOrNull() }

    companion object {
        private const val FILE_NAME = "wmux_ssh_known_hosts"

        /** Case-insensitive host, IPv6 brackets and a trailing dot removed. */
        internal fun normalizeHost(host: String): String =
            host.trim().removePrefix("[").removeSuffix("]").removeSuffix(".").lowercase()

        private fun slot(host: String, port: Int) = "host:${normalizeHost(host)}:$port"
    }
}
