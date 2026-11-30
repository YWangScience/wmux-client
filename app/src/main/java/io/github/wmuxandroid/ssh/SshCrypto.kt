package io.github.wmuxandroid.ssh

import com.jcraft.jsch.JSch
import java.io.ByteArrayInputStream
import java.io.DataInputStream
import java.security.MessageDigest
import java.util.Base64

/**
 * JSch setup and key-blob helpers.
 *
 * Why the explicit class names: JSch picks its EdDSA / X25519 implementation by Java version
 * (`JavaVersion.getVersion() >= 15` → the JCA classes in its multi-release jar). Android's JCA
 * has no EdDSA/XDH on API 26, and D8 only sees the jar's base classes, so we pin the
 * BouncyCastle *lightweight* implementations (`com.jcraft.jsch.bc.*`). Those call
 * `org.bouncycastle.crypto.*` directly and never register a JCA provider, so Android's stripped
 * platform "BC" provider is never touched or shadowed. Everything else (AES-CTR/GCM, ECDH, RSA,
 * HMAC) goes through the platform JCA (Conscrypt).
 */
internal object SshCrypto {
    @Volatile private var configured = false

    fun ensureConfigured() {
        if (configured) return
        synchronized(this) {
            if (configured) return
            JSch.setConfig("xdh", "com.jcraft.jsch.bc.XDH")
            JSch.setConfig("keypairgen.eddsa", "com.jcraft.jsch.bc.KeyPairGenEdDSA")
            JSch.setConfig("keypairgen_fromprivate.eddsa", "com.jcraft.jsch.bc.KeyPairGenEdDSA")
            JSch.setConfig("ssh-ed25519", "com.jcraft.jsch.bc.SignatureEd25519")
            JSch.setConfig("ssh-ed448", "com.jcraft.jsch.bc.SignatureEd448")
            configured = true
        }
    }

    /** `SHA256:<base64 without padding>` of an SSH wire-format public key blob (as `ssh-keygen -l`). */
    fun fingerprintSha256(blob: ByteArray): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(blob)
        return "SHA256:" + Base64.getEncoder().withoutPadding().encodeToString(digest)
    }

    /** The algorithm name at the head of a public key blob (`ssh-ed25519`, `ecdsa-sha2-nistp256`, `ssh-rsa`). */
    fun keyTypeOf(blob: ByteArray): String = try {
        val inp = DataInputStream(ByteArrayInputStream(blob))
        val len = inp.readInt()
        require(len in 1..64)
        val b = ByteArray(len)
        inp.readFully(b)
        String(b, Charsets.US_ASCII)
    } catch (_: Exception) {
        "unknown"
    }

    /** One `authorized_keys` line. */
    fun openSshPublicLine(blob: ByteArray, comment: String): String {
        val c = comment.replace(Regex("[\\r\\n]"), " ").trim()
        val base = keyTypeOf(blob) + " " + Base64.getEncoder().encodeToString(blob)
        return if (c.isEmpty()) base else "$base $c"
    }
}
