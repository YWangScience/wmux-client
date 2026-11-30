package io.github.wmuxandroid.ssh

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.util.concurrent.TimeUnit

class RemoteWmuxTest {

    @Test fun deviceNamesAcceptOnlyTheStrictAlphabet() {
        for (ok in listOf("OPPO-Pad-Mini", "pad", "a", "Pad_Mini.2", "x".repeat(48), "9lives")) {
            assertTrue(ok, DeviceNames.isValid(ok))
        }
        for (bad in listOf(
            "", "-rf", ".hidden", "a b", "a;b", "a&&b", "\$(id)", "`id`", "a|b", "a'b", "a\"b", "a\nb",
            "x".repeat(49), "패드", "a/b", "a\\b", "%OS%", "a>b", "a*b",
        )) {
            assertFalse(bad, DeviceNames.isValid(bad))
        }
    }

    @Test fun sanitizeProducesAValidName() {
        assertEquals("OPPO-Pad-Mini", DeviceNames.sanitize("OPPO Pad Mini"))
        assertEquals("rf", DeviceNames.sanitize("--rf"))
        assertEquals("android", DeviceNames.sanitize("패드"))
        assertEquals("a-b", DeviceNames.sanitize("a; b"))
        assertTrue(DeviceNames.isValid(DeviceNames.sanitize("x".repeat(100))))
    }

    @Test fun pairWithInvalidNameNeverRunsAnything() = runBlocking<Unit> {
        var calls = 0
        val remote = RemoteWmux { _, _, _ -> calls++; ExecResult(0, "", "") }
        try {
            remote.pair(RemoteShell.POSIX, "x; rm -rf ~")
            fail("expected IllegalArgumentException")
        } catch (_: IllegalArgumentException) {
        }
        assertEquals(0, calls)
    }

    @Test fun shellDetection() {
        assertEquals(RemoteShell.POSIX, RemoteWmux.classifyShell(":OS %OS%\n"))
        assertEquals(RemoteShell.POSIX, RemoteWmux.classifyShell("zsh:1: unrecognized modifier `O'\n"))
        assertEquals(RemoteShell.CMD, RemoteWmux.classifyShell("\$env:OS Windows_NT\r\n"))
        assertEquals(RemoteShell.POWERSHELL, RemoteWmux.classifyShell("Windows_NT\r\n%OS%\r\n"))
    }

    @Test fun windowsCommandLines() {
        val cmd = RemoteWmux.cmdLine("web pair --name Pad --json")
        assertTrue(cmd.startsWith("if exist \"%LOCALAPPDATA%\\wmux\\bin\\wmux.cmd\""))
        assertTrue(cmd.endsWith("else (wmux web pair --name Pad --json)"))
        val ps = RemoteWmux.powershellLine("daemon status --json")
        assertTrue(ps.contains("Join-Path \$env:LOCALAPPDATA 'wmux\\bin\\wmux.cmd'"))
        assertTrue(ps.contains("& \$w daemon status --json"))
    }

    @Test fun lastJsonObjectSkipsNotesAndHandlesPrettyPrint() {
        val out = "note: something {not json}\n{\n  \"code\": \"ABCD2345\",\n  \"expiresAt\": 1700000000000,\n  \"port\": 7681,\n  \"allowInput\": true\n}\n"
        val p = RemoteWmux.parsePair(out)!!
        assertEquals("ABCD2345", p.code)
        assertEquals(7681, p.port)
        assertTrue(p.allowInput)
        assertEquals(1_700_000_000_000L, p.expiresAt)
    }

    @Test fun parsePairRejectsBadCodesAndPorts() {
        assertNull(RemoteWmux.parsePair("{\"code\":\"ABCD1234\",\"port\":7681}")) // '1' is not in the alphabet
        assertNull(RemoteWmux.parsePair("{\"code\":\"ABCD2345\",\"port\":70000}"))
        assertNull(RemoteWmux.parsePair("{\"ok\":false,\"error\":\"x\"}"))
        assertNull(RemoteWmux.parsePair("garbage"))
    }

    @Test fun statusGate() {
        fun st(s: String) = RemoteWmux.parseStatus(RemoteWmux.lastJsonObject(s)!!)
        RemoteWmux.checkServing(st("{\"running\":true,\"web\":{\"running\":true,\"port\":7681,\"allowInput\":false}}"))
        expectKind(WmuxSshException.Kind.WEB_NOT_RUNNING) { RemoteWmux.checkServing(st("{\"ok\":false,\"running\":false,\"error\":\"ENOENT\"}")) }
        expectKind(WmuxSshException.Kind.WEB_NOT_RUNNING) { RemoteWmux.checkServing(st("{\"running\":true,\"web\":{\"running\":false}}")) }
        expectKind(WmuxSshException.Kind.PAIR_UNSUPPORTED) { RemoteWmux.checkServing(st("{\"running\":true,\"version\":\"3.0.0\"}")) }
    }

    @Test fun pairRefusals() {
        assertEquals(WmuxSshException.Kind.PAIR_BUSY, RemoteWmux.classifyPairRefusal("another pairing is in progress — cancel it first").kind)
        assertEquals(WmuxSshException.Kind.WEB_NOT_RUNNING, RemoteWmux.classifyPairRefusal("wmux web is not running — start it first with `wmux web`").kind)
        val insecure = RemoteWmux.classifyPairRefusal("refusing to mint a device credential: this server is bound to 0.0.0.0 over plain HTTP")
        assertEquals(WmuxSshException.Kind.INSECURE_TRANSPORT, insecure.kind)
        assertTrue(insecure.message!!.startsWith("refusing to mint"))
        assertEquals(WmuxSshException.Kind.COMMAND_FAILED, RemoteWmux.classifyPairRefusal("pairing is unavailable — the device roster could not be loaded").kind)
    }

    @Test fun notFoundDetection() {
        assertTrue(RemoteWmux.looksNotFound(ExecResult(127, "wmux-not-found\n", "")))
        assertTrue(RemoteWmux.looksNotFound(ExecResult(9009, "", "'wmux' is not recognized as an internal or external command")))
        assertTrue(RemoteWmux.looksNotFound(ExecResult(1, "", "wmux : The term 'wmux' is not recognized as the name of a cmdlet")))
        assertFalse(RemoteWmux.looksNotFound(ExecResult(1, "{\"ok\":false}", "")))
    }

    /** Runs the real POSIX script under /bin/sh against a fake `~/.wmux/runtime/current`. */
    @Test fun posixScriptFindsTheRuntimeByAbsolutePath() {
        assumeTrue(File("/bin/sh").canExecute())
        val home = Files.createTempDirectory("wmux-home").toFile()
        try {
            val rt = File(home, ".wmux/runtime/current")
            File(rt, "node/bin").mkdirs()
            File(rt, "resources/cli-bundle").mkdirs()
            File(rt, "resources/cli-bundle/index.js").writeText("// cli")
            val node = File(rt, "node/bin/node")
            node.writeText("#!/bin/sh\nprintf 'node:%s|' \"\$@\"\n")
            node.setExecutable(true)

            val out = runScript(home, "pair", "OPPO-Pad-Mini")
            assertEquals("node:${rt.path}/resources/cli-bundle/index.js|node:web|node:pair|node:--name|node:OPPO-Pad-Mini|node:--json|", out)
            val st = runScript(home, "status")
            assertTrue(st, st.endsWith("node:daemon|node:status|node:--json|"))
        } finally {
            home.deleteRecursively()
        }
    }

    private fun runScript(home: File, vararg args: String): String {
        val p = ProcessBuilder(listOf("/bin/sh", "-s", "--") + args).redirectErrorStream(true)
        p.environment().apply { clear(); put("HOME", home.path); put("PATH", "/usr/bin:/bin") }
        val proc = p.start()
        proc.outputStream.use { it.write(RemoteWmux.POSIX_SCRIPT.toByteArray()) }
        val out = proc.inputStream.readBytes().toString(Charsets.UTF_8)
        assertTrue(proc.waitFor(10, TimeUnit.SECONDS))
        return out
    }

    private fun expectKind(kind: WmuxSshException.Kind, block: () -> Unit) {
        try {
            block()
            fail("expected $kind")
        } catch (e: WmuxSshException) {
            assertEquals(kind, e.kind)
            assertNotNull(e.message)
        }
    }
}
