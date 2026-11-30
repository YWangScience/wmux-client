import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// State of one computer's tunnel.
public enum TunnelState: Hashable, Sendable {
    case idle
    case connecting
    /// `http://127.0.0.1:<local>` — give it to `WmuxClient` with the stored token.
    case open(URL)
    case reconnecting(attempt: Int, cause: String?)
    case failed(SSHError)
}

/// One supervised `ssh -N -L 127.0.0.1:<lp>:127.0.0.1:<rp>` per computer, using the system ssh.
///
/// - The local port is chosen once per computer (bind-probe) and reused for every restart while
///   the app runs, so the base URL stays stable; it is re-picked only if something else took it.
/// - Ready = the local port accepts a connection AND an HTTP request through it gets any answer
///   (so a refused forward / dead `wmux web` is detected instead of a silently broken tunnel).
/// - On loss: `.reconnecting` with backoff (1 s → 30 s, jittered). Host-key / auth / forwarding
///   failures and any failure before the first successful open are terminal (`.failed`).
/// - Each ssh runs under a tiny `/bin/sh` watchdog that kills it when this process disappears, and
///   `closeAll()` (call it from `applicationWillTerminate`) plus an `atexit` hook stop them on quit.
public final class SSHTunnelManager: @unchecked Sendable {
    public static let shared = SSHTunnelManager()

    public let tools: SSHTools
    /// Called on every state change (any thread). For SwiftUI, hop to the main actor.
    public var onStateChange: (@Sendable (_ computerId: String, _ state: TunnelState) -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return _onStateChange }
        set { lock.lock(); _onStateChange = newValue; lock.unlock() }
    }

    private let lock = NSLock()
    private var _onStateChange: (@Sendable (String, TunnelState) -> Void)?
    private var tunnels: [String: Tunnel] = [:]
    private var states: [String: TunnelState] = [:]
    private var ports: [String: Int] = [:]
    private var watchers: [String: [UUID: AsyncStream<TunnelState>.Continuation]] = [:]

    public init(tools: SSHTools = SSHTools()) {
        self.tools = tools
        TunnelRegistry.installExitHook()
    }

    /// Opens (or reuses) the tunnel and returns `http://127.0.0.1:<local>`. Idempotent while open
    /// for the same target and remote port.
    /// - Parameter remotePort: `wmux web`'s port on that computer; nil = `target.remoteWebPort`,
    ///   else asked over SSH (`wmux daemon status --json`).
    @discardableResult
    public func open(computerId: String, target: SSHTarget, remotePort: Int? = nil) async throws -> URL {
        guard target.isValid else { throw SSHError.invalidInput(L10n.t("ssh_err_bad_host", target.host)) }
        var rp = remotePort ?? target.remoteWebPort
        if rp == nil {
            let remote = RemoteWmux(exec: SystemSSH(target: target, tools: tools))
            rp = try await remote.webPort(try await remote.detectShell())
        }
        guard let remote = rp, (1...65535).contains(remote) else { throw SSHError.invalidInput(L10n.t("ssh_err_bad_port")) }
        let t: Tunnel = lock.withLock {
            if let existing = tunnels[computerId], existing.isUsable, existing.target.sameHost(target), existing.remotePort == remote {
                return existing
            }
            tunnels[computerId]?.shutdown()
            let t = Tunnel(manager: self, id: computerId, target: target, remotePort: remote)
            tunnels[computerId] = t
            return t
        }
        t.startIfNeeded()
        return try await t.awaitOpen()
    }

    public func state(computerId: String) -> TunnelState {
        lock.withLock { states[computerId] ?? .idle }
    }

    /// Current state first, then every change, until the consumer stops iterating.
    public func stateUpdates(computerId: String) -> AsyncStream<TunnelState> {
        AsyncStream { cont in
            let key = UUID()
            let current: TunnelState = lock.withLock {
                watchers[computerId, default: [:]][key] = cont
                return states[computerId] ?? .idle
            }
            cont.yield(current)
            cont.onTermination = { [weak self] _ in
                guard let self else { return }
                self.lock.withLock { _ = self.watchers[computerId]?.removeValue(forKey: key) }
            }
        }
    }

    /// The local port this computer's tunnel uses (or last used while the app runs), if any.
    public func localPort(computerId: String) -> Int? { lock.withLock { ports[computerId] } }

    public func close(computerId: String) {
        let t: Tunnel? = lock.withLock { tunnels.removeValue(forKey: computerId) }
        t?.shutdown()
        setState(computerId, .idle)
    }

    public func closeAll() {
        let all: [String] = lock.withLock { Array(tunnels.keys) }
        for id in all { close(computerId: id) }
    }

    /// After sleep/wake or a network change a running ssh can sit on a dead TCP connection until
    /// three keepalives fail (~45 s) while everything above it looks connected. Restart every tunnel
    /// now: the ssh process is ended and started again on the same local port, no backoff.
    public func restartAll() {
        let all: [Tunnel] = lock.withLock { Array(tunnels.values) }
        for t in all { t.restartNow() }
    }

    /// Skip the current backoff wait for this computer (e.g. after a network change).
    public func reconnectNow(computerId: String) {
        let t: Tunnel? = lock.withLock { tunnels[computerId] }
        t?.kick()
    }

    // MARK: internals

    fileprivate func setState(_ id: String, _ s: TunnelState) {
        let (cb, ws): ((@Sendable (String, TunnelState) -> Void)?, [AsyncStream<TunnelState>.Continuation]) = lock.withLock {
            states[id] = s
            return (_onStateChange, Array((watchers[id] ?? [:]).values))
        }
        for w in ws { w.yield(s) }
        cb?(id, s)
    }

    fileprivate func rememberedPort(_ id: String) -> Int? { lock.withLock { ports[id] } }
    fileprivate func remember(_ id: String, port: Int) { lock.withLock { ports[id] = port } }

    fileprivate func isCurrent(_ t: Tunnel) -> Bool { lock.withLock { tunnels[t.id] === t } }

    /// The `/bin/sh` watchdog each ssh runs under: `sh -c <script> name <parentPid> <exe> <args…>`.
    /// It kills the child when `parentPid` disappears or when the watchdog gets TERM/INT/HUP.
    public static var watchdogScript: String { SupervisedProcess.watchdog }
}

/// ssh could not bind the chosen local port (someone took it): retry at once with a new one.
private struct LocalPortTaken: LocalizedError { var errorDescription: String? { L10n.t("ssh_err_no_local_port") } }

/// One computer's supervised ssh.
private final class Tunnel: @unchecked Sendable {
    let id: String
    let target: SSHTarget
    let remotePort: Int
    private weak var manager: SSHTunnelManager?
    private let tools: SSHTools
    private let lock = NSLock()
    private var task: Task<Void, Never>?
    private var closed = false
    private var current: SupervisedProcess?
    private var openURL: URL?
    private var failure: Error?
    private var waiters: [UUID: CheckedContinuation<URL, Error>] = [:]
    private var kickContinuation: CheckedContinuation<Void, Never>?
    private var sleepGeneration = 0

    init(manager: SSHTunnelManager, id: String, target: SSHTarget, remotePort: Int) {
        self.manager = manager
        self.id = id
        self.target = target
        self.remotePort = remotePort
        self.tools = manager.tools
    }

    var isUsable: Bool { lock.withLock { !closed && failure == nil && task != nil } }

    func startIfNeeded() {
        lock.withLock {
            guard task == nil, !closed else { return }
            task = Task.detached { [self] in await self.supervise() }
        }
    }

    /// Waits for `.open` (or a terminal failure). Cancelling the calling task stops the wait
    /// (with `CancellationError`) but not the tunnel.
    func awaitOpen() async throws -> URL {
        let key = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<URL, Error>) in
                lock.lock()
                if let u = openURL {
                    lock.unlock(); cont.resume(returning: u)
                } else if let f = failure {
                    lock.unlock(); cont.resume(throwing: f)
                } else if closed {
                    lock.unlock(); cont.resume(throwing: SSHError.connectFailed("the tunnel was closed"))
                } else if Task.isCancelled {
                    lock.unlock(); cont.resume(throwing: CancellationError())
                } else {
                    waiters[key] = cont; lock.unlock()
                }
            }
        } onCancel: {
            let c: CheckedContinuation<URL, Error>? = lock.withLock { waiters.removeValue(forKey: key) }
            c?.resume(throwing: CancellationError())
        }
    }

    /// End the running ssh (the supervision loop restarts it) and skip the backoff before the restart.
    func restartNow() {
        let p: SupervisedProcess? = lock.withLock { current }
        p?.terminate()
        // The loop enters its backoff wait only after it has seen the exit; kick once it is there.
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.kick() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.0) { [weak self] in self?.kick() }
    }

    /// Ends the current backoff wait (all of them when `generation` is nil).
    func kick(generation: Int? = nil) {
        let k: CheckedContinuation<Void, Never>? = lock.withLock {
            guard generation == nil || generation == sleepGeneration else { return nil }
            let k = kickContinuation; kickContinuation = nil; return k
        }
        k?.resume()
    }

    func shutdown() {
        let (p, t, ws): (SupervisedProcess?, Task<Void, Never>?, [CheckedContinuation<URL, Error>]) = lock.withLock {
            closed = true
            let ws = Array(waiters.values); waiters = [:]
            return (current, task, ws)
        }
        p?.terminate()
        t?.cancel()
        kick()
        for w in ws { w.resume(throwing: SSHError.connectFailed("the tunnel was closed")) }
    }

    private var isClosed: Bool { lock.withLock { closed } }

    private func publish(_ s: TunnelState) {
        guard let m = manager, m.isCurrent(self) else { return }
        m.setState(id, s)
    }

    private func resolveWaiters(_ result: Result<URL, Error>) {
        let ws: [CheckedContinuation<URL, Error>] = lock.withLock {
            switch result {
            case .success(let u): openURL = u
            case .failure(let e): failure = e
            }
            let ws = Array(waiters.values); waiters = [:]; return ws
        }
        for w in ws { w.resume(with: result) }
    }

    private func supervise() async {
        var attempt = 0
        var everOpen = false
        var portRetries = 0
        publish(.connecting)
        while !isClosed && !Task.isCancelled {
            var cause: String?
            do {
                let lp = try pickLocalPort()
                let url = URL(string: "http://127.0.0.1:\(lp)")!
                let proc = try SupervisedProcess.start(tools: tools, target: target, localPort: lp, remotePort: remotePort)
                lock.withLock { current = proc }
                if isClosed { proc.terminate(); break }
                try await waitReady(proc, localPort: lp)
                manager?.remember(id, port: lp)
                everOpen = true
                attempt = 0
                portRetries = 0
                lock.withLock { openURL = url; failure = nil }
                publish(.open(url))
                resolveWaiters(.success(url))
                let code = await proc.waitExit()
                lock.withLock { openURL = nil; current = nil }
                if isClosed { break }
                let err = classifySSHStderr(proc.stderrText)
                if let e = err, e.isTerminal {
                    let enriched = await SSHHostKeys(tools: tools).enrich(e, target) ?? e
                    publish(.failed(enriched))
                    resolveWaiters(.failure(enriched))
                    break
                }
                cause = err?.errorDescription ?? (sshExcerpt(proc.stderrText).isEmpty ? L10n.t("ssh_exited", Int(code)) : sshExcerpt(proc.stderrText))
            } catch is LocalPortTaken where portRetries < 5 {
                portRetries += 1
                lock.withLock { current = nil }
                continue
            } catch {
                lock.withLock { current?.terminate(); current = nil; openURL = nil }
                if isClosed { break }
                let sshErr = (error as? SSHError) ?? .connectFailed(error.localizedDescription)
                if !everOpen || sshErr.isTerminal {
                    publish(.failed(sshErr))
                    resolveWaiters(.failure(sshErr))
                    break
                }
                cause = sshErr.errorDescription
            }
            if isClosed { break }
            attempt += 1
            publish(.reconnecting(attempt: attempt, cause: cause))
            let capped = min(1_000 * (1 << min(attempt - 1, 16)), 30_000)
            let ms = capped / 2 + Int.random(in: 0...(capped / 2))
            await sleepOrKick(ms)
        }
        lock.withLock { current?.terminate(); current = nil }
    }

    private func sleepOrKick(_ ms: Int) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let gen: Int? = lock.withLock {
                if closed { return nil }
                sleepGeneration += 1
                kickContinuation = cont
                return sleepGeneration
            }
            guard let gen else { return cont.resume() }
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(ms)) { [weak self] in self?.kick(generation: gen) }
        }
    }

    /// The remembered port when it is still free, else a fresh one.
    private func pickLocalPort() throws -> Int {
        if let p = manager?.rememberedPort(id), PortProbe.isFree(p) { return p }
        guard let p = PortProbe.freePort() else { throw SSHError.connectFailed("could not find a free local port") }
        manager?.remember(id, port: p)
        return p
    }

    /// Poll until the forward answers HTTP, ssh exits, or 30 s pass.
    private func waitReady(_ proc: SupervisedProcess, localPort: Int) async throws {
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            if isClosed { throw SSHError.connectFailed("the tunnel was closed") }
            if !proc.isRunning {
                _ = await proc.waitExit()
                let st = proc.stderrText
                if st.contains("Address already in use") || st.lowercased().contains("could not request local forwarding") {
                    manager?.remember(id, port: PortProbe.freePort() ?? localPort)
                    throw LocalPortTaken()
                }
                throw await SSHHostKeys(tools: tools).enrich(classifySSHStderr(st), target)
                    ?? SSHError.connectFailed(sshExcerpt(st).isEmpty ? "ssh exited" : sshExcerpt(st))
            }
            if PortProbe.canConnect(localPort) {
                if await httpAnswers(localPort) { return }
                try? await Task.sleep(nanoseconds: 150_000_000)
                let st = proc.stderrText.lowercased()
                if st.contains("administratively prohibited") { throw SSHError.forwardingRefused }
                if st.contains("connect failed") || st.contains("connection refused") {
                    throw RemoteWmux.webNotRunning("wmux web is not answering on port \(remotePort) there")
                }
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        throw SSHError.connectFailed("timed out waiting for the SSH tunnel")
    }

    /// Any HTTP answer from the far end (status irrelevant) proves the whole path works.
    private func httpAnswers(_ port: Int) async -> Bool {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/config")!)
        req.timeoutInterval = 8
        do {
            let (_, resp) = try await WmuxHTTP.shared.data(for: req)
            return resp is HTTPURLResponse
        } catch {
            return false
        }
    }
}

/// An `ssh -N` child running under a `/bin/sh` watchdog.
final class SupervisedProcess: @unchecked Sendable {
    private let process: Process
    private let stderr = PipeCollector(limit: 64 * 1024)
    private let lock = NSLock()
    private var exitCode: Int32?
    private var exitWaiters: [CheckedContinuation<Int32, Never>] = []

    /// Kills ssh when the parent (this app) is gone, or when the watchdog itself is terminated.
    static let watchdog = """
    pp=$1; shift; exe=$1; shift
    "$exe" "$@" </dev/null &
    p=$!
    trap 'kill $p 2>/dev/null; exit 143' TERM INT HUP
    while kill -0 "$p" 2>/dev/null; do
      if ! kill -0 "$pp" 2>/dev/null; then kill "$p" 2>/dev/null; break; fi
      sleep 1 &
      wait $!
    done
    wait "$p"
    """

    static func arguments(tools: SSHTools, target: SSHTarget, localPort: Int, remotePort: Int) -> [String] {
        var a = ["-N", "-o", "ExitOnForwardFailure=yes"] + tools.baseOptions(target, logLevel: "INFO")
        a += ["-L", "127.0.0.1:\(localPort):127.0.0.1:\(remotePort)", "--", target.host]
        return a
    }

    static func start(tools: SSHTools, target: SSHTarget, localPort: Int, remotePort: Int) throws -> SupervisedProcess {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", watchdog, "wmux-ssh-tunnel", String(getpid()), tools.ssh]
            + arguments(tools: tools, target: target, localPort: localPort, remotePort: remotePort)
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        let errPipe = Pipe()
        p.standardError = errPipe
        let sp = SupervisedProcess(p)
        errPipe.fileHandleForReading.readabilityHandler = { [weak sp] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil } else { sp?.stderr.append(d) }
        }
        p.terminationHandler = { [weak sp] proc in
            // Give the stderr pipe a moment to drain before waiters read it.
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(100)) { sp?.finished(proc.terminationStatus) }
        }
        try p.run()
        TunnelRegistry.add(p.processIdentifier)
        return sp
    }

    private init(_ p: Process) { process = p }

    var isRunning: Bool { lock.withLock { exitCode == nil } }
    var stderrText: String { stderr.text }

    func terminate() {
        if process.isRunning { process.terminate() }
    }

    func waitExit() async -> Int32 {
        await withCheckedContinuation { cont in
            lock.lock()
            if let c = exitCode { lock.unlock(); cont.resume(returning: c) } else { exitWaiters.append(cont); lock.unlock() }
        }
    }

    private func finished(_ code: Int32) {
        TunnelRegistry.remove(process.processIdentifier)
        let ws: [CheckedContinuation<Int32, Never>] = lock.withLock {
            exitCode = code
            let w = exitWaiters; exitWaiters = []; return w
        }
        for w in ws { w.resume(returning: code) }
    }
}

/// Pids of running watchdogs, killed from an `atexit` hook on normal process exit.
enum TunnelRegistry {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var pids = Set<Int32>()
    nonisolated(unsafe) private static var installed = false

    static func add(_ pid: Int32) { lock.withLock { _ = pids.insert(pid) } }
    static func remove(_ pid: Int32) { lock.withLock { _ = pids.remove(pid) } }

    static func installExitHook() {
        lock.withLock {
            guard !installed else { return }
            installed = true
            atexit { TunnelRegistry.killAll() }
        }
    }

    static func killAll() {
        let all = lock.withLock { pids }
        for p in all { kill(p, SIGTERM) }
    }
}

/// Loopback port helpers (bind-probe / connect-probe).
enum PortProbe {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handedOut = Set<Int>()

    /// Bind 127.0.0.1:`port` (0 = any) and return the bound port, or nil.
    static func bind(_ port: Int) -> Int? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        // Like ssh's own listener: a port whose old connections linger in TIME_WAIT is still usable.
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard ok == 0 else { return nil }
        var out = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let got = withUnsafeMutablePointer(to: &out) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
        }
        guard got == 0 else { return nil }
        return Int(UInt16(bigEndian: out.sin_port))
    }

    static func isFree(_ port: Int) -> Bool { bind(port) != nil }

    /// A free ephemeral port not handed out before in this process.
    static func freePort() -> Int? {
        for _ in 0..<20 {
            guard let p = bind(0) else { continue }
            let fresh = lock.withLock { handedOut.insert(p).inserted }
            if fresh { return p }
        }
        return bind(0)
    }

    /// TCP connect to 127.0.0.1:`port` succeeds.
    static func canConnect(_ port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let r = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        return r == 0
    }
}
