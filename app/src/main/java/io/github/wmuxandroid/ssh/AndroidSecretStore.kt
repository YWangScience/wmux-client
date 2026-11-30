package io.github.wmuxandroid.ssh

import android.content.Context
import android.content.SharedPreferences
import android.util.Log
import androidx.security.crypto.EncryptedSharedPreferences
import androidx.security.crypto.MasterKey

/**
 * The only Android-specific storage code in this package: EncryptedSharedPreferences (values
 * AES-256-GCM, keys AES-256-SIV) under an Android Keystore master key. The private keys and
 * host-key pins never touch disk in the clear.
 *
 * Keystore entries do not survive a backup/restore onto another device, so a restored prefs file
 * cannot be decrypted. Rather than crash-looping we drop that file and start empty (the user
 * re-adds the key / re-confirms the host). Exclude these files from backup (A: data_extraction_rules).
 */
internal fun encryptedSecretStore(context: Context, fileName: String): SecretStore {
    val app = context.applicationContext
    val prefs: SharedPreferences = try {
        open(app, fileName)
    } catch (e: Exception) {
        Log.w("wmux-ssh", "encrypted store $fileName unreadable, resetting it", e)
        app.deleteSharedPreferences(fileName)
        open(app, fileName)
    }
    return PrefsSecretStore(prefs)
}

private fun open(context: Context, fileName: String): SharedPreferences {
    val master = MasterKey.Builder(context)
        .setKeyScheme(MasterKey.KeyScheme.AES256_GCM)
        .build()
    return EncryptedSharedPreferences.create(
        context,
        fileName,
        master,
        EncryptedSharedPreferences.PrefKeyEncryptionScheme.AES256_SIV,
        EncryptedSharedPreferences.PrefValueEncryptionScheme.AES256_GCM,
    )
}

private class PrefsSecretStore(private val prefs: SharedPreferences) : SecretStore {
    override fun get(key: String): String? = prefs.getString(key, null)
    override fun put(key: String, value: String) { prefs.edit().putString(key, value).commit() }
    override fun remove(key: String) { prefs.edit().remove(key).commit() }
    override fun keys(): Set<String> = prefs.all.keys.toSet()
}
