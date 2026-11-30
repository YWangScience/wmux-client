package io.github.wmuxandroid.ssh

import java.util.concurrent.ConcurrentHashMap

/**
 * Tiny string key/value store the key manager and host-key store sit on. The Android build uses
 * [encryptedSecretStore] (EncryptedSharedPreferences, AES-256-GCM under an Android Keystore
 * master key); JVM tests use [InMemorySecretStore].
 */
interface SecretStore {
    fun get(key: String): String?
    fun put(key: String, value: String)
    fun remove(key: String)
    fun keys(): Set<String>
}

class InMemorySecretStore : SecretStore {
    private val map = ConcurrentHashMap<String, String>()
    override fun get(key: String): String? = map[key]
    override fun put(key: String, value: String) { map[key] = value }
    override fun remove(key: String) { map.remove(key) }
    override fun keys(): Set<String> = map.keys.toSet()
}
