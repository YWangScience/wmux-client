import Foundation
import Observation

/// Grid size in cells.
struct GridSize: Equatable, Hashable {
    var cols: Int
    var rows: Int
}

/// Something that can show the terminal page (the WKWebView host). Main thread only.
@MainActor
protocol TerminalPageHost: AnyObject {
    /// Deliver page messages (terminal.js protocol) in order, in one batch.
    func postToPage(_ messages: [String])
    /// The page has booted and takes messages.
    var isPageReady: Bool { get }
}

private struct WeakHost {
    weak var ref: TerminalPageHost?
}

/// Drives one terminal emulator (xterm.js in a WKWebView). Port of the Android
/// `TerminalController`: output is queued until the page is ready, coalesced and handed to the
/// page at most once per frame (≤16 ms); the output since the last [reset] is kept (capped) so a
/// re-created web view repaints without a new snapshot.
@MainActor
@Observable
final class TerminalController {
    static let defaultFontSize: Double = 13
    static let minFontSize: Double = 6
    static let maxFontSize: Double = 36

    /// Font size in CSS px (= points). Changes from the A−/A+ buttons, menu commands and the page's
    /// fit-width all land here.
    private(set) var fontSize: Double

    /// cols/rows the view fits at its current size and the user's font size (settled, ~150 ms).
    private(set) var gridSize: GridSize?

    /// Called when [fontSize] changes (to persist it).
    @ObservationIgnored var onFontChange: ((Double) -> Void)?
    /// Called when the page reports a new [gridSize].
    @ObservationIgnored var onGridChange: ((GridSize) -> Void)?

    init(fontSize: Double? = nil) {
        self.fontSize = Self.clampFont(fontSize ?? Self.defaultFontSize)
    }

    // ── public API ─────────────────────────────────────────────────────────────

    /// Feed PTY output. Queued until the page is ready.
    func write(_ bytes: Data) {
        guard !bytes.isEmpty else { return }
        appendReplay(bytes)
        if viewReady { outbox.append(.data(bytes)) }
        scheduleFlush()
    }

    /// Clear the emulator (scrollback, modes, screen) before painting a fresh snapshot.
    func reset() {
        replay.removeAll()
        replayBytes = 0
        if viewReady {
            outbox.removeAll { if case .data = $0 { return true } else { return false } }
            outbox.append(.reset)
        }
        scheduleFlush()
    }

    /// Force the emulator grid to exactly cols×rows (the computer's PTY size). The font stays the
    /// user's; a grid larger than the view pans. [gridSize] keeps reporting what the view fits.
    func resizeTo(cols: Int, rows: Int) {
        guard cols > 0, rows > 0 else { return }
        fixedGrid = GridSize(cols: cols, rows: rows)
        if viewReady { outbox.append(.geometry(cols, rows)) }
        scheduleFlush()
    }

    /// One-shot: set the font so the current grid's width fits the view.
    func fitWidth() {
        if viewReady { outbox.append(.cmd("W")) }
        scheduleFlush()
    }

    /// Contract §4: after a snapshot whose meta says so, clear the mouse/focus reporting the replay
    /// re-armed (never ?2004 — the live shell owns bracketed paste).
    func disarmMouseAndFocus() { write(Self.disarmBytes) }

    func setFontSize(_ px: Double) {
        let v = Self.clampFont(px)
        guard v != fontSize else { return }
        fontSize = v
        onFontChange?(v)
        if viewReady { outbox.append(.font(v)) }
        scheduleFlush()
    }

    func adjustFont(by delta: Double) { setFontSize(fontSize + delta) }

    /// The palette in use app-wide; new controllers start with it, so a pane opened (or switched to)
    /// never shows the default dark palette first.
    static var currentTheme = "dark"

    /// Palette of the page ("dark" | "light"), applied live and on every (re)load.
    var theme: String = TerminalController.currentTheme {
        didSet {
            guard oldValue != theme else { return }
            onThemeChange?(theme)
            if viewReady { outbox.append(.cmd("T" + theme)) }
            scheduleFlush()
        }
    }
    @ObservationIgnored var onThemeChange: ((String) -> Void)?

    /// Whether the pane understands kitty CSI-u Shift+Enter without negotiating it (agent panes).
    var remoteAcceptsCsiU: Bool = false {
        didSet {
            guard oldValue != remoteAcceptsCsiU else { return }
            if viewReady { outbox.append(.csiU(remoteAcceptsCsiU)) }
            scheduleFlush()
        }
    }

    // ── find (⌘F) ──

    /// The page's answer to the last search: match index (-1 = none) and count (-1 = too many to
    /// count); nil before any search.
    private(set) var searchResult: (index: Int, count: Int)?

    /// Find `query` from the current match on (forward, or backward with `previous`).
    /// `incremental` keeps the current match when it still matches (search-as-you-type).
    func search(_ query: String, previous: Bool = false, caseSensitive: Bool = false, incremental: Bool = false) {
        let o: [String: Any] = ["q": query, "prev": previous, "caseSensitive": caseSensitive, "incremental": incremental]
        guard let d = try? JSONSerialization.data(withJSONObject: o), let json = String(data: d, encoding: .utf8) else { return }
        if query.isEmpty { searchResult = nil }
        command("Q" + json)
    }

    /// End the search: highlights and the match selection go away.
    func endSearch() {
        searchResult = nil
        command("q")
    }

    func onSearchResult(index: Int, count: Int) { searchResult = (index, count) }

    /// Redraw the whole screen (the window came back into view: a hidden page may not have painted
    /// what arrived meanwhile).
    func repaint() { command("V") }

    /// Ask the page for something that is not output (e.g. "p<text>" paste, "o" focus).
    func command(_ msg: String) {
        if viewReady { outbox.append(.cmd(msg)) }
        scheduleFlush()
    }

    // ── view attachment ────────────────────────────────────────────────────────

    private enum Out {
        case data(Data)
        case reset
        case geometry(Int, Int)
        case font(Double)
        case csiU(Bool)
        case cmd(String)
    }

    @ObservationIgnored private var outbox: [Out] = []
    @ObservationIgnored private var replay: [Data] = []
    @ObservationIgnored private var replayBytes = 0
    @ObservationIgnored private var fixedGrid: GridSize?
    @ObservationIgnored private weak var host: TerminalPageHost?
    /// Every live view of this terminal, oldest first (normally one; two during a layout change).
    @ObservationIgnored private var views: [WeakHost] = []
    @ObservationIgnored private var viewReady = false
    @ObservationIgnored private var flushScheduled = false
    @ObservationIgnored private var lastFlushAt: TimeInterval = 0

    /// Test builds' `buffer` probe: the bridge state as the controller sees it.
    func debugState(_ h: TerminalPageHost?) -> String {
        "attachedHere=\(host != nil && host === h) hostSet=\(host != nil) viewReady=\(viewReady) replay=\(replayBytes) outbox=\(outbox.count)"
    }

    /// A view of this terminal was created: it becomes the one the output goes to.
    func attach(_ h: TerminalPageHost) {
        views.removeAll { $0.ref == nil || $0.ref === h }
        views.append(WeakHost(ref: h))
        host = h
        viewReady = false
        outbox.removeAll()
    }

    /// A view of this terminal is going away. SwiftUI can build a terminal's new view (a layout
    /// change: the single tile shown at launch → the computer's split) before it tears the old one
    /// down, in either order; if the one going away was the current one, the newest view still
    /// alive takes over — otherwise that view would stay empty (a black pane) for good.
    func detach(_ h: TerminalPageHost) {
        views.removeAll { $0.ref == nil || $0.ref === h }
        guard host === h else { return }
        host = nil
        viewReady = false
        outbox.removeAll()
        handOver()
    }

    /// The current view is gone: hand everything to the newest view still alive (replayed at once
    /// if its page has booted, else when it does).
    private func handOver() {
        views.removeAll { $0.ref == nil }
        guard host == nil, let next = views.last?.ref else { return }
        host = next
        viewReady = false
        outbox.removeAll()
        if next.isPageReady { onViewReady(next) }
    }

    /// The page finished booting: replay the whole state in order.
    func onViewReady(_ h: TerminalPageHost) {
        // The current view went away without a detach (released): this one takes over.
        if host == nil, views.contains(where: { $0.ref === h }) { host = h }
        guard host === h else { return }
        viewReady = true
        outbox.removeAll()
        // The page loaded with whatever theme was current then; re-assert the one in effect now.
        outbox.append(.cmd("T" + theme))
        outbox.append(.font(fontSize))
        outbox.append(.csiU(remoteAcceptsCsiU))
        if let g = fixedGrid { outbox.append(.geometry(g.cols, g.rows)) }
        outbox.append(.reset)
        for chunk in replay { outbox.append(.data(chunk)) }
        scheduleFlush()
    }

    func onGridSize(cols: Int, rows: Int) {
        let g = GridSize(cols: cols, rows: rows)
        guard gridSize != g else { return }
        gridSize = g
        onGridChange?(g)
    }

    /// The page changed the font itself (fit width): record it without echoing it back.
    func onFontFromView(_ px: Double) {
        let v = Self.clampFont(px)
        guard v != fontSize else { return }
        fontSize = v
        onFontChange?(v)
    }

    private func appendReplay(_ bytes: Data) {
        replay.append(bytes)
        replayBytes += bytes.count
        while replayBytes > Self.replayCap && replay.count > 1 {
            replayBytes -= replay.removeFirst().count
        }
    }

    private func scheduleFlush() {
        guard !flushScheduled else { return }
        flushScheduled = true
        let now = ProcessInfo.processInfo.systemUptime
        let wait = min(max(lastFlushAt + Self.frame - now, 0), Self.frame)
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            MainActor.assumeIsolated { self?.flush() }
        }
    }

    private func flush() {
        flushScheduled = false
        lastFlushAt = ProcessInfo.processInfo.systemUptime
        if host == nil { handOver() }
        guard let h = host, viewReady, !outbox.isEmpty else { return }
        var budget = Self.frameBudgetBytes
        var batch: [String] = []
        while !outbox.isEmpty {
            if case .data = outbox[0] {
                if budget <= 0 { scheduleFlush(); break }
                let chunk = takeData(limit: min(Self.maxMessageBytes, budget))
                budget -= chunk.count
                batch.append("d" + chunk.base64EncodedString())
                continue
            }
            switch outbox.removeFirst() {
            case .data: break
            case .reset: batch.append("r")
            case let .geometry(c, r): batch.append(c > 0 ? "z\(c),\(r)" : "z")
            case let .font(px): batch.append("F\(Self.fmt(px))")
            case let .csiU(on): batch.append(on ? "u1" : "u0")
            case let .cmd(text): batch.append(text)
            }
        }
        if !batch.isEmpty { h.postToPage(batch) }
    }

    /// Coalesce consecutive queued output into one chunk of at most [limit] bytes.
    private func takeData(limit: Int) -> Data {
        guard case let .data(first) = outbox.removeFirst() else { return Data() }
        if first.count >= limit {
            if first.count > limit { outbox.insert(.data(first.subdata(in: first.startIndex + limit ..< first.endIndex)), at: 0) }
            return first.prefix(limit)
        }
        var merged = Data(first)
        while merged.count < limit, let head = outbox.first, case let .data(next) = head {
            outbox.removeFirst()
            let room = limit - merged.count
            if next.count > room {
                merged.append(next.prefix(room))
                outbox.insert(.data(next.subdata(in: next.startIndex + room ..< next.endIndex)), at: 0)
                break
            }
            merged.append(next)
        }
        return merged
    }

    private static func clampFont(_ v: Double) -> Double { min(max(v, minFontSize), maxFontSize) }

    private static func fmt(_ v: Double) -> String {
        v == v.rounded() ? String(Int(v)) : String(v)
    }

    private static let frame: TimeInterval = 0.016
    private static let maxMessageBytes = 256 * 1024
    private static let frameBudgetBytes = 1024 * 1024
    private static let replayCap = 8 * 1024 * 1024

    // Upstream staleReplayModeReset.ts (MIT, (c) 2025 openwong2kim) — never ?2004.
    private static let disarmBytes = Data((
        "\u{1b}[?9l" + "\u{1b}[?1000l" + "\u{1b}[?1002l" + "\u{1b}[?1003l" + "\u{1b}[?1006l" +
        "\u{1b}[?1004l" + "\u{1b}7" + "\u{1b}[?6l" + "\u{1b}[r" + "\u{1b}8"
    ).utf8)
}
