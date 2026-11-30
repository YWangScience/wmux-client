import AppKit
import SwiftUI
import WmuxCore

/// "Pane Layout" setting: show a workspace's terminals the way the computer arranges them, or one
/// terminal per page (the original view).
enum PaneLayoutMode: String, CaseIterable, Identifiable {
    case mirror, single

    static let storageKey = "paneLayoutMode"

    static var current: PaneLayoutMode {
        PaneLayoutMode(rawValue: UserDefaults.standard.string(forKey: storageKey) ?? "") ?? .mirror
    }

    var id: String { rawValue }
    var label: String { L10n.t(self == .mirror ? "pane_layout_mirror" : "pane_layout_single") }
}

/// A node of the shown workspace's layout: a tile, or a split of further nodes.
struct LayoutNodeView: View {
    let fleet: FleetModel
    let node: LayoutNode
    /// More than one tile on screen (tiles then get a focus outline).
    let multi: Bool
    let theme: String

    var body: some View {
        switch node {
        case .tile(let t):
            TileView(fleet: fleet, tile: t, multi: multi, theme: theme)
        case .split(let s):
            SplitNodeView(fleet: fleet, split: s, multi: multi, theme: theme)
        }
    }
}

/// Children side by side or stacked, in the computer's proportions, with draggable 1 px dividers
/// (local only: a drag is not sent to the computer and not kept across launches).
struct SplitNodeView: View {
    let fleet: FleetModel
    let split: LayoutSplit
    let multi: Bool
    let theme: String
    /// Sizes while a divider is being dragged.
    @State private var live: [Double]?
    @State private var dragStart: [Double]?

    static let handle: CGFloat = 5
    static let minTile: CGFloat = 80

    var body: some View {
        GeometryReader { geo in
            let horizontal = split.axis == .horizontal
            let n = split.children.count
            let total = horizontal ? geo.size.width : geo.size.height
            let avail = max(0, total - Self.handle * CGFloat(n - 1))
            let sizes = live ?? split.sizes
            let stack = Group {
                ForEach(Array(split.children.enumerated()), id: \.element.id) { i, child in
                    AnyView(LayoutNodeView(fleet: fleet, node: child, multi: multi, theme: theme))
                        .frame(width: horizontal ? avail * sizes[i] : nil, height: horizontal ? nil : avail * sizes[i])
                    if i < n - 1 {
                        SplitDivider(axis: split.axis, theme: theme)
                            .gesture(drag(at: i, avail: avail, horizontal: horizontal))
                    }
                }
            }
            if horizontal {
                HStack(spacing: 0) { stack }
            } else {
                VStack(spacing: 0) { stack }
            }
        }
    }

    private func drag(at i: Int, avail: CGFloat, horizontal: Bool) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { g in
                let start = dragStart ?? (live ?? split.sizes)
                if dragStart == nil { dragStart = start }
                guard avail > 0 else { return }
                let d = Double((horizontal ? g.translation.width : g.translation.height) / avail)
                let pair = start[i] + start[i + 1]
                let lo = min(Double(Self.minTile / avail), pair / 2)
                var next = start
                next[i] = min(max(start[i] + d, lo), pair - lo)
                next[i + 1] = pair - next[i]
                live = next
            }
            .onEnded { _ in
                if let s = live { fleet.setSplitSizes(split.id, s) }
                live = nil
                dragStart = nil
            }
    }
}

/// A 1 px line in the terminal palette inside a slightly wider grab strip (the strip is the
/// terminal's background, so it reads as a hairline between tiles).
struct SplitDivider: View {
    let axis: SplitAxis
    let theme: String
    @State private var hovering = false

    var body: some View {
        let horizontal = axis == .horizontal
        ZStack {
            TerminalTheme.background(theme)
            Rectangle()
                .fill(TerminalTheme.divider(theme))
                .frame(width: horizontal ? 1 : nil, height: horizontal ? nil : 1)
        }
        .frame(width: horizontal ? SplitNodeView.handle : nil, height: horizontal ? nil : SplitNodeView.handle)
        .contentShape(Rectangle())
        .onHover { inside in
            guard inside != hovering else { return }
            hovering = inside
            if inside {
                (horizontal ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).push()
            } else {
                NSCursor.pop()
            }
        }
        .onDisappear { if hovering { NSCursor.pop(); hovering = false } }
    }
}

/// One leaf: an optional tab bar (more than one tab) and the shown tab — a live terminal, or a
/// static placeholder for a tab that is not streamed here.
struct TileView: View {
    let fleet: FleetModel
    let tile: LayoutTile
    let multi: Bool
    let theme: String

    var body: some View {
        let focused = fleet.focusedTileId == tile.id
        VStack(spacing: 0) {
            if tile.tabs.count > 1 {
                TileTabBar(fleet: fleet, tile: tile, focused: focused, theme: theme)
            }
            content(focused: focused)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(TerminalTheme.background(theme))
        .overlay {
            if multi && focused {
                Rectangle()
                    .strokeBorder(StatusColors.accent.opacity(0.4), lineWidth: 1.5)
                    .allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder
    private func content(focused: Bool) -> some View {
        if let sid = tile.activeSessionId {
            if fleet.visibleSessionIds.contains(sid), let p = fleet.panes[sid] {
                PaneTileContent(fleet: fleet, pane: p, tileId: tile.id, focused: focused, theme: theme)
            } else if fleet.visibleSessionIds.contains(sid) {
                placeholder(icon: nil, text: L10n.t("pane_connecting"), progress: true)
            } else {
                // Over the cap of streamed tiles: a click focuses it (the focused tile always streams).
                placeholder(icon: "pause.circle", text: L10n.t("tile_not_streamed"))
            }
        } else if let tab = tile.activeTab {
            if tab.isTerminal {
                placeholder(icon: "hourglass", text: L10n.t("tab_terminal_unavailable"))
            } else {
                placeholder(icon: tabIcon(tab.kind), text: (tab.title ?? tabKindLabel(tab.kind)) + "\n" + L10n.t("tab_computer_only"))
            }
        }
    }

    private func placeholder(icon: String?, text: String, progress: Bool = false) -> some View {
        VStack(spacing: 10) {
            if progress {
                ProgressView().controlSize(.small)
            } else if let icon {
                Image(systemName: icon).font(.system(size: 28)).foregroundStyle(.tertiary)
            }
            Text(text).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { fleet.focusTile(tile.id) }
    }
}

/// "Terminal", "Browser", … for a desktop tab kind; unknown kinds (the set is open) read as "Other".
func tabKindLabel(_ kind: String) -> String {
    L10n.has("tab_kind_" + kind) ? L10n.t("tab_kind_" + kind) : L10n.t("tab_kind_other")
}

func tabIcon(_ kind: String) -> String {
    switch kind {
    case "terminal": return "terminal"
    case "browser": return "globe"
    case "editor": return "doc.text"
    case "diff": return "plusminus"
    case "git": return "arrow.triangle.branch"
    case "review": return "checklist"
    case "remote-terminal": return "network"
    default: return "square.dashed"
    }
}

/// A tile's tabs: terminals (alias / title + agent or liveness dot) switch locally; other kinds
/// are shown disabled with their title.
struct TileTabBar: View {
    let fleet: FleetModel
    let tile: LayoutTile
    let focused: Bool
    let theme: String

    var body: some View {
        let dark = theme == "dark"
        HStack(spacing: 1) {
            ForEach(Array(tile.tabs.enumerated()), id: \.element.id) { i, tab in
                tabButton(tab, active: i == tile.activeIndex, dark: dark)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
        .frame(height: 26)
        .background(
            TerminalTheme.background(theme)
                .contentShape(Rectangle())
                .onTapGesture { fleet.focusTile(tile.id) }
        )
        .overlay(alignment: .bottom) {
            Rectangle().fill(TerminalTheme.divider(theme)).frame(height: 1)
        }
    }

    @ViewBuilder
    private func tabButton(_ tab: LayoutTab, active: Bool, dark: Bool) -> some View {
        let row = tab.sessionId.flatMap { fleet.row($0) }
        let title: String = {
            if let row { return fleet.nameOf(row) }
            if let sid = tab.sessionId { return sid }
            return tab.title ?? tabKindLabel(tab.kind)
        }()
        let enabled = tab.streamable
        Button {
            fleet.activateTab(tile: tile.id, tab: tab.id)
        } label: {
            HStack(spacing: 5) {
                if tab.isTerminal {
                    Circle().fill(dotColor(row)).frame(width: 6, height: 6)
                } else {
                    Image(systemName: tabIcon(tab.kind)).font(.system(size: 10))
                }
                Text(title)
                    .font(.system(size: 11.5, weight: active ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .foregroundStyle(enabled ? (active ? Color.primary : Color.secondary) : Color.secondary.opacity(0.6))
            .padding(.horizontal, 9)
            .frame(maxWidth: 200, minHeight: 22, maxHeight: 22)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(active ? (dark ? Color.white.opacity(focused ? 0.11 : 0.07) : Color.black.opacity(focused ? 0.08 : 0.05)) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(enabled ? title : title + " — " + L10n.t("tab_computer_only"))
    }

    private func dotColor(_ row: SessionRow?) -> Color {
        guard let row else { return Color.secondary.opacity(0.4) }
        if row.state == "exited" || row.state == "dead" { return StatusColors.danger }
        if row.agentAlive != false, let live = fleet.liveness(row) {
            return livenessLabel(live.state, tool: live.tool).1
        }
        return row.agentChip != nil ? StatusColors.idle : Color.secondary.opacity(0.4)
    }
}
