import Foundation

// ── flat Fleet list: group headers and panes as rows of one list ────────────────

/// One row of the Fleet sidebar when group headers are list rows too, so a native list `.onMove`
/// can drag whole workspace groups as well as panes.
public enum FleetItem: Hashable, Sendable {
    case header(key: String)
    case row(id: String, group: String)

    /// Stable list identity (headers can't collide with session ids).
    public var listId: String {
        switch self {
        case .header(let key): return FleetItem.headerPrefix + key
        case .row(let id, _): return id
        }
    }

    public static let headerPrefix = "group:"
}

public func flattenFleet(_ groups: [WorkspaceGroup]) -> [FleetItem] {
    groups.flatMap { g in [FleetItem.header(key: g.key)] + g.rows.map { FleetItem.row(id: $0.id, group: g.key) } }
}

/// Applies a native list move (`from` item index → insert before `to`, 0...items.count) over
/// [flattenFleet]. A header moves its whole group: it lands before the first other group header at
/// or after `to` (dropping inside a group puts it after that group). A pane moves within its own
/// group only; a drop outside it returns nil (workspace membership belongs to the computer).
public func applyFleetMove(_ groups: [WorkspaceGroup], from: Int, to: Int) -> [WorkspaceGroup]? {
    let items = flattenFleet(groups)
    guard items.indices.contains(from), to >= 0, to <= items.count, to != from, to != from + 1 else { return nil }
    switch items[from] {
    case .header(let key):
        guard let gi = groups.firstIndex(where: { $0.key == key }) else { return nil }
        var rest = groups
        let moving = rest.remove(at: gi)
        var insertAt = rest.count
        for (pos, item) in items.enumerated() where pos >= to {
            if case .header(let k) = item, k != key, let ri = rest.firstIndex(where: { $0.key == k }) {
                insertAt = ri
                break
            }
        }
        rest.insert(moving, at: insertAt)
        return rest.map(\.key) == groups.map(\.key) ? nil : rest
    case .row(let id, let gk):
        guard let gi = groups.firstIndex(where: { $0.key == gk }),
              let headerPos = items.firstIndex(of: .header(key: gk)) else { return nil }
        let first = headerPos + 1, end = first + groups[gi].rows.count   // rows occupy first..<end
        guard to >= first, to <= end else { return nil }
        var rows = groups[gi].rows
        guard let old = rows.firstIndex(where: { $0.id == id }) else { return nil }
        let r = rows.remove(at: old)
        var dest = to - first
        if dest > old { dest -= 1 }
        guard dest != old else { return nil }
        rows.insert(r, at: dest)
        var out = groups
        out[gi].rows = rows
        return out
    }
}
