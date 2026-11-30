import Foundation

/// A computer reached over SSH with the system `/usr/bin/ssh` — so the user's `~/.ssh/config`,
/// keys, agent and `known_hosts` apply.
public struct SSHTarget: Codable, Hashable, Sendable {
    /// An ssh_config alias, a host name / IP, or `user@host`.
    public var host: String
    /// Overrides the port from ssh_config (nil = ssh decides, usually 22).
    public var port: Int?
    /// Loopback port of `wmux web` on that computer. Known after pairing; when nil the tunnel asks
    /// the host (`wmux daemon status --json`).
    public var remoteWebPort: Int?

    public init(host: String, port: Int? = nil, remoteWebPort: Int? = nil) {
        self.host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        self.port = port
        self.remoteWebPort = remoteWebPort
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        host = try c.decode(String.self, forKey: .host)
        port = try? c.decodeIfPresent(Int.self, forKey: .port)
        remoteWebPort = try? c.decodeIfPresent(Int.self, forKey: .remoteWebPort)
    }

    /// `host` is passed to ssh as one argv word, never through a shell. It still must not look like
    /// an option (`-oProxyCommand=…`) or carry whitespace / control characters.
    public static func isValidHost(_ h: String) -> Bool {
        h.range(of: "^[A-Za-z0-9_.%\\[\\]:@+][A-Za-z0-9_.%\\[\\]:@+-]{0,253}$", options: .regularExpression) != nil
            && !h.hasPrefix("-")
    }

    public var isValid: Bool {
        Self.isValidHost(host) && (port.map { (1...65535).contains($0) } ?? true)
            && (remoteWebPort.map { (1...65535).contains($0) } ?? true)
    }

    /// `user@host:port` style label for display.
    public var displayLabel: String { port.map { "\(host):\($0)" } ?? host }

    /// Same machine (ignoring the remembered web port).
    func sameHost(_ o: SSHTarget) -> Bool { host == o.host && port == o.port }
}

/// Everything that can go wrong reaching wmux over SSH. Associated strings are user-presentable.
public enum SSHError: Error, LocalizedError, Hashable, Sendable {
    /// First contact: the host key is not in known_hosts. The string lists the fingerprints
    /// (`ED25519 SHA256:…`) to show; call `SSHHostKeys.trustHost(_:)` after the user confirms.
    case hostKeyUnknown(String)
    /// The host presented a different key than the trusted one. Hard stop — never "trust anyway".
    case hostKeyChanged(String)
    /// Key/agent refused (BatchMode: no password prompts).
    case authFailed(String)
    /// No wmux CLI on that computer.
    case wmuxNotFound
    /// The daemon or `wmux web` is not running there.
    case webNotRunning(String)
    /// Another pairing holds the host's single pairing slot.
    case pairBusy
    /// The wmux there predates `wmux web pair` — update wmux on that computer.
    case pairUnsupported
    /// `wmux web` runs with `--expose` (plain HTTP): it refuses to mint a credential.
    case insecureTransport(String)
    /// sshd refused the port forward (`AllowTcpForwarding no`).
    case forwardingRefused
    /// DNS, refused, timeout, network gone. Retryable.
    case connectFailed(String)
    /// Anything else the remote side said (bounded excerpt).
    case commandFailed(String)
    /// Invalid host / device name / port given by the caller; nothing was run.
    case invalidInput(String)

    /// Localized, for people (the associated strings are kept for diagnostics where noted).
    public var errorDescription: String? {
        switch self {
        case .hostKeyUnknown: return L10n.t("ssh_err_host_key_unknown")
        case .hostKeyChanged: return L10n.t("ssh_err_host_key_mismatch")
        case .authFailed: return L10n.t("ssh_err_auth")
        case .wmuxNotFound: return L10n.t("ssh_err_wmux_not_found")
        case .webNotRunning: return L10n.t("ssh_err_web_not_running")
        case .pairBusy: return L10n.t("ssh_err_pair_busy")
        case .pairUnsupported: return L10n.t("ssh_err_pair_unsupported")
        // The daemon's own operator-facing explanation, verbatim (contract §2).
        case .insecureTransport(let m): return m.isEmpty ? L10n.t("ssh_err_insecure") : m
        case .forwardingRefused: return L10n.t("ssh_err_forwarding_refused")
        case .connectFailed(let m): return L10n.t("ssh_err_connect", m)
        case .commandFailed(let m): return L10n.t("ssh_err_command_failed", m)
        case .invalidInput(let m): return m
        }
    }

    /// Errors that a retry cannot fix without the user doing something.
    public var isTerminal: Bool {
        switch self {
        case .hostKeyUnknown, .hostKeyChanged, .authFailed, .invalidInput, .forwardingRefused: return true
        default: return false
        }
    }
}

/// Maps ssh's own diagnostics (stderr) to `SSHError`. Nil when stderr shows no ssh-level failure.
/// `hostKeyUnknown` comes back with an empty fingerprint; `SystemSSH` fills it in via ssh-keyscan.
public func classifySSHStderr(_ stderr: String) -> SSHError? {
    let s = stderr
    let lower = s.lowercased()
    let ex = sshExcerpt(s)
    if s.contains("REMOTE HOST IDENTIFICATION HAS CHANGED") || (lower.contains("host key for") && lower.contains("has changed")) {
        return .hostKeyChanged(ex)
    }
    if lower.contains("host key verification failed") || lower.contains("host key is known for")
        || lower.contains("you have requested strict checking") {
        return .hostKeyUnknown("")
    }
    if lower.contains("permission denied") || lower.contains("too many authentication failures")
        || lower.contains("no more authentication methods") {
        return .authFailed(ex)
    }
    if lower.contains("administratively prohibited") || lower.contains("remote port forwarding failed")
        || lower.contains("port forwarding is disabled") {
        return .forwardingRefused
    }
    if lower.contains("could not resolve hostname") || lower.contains("nodename nor servname")
        || lower.contains("name or service not known") {
        return .connectFailed(ex)
    }
    if lower.contains("connection refused") || lower.contains("timed out") || lower.contains("no route to host")
        || lower.contains("network is unreachable") || lower.contains("connection closed by")
        || lower.contains("connection reset") || lower.contains("kex_exchange_identification")
        || lower.contains("broken pipe") || lower.contains("host is down") {
        return .connectFailed(ex)
    }
    return nil
}

/// The last few meaningful lines of ssh / CLI output, bounded.
func sshExcerpt(_ text: String) -> String {
    let lines = text.split(whereSeparator: { $0 == "\n" || $0 == "\r" })
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty && !$0.hasPrefix("@@@") && !$0.hasPrefix("Warning: Permanently added") }
    return String(lines.suffix(3).joined(separator: " ").prefix(300))
}

/// Paths and common options for the system OpenSSH tools.
public struct SSHTools: Sendable {
    public var ssh = "/usr/bin/ssh"
    public var keyscan = "/usr/bin/ssh-keyscan"
    public var keygen = "/usr/bin/ssh-keygen"
    /// Extra `-o` options (e.g. a test `UserKnownHostsFile`), added after the defaults.
    public var extraOptions: [String] = []

    public init() {}

    /// Options for every non-interactive connection: never prompt, never accept a new host key
    /// silently, give up on a dead link within ~45 s.
    /// `logLevel` INFO for tunnels: ssh reports refused channel opens (`open failed: …`) at INFO.
    func baseOptions(_ t: SSHTarget, logLevel: String = "ERROR") -> [String] {
        var a = ["-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes", "-o", "ConnectTimeout=15",
                 "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3", "-o", "LogLevel=\(logLevel)"]
        for o in extraOptions { a += ["-o", o] }
        if let p = t.port { a += ["-p", String(p)] }
        return a
    }
}

/// Runs one remote command per SSH connection with the system ssh.
public struct SystemSSH: Sendable {
    public var target: SSHTarget
    public var tools: SSHTools

    public init(target: SSHTarget, tools: SSHTools = SSHTools()) {
        self.target = target
        self.tools = tools
    }

    /// `ssh … host <command>`; `stdin` is piped to the remote command. Throws `SSHError` for
    /// ssh-level failures (exit 255 with a recognised diagnostic); otherwise returns the output.
    public func exec(_ command: String, stdin: Data?, timeout: TimeInterval) async throws -> ProcessOutput {
        guard target.isValid else { throw SSHError.invalidInput(L10n.t("ssh_err_bad_host", target.host)) }
        var args = tools.baseOptions(target)
        if stdin == nil { args.append("-n") }
        args += ["-T", "--", target.host, command]
        let r = try await ProcessRunner.run(tools.ssh, args, stdin: stdin, timeout: timeout)
        if r.exitCode == 255 || r.timedOut {
            if let e = await SSHHostKeys(tools: tools).enrich(classifySSHStderr(r.stderr), target) { throw e }
            if r.timedOut { throw SSHError.connectFailed("timed out") }
            throw SSHError.connectFailed(sshExcerpt(r.stderr).isEmpty ? "ssh exited with status 255" : sshExcerpt(r.stderr))
        }
        return r
    }
}

/// One host-key scan: the exact `known_hosts` lines that `trustHost` would append, plus their
/// fingerprints for the confirmation dialog.
public struct HostKeyScan: Hashable, Sendable {
    /// The name ssh looks up in known_hosts (`host` or `[host]:port`, or the HostKeyAlias).
    public var knownHostsName: String
    public var lines: [String]
    /// `ED25519 SHA256:…` per key.
    public var fingerprints: [String]
    public var summary: String { fingerprints.joined(separator: ", ") }
}

/// Host-key trust on top of the user's known_hosts (`StrictHostKeyChecking=yes` everywhere, so
/// nothing is ever trusted without `trustHost`).
public struct SSHHostKeys: Sendable {
    public var tools: SSHTools
    private static let cache = ScanCache()

    public init(tools: SSHTools = SSHTools()) { self.tools = tools }

    /// Effective settings from `ssh -G` (hostname, port, hostkeyalias, userknownhostsfile).
    func resolve(_ t: SSHTarget) async throws -> (hostname: String, port: Int, alias: String?, knownHosts: String) {
        var args: [String] = []
        if let p = t.port { args += ["-p", String(p)] }
        for o in tools.extraOptions { args += ["-o", o] }
        args += ["-G", "--", t.host]
        let r = try await ProcessRunner.run(tools.ssh, args, timeout: 10)
        var hostname = t.host.split(separator: "@").last.map(String.init) ?? t.host
        var port = t.port ?? 22
        var alias: String?
        var known = "~/.ssh/known_hosts"
        for line in r.stdout.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            switch parts[0] {
            case "hostname": hostname = parts[1]
            case "port": port = Int(parts[1]) ?? port
            case "hostkeyalias": alias = parts[1] == "none" ? nil : parts[1]
            case "userknownhostsfile": known = String(parts[1].split(separator: " ").first ?? "~/.ssh/known_hosts")
            default: break
            }
        }
        if known.hasPrefix("~/") { known = NSHomeDirectory() + known.dropFirst(1) }
        return (hostname, port, alias, known)
    }

    /// Fetch the host's keys (`ssh-keyscan`) and their fingerprints (`ssh-keygen -lf -`).
    public func scan(_ t: SSHTarget) async throws -> HostKeyScan {
        guard t.isValid else { throw SSHError.invalidInput(L10n.t("ssh_err_bad_host", t.host)) }
        let (hostname, port, alias, _) = try await resolve(t)
        guard SSHTarget.isValidHost(hostname) else { throw SSHError.invalidInput(L10n.t("ssh_err_bad_host", hostname)) }
        let ks = try await ProcessRunner.run(tools.keyscan, ["-T", "8", "-p", String(port), "--", hostname], timeout: 20)
        let name = alias ?? (port == 22 ? hostname : "[\(hostname)]:\(port)")
        let lines: [String] = ks.stdout.split(separator: "\n").compactMap { raw in
            let l = raw.trimmingCharacters(in: .whitespaces)
            guard !l.isEmpty, !l.hasPrefix("#") else { return nil }
            let f = l.split(separator: " ", maxSplits: 2).map(String.init)
            guard f.count == 3 else { return nil }
            return "\(name) \(f[1]) \(f[2])"
        }
        guard !lines.isEmpty else {
            throw SSHError.connectFailed("could not read the host key of \(hostname):\(port)")
        }
        let kg = try await ProcessRunner.run(tools.keygen, ["-l", "-f", "-"], stdin: Data((lines.joined(separator: "\n") + "\n").utf8), timeout: 10)
        let fps: [String] = kg.stdout.split(separator: "\n").compactMap { l in
            // "256 SHA256:abc… host (ED25519)"
            let f = l.split(separator: " ")
            guard f.count >= 2 else { return nil }
            let type = f.last.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "()")) } ?? ""
            return "\(type) \(f[1])"
        }
        let s = HostKeyScan(knownHostsName: name, lines: lines, fingerprints: fps)
        Self.cache.set(t, s)
        return s
    }

    /// Append the host's keys to known_hosts. Call ONLY after the user confirmed the fingerprint.
    /// Uses `scan` (what the user saw) when given, else the last scan for this target, else scans now.
    public func trustHost(_ t: SSHTarget, scan given: HostKeyScan? = nil) async throws {
        var s = given ?? Self.cache.get(t)
        if s == nil { s = try await scan(t) }
        guard let keys = s else { return }
        let (_, _, _, knownPath) = try await resolve(t)
        let url = URL(fileURLWithPath: knownPath)
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        let h = try FileHandle(forWritingTo: url)
        defer { try? h.close() }
        let end = try h.seekToEnd()
        var text = keys.lines.joined(separator: "\n") + "\n"
        if end > 0 {
            try h.seek(toOffset: end - 1)
            if let last = try h.read(upToCount: 1), last != Data([0x0A]) { text = "\n" + text }
            try h.seekToEnd()
        }
        try h.write(contentsOf: Data(text.utf8))
    }

    /// Fill in the fingerprint of a `.hostKeyUnknown` error.
    func enrich(_ e: SSHError?, _ t: SSHTarget) async -> SSHError? {
        guard case .hostKeyUnknown? = e else { return e }
        if let s = try? await scan(t) { return .hostKeyUnknown(s.summary) }
        return .hostKeyUnknown("")
    }

    final class ScanCache: @unchecked Sendable {
        private let lock = NSLock()
        private var map: [String: HostKeyScan] = [:]
        private func key(_ t: SSHTarget) -> String { "\(t.host)|\(t.port ?? 0)" }
        func set(_ t: SSHTarget, _ s: HostKeyScan) { lock.lock(); map[key(t)] = s; lock.unlock() }
        func get(_ t: SSHTarget) -> HostKeyScan? { lock.lock(); defer { lock.unlock() }; return map[key(t)] }
    }
}

/// Convenience: `SSHHostKeys().trustHost(target)`.
public func trustHost(_ target: SSHTarget, scan: HostKeyScan? = nil) async throws {
    try await SSHHostKeys().trustHost(target, scan: scan)
}
