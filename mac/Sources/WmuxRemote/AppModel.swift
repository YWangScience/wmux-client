import AppKit
import Foundation
import Network
import Observation
import WmuxCore

/// App-wide state shared by every window: the paired computers (persisted by `ComputerStore`), the
/// SSH tunnels, and the terminal font. Every `ComputerStore` / `SSHTunnelManager` call goes through
/// here so the rest of the UI does not depend on their exact shape.
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    @ObservationIgnored let store: ComputerStore
    @ObservationIgnored let tunnels: SSHTunnelManager

    private(set) var computers: [Computer] = []

    /// Terminal font size in px, shared by all panes and persisted.
    var fontSize: Double {
        didSet {
            guard oldValue != fontSize else { return }
            store.fontSize = fontSize
        }
    }

    /// Live SSH tunnel state per computer (the sidebar's SSH chip).
    private(set) var tunnelStates: [String: TunnelState] = [:]
    @ObservationIgnored private var pathMonitor: NWPathMonitor?
    @ObservationIgnored private var lastInterfaces: [String]?
    /// Bumped on wake / network change so windows refresh their lists at once.
    private(set) var wakeEpoch = 0

    /// Bumped when a computer is re-paired, so windows showing it reconnect.
    private(set) var pairEpoch: [String: Int] = [:]

    /// `--pair-link <url>` on the command line: open Add Computer with it and pair right away.
    var pendingPairLink: String? = AppModel.argument("--pair-link")
    /// `--debug-type <text>` (testing): typed into the first terminal that becomes ready, through
    /// xterm's own input path (same route as a keystroke: onData -> bridge -> input queue).
    @ObservationIgnored var debugTypeText: String? = AppModel.argument("--debug-type")

    static func argument(_ name: String) -> String? {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: name), i + 1 < a.count else { return nil }
        return a[i + 1]
    }

    private init() {
        // WMUX_REMOTE_DATA_DIR: a separate profile (computers, tokens, order) — used by test runs so
        // they never load or change the user's computers.
        if let dir = ProcessInfo.processInfo.environment["WMUX_REMOTE_DATA_DIR"], !dir.isEmpty {
            store = ComputerStore(directory: URL(fileURLWithPath: dir, isDirectory: true),
                                  keychainService: "io.github.wmuxandroid.remote.test")
        } else {
            store = ComputerStore()
        }
        tunnels = SSHTunnelManager.shared
        let f = store.fontSize
        fontSize = f > 0 ? f : TerminalController.defaultFontSize
        computers = store.list()
        tunnels.onStateChange = { id, state in
            Task { @MainActor in AppModel.shared.tunnelStates[id] = state }
        }
        // Waking from sleep: tunnels and streams are likely on dead TCP connections.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { _ in
            Task { @MainActor in AppModel.shared.networkMayHaveChanged() }
        }
        // A different network (Wi-Fi ↔ Ethernet, VPN, back online): same.
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in
            let names = path.status == .satisfied ? path.availableInterfaces.map(\.name).sorted() : []
            Task { @MainActor in AppModel.shared.pathChanged(names) }
        }
        monitor.start(queue: DispatchQueue(label: "wmux.path"))
        pathMonitor = monitor
    }

    private func pathChanged(_ interfaces: [String]) {
        defer { lastInterfaces = interfaces }
        guard let last = lastInterfaces else { return }   // the first report is the current network
        if interfaces != last && !interfaces.isEmpty { networkMayHaveChanged() }
    }

    func networkMayHaveChanged() {
        tunnels.restartAll()
        wakeEpoch += 1
    }

    func reload() { computers = store.list() }

    func computer(_ id: String?) -> Computer? {
        guard let id else { return nil }
        return computers.first { $0.id == id }
    }

    func hasToken(_ id: String) -> Bool { store.token(for: id) != nil }

    /// Base URL + token for a computer; opens (or reuses) the SSH tunnel for an SSH computer.
    func endpoint(for c: Computer) async throws -> ServerEndpoint {
        let token = store.token(for: c.id)
        switch c.transport {
        case let .direct(baseURL):
            return ServerEndpoint(baseURL: baseURL, token: token)
        case let .ssh(target):
            let url = try await tunnels.open(computerId: c.id, target: target, remotePort: target.remoteWebPort)
            return ServerEndpoint(baseURL: url, token: token)
        }
    }

    /// The user confirmed an SSH host key fingerprint: remember it (~/.ssh/known_hosts).
    func trustHostKey(computerId: String, prompt: HostKeyPrompt) async throws {
        guard let c = computer(computerId), case let .ssh(target) = c.transport else { return }
        try await trustHost(target)
    }

    func trustHost(_ target: SSHTarget) async throws {
        try await WmuxCore.trustHost(target)
    }

    // ── computers ──────────────────────────────────────────────────────────────

    /// Pair over Tailscale / URL. Returns the computer id.
    func pairDirect(baseURL: URL, code: String, name: String, existingId: String?) async throws -> String {
        let result = try await WmuxClient(endpoint: ServerEndpoint(baseURL: baseURL, token: nil)).pair(code: code)
        let display = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (baseURL.host ?? baseURL.absoluteString) : name.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = existingId ?? UUID().uuidString
        let c = Computer(id: id, name: display, transport: .direct(baseURL: baseURL))
        save(c, token: result.token)
        return id
    }

    /// Pair over SSH (`wmux web pair` on the computer + tunnel). Returns (id, allowInput).
    func pairSSH(target: SSHTarget, deviceName: String, name: String, existingId: String?) async throws -> (String, Bool?) {
        let id = existingId ?? UUID().uuidString
        tunnels.close(computerId: id)
        let r = try await pairOverSSH(target, deviceName: deviceName, tunnels: tunnels, computerId: id)
        var t = target
        t.remoteWebPort = r.remotePort
        let display = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? target.host : name.trimmingCharacters(in: .whitespacesAndNewlines)
        save(Computer(id: id, name: display, transport: .ssh(t)), token: r.token)
        return (id, r.allowInput)
    }

    private func save(_ c: Computer, token: String) {
        if store.list().contains(where: { $0.id == c.id }) { store.update(c) } else { store.add(c) }
        store.setToken(token, for: c.id)
        reload()
        pairEpoch[c.id, default: 0] += 1
    }

    func rename(_ id: String, to name: String) {
        guard var c = computer(id) else { return }
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return }
        c.name = n
        store.update(c)
        reload()
    }

    func remove(_ id: String) {
        tunnels.close(computerId: id)
        store.remove(id)
        UserDefaults.standard.removeObject(forKey: "lastSession." + id)
        reload()
    }

    // ── per-computer local state ───────────────────────────────────────────────

    func paneOrder(_ id: String) -> PaneOrder { store.paneOrder(for: id) }
    func setPaneOrder(_ id: String, _ o: PaneOrder) { store.setPaneOrder(o, for: id) }
    func aliases(_ id: String) -> [String: String] { store.aliases(for: id) }
    func setAliases(_ id: String, _ a: [String: String]) { store.setAliases(a, for: id) }

    func lastSession(_ computerId: String) -> String? {
        UserDefaults.standard.string(forKey: "lastSession." + computerId)
    }

    func setLastSession(computerId: String, sessionId: String?) {
        if let s = sessionId {
            UserDefaults.standard.set(s, forKey: "lastSession." + computerId)
        } else {
            UserDefaults.standard.removeObject(forKey: "lastSession." + computerId)
        }
    }

    var lastComputerId: String? {
        get { UserDefaults.standard.string(forKey: "lastComputer") }
        set { UserDefaults.standard.set(newValue, forKey: "lastComputer") }
    }
}

extension Computer {
    /// Host shown in dialogs (the SSH target or the URL host).
    var hostLabel: String {
        switch transport {
        case let .direct(u): return u.host ?? u.absoluteString
        case let .ssh(t): return t.displayLabel
        }
    }
}
