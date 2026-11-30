import Foundation

/// `GET /api/workspaces` — the daemon's live-pane roster per workspace, plus (while the desktop app
/// is attached) the desktop sidebar's own view: manual order, pinned, colour, split layout.
/// Every desktop field is optional — absent means "the desktop did not say".
public struct WorkspacesReply: JSONObjectDecodable, Hashable, Sendable {
    public var workspaces: [WorkspaceRow]
    /// The workspace the desktop is showing, when it is one of the listed rows.
    public var activeWorkspaceId: String?

    public init(workspaces: [WorkspaceRow] = [], activeWorkspaceId: String? = nil) {
        self.workspaces = workspaces
        self.activeWorkspaceId = activeWorkspaceId
    }

    public init?(json o: JSONObject) {
        workspaces = o.list("workspaces") { WorkspaceRow(json: $0) } ?? []
        activeWorkspaceId = o.text("activeWorkspaceId")
    }
}

public struct WorkspaceRow: JSONObjectDecodable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var panes: [WorkspacePane]
    /// Position in the desktop's manual list (0-based). Sort by it to mirror the sidebar.
    public var order: Int?
    public var pinned: Bool?
    /// Colour tag id (`red`, `blue`, …); unknown ids are treated as untagged.
    public var color: String?
    public var gitBranch: String?
    /// A sidebar workspace with no live pane (nothing to open).
    public var empty: Bool?
    /// Fan-out task drawn indented under `ownerWorkspaceId` (the only nesting signal).
    public var nested: Bool?
    public var ownerWorkspaceId: String?
    /// Desktop split layout; see `sessionOrder()`. Kept raw: only the leaf order is needed.
    public var layout: JSONObject?

    public init(id: String, name: String = "", panes: [WorkspacePane] = [], order: Int? = nil,
                pinned: Bool? = nil, color: String? = nil, gitBranch: String? = nil, empty: Bool? = nil,
                nested: Bool? = nil, ownerWorkspaceId: String? = nil, layout: JSONObject? = nil) {
        self.id = id; self.name = name; self.panes = panes; self.order = order; self.pinned = pinned
        self.color = color; self.gitBranch = gitBranch; self.empty = empty; self.nested = nested
        self.ownerWorkspaceId = ownerWorkspaceId; self.layout = layout
    }

    public init?(json o: JSONObject) {
        guard let id = o.text("id") else { return nil }
        self.init(
            id: id, name: o.str("name") ?? "", panes: o.list("panes") { WorkspacePane(json: $0) } ?? [],
            order: o.int("order"), pinned: o.bool("pinned"), color: o.str("color"), gitBranch: o.str("gitBranch"),
            empty: o.bool("empty"), nested: o.bool("nested"), ownerWorkspaceId: o.text("ownerWorkspaceId"),
            layout: o.obj("layout")
        )
    }

    /// Name as the desktop shows it (fan-out task workspaces drop their stored `wtask: ` prefix).
    public var displayName: String {
        let n = name.hasPrefix("wtask: ") ? String(name.dropFirst("wtask: ".count)) : name
        return n.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Session ids in the desktop sidebar's order: the layout's leaf panes depth-first, each pane's
    /// terminal tabs in tab order, then `unplaced` (stashed) sessions, then any `panes[]` entry the
    /// tree did not mention. Without a layout: `panes[]` order.
    public func sessionOrder() -> [String] {
        var out: [String] = []
        var seen = Set<String>()
        func add(_ s: String) { if seen.insert(s).inserted { out.append(s) } }
        func collect(_ node: JSONValue, _ depth: Int) {
            guard depth <= 32, let o = node.objectValue else { return }
            switch o.str("kind") {
            case "split": o.arr("children")?.forEach { collect($0, depth + 1) }
            case "leaf": o.arr("surfaces")?.forEach { s in if let p = s.objectValue?.str("ptyId") { add(p) } }
            default: break
            }
        }
        if let lay = layout {
            if let root = lay["root"] { collect(root, 0) }
            lay.arr("unplaced")?.forEach { if let s = $0.stringValue { add(s) } }
        }
        panes.forEach { add($0.sessionId) }
        return out
    }
}

public struct WorkspacePane: JSONObjectDecodable, Hashable, Sendable {
    public var sessionId: String
    public var paneId: String?
    public var paneName: String?
    public var surfaceTitle: String?

    public init(sessionId: String, paneId: String? = nil, paneName: String? = nil, surfaceTitle: String? = nil) {
        self.sessionId = sessionId
        self.paneId = paneId
        self.paneName = paneName
        self.surfaceTitle = surfaceTitle
    }

    public init?(json o: JSONObject) {
        guard let s = o.text("sessionId") else { return nil }
        self.init(sessionId: s, paneId: o.text("paneId"), paneName: o.str("paneName"), surfaceTitle: o.str("surfaceTitle"))
    }
}
