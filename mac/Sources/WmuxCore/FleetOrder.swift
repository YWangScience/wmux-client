import Foundation

/// One group of the Fleet list: a workspace and its panes.
public struct WorkspaceGroup: Hashable, Sendable, Identifiable {
    /// `workspaceId ?? workspace ?? ""` — the key `PaneOrder.groups` stores.
    public var key: String
    public var name: String?
    public var workspaceId: String?
    public var rows: [SessionRow]
    /// Desktop sidebar fields (when the computer's desktop app is attached).
    public var pinned: Bool
    public var color: String?
    /// A fan-out task workspace drawn under its owner.
    public var nested: Bool

    public var id: String { key }

    public init(key: String, name: String?, workspaceId: String?, rows: [SessionRow],
                pinned: Bool = false, color: String? = nil, nested: Bool = false) {
        self.key = key; self.name = name; self.workspaceId = workspaceId; self.rows = rows
        self.pinned = pinned; self.color = color; self.nested = nested
    }
}

/// The user's local ordering of one computer's Fleet list (the daemon has no reorder API).
/// `groups` are group keys, `panes` session ids. Anything not listed goes after the listed ones,
/// in server order; ids that no longer exist are dropped the next time the order is saved.
public struct PaneOrder: Codable, Hashable, Sendable {
    public var groups: [String]
    public var panes: [String]

    public init(groups: [String] = [], panes: [String] = []) {
        self.groups = groups
        self.panes = panes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        groups = (try? c.decodeIfPresent([String].self, forKey: .groups)) ?? []
        panes = (try? c.decodeIfPresent([String].self, forKey: .panes)) ?? []
    }

    public var isEmpty: Bool { groups.isEmpty && panes.isEmpty }
}

/// Group sessions by workspace, in first-seen order (the daemon's order).
public func groupByWorkspace(_ rows: [SessionRow]) -> [WorkspaceGroup] {
    var keys: [String] = []
    var map: [String: [SessionRow]] = [:]
    for r in rows {
        let k = r.workspaceId ?? r.workspace ?? ""
        if map[k] == nil { keys.append(k); map[k] = [] }
        map[k]!.append(r)
    }
    return keys.map { k in
        let list = map[k]!
        let first = list[0]
        return WorkspaceGroup(key: k, name: first.workspace.nonBlank, workspaceId: first.workspaceId, rows: list)
    }
}

/// The Fleet list's default grouping and order, mirroring the computer's sidebar: pinned
/// workspaces first, then the desktop's manual order; a nested fan-out task right after its
/// owner; inside a workspace, panes in the layout's order (`WorkspaceRow.sessionOrder()`).
/// Sessions no workspace row lists follow, grouped as before. Without `/api/workspaces` data this
/// is exactly `groupByWorkspace`. A local drag order (`applyOrder`) still wins over this.
public func groupForFleet(_ rows: [SessionRow], _ ws: WorkspacesReply?) -> [WorkspaceGroup] {
    let workspaces = (ws?.workspaces ?? []).filter { $0.empty != true }
    if workspaces.isEmpty { return groupByWorkspace(rows) }
    var byId: [String: SessionRow] = [:]
    for r in rows where byId[r.id] == nil { byId[r.id] = r }
    var used = Set<String>()
    let sorted = workspaces.enumerated().sorted { a, b in
        let pa = a.element.pinned == true ? 0 : 1, pb = b.element.pinned == true ? 0 : 1
        if pa != pb { return pa < pb }
        let oa = a.element.order ?? Int.max, ob = b.element.order ?? Int.max
        if oa != ob { return oa < ob }
        return a.offset < b.offset
    }.map { $0.element }
    let ids = Set(sorted.map { $0.id })
    var out: [WorkspaceGroup] = []

    func add(_ w: WorkspaceRow, nested: Bool) {
        let list = w.sessionOrder().compactMap { byId[$0] }.filter { used.insert($0.id).inserted }
        guard let first = list.first else { return }
        var name = w.displayName
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { name = first.workspace.nonBlank ?? "" }
        out.append(WorkspaceGroup(
            key: w.id, name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : name,
            workspaceId: w.id, rows: list, pinned: w.pinned == true, color: w.color, nested: nested
        ))
    }

    for w in sorted {
        let isChild = w.nested == true && w.ownerWorkspaceId != nil && ids.contains(w.ownerWorkspaceId!)
        if isChild { continue }
        add(w, nested: false)
        for c in sorted where c.nested == true && c.ownerWorkspaceId == w.id { add(c, nested: true) }
    }

    let rest = rows.filter { !used.contains($0.id) }
    for g in groupByWorkspace(rest) {
        if let i = out.firstIndex(where: { $0.key == g.key }) {
            out[i].rows += g.rows
        } else {
            out.append(g)
        }
    }
    return out
}

/// Sorts `groups` (and the rows inside each) by the saved `order`. Groups / panes the order does
/// not know keep their server order and go after the known ones; unknown ids in `order` are ignored.
public func applyOrder(_ groups: [WorkspaceGroup], _ order: PaneOrder) -> [WorkspaceGroup] {
    if order.isEmpty { return groups }
    var gIdx: [String: Int] = [:]
    for (i, k) in order.groups.enumerated() where gIdx[k] == nil { gIdx[k] = i }
    var pIdx: [String: Int] = [:]
    for (i, k) in order.panes.enumerated() where pIdx[k] == nil { pIdx[k] = i }
    func stable<T>(_ items: [T], _ rank: (T) -> Int) -> [T] {
        items.enumerated().sorted { a, b in
            let ra = rank(a.element), rb = rank(b.element)
            return ra != rb ? ra < rb : a.offset < b.offset
        }.map { $0.element }
    }
    return stable(groups) { gIdx[$0.key] ?? Int.max }.map { g in
        var g = g
        g.rows = stable(g.rows) { pIdx[$0.id] ?? Int.max }
        return g
    }
}

/// The order exactly as displayed — saving this also prunes ids that no longer exist.
public func toPaneOrder(_ groups: [WorkspaceGroup]) -> PaneOrder {
    PaneOrder(groups: groups.map { $0.key }, panes: groups.flatMap { $0.rows.map { $0.id } })
}

extension Array where Element == WorkspaceGroup {
    /// The order exactly as displayed (see `toPaneOrder(_:)`).
    public func toPaneOrder() -> PaneOrder { WmuxCore.toPaneOrder(self) }
}

/// Moves pane `fromId` to the slot of `toId`; nil unless both are in the same group.
public func movePane(_ groups: [WorkspaceGroup], fromId: String, toId: String) -> [WorkspaceGroup]? {
    guard let gi = groups.firstIndex(where: { $0.rows.contains { $0.id == fromId } }) else { return nil }
    var rows = groups[gi].rows
    guard let from = rows.firstIndex(where: { $0.id == fromId }),
          let to = rows.firstIndex(where: { $0.id == toId }), from != to else { return nil }
    rows.insert(rows.remove(at: from), at: to)
    var out = groups
    out[gi].rows = rows
    return out
}

/// Moves group `fromKey` to the slot of group `toKey`; nil if either is missing.
public func moveGroup(_ groups: [WorkspaceGroup], fromKey: String, toKey: String) -> [WorkspaceGroup]? {
    guard let from = groups.firstIndex(where: { $0.key == fromKey }),
          let to = groups.firstIndex(where: { $0.key == toKey }), from != to else { return nil }
    var out = groups
    out.insert(out.remove(at: from), at: to)
    return out
}

/// Moves group `key` up (delta < 0) or down (delta > 0) by one; nil at either end.
public func moveGroupBy(_ groups: [WorkspaceGroup], key: String, delta: Int) -> [WorkspaceGroup]? {
    guard let from = groups.firstIndex(where: { $0.key == key }) else { return nil }
    let to = from + max(-1, min(1, delta))
    guard groups.indices.contains(to), to != from else { return nil }
    return moveGroup(groups, fromKey: key, toKey: groups[to].key)
}

public let paneNameMax = 64

/// One line, no control characters, collapsed whitespace, trimmed, at most `paneNameMax` UTF-16 units.
public func sanitizePaneName(_ raw: String) -> String {
    var flat = String.UnicodeScalarView()
    for u in raw.unicodeScalars {
        let v = u.value
        let isControl = v < 0x20 || (0x7F...0x9F).contains(v)
        flat.append(isControl || v == 0x2028 || v == 0x2029 || CharacterSet.whitespacesAndNewlines.contains(u) ? " " : u)
    }
    var s = String(flat).split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
    if s.utf16.count > paneNameMax {
        var units = Array(s.utf16.prefix(paneNameMax))
        if let last = units.last, UTF16.isLeadSurrogate(last) { units.removeLast() }
        s = String(decoding: units, as: UTF16.self)
        while s.last == " " { s.removeLast() }
    }
    return s
}
