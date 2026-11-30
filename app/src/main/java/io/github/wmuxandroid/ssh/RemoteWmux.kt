package io.github.wmuxandroid.ssh

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.longOrNull

/**
 * Device names travel as one word of a remote shell line (`--name <name>`), so they are
 * validated, never escaped: letters, digits, `.`, `_`, `-`, 1–48 chars, not starting with `-`
 * (it would read as a flag) or `.`. Same alphabet as upstream `safeDeviceName`
 * (src/main/remote/SshBootstrap.ts).
 */
object DeviceNames {
    val PATTERN = Regex("^[A-Za-z0-9][A-Za-z0-9._-]{0,47}$")

    fun isValid(name: String): Boolean = PATTERN.matches(name)

    /** Best-effort fix-up of free text (e.g. `Build.MODEL`): `OPPO Pad Mini` → `OPPO-Pad-Mini`. */
    fun sanitize(name: String, fallback: String = "android"): String {
        val cleaned = name.replace(Regex("[^A-Za-z0-9._-]+"), "-")
            .replace(Regex("^[-.]+|-+$"), "")
            .take(48)
            .trimEnd('-')
        return if (isValid(cleaned)) cleaned else fallback
    }
}

/** Runs one remote command over an established SSH session. */
internal fun interface RemoteExec {
    suspend fun exec(command: String, stdin: ByteArray?, timeoutMs: Long): ExecResult
}

internal data class ExecResult(val exitCode: Int?, val stdout: String, val stderr: String)

internal enum class RemoteShell { POSIX, CMD, POWERSHELL }

/** `wmux daemon status --json` — only the fields we read. Never carries the operator token. */
internal data class DaemonStatus(val running: Boolean, val web: Web?) {
    data class Web(val running: Boolean, val port: Int?, val allowInput: Boolean)
}

/** `wmux web pair --name <n> --json` (upstream `WebPairCliResult`, src/shared/sshPcContract.ts). */
internal data class WebPairCli(val code: String, val expiresAt: Long, val port: Int, val allowInput: Boolean)

/**
 * The remote half of "add computer over SSH", mirroring upstream `issuePairCode`/`reviveHost`:
 *
 *  - non-interactive ssh does not source rc files, so the CLI is located by absolute path:
 *    `~/.wmux/runtime/current` (the wmux-server runtime, `RUNTIME_*` in sshPcContract.ts), the
 *    macOS app bundle (`wmux.app/Contents/{MacOS/wmux,Resources/cli-bundle/index.js}` run with
 *    `ELECTRON_RUN_AS_NODE=1`, like the app's own shims — RunAsNode fuse is on), the Linux
 *    deb/rpm app (`/usr/lib/wmux`, `/opt/wmux`), then `wmux` on an extended PATH
 *    (`~/.local/bin`, `/usr/local/bin`, `/opt/homebrew/bin` — where the darwin shim lives);
 *  - Windows OpenSSH hosts (cmd or PowerShell default shell) use the Squirrel shim
 *    `%LOCALAPPDATA%\wmux\bin\wmux.cmd` (upstream src/main/cliShim.ts), then `wmux` on PATH;
 *  - the POSIX script goes over stdin to `sh -s`, and the only argument on the command line is
 *    the validated device name — nothing user-typed is ever spliced into a shell line;
 *  - it never starts, restarts or reconfigures `wmux web` (a transport change revokes every
 *    paired device) and never reads `wmux web --status` (it carries the operator token);
 *  - `daemon status --json` is read first: a daemon that does not report `web` predates
 *    `wmux web pair`, and an older CLI reads `web pair` as "start web" — so we stop there.
 */
internal class RemoteWmux(private val exec: RemoteExec) {

    suspend fun detectShell(): RemoteShell {
        val r = exec.exec(PROBE_COMMAND, null, 15_000)
        return classifyShell(r.stdout)
    }

    suspend fun status(shell: RemoteShell): DaemonStatus {
        val r = run(shell, Mode.STATUS, null)
        val obj = lastJsonObject(r.stdout)
        if (obj == null) {
            if (looksNotFound(r)) throw notFound()
            throw WmuxSshException(WmuxSshException.Kind.COMMAND_FAILED, "`wmux daemon status` failed on that computer: ${excerpt(r)}")
        }
        return parseStatus(obj)
    }

    /** Status gate + pair. Throws [WmuxSshException] with a kind the UI can switch on. */
    suspend fun pair(shell: RemoteShell, deviceName: String): WebPairCli {
        require(DeviceNames.isValid(deviceName)) { "invalid device name" }
        val st = status(shell)
        checkServing(st)
        val r = run(shell, Mode.PAIR, deviceName)
        parsePair(r.stdout)?.let { return it }
        val obj = lastJsonObject(r.stdout)
        if (obj != null && (obj["ok"] as? JsonPrimitive)?.booleanOrNull == false) {
            throw classifyPairRefusal((obj["error"] as? JsonPrimitive)?.contentOrNull.orEmpty().take(600))
        }
        if (looksNotFound(r)) throw notFound()
        throw WmuxSshException(
            WmuxSshException.Kind.PAIR_UNSUPPORTED,
            "the wmux on that computer could not issue a pairing code — update wmux there (${excerpt(r)})",
        )
    }

    /** The port `wmux web` listens on, for a tunnel opened without a stored port. */
    suspend fun webPort(shell: RemoteShell): Int {
        val st = status(shell)
        checkServing(st)
        return st.web?.port ?: throw WmuxSshException(
            WmuxSshException.Kind.PAIR_UNSUPPORTED,
            "the wmux on that computer does not report its web port — update wmux there",
        )
    }

    private enum class Mode { STATUS, PAIR }

    private suspend fun run(shell: RemoteShell, mode: Mode, name: String?): ExecResult {
        val wmuxArgs = when (mode) {
            Mode.STATUS -> "daemon status --json"
            Mode.PAIR -> "web pair --name $name --json"
        }
        return when (shell) {
            RemoteShell.POSIX -> exec.exec(
                if (mode == Mode.STATUS) "sh -s -- status" else "sh -s -- pair $name",
                POSIX_SCRIPT.toByteArray(Charsets.UTF_8),
                60_000,
            )
            RemoteShell.CMD -> exec.exec(cmdLine(wmuxArgs), null, 60_000)
            RemoteShell.POWERSHELL -> exec.exec(powershellLine(wmuxArgs), null, 60_000)
        }
    }

    companion object {
        /**
         * Tells the three shells apart with one portable line:
         * sh → `:OS %OS%` (zsh may print an error instead), cmd → `$env:OS Windows_NT`,
         * PowerShell → `Windows_NT` and `%OS%` on separate lines.
         */
        const val PROBE_COMMAND = "echo \$env:OS %OS%"

        fun classifyShell(out: String): RemoteShell = when {
            !out.contains("Windows_NT") -> RemoteShell.POSIX
            out.contains("\$env:OS") -> RemoteShell.CMD
            else -> RemoteShell.POWERSHELL
        }

        private const val WIN_SHIM = "%LOCALAPPDATA%\\wmux\\bin\\wmux.cmd"

        /** Starts with `if`, not a quote: `cmd /c` strips the outer quotes of a line that starts with one. */
        fun cmdLine(args: String) = "if exist \"$WIN_SHIM\" (\"$WIN_SHIM\" $args) else (wmux $args)"

        fun powershellLine(args: String) =
            "\$w = Join-Path \$env:LOCALAPPDATA 'wmux\\bin\\wmux.cmd'; " +
                "if (Test-Path -LiteralPath \$w) { & \$w $args } else { & wmux $args }"

        /** Fed to `sh -s -- <mode> [name]` on stdin. `$2` is the validated device name. */
        val POSIX_SCRIPT = """
            |PATH="${'$'}{PATH:-/usr/bin:/bin}:${'$'}HOME/.local/bin:/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin"
            |export PATH
            |run_wmux() {
            |  R="${'$'}HOME/.wmux/runtime/current"
            |  if [ -x "${'$'}R/node/bin/node" ] && [ -f "${'$'}R/resources/cli-bundle/index.js" ]; then
            |    exec "${'$'}R/node/bin/node" "${'$'}R/resources/cli-bundle/index.js" "${'$'}@"
            |  fi
            |  for A in "/Applications/wmux.app" "${'$'}HOME/Applications/wmux.app"; do
            |    if [ -x "${'$'}A/Contents/MacOS/wmux" ] && [ -f "${'$'}A/Contents/Resources/cli-bundle/index.js" ]; then
            |      ELECTRON_RUN_AS_NODE=1; export ELECTRON_RUN_AS_NODE
            |      exec "${'$'}A/Contents/MacOS/wmux" "${'$'}A/Contents/Resources/cli-bundle/index.js" "${'$'}@"
            |    fi
            |  done
            |  for D in /usr/lib/wmux /opt/wmux; do
            |    if [ -x "${'$'}D/wmux" ] && [ -f "${'$'}D/resources/cli-bundle/index.js" ]; then
            |      ELECTRON_RUN_AS_NODE=1; export ELECTRON_RUN_AS_NODE
            |      exec "${'$'}D/wmux" "${'$'}D/resources/cli-bundle/index.js" "${'$'}@"
            |    fi
            |  done
            |  if command -v wmux >/dev/null 2>&1; then exec wmux "${'$'}@"; fi
            |  echo "wmux-not-found"
            |  exit 127
            |}
            |case "${'$'}{1:-}" in
            |  status) run_wmux daemon status --json ;;
            |  pair) run_wmux web pair --name "${'$'}2" --json ;;
            |  *) echo "bad-mode"; exit 2 ;;
            |esac
            |""".trimMargin()

        private val json = Json { ignoreUnknownKeys = true; isLenient = false }

        /** The last parseable JSON object in a CLI's stdout (it may print notes first; may be pretty-printed). */
        fun lastJsonObject(stdout: String): JsonObject? {
            val text = stdout.takeLast(64 * 1024)
            var i = text.indexOf('{')
            while (i >= 0) {
                val v = runCatching { json.parseToJsonElement(text.substring(i).trim()) }.getOrNull()
                if (v is JsonObject) return v
                i = text.indexOf('{', i + 1)
            }
            return null
        }

        fun parseStatus(obj: JsonObject): DaemonStatus {
            val running = (obj["running"] as? JsonPrimitive)?.booleanOrNull == true
            val web = obj["web"] as? JsonObject
            return DaemonStatus(
                running = running,
                web = web?.let {
                    val port = (it["port"] as? JsonPrimitive)?.intOrNull?.takeIf { p -> p in 1..65535 }
                    DaemonStatus.Web(
                        running = (it["running"] as? JsonPrimitive)?.booleanOrNull == true,
                        port = port,
                        allowInput = (it["allowInput"] as? JsonPrimitive)?.booleanOrNull == true,
                    )
                },
            )
        }

        private val CODE_RE = Regex("^[A-HJ-NP-Z2-9]{8}$")

        fun parsePair(stdout: String): WebPairCli? {
            val obj = lastJsonObject(stdout) ?: return null
            val code = (obj["code"] as? JsonPrimitive)?.contentOrNull ?: return null
            if (!CODE_RE.matches(code)) return null
            val port = (obj["port"] as? JsonPrimitive)?.intOrNull ?: return null
            if (port !in 1..65535) return null
            return WebPairCli(
                code = code,
                expiresAt = (obj["expiresAt"] as? JsonPrimitive)?.longOrNull ?: 0L,
                port = port,
                allowInput = (obj["allowInput"] as? JsonPrimitive)?.booleanOrNull == true,
            )
        }

        fun checkServing(st: DaemonStatus) {
            if (!st.running) throw webNotRunning("the wmux daemon is not running on that computer")
            // Running but no `web` summary: a CLI from before `wmux web pair` (it would read
            // `web pair` as "start web" and restart the server), or a daemon that cannot say.
            val web = st.web ?: throw WmuxSshException(
                WmuxSshException.Kind.PAIR_UNSUPPORTED,
                "the wmux on that computer is too old to pair over SSH — update wmux there",
            )
            if (!web.running) throw webNotRunning("wmux web is not running on that computer")
        }

        fun classifyPairRefusal(error: String): WmuxSshException {
            val e = error.lowercase()
            return when {
                "another pairing is in progress" in e -> WmuxSshException(
                    WmuxSshException.Kind.PAIR_BUSY,
                    "another pairing is in progress on that computer — finish or cancel it there, then retry",
                )
                "refusing to mint" in e || "insecure-transport" in e -> WmuxSshException(WmuxSshException.Kind.INSECURE_TRANSPORT, error)
                "not running" in e -> webNotRunning("wmux web is not running on that computer")
                else -> WmuxSshException(WmuxSshException.Kind.COMMAND_FAILED, error.ifEmpty { "the wmux server refused to issue a pairing code" })
            }
        }

        fun webNotRunning(what: String) = WmuxSshException(
            WmuxSshException.Kind.WEB_NOT_RUNNING,
            "$what. On that computer run `wmux web` (or `wmux web --tailscale --allow-input` to also let this device type), then retry.",
        )

        private fun notFound() = WmuxSshException(
            WmuxSshException.Kind.WMUX_NOT_FOUND,
            "wmux was not found on that computer (looked in ~/.wmux/runtime, the wmux app, and PATH). Install wmux there first.",
        )

        fun looksNotFound(r: ExecResult): Boolean {
            val all = r.stdout + "\n" + r.stderr
            return "wmux-not-found" in all ||
                r.exitCode == 9009 ||
                Regex("'wmux'.{0,40}not recognized|term 'wmux' is not recognized", RegexOption.IGNORE_CASE).containsMatchIn(all) ||
                (r.exitCode == 127 && Regex("wmux.{0,20}not found", RegexOption.IGNORE_CASE).containsMatchIn(all))
        }

        fun excerpt(r: ExecResult): String {
            val text = (r.stderr.ifBlank { r.stdout }).lines().map { it.trim() }.filter { it.isNotEmpty() }
            return text.takeLast(3).joinToString(" ").take(300).ifEmpty { "exit ${r.exitCode}" }
        }
    }
}
