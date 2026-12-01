import AppKit
import SwiftUI
import WmuxCore

/// The detail area: the shown workspace's tiles (one tile in "One Pane per Page" mode, and for a
/// single-terminal workspace — then it looks exactly like a lone pane). The window toolbar shows
/// the focused tile's terminal: name / alias, agent + liveness chips, connection dot, grid size,
/// fit width, A−/A+, close.
struct PaneDetailView: View {
    let fleet: FleetModel
    let layout: TileLayout
    @State private var confirmClose = false
    @AppStorage(TerminalTheme.storageKey) private var themePref = "auto"
    @Environment(\.colorScheme) private var colorScheme
    private var themeName: String {
        _ = colorScheme   // re-evaluate when the appearance changes
        return TerminalTheme.effective(themePref)
    }
    private var isDark: Bool { themeName == "dark" }

    var body: some View {
        let pane = fleet.pane
        let row = fleet.row(fleet.selectedSessionId)
        LayoutNodeView(fleet: fleet, node: layout.root, multi: layout.tileCount > 1, theme: themeName)
            .background(TerminalTheme.background(themeName))
            // The pane's controls live in the window toolbar (one bar, not a second header row).
            .toolbar { paneToolbar(pane: pane, row: row) }
            // The terminal shows through the (glass) toolbar; give it the terminal's own background
            // and matching text so the pane title stays readable and the bar reads as part of it.
            .toolbarBackground(TerminalTheme.background(themeName), for: .windowToolbar)
            .toolbarBackground(.visible, for: .windowToolbar)
            .toolbarColorScheme(isDark ? .dark : .light, for: .windowToolbar)
            // Every visible tile asks for its size again when the window comes to the front.
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { n in
                fleet.reassertSizes()
                if (n.object as? NSWindow) === fleet.window { fleet.repaintVisible() }
            }
            // Back into view (launched behind other windows, another Space, unlocked screen, app
            // re-activated): a hidden page paints nothing, so redraw what arrived meanwhile.
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { n in
                guard let w = n.object as? NSWindow, w === fleet.window, w.occlusionState.contains(.visible) else { return }
                fleet.repaintVisible()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                fleet.repaintVisible()
            }
            .task(id: themeName) { TerminalController.currentTheme = themeName }
            .alert(L10n.t("pane_close_title", row.map { fleet.nameOf($0) } ?? (pane?.sessionId ?? "")), isPresented: $confirmClose) {
                Button(L10n.t("pane_close"), role: .destructive) { if let p = pane { fleet.closePane(p.sessionId) } }
                Button(L10n.t("cancel"), role: .cancel) {}
            } message: {
                Text(L10n.t("pane_close_body"))
            }
    }

    /// The focused terminal's part of the window toolbar: our own title on the left (the system one
    /// is hidden while a pane is open, see MainWindow) — plain text, no glass capsule — then a
    /// flexible space, then status and actions at the far right.
    @ToolbarContentBuilder
    private func paneToolbar(pane: PaneSession?, row: SessionRow?) -> some ToolbarContent {
        if #available(macOS 26.0, *) {
            ToolbarItem(placement: .navigation) { titleView() }
                .sharedBackgroundVisibility(.hidden)
            ToolbarSpacer(.flexible)
        } else {
            ToolbarItem(placement: .navigation) { titleView() }
        }
        ToolbarItemGroup(placement: .primaryAction) { toolbarItems(pane: pane, row: row) }
    }

    private func titleView() -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(fleet.focusedTitle ?? "")
                .font(.headline)
                .foregroundStyle(isDark ? Color.white : Color.primary)
                .lineLimit(1)
                .truncationMode(.tail)
            Text(fleet.computer?.name ?? "")
                .font(.caption)
                .foregroundStyle(isDark ? Color.white.opacity(0.55) : Color.secondary)
                .lineLimit(1)
        }
        .padding(.leading, 4)
        .frame(maxWidth: 420, alignment: .leading)
    }

    /// Status (connection, agent, liveness, grid) and the focused terminal's actions.
    @ViewBuilder
    private func toolbarItems(pane: PaneSession?, row: SessionRow?) -> some View {
        if let pane {
            let ctl = pane.controller
            Picker(L10n.t("view_mode"), selection: Binding(
                get: { fleet.isReading(pane.sessionId) },
                set: { fleet.setReading($0, sessionId: pane.sessionId) }
            )) {
                Text(L10n.t("view_terminal")).tag(false)
                Text(L10n.t("view_chat")).tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .help(L10n.t("view_mode_help"))
            // The computer's grid is wider than what fits at the user's font: offer a one-shot fit.
            let widerThanView = pane.cols != nil && ctl.gridSize != nil && pane.cols! > ctl.gridSize!.cols
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    if let a = row?.agentChip { StatusChip(a, .secondary) }
                    if pane.ended {
                        StatusChip(L10n.t("pane_ended_short"), StatusColors.danger)
                    } else if let live = newest(pane.liveness, row.flatMap { fleet.liveness($0) }) {
                        let (label, color) = livenessLabel(live.state, tool: live.tool)
                        StatusChip(label, color)
                    }
                    if let c = pane.cols, let r = pane.rows {
                        Text("\(c)×\(r)" + (pane.deskOwnsSize ? " · " + L10n.t("pane_desk_size") : ""))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .help(pane.deskOwnsSize ? L10n.t("pane_desk_size_help") : "")
                    }
                }
                Circle()
                    .fill(connColor(pane))
                    .frame(width: 8, height: 8)
                    .help(pane.connMessage ?? "")
            }
            .padding(.leading, 10)
            .padding(.trailing, 2)
            .fixedSize()
            if widerThanView {
                Button { ctl.fitWidth() } label: { Image(systemName: "arrow.left.and.right.square") }
                    .help(L10n.t("pane_fit_width"))
            }
            ControlGroup {
                Button { fleet.adjustFont(by: -1) } label: { Text("A−").font(.system(size: 11, weight: .semibold)) }
                    .help(L10n.t("pane_font_smaller"))
                Button { fleet.adjustFont(by: 1) } label: { Text("A+").font(.system(size: 13, weight: .semibold)) }
                    .help(L10n.t("pane_font_larger"))
            }
            .fixedSize()
            if fleet.allowInput {
                Button { confirmClose = true } label: { Label(L10n.t("pane_close"), systemImage: "xmark.square") }
                    .help(L10n.t("pane_close"))
            }
        }
        if fleet.allowInput {
            Button { fleet.createPane(workspaceId: nil, cwd: nil) } label: {
                Label(L10n.t("fleet_new_pane"), systemImage: "plus.rectangle")
            }
            .disabled(fleet.creatingPane)
            .help(L10n.t("fleet_new_pane"))
        }
        Button { fleet.refresh() } label: { Label(L10n.t("refresh"), systemImage: "arrow.clockwise") }
            .help(L10n.t("refresh"))
    }

    private func connColor(_ pane: PaneSession) -> Color {
        if pane.ended { return .secondary }
        switch pane.conn {
        case .open: return StatusColors.ok
        case .unauthorized, .closed: return StatusColors.danger
        default: return StatusColors.permission
        }
    }

    private func newest(_ a: LiveState?, _ b: LiveState?) -> LiveState? {
        guard let a else { return b }
        guard let b else { return a }
        return b.at > a.at ? b : a
    }
}

/// One tile's terminal: banners, inline approvals for this pane, and the terminal itself.
struct PaneTileContent: View {
    let fleet: FleetModel
    let pane: PaneSession
    let tileId: String
    let focused: Bool
    let theme: String
    @State private var approvalsExpanded = true

    var body: some View {
        let row = fleet.row(pane.sessionId)
        let allowInput = fleet.allowInput && !pane.inputRefused
        let approvals = fleet.approvalsFor(pane.sessionId)
        VStack(spacing: 0) {
            banners(allowInput: allowInput)
            if !approvals.isEmpty {
                approvalsBox(approvals)
            }
            if fleet.isReading(pane.sessionId) {
                ChatView(fleet: fleet, sessionId: pane.sessionId, theme: theme)
                    .contentShape(Rectangle())
                    .simultaneousGesture(TapGesture().onEnded { fleet.focusTile(tileId) })
            } else {
                TerminalView(
                    controller: pane.controller,
                    inputEnabled: allowInput && !pane.ended,
                    isFocused: focused,
                    focusToken: fleet.terminalFocusToken,
                    onActivate: { [weak fleet] in fleet?.focusTile(tileId) },
                    onInput: { [weak pane] in pane?.onInput($0) }
                )
                .id(pane.sessionId)
                .background(TerminalTheme.background(theme))
                .overlay(alignment: .topTrailing) {
                    if focused && fleet.find != nil {
                        FindBar(fleet: fleet, pane: pane)
                    }
                }
            }
        }
        // Every time a pane is shown (or the palette changes) it gets the palette in effect.
        .task(id: pane.sessionId + "|" + theme) {
            TerminalController.currentTheme = theme
            pane.controller.theme = theme
        }
        // Agents (Claude Code, Codex) understand CSI-u modified keys; plain shells may not.
        .onAppear { pane.controller.remoteAcceptsCsiU = row?.agentAlive == true }
        .onChange(of: row?.agentAlive) { _, alive in pane.controller.remoteAcceptsCsiU = alive == true }
    }

    @ViewBuilder
    private func banners(allowInput: Bool) -> some View {
        if pane.ended {
            Banner(systemImage: "stop.circle", text: L10n.t("pane_ended"), color: StatusColors.danger)
        } else if pane.conn == .unauthorized {
            Banner(systemImage: "lock", text: L10n.t("err_unknown_device"), color: StatusColors.danger)
        } else if pane.conn == .connecting {
            Banner(systemImage: "", text: L10n.t("pane_connecting"), color: .secondary, progress: true)
        } else if pane.conn == .reconnecting {
            Banner(systemImage: "", text: L10n.t("pane_reconnecting") + (pane.connMessage.map { " (\($0))" } ?? ""),
                   color: StatusColors.permission, progress: true)
        }
        if fleet.config != nil && !allowInput {
            Banner(systemImage: "eye", text: L10n.t("pane_read_only"), color: .secondary)
        }
        if let n = pane.omittedBytes {
            Banner(systemImage: "clock.arrow.circlepath", text: L10n.t("pane_history_omitted", formatBytes(n)), color: .secondary)
        }
    }

    private func approvalsBox(_ approvals: [Approval]) -> some View {
        VStack(spacing: 0) {
            Button {
                approvalsExpanded.toggle()
            } label: {
                HStack {
                    Text(L10n.t("pane_approvals_waiting", approvals.count))
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(StatusColors.input)
                    Spacer()
                    Image(systemName: approvalsExpanded ? "chevron.up" : "chevron.down")
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            if approvalsExpanded {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(approvals) { a in
                            ApprovalCardView(approval: a, paneLabel: nil, fleet: fleet, onOpenPane: nil)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
                }
                .frame(maxHeight: 320)
                .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
        }
        .background(.background.secondary)
    }
}
