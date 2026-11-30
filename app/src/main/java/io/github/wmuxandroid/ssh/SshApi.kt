package io.github.wmuxandroid.ssh

import java.io.IOException

/**
 * A computer reached over SSH (plain IP / hostname, no Tailscale).
 *
 * @property remoteWebPort loopback port of `wmux web` on that computer. Known after pairing
 *   ([SshPairResult.remotePort]) — store it and pass it back so a reconnect needs no remote
 *   command. When null, [SshTunnelManager.open] asks the host (`wmux daemon status --json`).
 */
data class SshTarget(
    val host: String,
    val port: Int = 22,
    val username: String,
    val auth: SshAuth,
    val remoteWebPort: Int? = null,
) {
    override fun toString(): String = "SshTarget($username@$host:$port, web=$remoteWebPort, auth=${auth.javaClass.simpleName})"
}

sealed interface SshAuth {
    data class Password(val password: String) : SshAuth {
        override fun toString(): String = "Password(***)"
    }

    /** A key held by [SshKeyManager]. [passphrase] overrides the one stored at import time. */
    data class Key(val keyId: String, val passphrase: String? = null) : SshAuth {
        override fun toString(): String = "Key($keyId)"
    }
}

/**
 * @property publicKeyOpenSsh one `authorized_keys` line, e.g. `ssh-ed25519 AAAA… label`.
 * @property fingerprintSha256 `SHA256:<base64, no padding>` — the form `ssh-keygen -l` prints.
 */
data class SshKeyInfo(
    val id: String,
    val label: String,
    val type: String,
    val publicKeyOpenSsh: String,
    val fingerprintSha256: String,
)

/** First contact with a host whose key we have never seen. Ask the user, [HostKeyStore.trust], retry. */
class HostKeyUnknownException(
    val host: String,
    val port: Int,
    val keyType: String,
    val fingerprintSha256: String,
) : Exception("unknown host key for $host:$port ($keyType $fingerprintSha256)")

/** The host presented a different key than the trusted one. Hard stop — never offer "trust anyway" inline. */
class HostKeyMismatchException(
    val host: String,
    val port: Int,
    val expected: String,
    val actual: String,
) : Exception("HOST KEY CHANGED for $host:$port: expected $expected, got $actual")

/** The SSH server refused our password / key (or the stored key could not be used). */
class SshAuthException(message: String) : Exception(message)

/** TCP / handshake failure: DNS, refused, timeout, network gone. Retryable. */
class SshConnectionException(message: String, cause: Throwable? = null) : IOException(message, cause)

/** The remote side is reachable over SSH, but wmux there cannot serve us. */
class WmuxSshException(val kind: Kind, message: String) : Exception(message) {
    enum class Kind {
        /** No wmux CLI on that computer (runtime, app bundle, PATH, Windows shim all checked). */
        WMUX_NOT_FOUND,
        /** The daemon or `wmux web` is not running there. Only someone at that computer starts it. */
        WEB_NOT_RUNNING,
        /** Another pairing (e.g. the desktop's computer card) holds the host's single pairing slot. */
        PAIR_BUSY,
        /** The wmux there predates `wmux web pair` — update wmux on that computer. */
        PAIR_UNSUPPORTED,
        /** `wmux web` runs with `--expose` (plaintext non-loopback bind): it refuses to mint a credential. */
        INSECURE_TRANSPORT,
        /** Anything else the remote command said; [message] carries a bounded excerpt. */
        COMMAND_FAILED,
        /** Extra: the SSH server refused the port forward (sshd `AllowTcpForwarding no`), or web is unreachable. */
        FORWARDING_REFUSED,
    }
}

sealed interface TunnelState {
    data object Idle : TunnelState
    data object Connecting : TunnelState
    /** [baseUrl] is `http://127.0.0.1:<local>` — give it to `WmuxClient` with the stored token. */
    data class Open(val baseUrl: String) : TunnelState
    data class Reconnecting(val attempt: Int, val cause: String?) : TunnelState
    data class Failed(val error: Throwable) : TunnelState
}

data class SshPairResult(
    val baseUrl: String,
    val token: String,
    val remotePort: Int,
    val allowInput: Boolean,
)
