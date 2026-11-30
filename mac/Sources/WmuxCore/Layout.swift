import Foundation

// ── split view: a typed workspace layout tree ───────────────────────────────────
//
// The computer's desktop sends each workspace's split layout as `WorkspaceRow.layout` (contract
// "Workspace layout tree"). This file parses it into a typed tree and implements the pure
// operations the Mac's mirror of it needs: mirror the desktop (with the unplaced / no-layout
// fallbacks), drop sessions that are gone, collapse empty tiles, switch a tile's tab and set a
// split's ratio (local divider drags). The Mac never creates splits of its own.

/// `horizontal` lays the children side by side (columns), `vertical` stacks them (rows) — the
/// desktop's words.
public enum SplitAxis: String, Hashable, Sendable {
    case horizontal, vertical
}

/// One tab of a tile. Terminal tabs carry the session they stream; every other kind (browser,
/// editor, diff, …) is drawn as a static, disabled tab with its title.
public struct LayoutTab: Hashable, Sendable, Identifiable {
    /// The desktop's `surfaceId`, or `pty:<sessionId>` for sessions appended by the mirror.
    public var id: String
    /// `terminal`, `browser`, `editor`, `diff`, `git`, `review`, `remote-terminal` or `other`.
    public var kind: String
    /// Terminal tabs: the session. nil = a placeholder slot (spawning / not listed).
    public var sessionId: String?
    /// Non-terminal tabs: the desktop's title.
    public var title: String?

    public init(id: String, kind: String = "terminal", sessionId: String? = nil, title: String? = nil) {
        self.id = id; self.kind = kind; self.sessionId = sessionId; self.title = title
    }

    /// A terminal tab for a session the desktop's tree does not hold.
    public static func terminal(_ sessionId: String) -> LayoutTab {
        LayoutTab(id: "pty:" + sessionId, kind: "terminal", sessionId: sessionId)
    }

    public var isTerminal: Bool { kind == "terminal" }
    /// A terminal tab with a session to stream.
    public var streamable: Bool { isTerminal && sessionId != nil }
}

/// A leaf of the tree: one tile showing one of its tabs.
public struct LayoutTile: Hashable, Sendable, Identifiable {
    /// The desktop's `paneId` (or the fallback tile's id).
    public var id: String
    public var tabs: [LayoutTab]
    public var activeIndex: Int

    public init(id: String, tabs: [LayoutTab], activeIndex: Int = 0) {
        self.id = id
        self.tabs = tabs
        self.activeIndex = tabs.isEmpty ? 0 : min(max(activeIndex, 0), tabs.count - 1)
    }

    public var activeTab: LayoutTab? { tabs.indices.contains(activeIndex) ? tabs[activeIndex] : nil }
    /// The session the tile shows (nil when its active tab is not a live terminal).
    public var activeSessionId: String? { activeTab.flatMap { $0.streamable ? $0.sessionId : nil } }
    public var sessionIds: [String] { tabs.compactMap { $0.streamable ? $0.sessionId : nil } }
    public func contains(session id: String) -> Bool { tabs.contains { $0.streamable && $0.sessionId == id } }
}

/// A split: children side by side (`horizontal`) or stacked (`vertical`), sized by `sizes`
/// (fractions summing to 1, one per child).
public struct LayoutSplit: Hashable, Sendable, Identifiable {
    public var id: String
    public var axis: SplitAxis
    public var sizes: [Double]
    public var children: [LayoutNode]

    public init(id: String, axis: SplitAxis, sizes: [Double], children: [LayoutNode]) {
        self.id = id
        self.axis = axis
        self.children = children
        self.sizes = normalizeSizes(sizes, count: children.count)
    }
}

/// Sizes as fractions summing to 1, one per child; missing / bad entries become an equal share.
public func normalizeSizes(_ sizes: [Double], count: Int) -> [Double] {
    guard count > 0 else { return [] }
    guard sizes.count == count, sizes.allSatisfy({ $0.isFinite && $0 > 0 }) else {
        return Array(repeating: 1.0 / Double(count), count: count)
    }
    let sum = sizes.reduce(0, +)
    return sizes.map { $0 / sum }
}

public indirect enum LayoutNode: Hashable, Sendable {
    case tile(LayoutTile)
    case split(LayoutSplit)

    public var id: String {
        switch self {
        case .tile(let t): return t.id
        case .split(let s): return s.id
        }
    }

    /// Tiles depth-first (the desktop's reading order).
    public var tiles: [LayoutTile] {
        switch self {
        case .tile(let t): return [t]
        case .split(let s): return s.children.flatMap(\.tiles)
        }
    }
}

/// A whole workspace's tile layout (the root may be a single tile).
public struct TileLayout: Hashable, Sendable {
    public var root: LayoutNode

    public init(root: LayoutNode) { self.root = root }

    /// At most this many tiles stream at once.
    public static let maxStreamedTiles = 8

    public var tiles: [LayoutTile] { root.tiles }
    public var tileCount: Int { tiles.count }
    public func tile(_ id: String?) -> LayoutTile? { id.flatMap { id in tiles.first { $0.id == id } } }
    public func tileContaining(session id: String) -> LayoutTile? { tiles.first { $0.contains(session: id) } }
    /// Every session the layout holds (shown or in a hidden tab), depth-first.
    public var sessionIds: [String] { tiles.flatMap(\.sessionIds) }
    /// The session each tile shows, depth-first.
    public var shownSessionIds: [String] { tiles.compactMap(\.activeSessionId) }

    /// Removes empty tiles, splits with no children, and splits with a single child (replaced by
    /// that child); a child split along its parent's axis merges into it. Renormalises the sizes.
    /// nil when nothing is left.
    public func collapsed() -> TileLayout? {
        collapse(root).map { TileLayout(root: $0) }
    }

    /// Drops terminal tabs whose session is not in `live` (placeholder slots and non-terminal tabs
    /// stay), then collapses. nil when no tile is left.
    public func droppingMissing(_ live: Set<String>) -> TileLayout? {
        mapTiles { t in
            var t = t
            let activeId = t.activeTab?.id
            t.tabs = t.tabs.filter { !$0.isTerminal || $0.sessionId == nil || live.contains($0.sessionId!) }
            if let id = activeId, let i = t.tabs.firstIndex(where: { $0.id == id }) {
                t.activeIndex = i
            } else if !t.tabs.isEmpty {
                // The shown tab went away: show the first terminal (else the first tab).
                t.activeIndex = t.tabs.firstIndex(where: \.streamable) ?? min(t.activeIndex, t.tabs.count - 1)
            }
            return t
        }.collapsed()
    }

    /// Shows tab `tabId` in tile `tileId` (no-op when either is unknown).
    public func activating(tile tileId: String, tab tabId: String) -> TileLayout {
        mapTiles { t in
            guard t.id == tileId, let i = t.tabs.firstIndex(where: { $0.id == tabId }) else { return t }
            var t = t
            t.activeIndex = i
            return t
        }
    }

    /// Shows the tab holding `sessionId`, wherever it is.
    public func activating(session id: String) -> TileLayout {
        guard let t = tileContaining(session: id),
              let tab = t.tabs.first(where: { $0.streamable && $0.sessionId == id }) else { return self }
        return activating(tile: t.id, tab: tab.id)
    }

    /// Sets the sizes of split `splitId` (normalised; each child keeps at least `minFraction`).
    public func settingSizes(split splitId: String, _ sizes: [Double], minFraction: Double = 0.05) -> TileLayout {
        func go(_ n: LayoutNode) -> LayoutNode {
            switch n {
            case .tile: return n
            case .split(var s):
                if s.id == splitId, sizes.count == s.children.count {
                    s.sizes = clampSizes(normalizeSizes(sizes, count: sizes.count), min: minFraction)
                    return .split(s)
                }
                s.children = s.children.map(go)
                return .split(s)
            }
        }
        return TileLayout(root: go(root))
    }

    /// Applies `f` to every tile (structure unchanged; call `collapsed()` after emptying tiles).
    public func mapTiles(_ f: (LayoutTile) -> LayoutTile) -> TileLayout {
        func go(_ n: LayoutNode) -> LayoutNode {
            switch n {
            case .tile(let t): return .tile(f(t))
            case .split(var s):
                s.children = s.children.map(go)
                return .split(s)
            }
        }
        return TileLayout(root: go(root))
    }
}

// ── geometry: moving focus between tiles with the arrow keys ───────────────────

/// A tile's place in the unit square (x to the right, y down).
public struct TileRect: Hashable, Sendable {
    public var x: Double, y: Double, w: Double, h: Double
    public init(x: Double, y: Double, w: Double, h: Double) { self.x = x; self.y = y; self.w = w; self.h = h }
    public var maxX: Double { x + w }
    public var maxY: Double { y + h }
}

public enum FocusDirection: String, Hashable, Sendable { case left, right, up, down }

extension TileLayout {
    /// Every tile's rect in the unit square, from the split sizes.
    public var tileRects: [String: TileRect] {
        var out: [String: TileRect] = [:]
        func go(_ n: LayoutNode, _ r: TileRect) {
            switch n {
            case .tile(let t): out[t.id] = r
            case .split(let s):
                var at = 0.0
                for (i, c) in s.children.enumerated() {
                    let f = s.sizes[i]
                    if s.axis == .horizontal {
                        go(c, TileRect(x: r.x + at * r.w, y: r.y, w: f * r.w, h: r.h))
                    } else {
                        go(c, TileRect(x: r.x, y: r.y + at * r.h, w: r.w, h: f * r.h))
                    }
                    at += f
                }
            }
        }
        go(root, TileRect(x: 0, y: 0, w: 1, h: 1))
        return out
    }

    /// The tile next to `tileId` in direction `dir` (the closest one that overlaps it across that
    /// direction; ties go to the larger overlap, then the one nearer its middle). nil at an edge.
    public func neighbor(of tileId: String, toward dir: FocusDirection) -> String? {
        let rects = tileRects
        guard let cur = rects[tileId] else { return nil }
        let eps = 1e-9
        var best: (id: String, gap: Double, overlap: Double, off: Double)?
        for t in tiles where t.id != tileId {
            guard let r = rects[t.id] else { continue }
            let gap: Double, overlap: Double, off: Double
            switch dir {
            case .right, .left:
                gap = dir == .right ? r.x - cur.maxX : cur.x - r.maxX
                overlap = min(cur.maxY, r.maxY) - max(cur.y, r.y)
                off = abs((r.y + r.h / 2) - (cur.y + cur.h / 2))
            case .down, .up:
                gap = dir == .down ? r.y - cur.maxY : cur.y - r.maxY
                overlap = min(cur.maxX, r.maxX) - max(cur.x, r.x)
                off = abs((r.x + r.w / 2) - (cur.x + cur.w / 2))
            }
            guard gap > -eps, overlap > eps else { continue }
            if let b = best {
                if gap < b.gap - eps || (abs(gap - b.gap) <= eps && (overlap > b.overlap + eps || (abs(overlap - b.overlap) <= eps && off < b.off))) {
                    best = (t.id, gap, overlap, off)
                }
            } else {
                best = (t.id, gap, overlap, off)
            }
        }
        return best?.id
    }
}

/// Each fraction at least `min` (when possible), summing to 1.
func clampSizes(_ s: [Double], min lo: Double) -> [Double] {
    guard s.count > 1, lo * Double(s.count) < 1 else { return s }
    var out = s.map { Swift.max($0, lo) }
    let excess = out.reduce(0, +) - 1
    if excess > 1e-12 {
        // Take the excess from the children above the floor, in proportion to their room.
        let room = out.map { $0 - lo }
        let total = room.reduce(0, +)
        if total > 0 { out = out.enumerated().map { $0.element - excess * room[$0.offset] / total } }
    }
    return out
}

private func collapse(_ n: LayoutNode) -> LayoutNode? {
    switch n {
    case .tile(let t):
        return t.tabs.isEmpty ? nil : .tile(LayoutTile(id: t.id, tabs: t.tabs, activeIndex: t.activeIndex))
    case .split(let s):
        var kids: [LayoutNode] = []
        var sizes: [Double] = []
        let norm = normalizeSizes(s.sizes, count: s.children.count)
        for (i, c) in s.children.enumerated() {
            guard let k = collapse(c) else { continue }
            // A child split along the same axis merges into this one (its share splits by its sizes).
            if case .split(let inner) = k, inner.axis == s.axis {
                for (j, g) in inner.children.enumerated() {
                    kids.append(g)
                    sizes.append(norm[i] * inner.sizes[j])
                }
            } else {
                kids.append(k)
                sizes.append(norm[i])
            }
        }
        if kids.isEmpty { return nil }
        if kids.count == 1 { return kids[0] }
        return .split(LayoutSplit(id: s.id, axis: s.axis, sizes: sizes, children: kids))
    }
}

// ── the desktop's tree ──────────────────────────────────────────────────────────

/// `WorkspaceRow.layout`, typed. Split ids are derived from their position (`split:0.1`), so they
/// stay the same across polls while the desktop's arrangement does.
public struct DesktopLayout: Hashable, Sendable {
    public var root: LayoutNode
    /// The desktop's focused pane (a tile id), when it is a leaf of `root`.
    public var activePaneId: String?
    /// Sessions of the workspace that no leaf holds (stashed / not placed yet).
    public var unplaced: [String]

    public init(root: LayoutNode, activePaneId: String? = nil, unplaced: [String] = []) {
        self.root = root; self.activePaneId = activePaneId; self.unplaced = unplaced
    }

    static let knownKinds: Set<String> = ["terminal", "browser", "editor", "diff", "git", "review", "remote-terminal", "other"]

    /// Parses the contract's `{root, activePaneId?, unplaced}`; nil when `root` is missing or not a
    /// node. Malformed children / tabs are skipped; unknown kinds read as `other`.
    public init?(json o: JSONObject) {
        var seenTiles = Set<String>()
        var seenTabs = Set<String>()
        var seenSessions = Set<String>()
        func node(_ v: JSONValue, _ path: String, _ depth: Int) -> LayoutNode? {
            guard depth <= 32, let n = v.objectValue else { return nil }
            switch n.str("kind") {
            case "split":
                let dir: SplitAxis = n.str("direction") == "vertical" ? .vertical : .horizontal
                let rawKids = n.arr("children") ?? []
                let rawSizes = n.arr("sizes")?.map { $0.doubleValue ?? .nan } ?? []
                var kids: [LayoutNode] = []
                var sizes: [Double] = []
                for (i, c) in rawKids.enumerated() {
                    guard let k = node(c, path + "." + String(i), depth + 1) else { continue }
                    kids.append(k)
                    sizes.append(rawSizes.count == rawKids.count ? rawSizes[i] : .nan)
                }
                if kids.isEmpty { return nil }
                return .split(LayoutSplit(id: "split:" + path, axis: dir, sizes: sizes, children: kids))
            case "leaf":
                guard let paneId = n.text("paneId"), seenTiles.insert(paneId).inserted else { return nil }
                var tabs: [LayoutTab] = []
                var activeId: String?
                let rawTabs = n.arr("surfaces") ?? []
                let active = n.int("activeIndex")
                for (i, s) in rawTabs.enumerated() {
                    guard let so = s.objectValue, let sid = so.text("surfaceId"), seenTabs.insert(sid).inserted else { continue }
                    var kind = so.str("kind") ?? "other"
                    if !Self.knownKinds.contains(kind) { kind = "other" }
                    var pty = kind == "terminal" ? so.text("ptyId") : nil
                    if let p = pty, !seenSessions.insert(p).inserted { pty = nil }
                    let tab = LayoutTab(id: sid, kind: kind, sessionId: pty, title: kind == "terminal" ? nil : so.str("title"))
                    tabs.append(tab)
                    if i == active { activeId = sid }
                }
                // The desktop's focused tab when it is a terminal, else the first terminal.
                let activeTab = tabs.first { $0.id == activeId }
                let index: Int
                if let a = activeTab, a.streamable {
                    index = tabs.firstIndex(of: a)!
                } else if let first = tabs.firstIndex(where: \.streamable) {
                    index = first
                } else {
                    index = activeTab.flatMap { tabs.firstIndex(of: $0) } ?? 0
                }
                return .tile(LayoutTile(id: paneId, tabs: tabs, activeIndex: index))
            default:
                return nil
            }
        }
        guard let rootV = o["root"], let root = node(rootV, "0", 1) else { return nil }
        self.root = root
        let ap = o.text("activePaneId")
        activePaneId = ap.flatMap { seenTiles.contains($0) ? $0 : nil }
        unplaced = (o.strings("unplaced") ?? []).filter { !seenSessions.contains($0) }
    }
}

extension WorkspaceRow {
    /// The desktop's layout tree, typed (nil when absent or unreadable).
    public var desktopLayout: DesktopLayout? { layout.flatMap { DesktopLayout(json: $0) } }
}

/// The layout the Mac shows for a workspace while it mirrors the computer:
/// - with the desktop's tree: that tree, minus terminal tabs whose session is not in `live`; the
///   workspace's `sessions` the tree does not hold (`unplaced`, daemon-only panes) are appended as
///   tabs of the last tile (a new tile when the tree is left empty);
/// - without one (desktop not attached / old daemon): one tile with `sessions` as tabs.
/// `sessions` is the workspace's session ids in sidebar order. nil when there is nothing to show.
public func mirrorLayout(desktop: DesktopLayout?, sessions: [String], live: Set<String>? = nil,
                         fallbackTileId: String) -> TileLayout? {
    let live = live ?? Set(sessions)
    var base: TileLayout?
    if let d = desktop {
        base = TileLayout(root: d.root).droppingMissing(live)
    }
    let held = Set(base?.sessionIds ?? [])
    var extra: [String] = []
    var seen = held
    for s in sessions where live.contains(s) && seen.insert(s).inserted { extra.append(s) }
    if extra.isEmpty { return base }
    guard var lay = base, let last = lay.tiles.last else {
        return TileLayout(root: .tile(LayoutTile(id: fallbackTileId, tabs: extra.map(LayoutTab.terminal), activeIndex: 0)))
    }
    lay = lay.mapTiles { t in
        guard t.id == last.id else { return t }
        var t = t
        let hadTerminal = t.activeSessionId != nil
        t.tabs += extra.map(LayoutTab.terminal)
        // A last tile that showed nothing streamable (a browser tab) shows the first appended terminal.
        if !hadTerminal, let i = t.tabs.firstIndex(where: \.streamable) { t.activeIndex = i }
        return t
    }
    return lay
}
