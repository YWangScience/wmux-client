import Foundation

/// Device names travel as one word of a remote shell line (`--name <name>`), so they are
/// validated, never escaped: letters, digits, `.`, `_`, `-`, 1–48 chars, not starting with `-`
/// or `.` (same alphabet as upstream `safeDeviceName`).
public enum DeviceNames {
    public static let pattern = "^[A-Za-z0-9][A-Za-z0-9._-]{0,47}$"

    public static func isValid(_ name: String) -> Bool {
        name.range(of: pattern, options: .regularExpression) != nil
    }

    /// Best-effort fix-up of free text (e.g. the Mac's name): `Yu's MacBook Pro` → `Yu-s-MacBook-Pro`.
    public static func sanitize(_ name: String, fallback: String = "mac") -> String {
        var s = name.replacingOccurrences(of: "[^A-Za-z0-9._-]+", with: "-", options: .regularExpression)
        s = s.replacingOccurrences(of: "^[-.]+|-+$", with: "", options: .regularExpression)
        s = String(s.prefix(48))
        while s.hasSuffix("-") { s.removeLast() }
        return isValid(s) ? s : fallback
    }

    /// A default name for this Mac (`Host.current().localizedName`, sanitised).
    public static var defaultForThisMac: String {
        sanitize(Host.current().localizedName ?? ProcessInfo.processInfo.hostName, fallback: "mac")
    }
}

/// Runs one remote command (a seam for tests; production uses `SystemSSH`).
public protocol RemoteExec: Sendable {
    func exec(_ command: String, stdin: Data?, timeout: TimeInterval) async throws -> ProcessOutput
}

extension SystemSSH: RemoteExec {}

public enum RemoteShell: String, Sendable { case posix, cmd, powershell }

/// `wmux daemon status --json` — only the fields we read. Never carries the operator token.
public struct DaemonStatus: Hashable, Sendable {
    public struct Web: Hashable, Sendable {
        public var running: Bool
        public var port: Int?
        public var allowInput: Bool
    }
    public var running: Bool
    public var web: Web?
}

/// `wmux web pair --name <n> --json` (upstream `WebPairCliResult`).
public struct WebPairCli: Hashable, Sendable {
    public var code: String
    public var expiresAt: Int64
    public var port: Int
    public var allowInput: Bool
}

/// The remote half of "add computer over SSH" (port of the Android `RemoteWmux`):
///  - non-interactive ssh does not source rc files, so the CLI is located by absolute path
///    (`~/.wmux/runtime/current`, the macOS app bundle with `ELECTRON_RUN_AS_NODE=1`, the Linux
///    package dirs, then `wmux` on an extended PATH); Windows OpenSSH hosts use the Squirrel shim;
///  - the POSIX script goes over stdin to `sh -s`; the only argument on the command line is the
///    validated device name — nothing user-typed is spliced into a shell line;
///  - it never starts / restarts `wmux web` and never reads `wmux web --status` (operator token);
///  - `daemon status --json` is read first: a daemon that does not report `web` predates
///    `wmux web pair` (an older CLI reads `web pair` as "start web"), so we stop there.
public struct RemoteWmux: Sendable {
    let exec: RemoteExec

    public init(exec: RemoteExec) { self.exec = exec }

    public func detectShell() async throws -> RemoteShell {
        let r = try await exec.exec(Self.probeCommand, stdin: nil, timeout: 30)
        return Self.classifyShell(r.stdout)
    }

    public func status(_ shell: RemoteShell) async throws -> DaemonStatus {
        let r = try await run(shell, pair: nil)
        guard let obj = Self.lastJSONObject(r.stdout) else {
            if Self.looksNotFound(r) { throw SSHError.wmuxNotFound }
            throw SSHError.commandFailed(L10n.t("ssh_err_daemon_status", Self.excerpt(r)))
        }
        return Self.parseStatus(obj)
    }

    /// Status gate + pair.
    public func pair(_ shell: RemoteShell, deviceName: String) async throws -> WebPairCli {
        guard DeviceNames.isValid(deviceName) else { throw SSHError.invalidInput(L10n.t("ssh_err_bad_device_name")) }
        try Self.checkServing(try await status(shell))
        let r = try await run(shell, pair: deviceName)
        if let p = Self.parsePair(r.stdout) { return p }
        if let obj = Self.lastJSONObject(r.stdout), obj.bool("ok") == false {
            throw Self.classifyPairRefusal(String((obj.text("error") ?? "").prefix(600)))
        }
        if Self.looksNotFound(r) { throw SSHError.wmuxNotFound }
        throw SSHError.commandFailed(L10n.t("ssh_err_pair_code_failed", Self.excerpt(r)))
    }

    /// The port `wmux web` listens on, for a tunnel opened without a stored port.
    public func webPort(_ shell: RemoteShell) async throws -> Int {
        let st = try await status(shell)
        try Self.checkServing(st)
        guard let p = st.web?.port else { throw SSHError.pairUnsupported }
        return p
    }

    private func run(_ shell: RemoteShell, pair name: String?) async throws -> ProcessOutput {
        let wmuxArgs = name.map { "web pair --name \($0) --json" } ?? "daemon status --json"
        switch shell {
        case .posix:
            return try await exec.exec(name.map { "sh -s -- pair \($0)" } ?? "sh -s -- status",
                                       stdin: Data(Self.posixScript.utf8), timeout: 60)
        case .cmd: return try await exec.exec(Self.cmdLine(wmuxArgs), stdin: nil, timeout: 60)
        case .powershell: return try await exec.exec(Self.powershellLine(wmuxArgs), stdin: nil, timeout: 60)
        }
    }

    /// Tells the three shells apart with one portable line: sh → `:OS %OS%` (zsh may print an
    /// error instead), cmd → `$env:OS Windows_NT`, PowerShell → `Windows_NT` and `%OS%`.
    public static let probeCommand = "echo $env:OS %OS%"

    public static func classifyShell(_ out: String) -> RemoteShell {
        if !out.contains("Windows_NT") { return .posix }
        return out.contains("$env:OS") ? .cmd : .powershell
    }

    static let winShim = "%LOCALAPPDATA%\\wmux\\bin\\wmux.cmd"

    /// Starts with `if`, not a quote: `cmd /c` strips the outer quotes of a line that starts with one.
    public static func cmdLine(_ args: String) -> String {
        "if exist \"\(winShim)\" (\"\(winShim)\" \(args)) else (wmux \(args))"
    }

    public static func powershellLine(_ args: String) -> String {
        "$w = Join-Path $env:LOCALAPPDATA 'wmux\\bin\\wmux.cmd'; if (Test-Path -LiteralPath $w) { & $w \(args) } else { & wmux \(args) }"
    }

    /// Fed to `sh -s -- <mode> [name]` on stdin. `$2` is the validated device name.
    public static let posixScript = """
    PATH="${PATH:-/usr/bin:/bin}:$HOME/.local/bin:/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin"
    export PATH
    run_wmux() {
      R="$HOME/.wmux/runtime/current"
      if [ -x "$R/node/bin/node" ] && [ -f "$R/resources/cli-bundle/index.js" ]; then
        exec "$R/node/bin/node" "$R/resources/cli-bundle/index.js" "$@"
      fi
      for A in "/Applications/wmux.app" "$HOME/Applications/wmux.app"; do
        if [ -x "$A/Contents/MacOS/wmux" ] && [ -f "$A/Contents/Resources/cli-bundle/index.js" ]; then
          ELECTRON_RUN_AS_NODE=1; export ELECTRON_RUN_AS_NODE
          exec "$A/Contents/MacOS/wmux" "$A/Contents/Resources/cli-bundle/index.js" "$@"
        fi
      done
      for D in /usr/lib/wmux /opt/wmux; do
        if [ -x "$D/wmux" ] && [ -f "$D/resources/cli-bundle/index.js" ]; then
          ELECTRON_RUN_AS_NODE=1; export ELECTRON_RUN_AS_NODE
          exec "$D/wmux" "$D/resources/cli-bundle/index.js" "$@"
        fi
      done
      if command -v wmux >/dev/null 2>&1; then exec wmux "$@"; fi
      echo "wmux-not-found"
      exit 127
    }
    case "${1:-}" in
      status) run_wmux daemon status --json ;;
      pair) run_wmux web pair --name "$2" --json ;;
      *) echo "bad-mode"; exit 2 ;;
    esac

    """

    /// The last parseable JSON object in a CLI's stdout (it may print notes first; may be pretty-printed).
    public static func lastJSONObject(_ stdout: String) -> JSONObject? {
        let text = String(stdout.suffix(64 * 1024))
        var idx = text.firstIndex(of: "{")
        while let i = idx {
            let candidate = text[i...].trimmingCharacters(in: .whitespacesAndNewlines)
            if let o = JSONValue.parse(candidate)?.objectValue { return o }
            idx = text[text.index(after: i)...].firstIndex(of: "{")
        }
        return nil
    }

    public static func parseStatus(_ obj: JSONObject) -> DaemonStatus {
        let web = obj.obj("web").map { w in
            DaemonStatus.Web(running: w.bool("running") == true,
                             port: w.int("port").flatMap { (1...65535).contains($0) ? $0 : nil },
                             allowInput: w.bool("allowInput") == true)
        }
        return DaemonStatus(running: obj.bool("running") == true, web: web)
    }

    public static func parsePair(_ stdout: String) -> WebPairCli? {
        guard let o = lastJSONObject(stdout), let code = o.str("code"), PairLink.isValidCode(code),
              let port = o.int("port"), (1...65535).contains(port) else { return nil }
        return WebPairCli(code: code, expiresAt: o.long("expiresAt") ?? 0, port: port, allowInput: o.bool("allowInput") == true)
    }

    public static func checkServing(_ st: DaemonStatus) throws {
        guard st.running else { throw webNotRunning("the wmux daemon is not running on that computer") }
        guard let web = st.web else { throw SSHError.pairUnsupported }
        guard web.running else { throw webNotRunning("wmux web is not running on that computer") }
    }

    public static func classifyPairRefusal(_ error: String) -> SSHError {
        let e = error.lowercased()
        if e.contains("another pairing is in progress") { return .pairBusy }
        if e.contains("refusing to mint") || e.contains("insecure-transport") { return .insecureTransport(error) }
        if e.contains("not running") { return webNotRunning("wmux web is not running on that computer") }
        return .commandFailed(error.isEmpty ? L10n.t("ssh_err_pair_refused") : error)
    }

    public static func webNotRunning(_ what: String) -> SSHError {
        .webNotRunning("\(what). On that computer run `wmux web` (or `wmux web --tailscale --allow-input` to also let this device type), then retry.")
    }

    public static func looksNotFound(_ r: ProcessOutput) -> Bool {
        let all = r.stdout + "\n" + r.stderr
        if all.contains("wmux-not-found") || r.exitCode == 9009 { return true }
        if all.range(of: "'wmux'.{0,40}not recognized|term 'wmux' is not recognized", options: [.regularExpression, .caseInsensitive]) != nil {
            return true
        }
        return r.exitCode == 127 && all.range(of: "wmux.{0,20}not found", options: [.regularExpression, .caseInsensitive]) != nil
    }

    public static func excerpt(_ r: ProcessOutput) -> String {
        let src = r.stderr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? r.stdout : r.stderr
        let lines = src.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let s = String(lines.suffix(3).joined(separator: " ").prefix(300))
        return s.isEmpty ? "exit \(r.exitCode)" : s
    }
}
