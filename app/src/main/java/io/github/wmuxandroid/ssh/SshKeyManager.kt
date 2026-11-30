package io.github.wmuxandroid.ssh

import android.content.Context
import com.jcraft.jsch.JSch
import com.jcraft.jsch.JSchException
import com.jcraft.jsch.KeyPair
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import java.io.ByteArrayOutputStream
import java.util.Base64
import java.util.UUID

/**
 * The app's own SSH client keys. Private keys live only in the encrypted store (see
 * [encryptedSecretStore]); [list] and the [SshKeyInfo] it returns carry public material only.
 *
 * Generated keys are Ed25519 in OpenSSH v1 format. [import] accepts what JSch reads: OpenSSH v1
 * (`BEGIN OPENSSH PRIVATE KEY`, ed25519/ecdsa/rsa, bcrypt-encrypted or not), PEM RSA/EC/DSA
 * (optionally encrypted) and PuTTY `.ppk` v2/v3.
 */
class SshKeyManager internal constructor(private val store: SecretStore) {

    constructor(context: Context) : this(encryptedSecretStore(context, FILE_NAME))

    @Serializable
    private data class Stored(
        val id: String,
        val label: String,
        val type: String,
        val privateKey: String,
        val passphrase: String? = null,
        val publicBlob: String,
        val createdAt: Long,
    )

    private val json = Json { ignoreUnknownKeys = true }
    private val lock = Any()

    fun list(): List<SshKeyInfo> = synchronized(lock) {
        store.keys().filter { it.startsWith(PREFIX) }
            .mapNotNull { load(it.removePrefix(PREFIX)) }
            .sortedBy { it.createdAt }
            .map { it.info() }
    }

    fun get(id: String): SshKeyInfo? = synchronized(lock) { load(id)?.info() }

    fun generateEd25519(label: String): SshKeyInfo {
        SshCrypto.ensureConfigured()
        val kp = KeyPair.genKeyPair(JSch(), KeyPair.ED25519)
        try {
            val out = ByteArrayOutputStream()
            kp.writeOpenSSHv1PrivateKey(out, null)
            return save(cleanLabel(label), out.toString(Charsets.US_ASCII.name()), null, kp.publicKeyBlob)
        } finally {
            kp.dispose()
        }
    }

    /**
     * @throws IllegalArgumentException not a private key we can read, a passphrase is needed, or
     *   the passphrase is wrong (the message says which — show it).
     */
    fun import(label: String, privateKeyText: String, passphrase: String?): SshKeyInfo {
        SshCrypto.ensureConfigured()
        val text = privateKeyText.trim().replace("\r\n", "\n") + "\n"
        val kp = try {
            KeyPair.load(JSch(), text.toByteArray(Charsets.UTF_8), null)
        } catch (e: JSchException) {
            throw IllegalArgumentException("not a private key this app can read (${e.message})")
        }
        try {
            val pass = passphrase?.takeIf { it.isNotEmpty() }
            val wasEncrypted = kp.isEncrypted
            if (wasEncrypted) {
                requireNotNull(pass) { "this key is protected by a passphrase — enter it" }
                require(kp.decrypt(pass.toByteArray(Charsets.UTF_8))) { "wrong passphrase for this key" }
            }
            val blob = kp.publicKeyBlob ?: throw IllegalArgumentException("could not read the public half of this key")
            // A passphrase on an unencrypted key means nothing; do not keep it.
            return save(cleanLabel(label), text, if (wasEncrypted) pass else null, blob)
        } finally {
            kp.dispose()
        }
    }

    fun delete(id: String) = synchronized(lock) { store.remove(PREFIX + id) }

    /** What the connector needs to authenticate with a stored key. */
    internal class Identity(val name: String, val privateKey: ByteArray, val passphrase: ByteArray?)

    internal fun identity(id: String, passphraseOverride: String?): Identity {
        val s = synchronized(lock) { load(id) } ?: throw SshAuthException("the SSH key for this computer was deleted from this device")
        val pass = passphraseOverride?.takeIf { it.isNotEmpty() } ?: s.passphrase
        return Identity("wmux-key-${s.id}", s.privateKey.toByteArray(Charsets.UTF_8), pass?.toByteArray(Charsets.UTF_8))
    }

    private fun save(label: String, privateText: String, passphrase: String?, blob: ByteArray): SshKeyInfo {
        val s = Stored(
            id = UUID.randomUUID().toString(),
            label = label,
            type = SshCrypto.keyTypeOf(blob),
            privateKey = privateText,
            passphrase = passphrase,
            publicBlob = Base64.getEncoder().encodeToString(blob),
            createdAt = System.currentTimeMillis(),
        )
        synchronized(lock) { store.put(PREFIX + s.id, json.encodeToString(Stored.serializer(), s)) }
        return s.info()
    }

    private fun load(id: String): Stored? =
        store.get(PREFIX + id)?.let { runCatching { json.decodeFromString(Stored.serializer(), it) }.getOrNull() }

    private fun Stored.info(): SshKeyInfo {
        val blob = Base64.getDecoder().decode(publicBlob)
        return SshKeyInfo(
            id = id,
            label = label,
            type = type,
            publicKeyOpenSsh = SshCrypto.openSshPublicLine(blob, label),
            fingerprintSha256 = SshCrypto.fingerprintSha256(blob),
        )
    }

    private fun cleanLabel(label: String): String =
        label.replace(Regex("[\\p{Cntrl}]"), " ").trim().take(64).ifEmpty { "wmux-android" }

    companion object {
        private const val FILE_NAME = "wmux_ssh_keys"
        private const val PREFIX = "key:"
    }
}
