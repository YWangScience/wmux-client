package io.github.wmuxandroid.ssh

import android.content.Context
import com.jcraft.jsch.Session
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.runInterruptible
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withTimeoutOrNull
import java.io.IOException
import java.net.BindException
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.ConcurrentHashMap
import kotlin.random.Random

/**
 * One supervised SSH tunnel per computer: `127.0.0.1:<local>` on this device →
 * `127.0.0.1:<remoteWebPort>` on the computer, where `wmux web` listens.
 *
 * - The local listener is ours (a [ServerSocket] bound to loopback), and each accepted connection
 *   becomes a `direct-tcpip` channel on the *current* SSH session. So the local port never changes
 *   while the tunnel exists, even across SSH reconnects; connections arriving mid-reconnect wait up
 *   to [SshOptions.sessionWaitMs] for the new session. After [close] the port number is remembered
 *   for the process lifetime and re-bound on the next [open] when it is still free.
 * - Keepalive every 15 s (3 misses = dead); on loss: [TunnelState.Reconnecting] with exponential
 *   backoff (1 s → 30 s, jittered). A network change skips the wait. Host-key and auth failures are
 *   terminal ([TunnelState.Failed]); so is any failure before the first successful open.
 * - Requests through the tunnel carry `Host: 127.0.0.1:<local>`, which the daemon's Host allowlist
 *   always accepts (upstream WebTerminalServer.ts: allowedHosts seeded with loopback names).
 *
 * Note: a loopback port is reachable by other apps on this device. They reach the daemon's
 * unauthenticated `/api/pair` and static page only; everything else needs the device token.
 */
class SshTunnelManager internal constructor(
    internal val keys: SshKeyManager,
    internal val hostKeys: HostKeyStore,
    internal val options: SshOptions,
) {
    constructor(context: Context, keys: SshKeyManager, hostKeys: HostKeyStore) : this(keys, hostKeys, SshOptions()) {
        watchNetwork(context) { onNetworkChanged() }
    }

    internal val connector = SshConnector(keys, hostKeys, options)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val tunnels = ConcurrentHashMap<String, Tunnel>()
    private val states = ConcurrentHashMap<String, MutableStateFlow<TunnelState>>()
    private val rememberedPorts = ConcurrentHashMap<String, Int>()
    private val mutex = Mutex()

    /**
     * Opens (or reuses) the tunnel and returns `http://127.0.0.1:<local>`. Idempotent while open:
     * the same computer and target return the same URL without a new SSH connection.
     *
     * @throws HostKeyUnknownException, HostKeyMismatchException, SshAuthException,
     *   SshConnectionException, WmuxSshException
     */
    suspend fun open(computerId: String, target: SshTarget): String = open(computerId, target, null)

    fun state(computerId: String): StateFlow<TunnelState> = flow(computerId).asStateFlow()

    /** The local port this computer's tunnel uses (or last used in this process), if any. */
    fun localPort(computerId: String): Int? = rememberedPorts[computerId]

    fun close(computerId: String) {
        tunnels.remove(computerId)?.shutdown()
        flow(computerId).value = TunnelState.Idle
    }

    fun closeAll() {
        for (id in tunnels.keys.toList()) close(id)
    }

    /** Network changed (Wi-Fi ↔ cellular, VPN): reconnect now instead of waiting for keepalive / backoff. */
    fun onNetworkChanged() {
        for (t in tunnels.values) t.kick.trySend(Kick.NETWORK)
    }

    /** Skip the current backoff wait for this computer. */
    fun reconnectNow(computerId: String) {
        tunnels[computerId]?.kick?.trySend(Kick.RETRY)
    }

    // ── internals ───────────────────────────────────────────────────────────────────────

    /** Connect a session without a tunnel (pairing runs remote commands on it, then hands it over). */
    internal suspend fun connectSession(target: SshTarget): Session =
        runInterruptible(Dispatchers.IO) { connector.connect(target) }

    internal suspend fun open(computerId: String, target: SshTarget, adopt: Session?): String {
        val t = mutex.withLock {
            val existing = tunnels[computerId]
            if (adopt == null && existing != null && existing.isUsable() && existing.sameAs(target) &&
                existing.state.value !is TunnelState.Failed
            ) {
                existing
            } else {
                existing?.shutdown()
                // The state flow is shared per computer: clear a previous attempt's Failed before the
                // new tunnel's awaitOpen() reads it (a retry after fixing authorized_keys would
                // otherwise report the stale "refused this key").
                flow(computerId).value = TunnelState.Connecting
                Tunnel(computerId, target, adopt).also {
                    tunnels[computerId] = it
                    it.start()
                }
            }
        }
        return t.awaitOpen()
    }

    private fun flow(id: String) = states.getOrPut(id) { MutableStateFlow(TunnelState.Idle) }

    private enum class Kick { NETWORK, RETRY }

    private inner class Tunnel(val id: String, val target: SshTarget, private var adopted: Session?) {
        val state = flow(id)
        val kick = Channel<Kick>(Channel.CONFLATED)
        private val sessionFlow = MutableStateFlow<Session?>(null)
        @Volatile private var remotePort: Int? = target.remoteWebPort
        @Volatile private var listener: ServerSocket? = null
        @Volatile private var closed = false
        private var job: Job? = null

        fun start() {
            state.value = TunnelState.Connecting
            job = scope.launch { supervise() }
        }

        fun isUsable() = !closed && job?.isActive == true

        fun sameAs(t: SshTarget): Boolean =
            t.copy(remoteWebPort = null) == target.copy(remoteWebPort = null) &&
                (t.remoteWebPort == null || t.remoteWebPort == remotePort)

        suspend fun awaitOpen(): String =
            when (val s = state.first { it is TunnelState.Open || it is TunnelState.Failed || (it is TunnelState.Idle && closed) }) {
                is TunnelState.Open -> s.baseUrl
                is TunnelState.Failed -> throw s.error
                else -> throw SshConnectionException("the tunnel was closed")
            }

        fun shutdown() {
            closed = true
            job?.cancel()
            runCatching { listener?.close() }
            sessionFlow.value?.disconnect()
            adopted?.disconnect()
        }

        private suspend fun supervise() {
            var attempt = 0
            var everOpen = false
            var cause: String? = null
            try {
                while (!closed) {
                    var session: Session? = null
                    try {
                        session = adopted ?: connectSession(target)
                        adopted = null
                        val port = resolveRemotePort(session)
                        val local = ensureListener()
                        sessionFlow.value = session
                        state.value = TunnelState.Open("http://127.0.0.1:$local")
                        everOpen = true
                        attempt = 0
                        cause = watch(session)
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Throwable) {
                        if (closed) return
                        if (!everOpen || isTerminal(e)) {
                            state.value = TunnelState.Failed(e)
                            closeListener()
                            return
                        }
                        cause = e.message ?: e.javaClass.simpleName
                    } finally {
                        sessionFlow.value = null
                        session?.disconnect()
                    }
                    if (closed) return
                    attempt++
                    state.value = TunnelState.Reconnecting(attempt, cause)
                    if (cause != KICKED) withTimeoutOrNull(backoff(attempt)) { kick.receive() }
                }
            } finally {
                if (closed) closeListener()
            }
        }

        /** Blocks while the session lives. Returns why it ended. */
        private suspend fun watch(session: Session): String {
            while (!closed) {
                if (!session.isConnected) return "connection lost"
                val k = withTimeoutOrNull(1_000) { kick.receive() }
                if (k == Kick.NETWORK) return KICKED
            }
            return "closed"
        }

        private suspend fun resolveRemotePort(session: Session): Int {
            val known = remotePort
            if (known != null && runInterruptible(Dispatchers.IO) { session.canForwardTo(known) }) return known
            // Unknown port, or it did not answer: ask the computer (never starts anything there).
            val remote = RemoteWmux(session.remoteExec())
            val port = remote.webPort(remote.detectShell())
            if (!runInterruptible(Dispatchers.IO) { session.canForwardTo(port) }) {
                throw WmuxSshException(
                    WmuxSshException.Kind.FORWARDING_REFUSED,
                    "wmux web runs on port $port there, but the SSH server would not forward to it " +
                        "(is `AllowTcpForwarding` disabled in that computer's sshd_config?)",
                )
            }
            remotePort = port
            return port
        }

        private fun ensureListener(): Int {
            listener?.takeIf { !it.isClosed }?.let { return it.localPort }
            val want = rememberedPorts[id] ?: 0
            val ss = bindLoopback(want) ?: bindLoopback(0) ?: throw IOException("could not bind a local port")
            rememberedPorts[id] = ss.localPort
            listener = ss
            scope.launch { acceptLoop(ss) }
            return ss.localPort
        }

        private fun closeListener() {
            runCatching { listener?.close() }
        }

        private suspend fun acceptLoop(ss: ServerSocket) {
            while (!ss.isClosed) {
                val sock = try {
                    runInterruptible { ss.accept() }
                } catch (_: IOException) {
                    break
                }
                scope.launch { serve(sock) }
            }
        }

        private suspend fun serve(sock: Socket) {
            val session = withTimeoutOrNull(options.sessionWaitMs) { sessionFlow.filterNotNull().first { it.isConnected } }
            val port = remotePort
            if (session == null || port == null || closed) {
                runCatching { sock.close() }
                return
            }
            try {
                sock.tcpNoDelay = true
                runInterruptible { session.forwardSocket(sock, port) }
            } catch (_: Exception) {
                runCatching { sock.close() }
            }
        }

        private fun isTerminal(e: Throwable) =
            e is HostKeyMismatchException || e is HostKeyUnknownException || e is SshAuthException

        private fun backoff(attempt: Int): Long {
            val exp = options.initialBackoffMs * (1L shl (attempt - 1).coerceIn(0, 16))
            val capped = exp.coerceAtMost(options.maxBackoffMs)
            return capped / 2 + Random.nextLong(capped / 2 + 1)
        }
    }

    private companion object {
        const val KICKED = "network changed"

        fun bindLoopback(port: Int): ServerSocket? {
            val ss = ServerSocket()
            return try {
                ss.reuseAddress = true
                ss.bind(InetSocketAddress(InetAddress.getByName("127.0.0.1"), port), 64)
                ss
            } catch (_: BindException) {
                ss.close(); null
            } catch (_: IOException) {
                ss.close(); null
            }
        }
    }
}
