package io.github.wmuxandroid.ssh

import com.jcraft.jsch.ChannelDirectTCPIP
import com.jcraft.jsch.ChannelExec
import com.jcraft.jsch.HostKey
import com.jcraft.jsch.HostKeyRepository
import com.jcraft.jsch.JSch
import com.jcraft.jsch.JSchException
import com.jcraft.jsch.JSchHostKeyException
import com.jcraft.jsch.Session
import com.jcraft.jsch.UIKeyboardInteractive
import com.jcraft.jsch.UserInfo
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.runInterruptible
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import java.io.ByteArrayInputStream
import java.io.OutputStream
import java.net.Socket

/** Tunables. Defaults: 15 s connect timeout, 15 s keepalive (dead after 3 unanswered), backoff ≤ 30 s. */
data class SshOptions(
    val connectTimeoutMs: Int = 15_000,
    val keepAliveIntervalMs: Int = 15_000,
    val keepAliveCountMax: Int = 3,
    val initialBackoffMs: Long = 1_000,
    val maxBackoffMs: Long = 30_000,
    /** How long a local connection waits for the SSH session while reconnecting before it is dropped. */
    val sessionWaitMs: Long = 20_000,
)

/** Opens authenticated, host-key-verified JSch sessions. Blocking; call from Dispatchers.IO. */
internal class SshConnector(
    private val keys: SshKeyManager,
    private val hostKeys: HostKeyStore,
    private val options: SshOptions,
) {
    init { SshCrypto.ensureConfigured() }

    fun connect(target: SshTarget): Session {
        require(target.port in 1..65535) { "invalid SSH port" }
        require(target.username.isNotBlank() && target.username.none { it.isISOControl() }) { "invalid SSH user name" }
        val host = HostKeyStore.normalizeHost(target.host)
        require(host.isNotEmpty() && host.none { it.isWhitespace() || it.isISOControl() }) { "invalid host" }

        val jsch = JSch()
        val repo = PinningRepository(target.host, target.port, hostKeys)
        jsch.setHostKeyRepository(repo)
        val session = jsch.getSession(target.username, host, target.port)
        session.setHostKeyRepository(repo)
        session.setConfig("StrictHostKeyChecking", "yes")
        session.setConfig("HashKnownHosts", "no")
        // Put the pinned key type first so a host with several keys keeps presenting the one we pinned.
        hostKeys.trustedKeyType(target.host, target.port)?.let { pinned ->
            val all = (JSch.getConfig("server_host_key") ?: "").split(',').filter { it.isNotBlank() }
            if (pinned in all) session.setConfig("server_host_key", (listOf(pinned) + (all - pinned)).joinToString(","))
        }
        when (val auth = target.auth) {
            is SshAuth.Password -> {
                session.setPassword(auth.password.toByteArray(Charsets.UTF_8))
                session.userInfo = PasswordUserInfo(auth.password)
                session.setConfig("PreferredAuthentications", "password,keyboard-interactive")
            }
            is SshAuth.Key -> {
                val id = keys.identity(auth.keyId, auth.passphrase)
                try {
                    jsch.addIdentity(id.name, id.privateKey, null, id.passphrase)
                } catch (e: JSchException) {
                    throw SshAuthException("could not use the stored SSH key: ${e.message ?: "unreadable key"} (passphrase?)")
                }
                session.userInfo = PasswordUserInfo(null)
                session.setConfig("PreferredAuthentications", "publickey")
            }
        }
        session.setServerAliveInterval(options.keepAliveIntervalMs)
        session.setServerAliveCountMax(options.keepAliveCountMax)
        session.setDaemonThread(true)
        try {
            session.connect(options.connectTimeoutMs)
        } catch (e: JSchException) {
            session.disconnect()
            throw map(e, target, repo)
        }
        return session
    }

    private fun map(e: JSchException, target: SshTarget, repo: PinningRepository): Exception {
        val seenFp = repo.seenFingerprint
        val seenType = repo.seenType ?: "unknown"
        when (repo.verdict) {
            HostKeyRepository.NOT_INCLUDED -> if (seenFp != null) {
                return HostKeyUnknownException(target.host, target.port, seenType, seenFp)
            }
            HostKeyRepository.CHANGED -> if (seenFp != null) {
                return HostKeyMismatchException(target.host, target.port, repo.expected ?: "?", seenFp)
            }
        }
        if (e is JSchHostKeyException) return SshConnectionException("host key rejected: ${e.message}", e)
        val msg = e.message.orEmpty()
        if (msg.startsWith("Auth fail") || msg.startsWith("Auth cancel") ||
            msg.contains("USERAUTH fail") || msg.contains("invalid privatekey")
        ) {
            return SshAuthException(
                when (target.auth) {
                    is SshAuth.Password -> "the computer refused this user name / password"
                    is SshAuth.Key -> "the computer refused this key — add its public key to ~/.ssh/authorized_keys (or check the passphrase)"
                },
            )
        }
        return SshConnectionException(describe(e), e)
    }

    private fun describe(e: JSchException): String {
        val cause = e.cause
        return when {
            cause is java.net.UnknownHostException -> "unknown host ${cause.message}"
            cause is java.net.ConnectException -> "connection refused (is SSH enabled on that computer?)"
            cause is java.net.SocketTimeoutException || e.message?.contains("timeout", true) == true -> "timed out connecting"
            cause is java.net.NoRouteToHostException -> "no route to host"
            else -> e.message ?: e.javaClass.simpleName
        }
    }
}

/** Pins by SHA-256 fingerprint. Never adds anything itself: trust is the user's call. */
private class PinningRepository(
    private val host: String,
    private val port: Int,
    private val store: HostKeyStore,
) : HostKeyRepository {
    @Volatile var verdict: Int = -1
    @Volatile var seenFingerprint: String? = null
    @Volatile var seenType: String? = null
    @Volatile var expected: String? = null

    override fun check(h: String?, key: ByteArray): Int {
        val fp = SshCrypto.fingerprintSha256(key)
        seenFingerprint = fp
        seenType = SshCrypto.keyTypeOf(key)
        val pinned = store.trusted(host, port)
        expected = pinned
        verdict = when {
            pinned == null -> HostKeyRepository.NOT_INCLUDED
            pinned == fp -> HostKeyRepository.OK
            else -> HostKeyRepository.CHANGED
        }
        return verdict
    }

    override fun add(hostkey: HostKey?, ui: UserInfo?) = Unit
    override fun remove(host: String?, type: String?) = Unit
    override fun remove(host: String?, type: String?, key: ByteArray?) = Unit
    override fun getKnownHostsRepositoryID(): String = "wmux-android"
    override fun getHostKey(): Array<HostKey> = emptyArray()
    override fun getHostKey(host: String?, type: String?): Array<HostKey> = emptyArray()
}

/** Answers password / keyboard-interactive prompts with the stored password; says "no" to everything else. */
private class PasswordUserInfo(private val password: String?) : UserInfo, UIKeyboardInteractive {
    override fun getPassphrase(): String? = null
    override fun getPassword(): String? = password
    override fun promptPassword(message: String?): Boolean = password != null
    override fun promptPassphrase(message: String?): Boolean = false
    override fun promptYesNo(message: String?): Boolean = false
    override fun showMessage(message: String?) = Unit
    override fun promptKeyboardInteractive(
        destination: String?, name: String?, instruction: String?, prompt: Array<out String>?, echo: BooleanArray?,
    ): Array<String>? {
        if (password == null || prompt == null) return null
        // Only a single hidden prompt (the password) is answered; OTP/2FA prompts are refused.
        if (prompt.size != 1 || echo?.getOrNull(0) == true) return null
        return arrayOf(password)
    }
}

/** Run one remote command; stdout/stderr bounded. */
internal suspend fun Session.execCommand(
    command: String,
    stdin: ByteArray?,
    timeoutMs: Long,
    maxBytes: Int = 256 * 1024,
): ExecResult = withContext(Dispatchers.IO) {
    val ch = openChannel("exec") as ChannelExec
    try {
        ch.setCommand(command)
        ch.setInputStream(ByteArrayInputStream(stdin ?: ByteArray(0)))
        val err = BoundedSink(maxBytes)
        ch.setErrStream(err, true)
        val out = ch.inputStream
        ch.connect(15_000)
        withTimeout(timeoutMs) {
            val stdout = runInterruptible {
                val sink = BoundedSink(maxBytes)
                val buf = ByteArray(8192)
                while (true) {
                    val n = out.read(buf)
                    if (n < 0) break
                    sink.write(buf, 0, n)
                }
                sink.text()
            }
            while (!ch.isClosed) delay(20)
            ExecResult(ch.exitStatus.takeIf { it >= 0 }, stdout, err.text())
        }
    } catch (e: JSchException) {
        throw SshConnectionException("could not run a command over SSH: ${e.message}", e)
    } finally {
        ch.disconnect()
    }
}

internal fun Session.remoteExec(): RemoteExec = RemoteExec { cmd, stdin, t -> execCommand(cmd, stdin, t) }

/** Pipe one accepted local socket to 127.0.0.1:[remotePort] on the SSH host (direct-tcpip). */
internal fun Session.forwardSocket(socket: Socket, remotePort: Int, timeoutMs: Int = 10_000) {
    val ch = getStreamForwarder("127.0.0.1", remotePort) as ChannelDirectTCPIP
    ch.setInputStream(socket.getInputStream())
    ch.setOutputStream(socket.getOutputStream())
    ch.connect(timeoutMs)
}

/** True when the SSH server opens a direct-tcpip channel to 127.0.0.1:[remotePort]. */
internal fun Session.canForwardTo(remotePort: Int, timeoutMs: Int = 10_000): Boolean = try {
    val ch = getStreamForwarder("127.0.0.1", remotePort) as ChannelDirectTCPIP
    ch.setInputStream(ByteArrayInputStream(ByteArray(0)))
    ch.setOutputStream(BoundedSink(0))
    ch.connect(timeoutMs) // throws when the server answers CHANNEL_OPEN_FAILURE
    ch.disconnect()
    true
} catch (_: JSchException) {
    false
}

private class BoundedSink(private val max: Int) : OutputStream() {
    private val buf = java.io.ByteArrayOutputStream()
    @Synchronized override fun write(b: Int) { if (buf.size() < max) buf.write(b) }
    @Synchronized override fun write(b: ByteArray, off: Int, len: Int) {
        val room = max - buf.size()
        if (room > 0) buf.write(b, off, minOf(room, len))
    }
    @Synchronized fun text(): String = buf.toString(Charsets.UTF_8.name())
}
