import Foundation

/// Keyboard navigation over the Fleet list's flat terminal order (Go menu).
public enum FleetNavigation {
    /// Session ids in sidebar order, across workspaces.
    public static func flatOrder(_ groups: [WorkspaceGroup]) -> [String] { groups.flatMap { $0.rows.map(\.id) } }

    /// The id `step` places after `current` (wrapping); the first (step > 0) or last (step < 0) id
    /// when `current` is not in the list. nil for an empty list.
    public static func step(_ ids: [String], from current: String?, by step: Int) -> String? {
        guard !ids.isEmpty else { return nil }
        guard let c = current, let i = ids.firstIndex(of: c) else { return step >= 0 ? ids.first : ids.last }
        let n = ids.count
        return ids[((i + step) % n + n) % n]
    }

    /// The first id after `current` (wrapping, `current` itself last) that satisfies `match`.
    public static func next(_ ids: [String], after current: String?, where match: (String) -> Bool) -> String? {
        guard !ids.isEmpty else { return nil }
        let start = current.flatMap { ids.firstIndex(of: $0) } ?? -1
        for k in 1...ids.count {
            let id = ids[((start + k) % ids.count + ids.count) % ids.count]
            if match(id) { return id }
        }
        return nil
    }
}
