package io.github.wmuxandroid.ssh

import com.jcraft.jsch.JSch
import com.jcraft.jsch.KeyPair
import io.github.wmuxandroid.net.ServerEndpoint
import io.github.wmuxandroid.net.WmuxApiException
import io.github.wmuxandroid.net.WmuxClient
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import okhttp3.OkHttpClient
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import org.apache.sshd.common.config.keys.AuthorizedKeyEntry
import org.apache.sshd.common.config.keys.KeyUtils
import org.apache.sshd.common.config.keys.PublicKeyEntryResolver
import org.apache.sshd.common.digest.BuiltinDigests
import org.apache.sshd.common.session.Session
import org.apache.sshd.common.session.SessionListener
import org.apache.sshd.server.Environment
import org.apache.sshd.server.ExitCallback
import org.apache.sshd.server.SshServer
import org.apache.sshd.server.channel.ChannelSession
import org.apache.sshd.server.command.Command
import org.apache.sshd.server.forward.AcceptAllForwardingFilter
import org.apache.sshd.server.keyprovider.SimpleGeneratorHostKeyProvider
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.io.OutputStream
import java.net.InetAddress
import java.nio.file.Files
import java.security.PublicKey
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

/**
 * End to end: JSch client → Apache MINA sshd (password + public key, TCP forwarding, a fake
 * `wmux` CLI) → MockWebServer standing in for `wmux web` behind the tunnel.
 */
class SshEndToEndTest {
    private lateinit var sshd: SshServer
    private lateinit var web: MockWebServer
    private lateinit var keys: SshKeyManager
    private lateinit var hostKeys: HostKeyStore
    private lateinit var manager: SshTunnelManager
    private val http = OkHttpClient.Builder().readTimeout(10, TimeUnit.SECONDS).build()

    /** What the fake host does: ok | web-off | old | missing | expose | busy | expose-http. */
    @Volatile private var mode = "ok"
    /** posix | cmd | powershell */
    @Volatile private var shell = "posix"
    @Volatile private var authorized: PublicKey? = null
    private val commands = ConcurrentLinkedQueue<String>()
    private val webHosts = ConcurrentLinkedQueue<String>()
    private val sessionsCreated = AtomicInteger()

    private val code = "ABCD2345"
    private val token = "dev1.secret1"

    @Before fun setUp() {
        web = MockWebServer()
        web.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                webHosts += request.getHeader("Host").orEmpty()
                val path = request.requestUrl!!
                return when (path.encodedPath) {
                    "/api/pair" -> when {
                        mode == "expose-http" -> json(403, """{"error":"insecure-transport","detail":"refusing to mint a device credential: bound to 0.0.0.0"}""")
                        path.queryParameter("code") == code -> json(200, """{"deviceId":"dev1","deviceSecret":"secret1","token":"$token"}""")
                        else -> json(403, """{"error":"invalid code","attemptsLeft":4}""")
                    }
                    "/api/config" ->
                        if (request.getHeader("Authorization") == "Bearer $token") {
                            json(200, """{"allowInput":true,"protocolVersion":1,"minProtocolVersion":1,"serverVersion":"4.3.1"}""")
                        } else {
                            json(401, """{"error":"unauthorized","reason":"unknown"}""")
                        }
                    else -> json(404, """{"error":"not found"}""")
                }
            }
        }
        web.start(InetAddress.getByName("127.0.0.1"), 0)

        sshd = SshServer.setUpDefaultServer()
        sshd.host = "127.0.0.1"
        sshd.port = 0
        sshd.keyPairProvider = SimpleGeneratorHostKeyProvider(Files.createTempDirectory("sshd").resolve("hostkey.ser"))
        sshd.setPasswordAuthenticator { user, pw, _ -> user == "yu" && pw == "secret" }
        sshd.setPublickeyAuthenticator { user, key, _ -> user == "yu" && authorized != null && KeyUtils.compareKeys(key, authorized) }
        sshd.forwardingFilter = AcceptAllForwardingFilter.INSTANCE
        sshd.setCommandFactory { _, command -> FakeWmux(command) }
        sshd.addSessionListener(object : SessionListener {
            override fun sessionCreated(session: Session) { sessionsCreated.incrementAndGet() }
        })
        sshd.start()

        keys = SshKeyManager(InMemorySecretStore())
        hostKeys = HostKeyStore(InMemorySecretStore())
        manager = SshTunnelManager(keys, hostKeys, SshOptions(initialBackoffMs = 200, maxBackoffMs = 1_000, keepAliveIntervalMs = 2_000))
    }

    @After fun tearDown() {
        manager.closeAll()
        sshd.stop(true)
        web.shutdown()
    }

    private fun json(status: Int, body: String) =
        MockResponse().setResponseCode(status).setHeader("Content-Type", "application/json").setBody(body)

    private fun serverFingerprint(): String =
        KeyUtils.getFingerPrint(BuiltinDigests.sha256, sshd.keyPairProvider.loadKeys(null).first().public)

    private fun target(auth: SshAuth = SshAuth.Password("secret"), webPort: Int? = null) =
        SshTarget(host = "127.0.0.1", port = sshd.port, username = "yu", auth = auth, remoteWebPort = webPort)

    private fun trustServer() {
        val t = target()
        try {
            runBlocking { manager.open("probe", t) }
        } catch (e: HostKeyUnknownException) {
            hostKeys.trust(e.host, e.port, e.keyType, e.fingerprintSha256)
        }
        manager.close("probe")
    }

    // ── host keys ───────────────────────────────────────────────────────────────────────

    @Test fun unknownHostKeyThenTrustThenPairOverSshWithPassword() = runBlocking<Unit> {
        val unknown = try {
            manager.pairOverSsh("pc1", target(), "OPPO-Pad-Mini", http)
            fail("expected HostKeyUnknownException"); error("")
        } catch (e: HostKeyUnknownException) {
            e
        }
        assertEquals("127.0.0.1", unknown.host)
        assertEquals(sshd.port, unknown.port)
        assertEquals(serverFingerprint(), unknown.fingerprintSha256)
        assertTrue(unknown.keyType, unknown.keyType.startsWith("ecdsa-") || unknown.keyType.startsWith("ssh-"))
        assertTrue("no remote command before the host key is trusted", commands.isEmpty())

        hostKeys.trust(unknown.host, unknown.port, unknown.keyType, unknown.fingerprintSha256)
        val r = manager.pairOverSsh("pc1", target(), "OPPO-Pad-Mini", http)
        assertEquals(token, r.token)
        assertEquals(web.port, r.remotePort)
        assertTrue(r.allowInput)
        assertTrue(r.baseUrl, Regex("^http://127\\.0\\.0\\.1:\\d+$").matches(r.baseUrl))
        assertEquals(TunnelState.Open(r.baseUrl), manager.state("pc1").value)
        assertTrue(commands.any { it == "sh -s -- pair OPPO-Pad-Mini" })

        // Normal use afterwards: the same tunnel, authenticated.
        val cfg = WmuxClient(ServerEndpoint(r.baseUrl, r.token), http).config()
        assertTrue(cfg.allowInput)
        val localHost = r.baseUrl.removePrefix("http://")
        assertTrue("daemon saw Host $webHosts", webHosts.all { it == localHost })
    }

    @Test fun changedHostKeyIsAHardStop() = runBlocking<Unit> {
        hostKeys.trust("127.0.0.1", sshd.port, "ssh-ed25519", "SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA")
        try {
            manager.open("pc1", target(webPort = web.port))
            fail("expected HostKeyMismatchException")
        } catch (e: HostKeyMismatchException) {
            assertEquals("SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA", e.expected)
            assertEquals(serverFingerprint(), e.actual)
        }
        assertTrue(manager.state("pc1").value is TunnelState.Failed)
        assertTrue(commands.isEmpty())
    }

    // ── auth ────────────────────────────────────────────────────────────────────────────

    @Test fun publicKeyAuthWithGeneratedEd25519() = runBlocking<Unit> {
        trustServer()
        val info = keys.generateEd25519("OPPO Pad")
        assertEquals("ssh-ed25519", info.type)
        assertTrue(info.publicKeyOpenSsh.startsWith("ssh-ed25519 AAAA"))
        assertTrue(info.publicKeyOpenSsh.endsWith(" OPPO Pad"))
        val pub = AuthorizedKeyEntry.parseAuthorizedKeyEntry(info.publicKeyOpenSsh)!!.resolvePublicKey(null, PublicKeyEntryResolver.FAILING)
        assertEquals(KeyUtils.getFingerPrint(BuiltinDigests.sha256, pub), info.fingerprintSha256)
        assertEquals(listOf(info), keys.list())

        // Not yet in authorized_keys → auth error.
        try {
            manager.open("pc1", target(SshAuth.Key(info.id), web.port))
            fail("expected SshAuthException")
        } catch (_: SshAuthException) {
        }
        authorized = pub
        val baseUrl = manager.open("pc1", target(SshAuth.Key(info.id), web.port))
        assertEquals(token, WmuxClient(ServerEndpoint(baseUrl, null), http).pair(code).token)
        assertTrue(WmuxClient(ServerEndpoint(baseUrl, token), http).config().allowInput)
    }

    @Test fun importedEncryptedKeyNeedsTheRightPassphrase() = runBlocking<Unit> {
        trustServer()
        val kp = KeyPair.genKeyPair(JSch(), KeyPair.ED25519)
        val out = ByteArrayOutputStream()
        kp.writeOpenSSHv1PrivateKey(out, "hunter2".toByteArray())
        val text = out.toString()
        try { keys.import("laptop", text, null); fail() } catch (e: IllegalArgumentException) { assertTrue(e.message!!.contains("passphrase")) }
        try { keys.import("laptop", text, "nope"); fail() } catch (e: IllegalArgumentException) { assertTrue(e.message!!.contains("wrong passphrase")) }
        try { keys.import("laptop", "ssh-ed25519 AAAA not a private key", null); fail() } catch (_: IllegalArgumentException) {}
        val info = keys.import("laptop", text, "hunter2")
        assertEquals(SshCrypto.fingerprintSha256(kp.publicKeyBlob), info.fingerprintSha256)
        authorized = AuthorizedKeyEntry.parseAuthorizedKeyEntry(info.publicKeyOpenSsh)!!.resolvePublicKey(null, PublicKeyEntryResolver.FAILING)
        val baseUrl = manager.open("pc1", target(SshAuth.Key(info.id), web.port))
        assertTrue(baseUrl.startsWith("http://127.0.0.1:"))
        keys.delete(info.id)
        assertTrue(keys.list().isEmpty())
    }

    @Test fun wrongPasswordIsAnAuthError() = runBlocking<Unit> {
        trustServer()
        try {
            manager.open("pc1", target(SshAuth.Password("wrong"), web.port))
            fail("expected SshAuthException")
        } catch (_: SshAuthException) {
        }
        assertTrue(manager.state("pc1").value is TunnelState.Failed)
    }

    // ── remote wmux states ──────────────────────────────────────────────────────────────

    @Test fun webNotRunning() = runBlocking<Unit> {
        trustServer()
        mode = "web-off"
        expectKind(WmuxSshException.Kind.WEB_NOT_RUNNING) { manager.pairOverSsh("pc1", target(), "Pad", http) }
        assertTrue("never runs `web pair` when web is off", commands.none { it.contains("pair") })
        mode = "pair-says-not-running"
        expectKind(WmuxSshException.Kind.WEB_NOT_RUNNING) { manager.pairOverSsh("pc1", target(), "Pad", http) }
        assertEquals(TunnelState.Idle, manager.state("pc1").value)
    }

    @Test fun oldCliIsNeverAskedToPair() = runBlocking<Unit> {
        trustServer()
        mode = "old"
        expectKind(WmuxSshException.Kind.PAIR_UNSUPPORTED) { manager.pairOverSsh("pc1", target(), "Pad", http) }
        assertTrue(commands.none { it.contains("pair") })
    }

    @Test fun wmuxMissing() = runBlocking<Unit> {
        trustServer()
        mode = "missing"
        expectKind(WmuxSshException.Kind.WMUX_NOT_FOUND) { manager.pairOverSsh("pc1", target(), "Pad", http) }
    }

    @Test fun pairBusy() = runBlocking<Unit> {
        trustServer()
        mode = "busy"
        expectKind(WmuxSshException.Kind.PAIR_BUSY) { manager.pairOverSsh("pc1", target(), "Pad", http) }
    }

    @Test fun exposedWebRefusesToMint() = runBlocking<Unit> {
        trustServer()
        mode = "expose" // `wmux web pair` itself refuses (startPairing → mintRefusal)
        val e1 = expectKind(WmuxSshException.Kind.INSECURE_TRANSPORT) { manager.pairOverSsh("pc1", target(), "Pad", http) }
        assertTrue(e1.message!!.startsWith("refusing to mint"))
        mode = "expose-http" // restarted with --expose after the code was minted: /api/pair says 403
        val e2 = expectKind(WmuxSshException.Kind.INSECURE_TRANSPORT) { manager.pairOverSsh("pc1", target(), "Pad", http) }
        assertTrue(e2.message!!.contains("0.0.0.0"))
    }

    @Test fun invalidDeviceNameIsRejectedBeforeConnecting() = runBlocking<Unit> {
        try {
            manager.pairOverSsh("pc1", target(), "pad; reboot", http)
            fail()
        } catch (_: IllegalArgumentException) {
        }
        assertEquals(0, sessionsCreated.get())
    }

    @Test fun windowsCmdHost() = runBlocking<Unit> {
        trustServer()
        shell = "cmd"
        val r = manager.pairOverSsh("pc1", target(), "Pad", http)
        assertEquals(token, r.token)
        assertTrue(commands.toString(), commands.any { it.startsWith("if exist \"%LOCALAPPDATA%\\wmux\\bin\\wmux.cmd\"") && it.contains("web pair --name Pad --json") })
        assertTrue(commands.none { it.startsWith("sh ") })
    }

    @Test fun windowsPowerShellHost() = runBlocking<Unit> {
        trustServer()
        shell = "powershell"
        val r = manager.pairOverSsh("pc1", target(), "Pad", http)
        assertEquals(token, r.token)
        assertTrue(commands.any { it.startsWith("\$w = Join-Path") })
    }

    // ── tunnel lifecycle ───────────────────────────────────────────────────────────────

    @Test fun openIsIdempotentAndDiscoversThePort() = runBlocking<Unit> {
        trustServer()
        val before = sessionsCreated.get()
        val a = manager.open("pc1", target()) // no stored port: asks `wmux daemon status --json`
        val b = manager.open("pc1", target())
        val c = manager.open("pc1", target(webPort = web.port))
        assertEquals(a, b)
        assertEquals(a, c)
        assertEquals(1, sessionsCreated.get() - before)
        assertTrue(commands.any { it == "sh -s -- status" })
    }

    @Test fun reconnectsOnTheSamePortAfterTheSessionDrops() = runBlocking<Unit> {
        trustServer()
        val baseUrl = manager.open("pc1", target(webPort = web.port))
        val client = WmuxClient(ServerEndpoint(baseUrl, token), http)
        assertTrue(client.config().allowInput)

        sshd.activeSessions.forEach { it.close(true) }
        withTimeout(10_000) { manager.state("pc1").first { it is TunnelState.Reconnecting } }
        val reopened = withTimeout(10_000) { manager.state("pc1").first { it is TunnelState.Open } }
        assertEquals(TunnelState.Open(baseUrl), reopened)
        assertTrue(client.config().allowInput)

        // close + open keeps the port for the process lifetime
        manager.close("pc1")
        assertEquals(TunnelState.Idle, manager.state("pc1").value)
        assertEquals(baseUrl, manager.open("pc1", target(webPort = web.port)))
    }

    @Test fun networkChangeReconnectsImmediately() = runBlocking<Unit> {
        trustServer()
        val baseUrl = manager.open("pc1", target(webPort = web.port))
        val before = sessionsCreated.get()
        manager.onNetworkChanged()
        withTimeout(10_000) { manager.state("pc1").first { it is TunnelState.Reconnecting } }
        withTimeout(10_000) { manager.state("pc1").first { it is TunnelState.Open } }
        assertTrue(sessionsCreated.get() > before)
        assertTrue(WmuxClient(ServerEndpoint(baseUrl, token), http).config().allowInput)
    }

    @Test fun wrongCodeSurfacesTheDaemonError() = runBlocking<Unit> {
        trustServer()
        val baseUrl = manager.open("pc1", target(webPort = web.port))
        try {
            WmuxClient(ServerEndpoint(baseUrl, null), http).pair("ZZZZ2345")
            fail()
        } catch (e: WmuxApiException) {
            assertEquals(403, e.status)
            assertEquals("invalid code", e.error)
        }
        assertNotEquals(0, web.requestCount)
    }

    private suspend fun expectKind(kind: WmuxSshException.Kind, block: suspend () -> Unit): WmuxSshException {
        try {
            block()
        } catch (e: WmuxSshException) {
            assertEquals(e.message, kind, e.kind)
            return e
        }
        fail("expected $kind"); error("")
    }

    // ── fake `wmux` behind sshd ────────────────────────────────────────────────────────

    private inner class FakeWmux(private val command: String) : Command {
        private lateinit var input: InputStream
        private lateinit var out: OutputStream
        private lateinit var err: OutputStream
        private var exit: ExitCallback? = null

        override fun setInputStream(`in`: InputStream) { input = `in` }
        override fun setOutputStream(o: OutputStream) { out = o }
        override fun setErrorStream(e: OutputStream) { err = e }
        override fun setExitCallback(callback: ExitCallback) { exit = callback }
        override fun destroy(channel: ChannelSession) = Unit

        override fun start(channel: ChannelSession, env: Environment) {
            commands += command
            Thread {
                val code = try { respond() } catch (e: Exception) { err.write("fake: $e\n".toByteArray()); 1 }
                out.flush(); err.flush()
                exit?.onExit(code)
            }.start()
        }

        private fun say(s: String) = out.write(s.toByteArray())

        private fun respond(): Int {
            if (command == RemoteWmux.PROBE_COMMAND) {
                say(when (shell) { "cmd" -> "\$env:OS Windows_NT\r\n"; "powershell" -> "Windows_NT\r\n%OS%\r\n"; else -> ":OS %OS%\n" })
                return 0
            }
            val isStatus: Boolean
            val name: String?
            when (shell) {
                "posix" -> {
                    val script = input.readBytes().toString(Charsets.UTF_8)
                    if (!script.contains("run_wmux") || !command.startsWith("sh -s -- ")) return 2
                    val args = command.removePrefix("sh -s -- ").split(' ')
                    isStatus = args[0] == "status"
                    name = args.getOrNull(1)
                }
                "cmd" -> {
                    if (!command.startsWith("if exist ")) return 2
                    isStatus = command.contains("daemon status --json")
                    name = Regex("--name (\\S+) --json").find(command)?.groupValues?.get(1)
                }
                else -> {
                    if (!command.startsWith("\$w = ")) return 2
                    isStatus = command.contains("daemon status --json")
                    name = Regex("--name (\\S+) --json").find(command)?.groupValues?.get(1)
                }
            }
            if (mode == "missing") {
                if (shell == "posix") { say("wmux-not-found\n"); return 127 }
                err.write("'wmux' is not recognized as an internal or external command,\r\n".toByteArray()); return 9009
            }
            val webPort = web.port
            if (isStatus) {
                say(when (mode) {
                    "web-off" -> """{"ok":true,"running":true,"version":"4.3.1","web":{"running":false}}"""
                    "old" -> """{"ok":true,"running":true,"version":"3.1.0"}"""
                    else -> "{\n  \"ok\": true,\n  \"running\": true,\n  \"version\": \"4.3.1\",\n  \"web\": {\"running\": true, \"port\": $webPort, \"allowInput\": true}\n}\n"
                })
                return 0
            }
            if (name == null) return 2
            return when (mode) {
                "pair-says-not-running" -> { say("""{"ok":false,"error":"wmux web is not running — start it first with `wmux web`"}"""); 1 }
                "busy" -> { say("""{"ok":false,"error":"another pairing is in progress — cancel it first"}"""); 1 }
                "expose" -> { say("""{"ok":false,"error":"refusing to mint a device credential: this server is bound to 0.0.0.0 over plain HTTP"}"""); 1 }
                else -> { say("{\n  \"code\": \"$code\",\n  \"expiresAt\": ${System.currentTimeMillis() + 600_000},\n  \"port\": $webPort,\n  \"allowInput\": true\n}\n"); 0 }
            }
        }
    }
}
