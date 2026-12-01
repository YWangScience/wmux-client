import AppKit
import Foundation
import Observation
import WmuxCore

enum FleetPhase: Equatable {
    case loading
    case ready
    /// No stored token — pair first.
    case needsPairing
    /// Our protocol is below the daemon's floor (contract §1): update the app, do not retry.
    case updateRequired(minProtocol: Int, ours: Int, serverVersion: String?)
    /// 401: `revoked` / `unknown` — re-pair.
    case unauthorized(reason: String?)
    /// Handshake failed; retrying in the background unless [retrying] is false.
    case unreachable(message: String, retrying: Bool)
    /// SSH: first contact with a host key we have not seen — ask the user to confirm it.
    case hostKeyUnknown(HostKeyPrompt)
}

/// What the host-key confirmation dialog shows.
struct HostKeyPrompt: Equatable, Identifiable {
    var host: String
    var fingerprint: String
    var id: String { host + "|" + fingerprint }
}

/// A transient message (Android's snackbar).
struct Toast: Identifiable, Equatable {
    let id = UUID()
    let text: String
}

/// Everything about one computer in one window: handshake, the Fleet list (polled every 4 s), the
/// attention stream, pending approvals and the open [PaneSession]. Port of the Android
/// `FleetViewModel`.
@MainActor
@Observable
final class FleetModel {
    let computerId: String
    @ObservationIgnored private let app: AppModel

    private(set) var phase: FleetPhase = .loading
    private(set) var config: ServerConfig?
    private(set) var sessions: [SessionRow] = []
    /// `/api/workspaces`: the computer's sidebar order and names (nil = unavailable).
    private(set) var workspaces: WorkspacesReply?
    /// Latest liveness per session from `/api/events` (fresher than the polled row).
    private(set) var liveOverride: [String: LiveState] = [:]
    private(set) var approvals: [Approval] = [] {
        didSet { if oldValue != approvals { ApprovalNotifier.shared.approvalsChanged(self) } }
    }
    /// The window showing this Fleet (notification clicks bring it forward).
    @ObservationIgnored weak var window: NSWindow?
    private(set) var refreshing = false
    private(set) var eventsConn: ConnState?
    /// Last poll failed (thin banner; the list keeps its last good contents).
    private(set) var pollError: String?
    private(set) var busyApprovals: Set<String> = []
    private(set) var creatingPane = false
    /// Local (this Mac) order and pane names for this computer — the daemon has neither.
    private(set) var paneOrder: PaneOrder
    private(set) var aliases: [String: String]
    private(set) var toasts: [Toast] = []

    /// The focused terminal (sidebar selection == focused tile's shown session). Change it with
    /// `select(_:)`.
    private(set) var selectedSessionId: String? {
        didSet {
            guard oldValue != selectedSessionId else { return }
            app.setLastSession(computerId: computerId, sessionId: selectedSessionId)
        }
    }

    // ── split view ──
    /// "Like the Computer" (mirror the workspace's split layout) or "One Pane per Page".
    private(set) var layoutMode: PaneLayoutMode = .mirror
    /// The detail area: the shown workspace's tiles (one tile in single mode). nil = nothing open.
    private(set) var layout: TileLayout?
    /// Group key of the workspace whose layout is shown.
    private(set) var shownKey: String?
    private(set) var focusedTileId: String?
    /// Live terminals by session id: the shown tab of every visible tile (at most 8), plus a few
    /// recently hidden ones so switching back is instant.
    private(set) var panes: [String: PaneSession] = [:]
    /// The sessions that are on screen and stream (subset of `panes`).
    private(set) var visibleSessionIds: Set<String> = []
    /// The focused terminal's session (toolbar, menu commands).
    var pane: PaneSession? { selectedSessionId.flatMap { visibleSessionIds.contains($0) ? panes[$0] : nil } }
    @ObservationIgnored private var hiddenLRU: [String] = []

    // ── find bar (⌘F) ──
    /// The find bar over the focused tile; nil = closed.
    var find: FindState?
    /// Bumped to hand the keyboard back to the focused terminal (after the find bar closes).
    private(set) var terminalFocusToken = 0
    @ObservationIgnored private var lastFindQuery = ""

    // ── reading view ──
    /// Terminals shown as their conversation ("Chat") instead of the terminal.
    private(set) var readingSessionIds: Set<String> = []
    private(set) var feeds: [String: TurnFeed] = [:]
    /// Local tab choices / divider drags over the computer's layout (not persisted): group key →
    /// tile id → tab id, and group key → split id → sizes.
    @ObservationIgnored private var tabOverrides: [String: [String: String]] = [:]
    @ObservationIgnored private var sizeOverrides: [String: [String: [Double]]] = [:]
    /// The first `/api/sessions` answer arrived (before it, nothing is known about the layout).
    @ObservationIgnored private var sessionsLoaded = false

    @ObservationIgnored private var client: WmuxClient?
    @ObservationIgnored private var connectTask: Task<Void, Never>?
    @ObservationIgnored private var loops: [Task<Void, Never>] = []
    @ObservationIgnored private var refreshInFlight = false

    init(computerId: String, app: AppModel) {
        self.computerId = computerId
        self.app = app
        self.paneOrder = app.paneOrder(computerId)
        self.aliases = app.aliases(computerId)
        self.selectedSessionId = app.lastSession(computerId)
        self.layoutMode = PaneLayoutMode.current
        DebugCommands.fleet = self
        ApprovalNotifier.shared.register(self)
        connect()
    }

    var computer: Computer? { app.computers.first { $0.id == computerId } }
    var allowInput: Bool { config?.allowInput == true }

    /// The Fleet groups in display order (the computer's order, then this Mac's local moves).
    var groups: [WorkspaceGroup] { applyOrder(groupForFleet(sessions, workspaces), paneOrder) }

    var hasLocalOrder: Bool { !paneOrder.groups.isEmpty || !paneOrder.panes.isEmpty }

    /// The local alias, else the daemon's name.
    func nameOf(_ row: SessionRow) -> String { aliases[row.id] ?? row.displayName }

    func row(_ id: String?) -> SessionRow? {
        guard let id else { return nil }
        return sessions.first { $0.id == id }
    }

    func liveness(_ row: SessionRow) -> LiveState? {
        let fromRow: LiveState? = row.liveness.flatMap { l in
            l.state.isEmpty ? nil : LiveState(state: l.state, at: l.at ?? 0)
        }
        guard let ev = liveOverride[row.id] else { return fromRow }
        guard let r = fromRow else { return ev }
        return ev.at >= r.at ? ev : r
    }

    func approvalsFor(_ sessionId: String) -> [Approval] { approvals.filter { $0.sessionId == sessionId } }

    // ── connection ─────────────────────────────────────────────────────────────

    func connect() {
        connectTask?.cancel()
        stopLoops()
        client = nil
        relayout()
        connectTask = Task { [weak self] in await self?.runConnect() }
    }

    private func runConnect() async {
        guard let computer else { return }
        guard app.hasToken(computerId) else {
            phase = .needsPairing
            return
        }
        phase = .loading
        var backoff: UInt64 = 2_000
        var made: WmuxClient?
        var cfg: ServerConfig?
        while cfg == nil {
            if Task.isCancelled { return }
            do {
                // SSH computers open (or reuse) their tunnel here.
                let c: WmuxClient
                if let m = made {
                    c = m
                } else {
                    c = WmuxClient(endpoint: try await app.endpoint(for: computer))
                    made = c
                }
                cfg = try await c.config()
            } catch is CancellationError {
                return
            } catch let e as WmuxAPIError where e.status == 401 {
                setUnauthorized(e.reason)
                return
            } catch {
                if Task.isCancelled { return }
                switch ErrorText.classify(error) {
                case let .hostKeyUnknown(fp):
                    phase = .hostKeyUnknown(HostKeyPrompt(host: computer.hostLabel, fingerprint: fp))
                    return
                case .fatal:
                    phase = .unreachable(message: ErrorText.describe(error), retrying: false)
                    return
                case .retry:
                    made = nil   // an SSH tunnel may come back on another local port
                    phase = .unreachable(message: ErrorText.describe(error), retrying: true)
                }
            }
            if cfg == nil {
                try? await Task.sleep(nanoseconds: backoff * 1_000_000)
                backoff = min(backoff * 2, 30_000)
            }
        }
        guard let config = cfg, let c = made, !Task.isCancelled else { return }
        if config.updateRequired {
            self.config = config
            phase = .updateRequired(minProtocol: config.minProtocolVersion, ours: clientProtocolVersion,
                                    serverVersion: config.serverVersion)
            return
        }
        self.config = config
        phase = .ready
        client = c
        relayout()
        loops = [
            Task { [weak self] in await self?.refreshAll(c, quiet: true) },
            Task { [weak self] in await self?.pollLoop(c) },
            Task { [weak self] in await self?.eventsLoop(c) },
        ]
    }

    private func stopLoops() {
        loops.forEach { $0.cancel() }
        loops = []
    }

    private func pollLoop(_ c: WmuxClient) async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: Self.pollNs)
            if Task.isCancelled { return }
            await refreshSessions(c, quiet: true)
        }
    }

    private func eventsLoop(_ c: WmuxClient) async {
        for await ev in c.events(since: nil) {
            if Task.isCancelled { return }
            switch ev {
            case let .connection(state, message):
                eventsConn = state
                switch state {
                case .open:
                    Task { await self.refreshApprovals(c); await self.refreshConfig(c) }
                    // Reconnected: the conversations on screen may have moved on.
                    for sid in readingSessionIds { feeds[sid]?.refresh() }
                case .unauthorized:
                    setUnauthorized(message)
                default: break
                }
            case .reset:
                Task { await self.refreshAll(c, quiet: true) }
            case .approval:
                Task { await self.refreshApprovals(c) }
            case let .liveness(sessionId, state, tool, agent, at):
                liveOverride[sessionId] = LiveState(state: state, agent: agent, tool: tool, at: at)
            case .gateState:
                Task { await self.refreshConfig(c) }
            case let .transcriptNudge(sessionId):
                // Only read when someone looks at it (the nudge says "something new").
                if readingSessionIds.contains(sessionId) { feeds[sessionId]?.refresh() }
            default:
                break
            }
        }
    }

    private func setUnauthorized(_ reason: String?) {
        phase = .unauthorized(reason: reason)
        client = nil
        stopLoops()
        connectTask?.cancel()
        relayout()
    }

    func refresh() {
        guard let c = client else {
            connect()
            return
        }
        Task {
            refreshing = true
            defer { refreshing = false }
            await refreshAll(c, quiet: false)
        }
    }

    private func refreshAll(_ c: WmuxClient, quiet: Bool) async {
        await refreshSessions(c, quiet: quiet)
        await refreshApprovals(c)
    }

    private func refreshConfig(_ c: WmuxClient) async {
        if let cfg = try? await c.config(), client === c { config = cfg }
    }

    private func refreshSessions(_ c: WmuxClient, quiet: Bool) async {
        if refreshInFlight { return }
        refreshInFlight = true
        defer { refreshInFlight = false }
        do {
            let rows = try await c.sessions()
            // The desktop's order and names. Optional: a daemon without the route (404) or a
            // failed poll keeps the last good copy / falls back to grouping by workspace.
            var ws: WorkspacesReply?
            do {
                ws = try await c.workspaces()
            } catch let e as WmuxAPIError where e.status == 404 {
                ws = nil
            } catch {
                ws = workspaces
            }
            guard client === c else { return }
            let changed = sessions != rows || workspaces != ws || !sessionsLoaded
            if sessions != rows { sessions = rows }
            if workspaces != ws { workspaces = ws }
            // The selection restored from the last launch points at a pane that is gone: drop it
            // (instead of opening a stream that can only answer 404).
            if !sessionsLoaded, let sid = selectedSessionId, !rows.contains(where: { $0.id == sid }) {
                selectedSessionId = nil
            }
            sessionsLoaded = true
            pollError = nil
            if changed { relayout() }
        } catch is CancellationError {
            return
        } catch let e as WmuxAPIError {
            if e.status == 401 { setUnauthorized(e.reason) } else { pollError = ErrorText.describe(e) }
            if !quiet { toast(ErrorText.describe(e)) }
        } catch {
            if Task.isCancelled { return }
            pollError = ErrorText.describe(error)
            if !quiet { toast(ErrorText.describe(error)) }
        }
    }

    private func refreshApprovals(_ c: WmuxClient) async {
        do {
            let list = try await c.approvalList().pending
            if client === c {
                // Changes reach the notifier through `approvals.didSet`; an unchanged answer still
                // does, so the first fetch of a computer (even an empty one) sets its baseline.
                if approvals != list { approvals = list } else { ApprovalNotifier.shared.approvalsChanged(self) }
            }
        } catch let e as WmuxAPIError where e.status == 401 {
            setUnauthorized(e.reason)
        } catch {}
    }

    // ── panes ──────────────────────────────────────────────────────────────────

    /// Sidebar selection (or an approval's "open pane"): focus the tile that shows `sessionId` —
    /// switching that tile's tab if needed — or show its workspace's layout.
    func select(_ sessionId: String?) {
        guard let sessionId else { return }
        selectedSessionId = sessionId
        relayout()
    }

    /// A click in a tile.
    func focusTile(_ tileId: String) {
        guard focusedTileId != tileId, let t = layout?.tile(tileId) else { return }
        focusedTileId = tileId
        selectedSessionId = t.activeSessionId
        relayout()
    }

    /// A click on a tab of a tile's tab bar: show it there (local only) and focus the tile.
    func activateTab(tile tileId: String, tab tabId: String) {
        guard let key = shownKey, let t = layout?.tile(tileId), let tab = t.tabs.first(where: { $0.id == tabId }),
              tab.streamable else { return }
        tabOverrides[key, default: [:]][tileId] = tabId
        focusedTileId = tileId
        selectedSessionId = tab.sessionId
        relayout()
    }

    /// A divider drag (local only, not persisted).
    func setSplitSizes(_ splitId: String, _ sizes: [Double]) {
        guard let key = shownKey else { return }
        sizeOverrides[key, default: [:]][splitId] = sizes
        relayout()
    }

    func setLayoutMode(_ mode: PaneLayoutMode) {
        guard mode != layoutMode else { return }
        layoutMode = mode
        relayout()
    }

    /// The focused tile's title for the toolbar (nil when nothing is open).
    var focusedTitle: String? {
        guard let l = layout else { return nil }
        if let r = row(selectedSessionId) { return nameOf(r) }
        if let sid = selectedSessionId { return sid }
        let tab = l.tile(focusedTileId)?.activeTab
        return tab?.title ?? tab.map { tabKindLabel($0.kind) }
    }

    // ── find bar ──

    /// ⌘F: open the find bar over the focused terminal (or put the cursor back in it).
    func openFind() {
        guard let sid = selectedSessionId, pane != nil, !readingSessionIds.contains(sid) else { return }
        if var f = find {
            f.focusToken += 1
            find = f
        } else {
            find = FindState(query: lastFindQuery, sessionId: sid)
            if !lastFindQuery.isEmpty { runFind(incremental: true) }
        }
    }

    /// The query or the case option changed (search as you type).
    func updateFind(query: String, caseSensitive: Bool) {
        guard var f = find else { return }
        let changed = f.query != query || f.caseSensitive != caseSensitive
        f.query = query
        f.caseSensitive = caseSensitive
        find = f
        lastFindQuery = query
        if changed { runFind(incremental: true) }
    }

    /// ⌘G / ⌘⇧G / Return / the arrows.
    func findStep(forward: Bool) {
        guard find != nil else { openFind(); return }
        runFind(previous: !forward)
    }

    private func runFind(previous: Bool = false, incremental: Bool = false) {
        guard var f = find, let p = pane else { return }
        if f.sessionId != p.sessionId {
            // Focus moved to another tile: the old one drops its highlights.
            if let old = f.sessionId { panes[old]?.controller.endSearch() }
            f.sessionId = p.sessionId
            find = f
        }
        p.controller.search(f.query, previous: previous, caseSensitive: f.caseSensitive, incremental: incremental)
    }

    /// The find bar's tile changed (focus moved): search there instead.
    func findFollowFocus() {
        guard let f = find, f.sessionId != selectedSessionId else { return }
        runFind(incremental: true)
    }

    /// Esc / ✕: close the find bar and give the keyboard back to the terminal.
    func closeFind() {
        guard let f = find else { return }
        if let sid = f.sessionId { panes[sid]?.controller.endSearch() }
        find = nil
        terminalFocusToken += 1
    }

    // ── reading view (Terminal | Chat) ──

    func isReading(_ sessionId: String?) -> Bool { sessionId.map { readingSessionIds.contains($0) } ?? false }

    /// Show the focused terminal as its conversation, or back as the terminal.
    func setReading(_ on: Bool, sessionId: String? = nil) {
        guard let sid = sessionId ?? selectedSessionId else { return }
        if on {
            if find != nil { closeFind() }
            readingSessionIds.insert(sid)
            feed(for: sid).refresh()
        } else {
            readingSessionIds.remove(sid)
            terminalFocusToken += 1
        }
    }

    func feed(for sessionId: String) -> TurnFeed {
        if let f = feeds[sessionId] { return f }
        let f = TurnFeed(sessionId: sessionId) { [weak self] in self?.client }
        feeds[sessionId] = f
        return f
    }

    var allowTranscript: Bool { config?.allowTranscript == true }

    // ── Go menu ──

    /// Every terminal in sidebar order, across workspaces.
    var flatSessionIds: [String] { FleetNavigation.flatOrder(groups) }

    /// ⌘1…⌘9: the Nth terminal of the sidebar.
    func selectNth(_ n: Int) {
        let ids = flatSessionIds
        guard n >= 1, n <= ids.count else { return }
        select(ids[n - 1])
    }

    /// ⌘⇧] / ⌘⇧[: next / previous terminal of the sidebar (wrapping).
    func selectStep(_ step: Int) {
        select(FleetNavigation.step(flatSessionIds, from: selectedSessionId, by: step))
    }

    /// ⌘J: the next terminal (after the focused one, wrapping) with a pending approval.
    func jumpToNextApproval() {
        let waiting = Set(approvals.map(\.sessionId))
        guard let id = FleetNavigation.next(flatSessionIds, after: selectedSessionId, where: { waiting.contains($0) }) else { return }
        select(id)
    }

    var hasPendingApproval: Bool { approvals.contains { a in sessions.contains { $0.id == a.sessionId } } }

    /// ⌘⌥ arrows: focus the neighbouring tile.
    func moveFocus(_ dir: FocusDirection) {
        guard let l = layout, let cur = focusedTileId, let next = l.neighbor(of: cur, toward: dir) else { return }
        focusTile(next)
    }

    /// The group (workspace) key a session is listed under.
    func groupKey(of sessionId: String) -> String? {
        groups.first { g in g.rows.contains { $0.id == sessionId } }?.key
    }

    /// The computer's layout of workspace `key`, with this Mac's tab choices and divider drags.
    private func mirrored(_ key: String) -> TileLayout? {
        let live = Set(sessions.map(\.id))
        let rows = groups.first { $0.key == key }?.rows.map(\.id) ?? []
        let desk = workspaces?.workspaces.first { $0.id == key }?.desktopLayout
        guard var m = mirrorLayout(desktop: desk, sessions: rows, live: live, fallbackTileId: "flat:" + key) else { return nil }
        for (tile, tab) in tabOverrides[key] ?? [:] { m = m.activating(tile: tile, tab: tab) }
        for (split, sizes) in sizeOverrides[key] ?? [:] { m = m.settingSizes(split: split, sizes) }
        return m
    }

    /// Recomputes what the detail area shows (after a poll, a selection, a click, a mode switch)
    /// and which terminals stream. Keeps `selectedSessionId` == the focused tile's shown session.
    private func relayout() {
        if layoutMode == .single || !sessionsLoaded || phase != .ready {
            // One terminal fills the detail area (also the mirror's view until the first poll).
            let next = selectedSessionId.map { TileLayout(root: .tile(LayoutTile(id: "single", tabs: [.terminal($0)]))) }
            if layout != next { layout = next }
            focusedTileId = next == nil ? nil : "single"
            if sessionsLoaded { shownKey = selectedSessionId.flatMap(groupKey(of:)) }
            syncPanes()
            return
        }
        var key = shownKey
        var lay = key.flatMap(mirrored)
        if let sid = selectedSessionId, lay?.tileContaining(session: sid) == nil,
           let k = groupKey(of: sid), let other = mirrored(k), other.tileContaining(session: sid) != nil {
            // The selected terminal belongs to another workspace: show that one.
            key = k
            lay = other
        }
        if shownKey != key { shownKey = key }
        if var l = lay {
            if let sid = selectedSessionId, let t = l.tileContaining(session: sid) {
                if t.activeSessionId != sid, let key, let tab = t.tabs.first(where: { $0.sessionId == sid }) {
                    tabOverrides[key, default: [:]][t.id] = tab.id
                    l = l.activating(tile: t.id, tab: tab.id)
                }
                focusedTileId = t.id
            } else if l.tile(focusedTileId) == nil {
                focusedTileId = l.tiles.first(where: { $0.activeSessionId != nil })?.id ?? l.tiles.first?.id
            }
            let sel = l.tile(focusedTileId)?.activeSessionId
            if selectedSessionId != sel { selectedSessionId = sel }
            if layout != l { layout = l }
        } else {
            if layout != nil { layout = nil }
            focusedTileId = nil
            if let sid = selectedSessionId, !sessions.contains(where: { $0.id == sid }) { selectedSessionId = nil }
        }
        syncPanes()
    }

    /// One live `PaneSession` per visible terminal (the shown tab of each tile, focused first, at
    /// most 8); the 3 most recently hidden stay open (both modes) so switching back is instant.
    private func syncPanes() {
        guard let c = client else {
            panes.values.forEach { $0.close() }
            if !panes.isEmpty { panes = [:] }
            hiddenLRU = []
            if !visibleSessionIds.isEmpty { visibleSessionIds = [] }
            return
        }
        var want: [String] = []
        if let l = layout {
            if let f = l.tile(focusedTileId)?.activeSessionId { want.append(f) }
            for s in l.shownSessionIds where !want.contains(s) && want.count < TileLayout.maxStreamedTiles { want.append(s) }
        }
        let wantSet = Set(want)
        var next = panes
        for (id, p) in next where p.client !== c {
            p.close()
            next[id] = nil
        }
        for id in want where next[id] == nil { next[id] = makePane(id, c) }
        let live = sessionsLoaded ? Set(sessions.map(\.id)) : nil
        var lru = hiddenLRU.filter { !wantSet.contains($0) && next[$0] != nil }
        for id in visibleSessionIds where !wantSet.contains(id) && next[id] != nil && !lru.contains(id) { lru.insert(id, at: 0) }
        for id in lru where live != nil && !live!.contains(id) { next[id]?.close(); next[id] = nil }
        lru = lru.filter { next[$0] != nil }
        let keep = Self.hiddenKept   // both modes: switching back is instant
        while lru.count > keep {
            let id = lru.removeLast()
            next[id]?.close()
            next[id] = nil
        }
        // Anything else that is neither visible nor kept.
        for id in Array(next.keys) where !wantSet.contains(id) && !lru.contains(id) {
            next[id]?.close()
            next[id] = nil
        }
        hiddenLRU = lru
        if next.count != panes.count || next.contains(where: { panes[$0.key] !== $0.value }) { panes = next }
        if visibleSessionIds != wantSet { visibleSessionIds = wantSet }
    }

    private func makePane(_ sessionId: String, _ c: WmuxClient) -> PaneSession {
        PaneSession(
            sessionId: sessionId,
            client: c,
            fontSize: app.fontSize,
            inputAllowed: { [weak self] in self?.config?.allowInput == true },
            onMessage: { [weak self] in self?.toast($0) },
            onUnauthorized: { [weak self] in self?.setUnauthorized($0) },
            onFontChange: { [weak self] in self?.app.fontSize = $0 }
        )
    }

    /// The window came into view: every visible terminal redraws.
    func repaintVisible() {
        for id in visibleSessionIds { panes[id]?.controller.repaint() }
    }

    /// The window came to the front: every visible tile asks for its size again.
    func reassertSizes() {
        for id in visibleSessionIds { panes[id]?.reassertSize() }
    }

    /// A−/A+ and the View menu: one font for every terminal on screen (persisted app-wide).
    func adjustFont(by delta: Double) {
        setFont((pane?.controller.fontSize ?? app.fontSize) + delta)
    }

    func setFont(_ px: Double) {
        let v = min(max(px, TerminalController.minFontSize), TerminalController.maxFontSize)
        app.fontSize = v
        for p in panes.values { p.controller.setFontSize(v) }
    }

    func createPane(workspaceId: String?, cwd: String?) {
        guard let c = client, !creatingPane else { return }
        creatingPane = true
        Task {
            defer { creatingPane = false }
            do {
                let row = try await c.createSession(workspaceId: workspaceId, cwd: cwd)
                sessions = sessions.filter { $0.id != row.id } + [row]
                select(row.id)
            } catch {
                toast(L10n.t("pane_create_failed", ErrorText.describe(error)))
            }
        }
    }

    func closePane(_ sessionId: String) {
        guard let c = client else { return }
        Task {
            do {
                try await c.closeSession(sessionId)
                sessions = sessions.filter { $0.id != sessionId }
                if selectedSessionId == sessionId { selectedSessionId = nil }
                relayout()
            } catch {
                toast(L10n.t("pane_close_failed", ErrorText.describe(error)))
            }
        }
    }

    // ── local order & names ────────────────────────────────────────────────────

    /// Save the Fleet order as displayed.
    func savePaneOrder(_ order: PaneOrder) {
        guard order != paneOrder else { return }
        paneOrder = order
        app.setPaneOrder(computerId, order)
        relayout()
    }

    func resetOrder() { savePaneOrder(PaneOrder()) }

    /// Drag within a group: move pane [fromId] to where [toId] is.
    func movePane(_ fromId: String, to toId: String) {
        guard fromId != toId, let next = WmuxCore.movePane(groups, fromId: fromId, toId: toId) else { return }
        savePaneOrder(toPaneOrder(next))
    }

    /// Drag a group header onto another one.
    func moveGroup(_ fromKey: String, to toKey: String) {
        guard fromKey != toKey, let next = WmuxCore.moveGroup(groups, fromKey: fromKey, toKey: toKey) else { return }
        savePaneOrder(toPaneOrder(next))
    }

    /// Group header menu: move a workspace group up (-1) or down (+1).
    func moveGroup(_ key: String, by delta: Int) {
        let g = groups
        guard let i = g.firstIndex(where: { $0.key == key }) else { return }
        let j = i + delta
        guard j >= 0, j < g.count else { return }
        moveGroup(key, to: g[j].key)
    }

    /// A workspace's name as shown: this Mac's alias, else the computer's name.
    func groupName(_ g: WorkspaceGroup) -> String? { aliases[FleetItem.headerPrefix + g.key] ?? g.name }

    /// Local alias for a whole workspace group (the daemon has no rename route). Blank, or the
    /// computer's own name, clears it.
    func renameGroup(_ g: WorkspaceGroup, name: String) {
        let clean = sanitizePaneName(name)
        let key = FleetItem.headerPrefix + g.key
        var next = aliases
        if clean.isEmpty || clean == g.name { next.removeValue(forKey: key) } else { next[key] = clean }
        aliases = next
        app.setAliases(computerId, next)
    }

    /// Native list move over the flat list (group headers are rows): a header drags its whole
    /// group, a pane moves within its group.
    func applyFlatMove(from: Int, to: Int) {
        guard let next = applyFleetMove(groups, from: from, to: to) else { return }
        savePaneOrder(toPaneOrder(next))
    }

    /// Set (or, when [name] is blank or the daemon's own name, clear) the local alias of [row].
    /// With [alsoClaude], also types `/rename <name>` + Enter into the pane so Claude Code names its
    /// session (the contract has no rename route).
    func renamePane(_ row: SessionRow, name: String, alsoClaude: Bool) {
        let clean = sanitizePaneName(name)
        let live = Set(sessions.map(\.id))
        // Prune aliases of panes that are gone; workspace aliases ("group:<key>") are kept.
        var next = aliases.filter {
            $0.key == row.id || $0.key.hasPrefix(FleetItem.headerPrefix) || live.isEmpty || live.contains($0.key)
        }
        if clean.isEmpty || clean == row.displayName { next.removeValue(forKey: row.id) } else { next[row.id] = clean }
        aliases = next
        app.setAliases(computerId, next)

        guard alsoClaude, !clean.isEmpty, row.runsClaude, allowInput, let c = client else { return }
        Task {
            do {
                try await c.sendInput(sessionId: row.id, bytes: Data("/rename \(clean)".utf8))
                // A separate Enter so the TUI never takes it as part of a paste.
                try await Task.sleep(nanoseconds: 150_000_000)
                try await c.sendInput(sessionId: row.id, bytes: Data("\r".utf8))
            } catch {
                toast(L10n.t("pane_rename_failed", ErrorText.describe(error)))
            }
        }
    }

    // ── approvals ──────────────────────────────────────────────────────────────

    func approve(_ a: Approval, choice: ApprovalChoice? = nil) {
        approvalAction(a) { try await $0.approve(a, choice: choice) }
    }

    func deny(_ a: Approval) { approvalAction(a) { try await $0.deny(a) } }

    func decline(_ a: Approval) {
        approvalAction(a) { try await $0.declineApproval(id: a.id, fingerprint: a.promptFingerprint) }
    }

    func answerForm(_ a: Approval, action: String?, answers: [QuestionAnswer]?, text: String?) {
        approvalAction(a) { try await $0.answerForm(a, action: action, answers: answers, text: text) }
    }

    private func approvalAction(_ a: Approval, _ block: @escaping (WmuxClient) async throws -> ApprovalResponse) {
        guard let c = client, !busyApprovals.contains(a.id) else { return }
        busyApprovals.insert(a.id)
        Task {
            do {
                _ = try await block(c)
                // Optimistically drop the card; the refetch brings it back if still pending.
                approvals.removeAll { $0.id == a.id }
            } catch let e as WmuxAPIError {
                if e.status == 401 { setUnauthorized(e.reason) }
                toast(Self.approvalErrorText(e))
            } catch {
                toast(ErrorText.describe(error))
            }
            busyApprovals.remove(a.id)
            await refreshApprovals(c)
        }
    }

    private static func approvalErrorText(_ e: WmuxAPIError) -> String {
        switch e.error {
        case "already-resolved": return L10n.t("approval_err_already_resolved")
        case "prompt-changed": return L10n.t("approval_err_prompt_changed")
        case "prompt-unverified": return L10n.t("approval_err_unverified")
        case "answer-uncertain": return L10n.t("approval_err_uncertain")
        case "agent-unavailable": return L10n.t("approval_err_agent_unavailable")
        default:
            if e.isReadOnly { return L10n.t("err_read_only") }
            if e.status == 404 || e.status == 410 { return L10n.t("approval_err_gone") }
            return ApprovalFailure(from: e).message
        }
    }

    // ── host keys / messages / teardown ────────────────────────────────────────

    func trustHostKey(_ p: HostKeyPrompt) {
        Task {
            do {
                try await app.trustHostKey(computerId: computerId, prompt: p)
                connect()
            } catch {
                phase = .unreachable(message: ErrorText.describe(error), retrying: false)
            }
        }
    }

    func toast(_ text: String) {
        let t = Toast(text: text)
        toasts.append(t)
        if toasts.count > 3 { toasts.removeFirst(toasts.count - 3) }
        Task {
            try? await Task.sleep(nanoseconds: 4_500_000_000)
            toasts.removeAll { $0.id == t.id }
        }
    }

    func dismissToast(_ t: Toast) { toasts.removeAll { $0.id == t.id } }

    func shutdown() {
        ApprovalNotifier.shared.unregister(self)
        connectTask?.cancel()
        stopLoops()
        client = nil
        syncPanes()
    }

    private static let pollNs: UInt64 = 4_000_000_000
    /// Hidden terminals kept streaming for an instant switch back.
    private static let hiddenKept = 3
}
