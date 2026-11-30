import Foundation
import WmuxCore

/// A fake daemon: our copy of the Node fake (with the `/_streams` hook) on a free port, or the
/// already running one on 17681 when node is unavailable. `WMUX_FAKE_URL` overrides.
final class FakeDaemon {
    let baseURL: URL
    let hasStreamsHook: Bool
    private var process: Process?

    init?() {
        let env = ProcessInfo.processInfo.environment
        if let u = env["WMUX_FAKE_URL"].flatMap(URL.init(string:)) {
            baseURL = u; hasStreamsHook = false; return
        }
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Fixtures/fake-wmux.mjs").standardizedFileURL
        let node = ["/opt/homebrew/bin/node", "/usr/local/bin/node", "/usr/bin/node"].first { FileManager.default.isExecutableFile(atPath: $0) }
        if let node, FileManager.default.fileExists(atPath: fixture.path), let port = freeLoopbackPort() {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: node)
            p.arguments = [fixture.path]
            var e = env; e["PORT"] = String(port)
            p.environment = e
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            if (try? p.run()) != nil {
                process = p
                baseURL = URL(string: "http://127.0.0.1:\(port)")!
                hasStreamsHook = true
                return
            }
        }
        baseURL = URL(string: "http://127.0.0.1:17681")!
        hasStreamsHook = false
    }

    func waitUp() async -> Bool {
        for _ in 0..<50 {
            if let (_, r) = try? await URLSession.shared.data(from: baseURL.appendingPathComponent("api/config")),
               (r as? HTTPURLResponse)?.statusCode == 200 { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return false
    }

    func openStreams() async -> [String: Int]? {
        guard hasStreamsHook, let (d, _) = try? await URLSession.shared.data(from: baseURL.appendingPathComponent("_streams")) else { return nil }
        return JSONValue.parse(d)?.objectValue?.compactMapValues { $0.intValue }
    }

    func stop() { process?.terminate() }
}

func freeLoopbackPort() -> Int? {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var addr = sockaddr_in()
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_addr.s_addr = inet_addr("127.0.0.1")
    guard withUnsafePointer(to: &addr, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }) == 0 else { return nil }
    var out = sockaddr_in()
    var len = socklen_t(MemoryLayout<sockaddr_in>.size)
    _ = withUnsafeMutablePointer(to: &out) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
    return Int(UInt16(bigEndian: out.sin_port))
}

func testEndToEnd(_ fake: FakeDaemon) async {
    T.begin("end-to-end (fake daemon \(fake.baseURL.absoluteString))")
    guard await fake.waitUp() else { return T.check(false, "fake daemon not reachable at \(fake.baseURL)") }
    await runAgainst(fake, baseURL: fake.baseURL)
}

/// The fake-daemon checks, through `baseURL` (direct, or an SSH tunnel to it).
func runAgainst(_ fake: FakeDaemon, baseURL: URL) async {
    await T.run("pair/config/sessions/workspaces") {
        let anon = WmuxClient(endpoint: ServerEndpoint(baseURL: baseURL, token: nil))
        let token = try await anon.pair(code: "ABCD2345").token
        T.eq(token, "dev1.sec")
        let c = WmuxClient(endpoint: ServerEndpoint(baseURL: baseURL, token: token))
        let cfg = try await c.config()
        T.check(cfg.allowInput && !cfg.updateRequired, "config"); T.eq(cfg.gateEnabled, true); T.eq(cfg.serverVersion, "fake")
        let rows = try await c.sessions()
        T.eq(Set(rows.map(\.id)), ["s1", "s2", "s3"])
        T.eq(rows.first { $0.id == "s1" }?.displayName, "✳ GW overlap review")
        T.eq(rows.first { $0.id == "s2" }?.displayName, "w24-1")
        T.eq(rows.first { $0.id == "s1" }?.agentChip, "claude")
        let ws = try await c.workspaces()
        T.eq(ws.activeWorkspaceId, "ws1")
        let groups = groupForFleet(rows, ws)
        T.eq(groups.map(\.key), ["ws2", "ws1"], "pinned workspace first")
        T.eq(groups.last?.rows.map(\.id), ["s3", "s1"], "layout order")
        T.eq(groups.last?.color, "blue")
        _ = try await c.approvalList()
        let backlog = try await c.eventsBacklog()
        T.eq(backlog.epoch, "e1")
    }

    let c = WmuxClient(endpoint: ServerEndpoint(baseURL: baseURL, token: "dev1.sec"))
    let before = await fake.openStreams()?["s2"] ?? 0
    // paneStream: meta + snapshot arrive, input echoes as data, resize re-paints, stop closes.
    let got = Box<[PaneEvent]>([])
    let stream = c.paneStream(sessionId: "s2")
    let consumer = Task {
        for await e in stream {
            got.mutate { $0.append(e) }
        }
    }
    func waitFor(_ what: String, _ pred: @escaping ([PaneEvent]) -> Bool) async -> Bool {
        for _ in 0..<100 {
            if pred(got.value) { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        T.check(false, "timed out waiting for \(what); got \(got.value.map { String(describing: $0).prefix(60) })")
        return false
    }
    if await waitFor("meta+snapshot", { evs in evs.contains { if case .snapshot = $0 { return true }; return false } }) {
        let evs = got.value
        T.eq(evs.first, .connection(.connecting, nil))
        T.check(evs.contains(.connection(.open, nil)), "open state")
        let mi = evs.firstIndex { if case .meta = $0 { return true }; return false }
        let si = evs.firstIndex { if case .snapshot = $0 { return true }; return false }
        T.check(mi != nil && si != nil && mi! < si!, "meta precedes snapshot")
        if let mi, case .meta(let m) = evs[mi] { T.check(m.shouldDisarmMouse, "fake says commandRunning:false") }
        if let si, case .snapshot(let d) = evs[si] {
            T.check(String(decoding: d, as: UTF8.self).contains("FAKE wmux pane s2"), "snapshot decoded")
        }
        if let n = await fake.openStreams()?["s2"] { T.eq(n, before + 1, "one stream open on the daemon") }

        await T.run("input echo") {
            try await c.sendInput(sessionId: "s2", bytes: Data("echo hi\r".utf8))
            _ = await waitFor("input echo") { $0.contains(.data(Data("echo hi\r".utf8))) }
        }
        await T.run("resize") {
            let r = await c.resize(sessionId: "s2", cols: 90, rows: 28)
            T.eq(r, .ok(cols: 90, rows: 28))
            _ = await waitFor("resize meta") { $0.contains { if case .meta(let m) = $0 { return m.cols == 90 && m.rows == 28 }; return false } }
            // Desk takes the size → 409 desk-owns-size.
            _ = try await URLSession.shared.data(from: URL(string: "\(fake.baseURL.absoluteString)/_desk?s=s2&cols=151&rows=47")!)
            T.eq(await c.resize(sessionId: "s2", cols: 80, rows: 24), .deskOwns(cols: 151, rows: 47))
            _ = try await URLSession.shared.data(from: URL(string: "\(fake.baseURL.absoluteString)/_desk?s=s2&cols=0")!)
            T.eq(await c.resize(sessionId: "s2", cols: 100, rows: 30), .ok(cols: 100, rows: 30))
        }
    }
    consumer.cancel()
    _ = await consumer.value
    if fake.hasStreamsHook {
        var closed = false
        for _ in 0..<40 {
            if (await fake.openStreams()?["s2"] ?? 0) == before { closed = true; break }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        T.check(closed, "cancelling the consumer closes the HTTP stream")
    } else {
        T.skip("stream-close check needs the /_streams hook (node fixture)")
    }
    let missing = await collect(c.paneStream(sessionId: "nope"), seconds: 5)
    T.eq(missing.last, .connection(.closed, "session not found"))

    // Fleet events: opens, stays open; stopping the consumer ends it.
    let fe = await collect(c.events(), max: 2, seconds: 5)
    T.eq(fe, [.connection(.connecting, nil), .connection(.open, nil)])
}

/// System-ssh checks against localhost, only when key login to localhost works. Uses a private
/// known_hosts file so the user's ~/.ssh/known_hosts is never touched.
func testSSHLive(_ fake: FakeDaemon) async {
    T.begin("ssh (system ssh → localhost)")
    if ProcessInfo.processInfo.environment["WMUX_SKIP_SSH"] != nil { return T.skip("WMUX_SKIP_SSH set") }
    let kh = FileManager.default.temporaryDirectory.appendingPathComponent("wmux-kh-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: kh) }
    var tools = SSHTools()
    tools.extraOptions = ["UserKnownHostsFile=\(kh.path)", "GlobalKnownHostsFile=/dev/null"]
    let target = SSHTarget(host: "localhost")
    let ssh = SystemSSH(target: target, tools: tools)

    // 1. Unknown host key → error with fingerprint; nothing trusted silently.
    var scanned = false
    do {
        _ = try await ssh.exec("true", stdin: nil, timeout: 20)
        T.check(false, "expected hostKeyUnknown with an empty known_hosts")
    } catch SSHError.hostKeyUnknown(let fp) {
        T.check(fp.contains("SHA256:"), "fingerprint shown: \(fp)")
        scanned = true
    } catch SSHError.connectFailed(let m) {
        return T.skip("no sshd on localhost (\(m))")
    } catch {
        T.check(false, "unexpected \(error)")
    }
    guard scanned else { return }
    T.check(!FileManager.default.fileExists(atPath: kh.path) || (try? String(contentsOf: kh)) == "", "known_hosts untouched before trust")

    // 2. trustHost writes exactly the scanned keys to (our private) known_hosts.
    await T.run("trustHost") { try await SSHHostKeys(tools: tools).trustHost(target) }
    let khText = (try? String(contentsOf: kh)) ?? ""
    T.check(khText.hasPrefix("localhost "), "known_hosts lines for localhost")

    // 3. Now exec works (if key login to localhost is set up).
    let probe: ProcessOutput
    do {
        probe = try await ssh.exec(RemoteWmux.probeCommand, stdin: nil, timeout: 20)
    } catch SSHError.authFailed {
        return T.skip("no key login to localhost; tunnel checks skipped")
    } catch {
        return T.check(false, "exec after trust: \(error)")
    }
    T.eq(RemoteWmux.classifyShell(probe.stdout), .posix)
    await T.run("stdin to sh -s") {
        let r = try await ssh.exec("sh -s -- a b", stdin: Data("echo \"$1-$2\"\n".utf8), timeout: 20)
        T.eq(r.stdout, "a-b\n")
    }

    // 4. Tunnel to the fake daemon through localhost.
    guard let fakePort = fake.baseURL.port else { return }
    let tunnels = SSHTunnelManager(tools: tools)
    defer { tunnels.closeAll() }
    let states = Box<[TunnelState]>([])
    tunnels.onStateChange = { id, s in if id == "pc1" { states.mutate { $0.append(s) } } }
    do {
        let url = try await tunnels.open(computerId: "pc1", target: target, remotePort: fakePort)
        T.check(url.absoluteString.hasPrefix("http://127.0.0.1:"), "tunnel URL \(url)")
        if case .open(let u) = tunnels.state(computerId: "pc1") { T.eq(u, url) } else { T.check(false, "state open") }
        let again = try await tunnels.open(computerId: "pc1", target: target, remotePort: fakePort)
        T.eq(again, url, "open is idempotent")
        let cfg = try await WmuxClient(endpoint: ServerEndpoint(baseURL: url, token: "dev1.sec")).config()
        T.eq(cfg.serverVersion, "fake", "config through the tunnel")
        await runAgainst(fake, baseURL: url)

        // Kill ssh behind the manager's back → auto-restart on the same local port.
        let lp = tunnels.localPort(computerId: "pc1")
        let pk = Process()
        pk.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        pk.arguments = ["-f", "127.0.0.1:\(lp ?? 0):127.0.0.1:\(fakePort)"]
        try pk.run(); pk.waitUntilExit()
        var reopened = false
        for _ in 0..<100 {
            try? await Task.sleep(nanoseconds: 100_000_000)
            if states.value.contains(where: { if case .reconnecting = $0 { return true }; return false }),
               case .open = tunnels.state(computerId: "pc1") { reopened = true; break }
        }
        T.check(reopened, "tunnel restarted after ssh died: \(states.value)")
        T.eq(tunnels.localPort(computerId: "pc1"), lp, "same local port after restart")
        _ = try await WmuxClient(endpoint: ServerEndpoint(baseURL: url, token: "dev1.sec")).config()

        // Wake / network change: restartAll() replaces a healthy-looking ssh at once (no backoff).
        states.mutate { $0.removeAll() }
        let t0 = Date()
        tunnels.restartAll()
        var restarted = false
        for _ in 0..<60 {
            try? await Task.sleep(nanoseconds: 100_000_000)
            if states.value.contains(where: { if case .reconnecting = $0 { return true }; return false }),
               case .open = tunnels.state(computerId: "pc1") { restarted = true; break }
        }
        T.check(restarted, "restartAll re-opened the tunnel: \(states.value)")
        T.check(Date().timeIntervalSince(t0) < 5, "restartAll skips the backoff (\(Date().timeIntervalSince(t0)) s)")
        T.eq(tunnels.localPort(computerId: "pc1"), lp, "same local port after restartAll")
        _ = try await WmuxClient(endpoint: ServerEndpoint(baseURL: url, token: "dev1.sec")).config()

        tunnels.close(computerId: "pc1")
        T.eq(tunnels.state(computerId: "pc1"), .idle)
        var gone = false
        for _ in 0..<30 {
            if !canConnect(lp ?? 0) { gone = true; break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        T.check(gone, "local port released after close")
        let reopenedURL = try await tunnels.open(computerId: "pc1", target: target, remotePort: fakePort)
        T.eq(reopenedURL, url, "stable local port per computer while the app runs")
        tunnels.close(computerId: "pc1")
    } catch {
        T.check(false, "tunnel: \(error)")
    }

    // 5. Nothing listens on the remote port → web-not-running, not a hang.
    if let dead = freeLoopbackPort() {
        await T.expectThrow("dead remote port", { try await tunnels.open(computerId: "pc2", target: target, remotePort: dead) }) {
            isSSH($0) { if case .webNotRunning = $0 { return true }; return false }
        }
        T.check({ if case .failed = tunnels.state(computerId: "pc2") { return true }; return false }(), "state failed")
        tunnels.close(computerId: "pc2")
    }
}

/// The tunnel watchdog kills its child when the app (parent pid) dies or when it is terminated.
func testWatchdog() async {
    T.begin("tunnel watchdog")
    func spawn(_ exe: String, _ args: [String]) -> Process? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        return (try? p.run()) == nil ? nil : p
    }
    func children(_ pid: Int32) -> [Int32] {
        let p = Process()
        let out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        p.arguments = ["-P", String(pid)]
        p.standardOutput = out
        try? p.run(); p.waitUntilExit()
        return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .split(separator: "\n").compactMap { Int32($0) }
    }
    func alive(_ pid: Int32) -> Bool { kill(pid, 0) == 0 }
    func waitGone(_ pid: Int32, _ seconds: Double) async -> Bool {
        for _ in 0..<Int(seconds * 10) {
            if !alive(pid) { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return !alive(pid)
    }
    let script = SSHTunnelManager.watchdogScript
    // Parent dies → child killed.
    guard let parent = spawn("/bin/sleep", ["600"]),
          let dog = spawn("/bin/sh", ["-c", script, "wmux-ssh-tunnel", String(parent.processIdentifier), "/bin/sleep", "600"]) else {
        return T.check(false, "spawn")
    }
    try? await Task.sleep(nanoseconds: 300_000_000)
    let kids = children(dog.processIdentifier)
    T.eq(kids.count >= 1, true, "watchdog started its child")
    parent.terminate()
    T.check(await waitGone(dog.processIdentifier, 5), "watchdog exits when the parent dies")
    T.check(kids.allSatisfy { !alive($0) }, "child killed when the parent dies")
    // Watchdog terminated (manager.close) → child killed.
    guard let dog2 = spawn("/bin/sh", ["-c", script, "wmux-ssh-tunnel", String(getpid()), "/bin/sleep", "600"]) else {
        return T.check(false, "spawn 2")
    }
    try? await Task.sleep(nanoseconds: 300_000_000)
    let kids2 = children(dog2.processIdentifier)
    dog2.terminate()
    T.check(await waitGone(dog2.processIdentifier, 3), "watchdog exits on TERM")
    try? await Task.sleep(nanoseconds: 200_000_000)
    T.check(!kids2.isEmpty && kids2.allSatisfy { !alive($0) }, "child killed on TERM")
    // Child exits by itself → watchdog exits with its status.
    guard let dog3 = spawn("/bin/sh", ["-c", script, "wmux-ssh-tunnel", String(getpid()), "/bin/sh", "-c", "exit 255"]) else {
        return T.check(false, "spawn 3")
    }
    dog3.waitUntilExit()
    T.eq(dog3.terminationStatus, 255, "child's exit status passes through")
}

func canConnect(_ port: Int) -> Bool {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { return false }
    defer { close(fd) }
    var addr = sockaddr_in()
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = in_port_t(UInt16(port).bigEndian)
    addr.sin_addr.s_addr = inet_addr("127.0.0.1")
    return withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } } == 0
}
