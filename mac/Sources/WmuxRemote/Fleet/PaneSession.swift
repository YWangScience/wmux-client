import Foundation
import Observation
import WmuxCore

/// Latest agent state for a pane, from `/api/sessions` `liveness` or an SSE liveness frame.
struct LiveState: Equatable {
    var state: String
    var agent: String? = nil
    var tool: String? = nil
    var at: Int64 = 0
}

/// One open pane: its SSE stream, terminal state, strictly-ordered input queue and resize
/// negotiation. Port of the Android `PaneSession`. Owned by the [FleetModel], so the stream
/// survives the terminal view being re-created.
@MainActor
@Observable
final class PaneSession {
    let sessionId: String
    @ObservationIgnored let client: WmuxClient
    let controller: TerminalController

    // state
    private(set) var conn: ConnState = .connecting
    private(set) var connMessage: String?
    private(set) var ended = false
    private(set) var liveness: LiveState?
    /// Bytes of earlier history the snapshot left out (meta `truncated`).
    private(set) var omittedBytes: Int64?
    /// PTY geometry we render at.
    private(set) var cols: Int?
    private(set) var rows: Int?
    /// The desk is showing this pane and owns its size (409 desk-owns-size).
    private(set) var deskOwnsSize = false
    /// The daemon refused input with 403 even though config said otherwise.
    private(set) var inputRefused = false

    @ObservationIgnored private let inputAllowed: () -> Bool
    @ObservationIgnored private let onMessage: (String) -> Void
    @ObservationIgnored private let onUnauthorized: (String?) -> Void

    @ObservationIgnored private var streamTask: Task<Void, Never>?
    @ObservationIgnored private var inputTask: Task<Void, Never>?
    /// Typed chunks waiting for the POST in flight; sent as one body (InputCoalescer).
    @ObservationIgnored private var inputQueue: [Data] = []
    @ObservationIgnored private var resizeDebounce: Task<Void, Never>?
    @ObservationIgnored private var resizeTask: Task<Void, Never>?
    /// Bumped on every stream (re)open: a reconnect is worth one fresh resize.
    @ObservationIgnored private var streamEpoch = 0
    @ObservationIgnored private var lastResizeKey: (GridSize, Int)?
    @ObservationIgnored private var resizeRouteMissing = false
    @ObservationIgnored private var disarmAfterSnapshot = false
    @ObservationIgnored private var lastToast: [String: TimeInterval] = [:]
    @ObservationIgnored private var closed = false

    init(
        sessionId: String,
        client: WmuxClient,
        fontSize: Double?,
        inputAllowed: @escaping () -> Bool,
        onMessage: @escaping (String) -> Void,
        onUnauthorized: @escaping (String?) -> Void,
        onFontChange: @escaping (Double) -> Void
    ) {
        self.sessionId = sessionId
        self.client = client
        self.controller = TerminalController(fontSize: fontSize)
        self.inputAllowed = inputAllowed
        self.onMessage = onMessage
        self.onUnauthorized = onUnauthorized
        controller.onFontChange = onFontChange

        streamTask = Task { [weak self] in
            guard let events = self?.client.paneStream(sessionId: sessionId) else { return }
            for await ev in events {
                guard let self, !Task.isCancelled else { return }
                self.onEvent(ev)
            }
        }
        observeGrid()
    }

    /// Typed bytes from the terminal. Queued and sent one at a time, in order.
    func onInput(_ bytes: Data) {
        guard !bytes.isEmpty, !ended else { return }
        if !inputAllowed() || inputRefused {
            toast("input_disabled_short")
            return
        }
        inputQueue.append(bytes)
        pumpInput()
    }

    func close() {
        guard !closed else { return }
        closed = true
        inputQueue.removeAll()
        inputTask?.cancel()
        streamTask?.cancel()
        resizeDebounce?.cancel()
        resizeTask?.cancel()
    }

    // ── stream ─────────────────────────────────────────────────────────────────

    private func onEvent(_ ev: PaneEvent) {
        switch ev {
        case let .meta(m):
            controller.resizeTo(cols: m.cols, rows: m.rows)
            cols = m.cols
            rows = m.rows
            if !m.resize {
                omittedBytes = (m.truncated && m.omittedBytes > 0) ? m.omittedBytes : nil
                disarmAfterSnapshot = m.shouldDisarmMouse
            }
        case let .snapshot(bytes):
            controller.reset()
            controller.write(bytes)
            if disarmAfterSnapshot { controller.disarmMouseAndFocus() }
            disarmAfterSnapshot = false
        case let .data(bytes):
            controller.write(bytes)
        case .exit:
            ended = true
        case let .liveness(state, agent, at):
            liveness = LiveState(state: state, agent: agent, tool: nil, at: at)
        case let .connection(state, message):
            conn = state
            connMessage = message
            switch state {
            case .open:
                streamEpoch += 1
                scheduleResize()
            case .unauthorized:
                onUnauthorized(message)
            case .closed:
                ended = true
            default:
                break
            }
        }
    }

    // ── input ──────────────────────────────────────────────────────────────────

    /// One POST at a time, in order; whatever was typed while it was in flight goes out as the next
    /// single body. A refused body (409) is dropped on its own — later keys are never merged into it.
    private func pumpInput() {
        guard inputTask == nil else { return }
        inputTask = Task { [weak self] in
            while true {
                guard let self, !self.closed else { return }
                guard let body = InputCoalescer.takeBatch(&self.inputQueue) else {
                    self.inputTask = nil
                    return
                }
                await self.deliver(body)
            }
        }
    }

    private func deliver(_ bytes: Data) async {
        do {
            try await client.sendInput(sessionId: sessionId, bytes: bytes)
        } catch is CancellationError {
            return
        } catch let e as WmuxAPIError {
            switch (e.status, e.error) {
            case (409, "terminal-prompt-active"): toast("input_prompt_active")
            case (409, "folder-trust"): toast("input_folder_trust")
            case (403, _):
                inputRefused = true
                toast("input_disabled_short")
            case (404, _):
                ended = true
                toast("pane_gone")
            case (401, _): onUnauthorized(e.reason)
            default: onMessage(L10n.t("input_failed", ErrorText.describe(e)))
            }
        } catch {
            // Not retried: the request may have reached the daemon, and a doubled keystroke is
            // worse than a dropped one the user can see.
            toast("input_not_sent")
        }
    }

    // ── resize negotiation ─────────────────────────────────────────────────────

    /// Something on our side changed (the window came to the front): forget the last answer and ask
    /// for our grid again — another device (the tablet) may have resized the pane meanwhile. The
    /// desk still wins while it shows the pane (409).
    func reassertSize() {
        lastResizeKey = nil
        scheduleResize()
    }

    private func observeGrid() {
        controller.onGridChange = { [weak self] _ in self?.scheduleResize() }
    }

    /// combine(gridSize, streamEpoch).debounce(400 ms).distinctUntilChanged().collectLatest { … }
    private func scheduleResize() {
        resizeDebounce?.cancel()
        resizeDebounce = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.resizeDebounceNs)
            guard !Task.isCancelled, let self else { return }
            guard let grid = self.controller.gridSize, self.streamEpoch > 0 else { return }
            if let last = self.lastResizeKey, last.0 == grid, last.1 == self.streamEpoch { return }
            self.lastResizeKey = (grid, self.streamEpoch)
            self.resizeTask?.cancel()
            self.resizeTask = Task { [weak self] in await self?.negotiate(grid) }
        }
    }

    private func negotiate(_ grid: GridSize) async {
        if resizeRouteMissing || ended { return }
        // A grid this small means the view is not laid out (or collapsed), not that the user wants
        // a tiny PTY: never push it to the computer, it hard-wraps the pane there.
        if grid.cols < Self.minSaneCols || grid.rows < Self.minSaneRows { return }
        let c = min(max(grid.cols, Self.minResizeCols), Self.maxResizeDim)
        let r = min(max(grid.rows, Self.minResizeRows), Self.maxResizeDim)
        if cols == c && rows == r && !deskOwnsSize { return }
        for _ in 0 ..< Self.maxResizeTries {
            if Task.isCancelled { return }
            let result = await client.resize(sessionId: sessionId, cols: c, rows: r)
            if Task.isCancelled { return }
            switch result {
            case let .ok(oc, or):
                controller.resizeTo(cols: oc, rows: or)
                cols = oc; rows = or; deskOwnsSize = false
                return
            case let .deskOwns(dc, dr):
                // The answer, not an error: render at the desk's size; ask again only when our
                // viewport changes or the stream reconnects.
                controller.resizeTo(cols: dc, rows: dr)
                cols = dc; rows = dr; deskOwnsSize = true
                return
            case let .tooOften(tc, tr, retryAfterMs):
                if let tc, let tr { controller.resizeTo(cols: tc, rows: tr) }
                let ms = min(max(retryAfterMs, 100), 5_000)
                try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
            case .unsupported:
                // Pre-resize daemon (or pane gone): render at the pane's own size, stop asking.
                resizeRouteMissing = true
                return
            case .failed:
                return
            }
        }
    }

    private func toast(_ key: String) {
        let now = ProcessInfo.processInfo.systemUptime
        if now - (lastToast[key] ?? -100) < 3 { return }
        lastToast[key] = now
        onMessage(L10n.t(key))
    }

    private static let resizeDebounceNs: UInt64 = 400_000_000
    private static let minSaneCols = 10
    private static let minSaneRows = 4
    private static let minResizeCols = 40
    private static let minResizeRows = 8
    private static let maxResizeDim = 1000
    private static let maxResizeTries = 4
}
