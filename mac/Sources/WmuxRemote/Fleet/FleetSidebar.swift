import SwiftUI
import WmuxCore

/// The Fleet list: banners, "Needs attention" approvals, then the computer's workspace groups in
/// its sidebar order (plus this Mac's local moves). Drag rows to reorder within a group; drag a
/// group header onto another to move the group; right-click for Rename / Close / order.
struct FleetSidebar: View {
    @Bindable var fleet: FleetModel
    @State private var renaming: SessionRow?
    @State private var closing: SessionRow?
    @State private var renamingGroup: WorkspaceGroup?
    @State private var revealedRestored = false

    var body: some View {
        let groups = fleet.groups
        let labels = Dictionary(fleet.sessions.map { ($0.id, fleet.nameOf($0)) }, uniquingKeysWith: { a, _ in a })
        // Selecting a workspace header row must not open anything (or close the open pane).
        let selection = Binding<String?>(
            get: { fleet.selectedSessionId },
            set: { id in
                guard let id, !id.hasPrefix(FleetItem.headerPrefix) else { return }
                fleet.select(id)
            }
        )
        ScrollViewReader { proxy in
        List(selection: selection) {
            if let err = fleet.pollError {
                Banner(systemImage: "icloud.slash", text: err, color: StatusColors.permission)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .selectionDisabled()
            }
            if fleet.config != nil && !fleet.allowInput {
                Banner(systemImage: "lock", text: L10n.t("fleet_read_only"), color: .secondary)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .selectionDisabled()
            }
            if !fleet.approvals.isEmpty {
                Section {
                    ForEach(fleet.approvals) { a in
                        ApprovalCardView(
                            approval: a,
                            paneLabel: labels[a.sessionId],
                            fleet: fleet,
                            onOpenPane: labels[a.sessionId] != nil ? { fleet.select(a.sessionId) } : nil
                        )
                        .selectionDisabled()
                        .listRowSeparator(.hidden)
                    }
                } header: {
                    Text(L10n.t("fleet_needs_attention", fleet.approvals.count).uppercased())
                        .foregroundStyle(StatusColors.input)
                }
            }
            if fleet.sessions.isEmpty && fleet.config != nil {
                Text(L10n.t("fleet_empty"))
                    .foregroundStyle(.secondary)
                    .selectionDisabled()
            }
            // Group headers are list rows too (not Section headers), so the list's native drag can
            // move a whole workspace: drag a header to move the group, a pane to reorder within it.
            let byKey = Dictionary(groups.enumerated().map { ($0.element.key, ($0.offset, $0.element)) }, uniquingKeysWith: { a, _ in a })
            let rowsById = Dictionary(fleet.sessions.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            ForEach(flattenFleet(groups), id: \.listId) { item in
                switch item {
                case .header(let key):
                    if let (gi, g) = byKey[key] {
                        GroupHeader(group: g, index: gi, count: groups.count, fleet: fleet, onRename: { renamingGroup = g })
                            .tag(item.listId)
                    }
                case .row(let id, _):
                    if let row = rowsById[id] {
                        SessionRowView(row: row, fleet: fleet)
                            .tag(row.id)
                            .contextMenu { rowMenu(row) }
                    }
                }
            }
            .onMove { from, to in
                guard let f = from.first else { return }
                fleet.applyFlatMove(from: f, to: to)
            }
        }
        .listStyle(.sidebar)
        // No scroller in the sidebar: the list refreshes every few seconds and overlay scrollers
        // flash on every change, so the knob kept popping in and out. Wheel/trackpad still scroll.
        .scrollIndicators(.never)
        // The selection restored at launch (or picked from the keyboard, an approval, a tile) may be
        // below the fold: bring it into view. A row already visible does not move.
        .onChange(of: fleet.selectedSessionId) { _, id in reveal(id, proxy) }
        .onChange(of: fleet.sessions.map(\.id)) { _, ids in
            guard !revealedRestored, let id = fleet.selectedSessionId, ids.contains(id) else { return }
            revealedRestored = true
            reveal(id, proxy)
        }
        }
        .sheet(item: $renamingGroup) { g in
            RenameGroupSheet(original: g.name ?? L10n.t("fleet_no_workspace"),
                             current: fleet.groupName(g) ?? "") { name in
                fleet.renameGroup(g, name: name)
            }
        }
        .sheet(item: $renaming) { row in
            RenamePaneSheet(row: row, alias: fleet.aliases[row.id],
                            canRenameClaude: fleet.allowInput && row.runsClaude) { name, alsoClaude in
                fleet.renamePane(row, name: name, alsoClaude: alsoClaude)
            }
        }
        .alert(
            L10n.t("pane_close_title", closing.map { fleet.nameOf($0) } ?? ""),
            isPresented: Binding(get: { closing != nil }, set: { if !$0 { closing = nil } }),
            presenting: closing
        ) { row in
            Button(L10n.t("pane_close"), role: .destructive) { fleet.closePane(row.id) }
            Button(L10n.t("cancel"), role: .cancel) {}
        } message: { _ in
            Text(L10n.t("pane_close_body"))
        }
    }

    private func reveal(_ id: String?, _ proxy: ScrollViewProxy) {
        guard let id, fleet.sessions.contains(where: { $0.id == id }) else { return }
        // After this update's layout, so a row that just appeared can be scrolled to.
        DispatchQueue.main.async { proxy.scrollTo(id) }
    }

    @ViewBuilder
    private func rowMenu(_ row: SessionRow) -> some View {
        Button(L10n.t("pane_rename")) { renaming = row }
        if fleet.allowInput {
            Button(L10n.t("pane_close")) { closing = row }
        }
        if fleet.hasLocalOrder {
            Divider()
            Button(L10n.t("fleet_reset_order")) { fleet.resetOrder() }
        }
    }

}

private struct GroupHeader: View {
    let group: WorkspaceGroup
    let index: Int
    let count: Int
    let fleet: FleetModel
    let onRename: () -> Void

    var body: some View {
        let shown = fleet.groupName(group)
        let aliased = shown != group.name
        HStack(spacing: 5) {
            if group.nested { Text("↳").foregroundStyle(.tertiary) }
            if let c = workspaceColor(group.color) {
                Circle().fill(c).frame(width: 7, height: 7)
            }
            if group.pinned {
                Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.secondary)
                    .help(L10n.t("fleet_pinned"))
            }
            Text((shown ?? L10n.t("fleet_no_workspace")).uppercased())
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(aliased ? L10n.t("pane_rename_original", group.name ?? L10n.t("fleet_no_workspace")) : "")
            Spacer(minLength: 0)
            if fleet.allowInput {
                Button {
                    fleet.createPane(workspaceId: group.workspaceId, cwd: group.rows.compactMap(\.spawnCwd).first)
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.borderless)
                .disabled(fleet.creatingPane)
                .help(L10n.t("fleet_new_pane_here"))
            }
        }
        .padding(.top, index == 0 ? 2 : 10)
        .padding(.bottom, 2)
        .contentShape(Rectangle())
        .contextMenu {
            Button(L10n.t("fleet_group_rename"), action: onRename)
            Divider()
            if fleet.allowInput {
                Button(L10n.t("fleet_new_pane_here")) {
                    fleet.createPane(workspaceId: group.workspaceId, cwd: group.rows.compactMap(\.spawnCwd).first)
                }
                Divider()
            }
            Button(L10n.t("fleet_group_move_up")) { fleet.moveGroup(group.key, by: -1) }.disabled(index == 0)
            Button(L10n.t("fleet_group_move_down")) { fleet.moveGroup(group.key, by: 1) }.disabled(index >= count - 1)
            if fleet.hasLocalOrder {
                Divider()
                Button(L10n.t("fleet_reset_order")) { fleet.resetOrder() }
            }
        }
    }
}

struct SessionRowView: View {
    let row: SessionRow
    let fleet: FleetModel

    var body: some View {
        let alias = fleet.aliases[row.id]
        let pending = fleet.approvals.filter { $0.sessionId == row.id }.count
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "terminal")
                .foregroundStyle(.secondary)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(alias ?? row.displayName)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                // Like the desktop row's trailer: the pane name, and under a local alias also the
                // computer's own title, so the pane stays identifiable.
                let secondary = [
                    alias != nil ? row.displayName : nil,
                    row.paneName.flatMap { $0.isEmpty || $0 == row.displayName || $0 == alias ? nil : $0 },
                ].compactMap { $0 }.joined(separator: " · ")
                if !secondary.isEmpty {
                    Text(secondary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                chips(pending: pending)
                if let t = row.lastAssistantText, !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(t).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                let sub = [row.cwdLeaf.flatMap { $0 == row.displayName ? nil : $0 }, "\(row.cols)×\(row.rows)"]
                    .compactMap { $0 }.joined(separator: " · ")
                Text(sub).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
            }
        }
        .padding(.vertical, 3)
    }

    @ViewBuilder
    private func chips(pending: Int) -> some View {
        let live = fleet.liveness(row)
        let showLive = !row.deferred && live.map { row.agentAlive != false || $0.state != "idle" } == true
        let ended = row.state == "exited" || row.state == "dead"
        if row.agentChip != nil || row.deferred || showLive || pending > 0 || ended {
            FlowLayout(spacing: 4) {
                if let a = row.agentChip { StatusChip(a, .secondary) }
                if row.deferred {
                    StatusChip(L10n.t("fleet_recovering"), StatusColors.idle)
                } else if showLive, let live {
                    let (label, color) = livenessLabel(live.state, tool: live.tool)
                    StatusChip(label, color)
                }
                if pending > 0 { StatusChip(L10n.t("fleet_pending", pending), StatusColors.permission) }
                if ended { StatusChip(L10n.t("pane_ended_short"), StatusColors.danger) }
            }
        }
    }
}

/// Rename a pane locally (optionally `/rename` the Claude session too).
struct RenamePaneSheet: View {
    let row: SessionRow
    let alias: String?
    let canRenameClaude: Bool
    let onSave: (String, Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var alsoClaude = false
    @FocusState private var focused: Bool

    var body: some View {
        let clean = sanitizePaneName(text)
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.t("pane_rename_title")).font(.headline)
            TextField(row.displayName, text: $text)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit(save)
                .onChange(of: text) { _, v in if v.count > paneNameMax { text = String(v.prefix(paneNameMax)) } }
            Text(L10n.t("pane_rename_hint")).font(.caption).foregroundStyle(.secondary)
            Text(L10n.t("pane_rename_original", row.displayName))
                .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            if canRenameClaude {
                Toggle(L10n.t("pane_rename_claude"), isOn: Binding(get: { alsoClaude && !clean.isEmpty }, set: { alsoClaude = $0 }))
                    .disabled(clean.isEmpty)
            }
            HStack {
                Spacer()
                Button(L10n.t("cancel"), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(L10n.t("pane_rename_save"), action: save)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear {
            text = alias ?? row.displayName
            focused = true
        }
    }

    private func save() {
        let clean = sanitizePaneName(text)
        onSave(text, alsoClaude && !clean.isEmpty)
        dismiss()
    }
}

/// Minimal wrapping HStack.
struct FlowLayout: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, lineH: CGFloat = 0, widest: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0 && x + s.width > maxW {
                y += lineH + spacing
                x = 0
                lineH = 0
            }
            x += s.width + spacing
            lineH = max(lineH, s.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: min(widest, maxW), height: y + lineH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, lineH: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX && x + s.width > bounds.maxX {
                y += lineH + spacing
                x = bounds.minX
                lineH = 0
            }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing
            lineH = max(lineH, s.height)
        }
    }
}

/// Rename a whole workspace group (local alias; clear to restore the computer's name).
struct RenameGroupSheet: View {
    let original: String
    let current: String
    let onSave: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.t("group_rename_title")).font(.headline)
            TextField(original, text: $text)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit(save)
                .onChange(of: text) { _, v in if v.count > paneNameMax { text = String(v.prefix(paneNameMax)) } }
            Text(L10n.t("pane_rename_hint")).font(.caption).foregroundStyle(.secondary)
            Text(L10n.t("pane_rename_original", original))
                .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            HStack {
                Spacer()
                Button(L10n.t("cancel"), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(L10n.t("pane_rename_save"), action: save)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear {
            text = current
            focused = true
        }
    }

    private func save() {
        onSave(text)
        dismiss()
    }
}
