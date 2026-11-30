package io.github.wmuxandroid.data

import io.github.wmuxandroid.net.ServerEndpoint
import io.github.wmuxandroid.ssh.SshAuth
import io.github.wmuxandroid.ssh.SshTarget
import io.github.wmuxandroid.ssh.SshTunnelManager
import io.github.wmuxandroid.ssh.TunnelState
import kotlinx.coroutines.flow.StateFlow

/**
 * Resolves how to reach each computer. Direct computers use their stored base URL; SSH computers
 * open (or reuse) a local port-forward first and use the URL it returns, which stays stable for
 * the process lifetime, so a [io.github.wmuxandroid.net.WmuxClient] built on it survives tunnel
 * reconnects.
 */
class ConnectionRepository(
    private val store: ComputerStore,
    val tunnels: SshTunnelManager,
) {
    class MissingCredentialsException(val computerId: String) : Exception("no device token for $computerId")

    /**
     * The endpoint for [computerId]. Opens the SSH tunnel when needed; throws whatever the tunnel
     * manager throws (host-key, auth, connection errors) or [MissingCredentialsException].
     */
    suspend fun endpoint(computerId: String): ServerEndpoint {
        val c = store.get(computerId) ?: throw MissingCredentialsException(computerId)
        val token = store.token(computerId) ?: throw MissingCredentialsException(computerId)
        val ssh = c.ssh ?: return ServerEndpoint(c.baseUrl, token)
        val baseUrl = tunnels.open(computerId, sshTarget(c.id, ssh))
        return ServerEndpoint(baseUrl, token)
    }

    /** Tunnel state for an SSH computer; null for a direct one. */
    fun tunnelState(computerId: String): StateFlow<TunnelState>? =
        store.get(computerId)?.ssh?.let { tunnels.state(computerId) }

    fun sshTarget(computerId: String, ssh: Transport.Ssh): SshTarget = SshTarget(
        host = ssh.host,
        port = ssh.port,
        username = ssh.username,
        auth = if (ssh.authKind == Transport.Ssh.AUTH_KEY && ssh.keyId != null) {
            SshAuth.Key(ssh.keyId, null)
        } else {
            SshAuth.Password(store.sshPassword(computerId) ?: "")
        },
        remoteWebPort = ssh.remoteWebPort,
    )

    /** Drop a computer's tunnel (computer removed or re-paired). */
    fun close(computerId: String) = tunnels.close(computerId)
}
