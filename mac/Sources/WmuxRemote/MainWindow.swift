import AppKit
import SwiftUI
import WmuxCore

struct FleetFocusKey: FocusedValueKey { typealias Value = FleetModel }

extension FocusedValues {
    /// The Fleet of the key window (for menu commands).
    var fleet: FleetModel? {
        get { self[FleetFocusKey.self] }
        set { self[FleetFocusKey.self] = newValue }
    }
}

/// One window: sidebar = computer picker + Fleet list; detail = the open pane.
struct MainWindow: View {
    @SceneStorage("computerId") private var storedComputerId: String = ""
    @State private var fleet: FleetModel?
    @State private var addRequest: AddRequest?
    @State private var repairId: String?
    @State private var columns = NavigationSplitViewVisibility.all
    @AppStorage(TerminalTheme.storageKey) private var themePref = "auto"
    @AppStorage(PaneLayoutMode.storageKey) private var layoutModePref = PaneLayoutMode.mirror.rawValue
    @Environment(\.colorScheme) private var colorScheme
    private var app: AppModel { AppModel.shared }

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            sidebar
                .navigationSplitViewColumnWidth(min: 240, ideal: 300, max: 460)
                // SwiftUI ignores min/ideal for a new window's first layout (and restores a too
                // narrow autosaved width): enforce them on the underlying split view.
                .background(SidebarWidthFix(minWidth: 240, idealWidth: 300, maxWidth: 460))
                // Our own toggle replaces the system one (see the toolbar below).
                .toolbar(removing: .sidebarToggle)
        } detail: {
            detail
                .frame(minWidth: 420, minHeight: 300)
        }
        // One bar: with a pane open the title is the pane (alias or the computer's title) and the
        // subtitle the computer; the pane's status and actions sit in the toolbar (PaneDetailView).
        .navigationTitle(paneTitle ?? fleet?.computer?.name ?? L10n.t("app_name"))
        .navigationSubtitle(paneTitle == nil ? "" : (fleet?.computer?.name ?? ""))
        .modifier(HideSystemTitle(active: paneTitle != nil))
        // With a pane open the whole window takes the terminal palette's appearance, so the window
        // chrome AppKit draws itself (the floating sidebar's glass outline, controls) matches it —
        // a light outline around a dark sidebar otherwise. No pane: follow the system.
        .preferredColorScheme(paneTitle == nil ? nil
                              : (TerminalTheme.effective(themePref) == "dark" ? .dark : .light))
        // Our own sidebar toggle: the system one draws a dark glyph that vanishes on the dark,
        // terminal-coloured toolbar a pane gets. Light glyph there, default colour otherwise.
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    withAnimation { columns = columns == .detailOnly ? .all : .detailOnly }
                } label: {
                    Image(systemName: "sidebar.left")
                        .foregroundStyle(paneTitle != nil && TerminalTheme.effective(themePref) == "dark"
                                         ? Color.white.opacity(0.85) : Color.primary)
                }
                .help(L10n.t(columns == .detailOnly ? "sidebar_show" : "sidebar_hide"))
                .keyboardShortcut("s", modifiers: [.command, .control])
            }
        }
        // Overlay scrollers (transparent track) everywhere, even with a mouse attached.
        .background(OverlayScrollers())
        // The Fleet knows its window (a notification click brings it forward).
        .background(WindowReader { [weak fleet] w in fleet?.window = w })
        .toolbar {
            // With a pane open these two live at the far right with the pane's own controls
            // (PaneDetailView); here they serve the no-pane state.
            ToolbarItemGroup(placement: .primaryAction) {
                if paneTitle == nil, let f = fleet, f.phase == .ready, f.allowInput {
                    Button { f.createPane(workspaceId: nil, cwd: nil) } label: {
                        Label(L10n.t("fleet_new_pane"), systemImage: "plus.rectangle")
                    }
                    .disabled(f.creatingPane)
                    .help(L10n.t("fleet_new_pane"))
                }
                if paneTitle == nil, let f = fleet {
                    Button { f.refresh() } label: { Label(L10n.t("refresh"), systemImage: "arrow.clockwise") }
                        .help(L10n.t("refresh"))
                }
            }
        }
        .overlay(alignment: .bottom) {
            if let f = fleet { ToastOverlay(toasts: f.toasts, dismiss: f.dismissToast) }
        }
        .sheet(item: $addRequest) { req in
            AddComputerSheet(existingId: nil, initialLink: req.link) { id in select(id) }
        }
        .sheet(item: Binding(get: { repairId.map(IdBox.init) }, set: { repairId = $0?.id })) { box in
            AddComputerSheet(existingId: box.id) { id in
                select(id)
                fleet?.connect()
            }
        }
        .focusedSceneValue(\.fleet, fleet)
        .onAppear {
            initialSelect()
            if let link = app.pendingPairLink {
                app.pendingPairLink = nil
                addRequest = AddRequest(link: link)
            }
        }
        .onChange(of: app.computers.map(\.id)) { _, ids in
            if let f = fleet, !ids.contains(f.computerId) {
                f.shutdown()
                fleet = nil
                initialSelect()
            } else if fleet == nil {
                initialSelect()
            }
        }
        .onChange(of: fleet.map { app.pairEpoch[$0.computerId] ?? 0 }) { _, _ in fleet?.connect() }
        .onChange(of: app.wakeEpoch) { _, _ in fleet?.refresh() }
        // Pane Layout setting: live, the sidebar and connection stay as they are.
        .onChange(of: layoutModePref) { _, v in fleet?.setLayoutMode(PaneLayoutMode(rawValue: v) ?? .mirror) }
        .focusedSceneValue(\.addComputer, AddComputerAction { addRequest = AddRequest(link: nil) })
        .modifier(EggCenterCapture())
    }

    private var paneTitle: String? {
        guard let f = fleet, f.phase == .ready, f.layout != nil else { return nil }
        return f.focusedTitle
    }

    // ── sidebar ────────────────────────────────────────────────────────────────

    private var sidebar: some View {
        VStack(spacing: 0) {
            computerPicker
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
            Divider()
            if let f = fleet, f.phase == .ready {
                FleetSidebar(fleet: f)
            } else {
                List {}.listStyle(.sidebar)
            }
        }
        // With a pane open the toolbar is opaque in the terminal's colour; give the sidebar the same
        // opaque background and matching light/dark scheme so the window reads as one surface.
        .modifier(TerminalChrome(active: paneTitle != nil,
                                 theme: TerminalTheme.effective(themePref),
                                 systemScheme: colorScheme))
    }

    private var computerPicker: some View {
        HStack(spacing: 6) {
            Menu {
                ForEach(app.computers) { c in
                    Button {
                        select(c.id)
                    } label: {
                        if c.id == fleet?.computerId {
                            Label(c.name, systemImage: "checkmark")
                        } else {
                            Text(c.name)
                        }
                    }
                }
                if !app.computers.isEmpty { Divider() }
                Button(L10n.t("computers_add")) { addRequest = AddRequest(link: nil) }
                SettingsLink { Text(L10n.t("computers_manage")) }
            } label: {
                Label(fleet?.computer?.name ?? L10n.t("computers_none_selected"), systemImage: "desktopcomputer")
                    .lineLimit(1)
            }
            .menuStyle(.borderlessButton)
            .help(L10n.t("switch_computer"))
            if let c = fleet?.computer, case .ssh = c.transport {
                let (label, color) = tunnelChip(app.tunnelStates[c.id])
                StatusChip(label, color)
                    .help(tunnelHelp(app.tunnelStates[c.id]))
            }
            Spacer(minLength: 0)
        }
    }

    private func tunnelChip(_ s: TunnelState?) -> (String, Color) {
        switch s {
        case .open: return (L10n.t("ssh_tunnel"), StatusColors.ok)
        case .connecting, .reconnecting: return (L10n.t("ssh_tunnel_reconnecting"), StatusColors.permission)
        case .failed: return (L10n.t("ssh_tunnel_failed"), StatusColors.danger)
        case .idle, .none: return (L10n.t("ssh_tunnel"), .secondary)
        }
    }

    private func tunnelHelp(_ s: TunnelState?) -> String {
        switch s {
        case .reconnecting(let attempt, let cause): return "#\(attempt)" + (cause.map { " · \($0)" } ?? "")
        case .failed(let e): return ErrorText.describe(e)
        default: return ""
        }
    }

    // ── detail ─────────────────────────────────────────────────────────────────

    @ViewBuilder
    private var detail: some View {
        if let f = fleet {
            switch f.phase {
            case .ready:
                if let l = f.layout {
                    PaneDetailView(fleet: f, layout: l)
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "terminal").font(.system(size: 44)).foregroundStyle(.tertiary)
                        Text(L10n.t("pane_select")).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            case .loading:
                VStack(spacing: 12) {
                    ProgressView()
                    Text(L10n.t("phase_loading", f.computer?.name ?? "")).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .needsPairing:
                PhaseMessage(icon: "link.badge.plus", title: L10n.t("phase_needs_pairing"), detail: nil,
                             action: L10n.t("computer_repair")) { repairId = f.computerId }
            case let .unauthorized(reason):
                PhaseMessage(icon: "lock.slash", title: L10n.t(reason == "revoked" ? "err_revoked" : "err_unknown_device"),
                             detail: L10n.t("phase_unauthorized_hint"), action: L10n.t("computer_repair")) { repairId = f.computerId }
            case let .updateRequired(minP, ours, ver):
                PhaseMessage(icon: "arrow.down.app", title: L10n.t("phase_update_required"),
                             detail: L10n.t("phase_update_required_detail", ours, minP, ver ?? "?"), action: nil, onAction: nil)
            case let .unreachable(message, retrying):
                let isSSH: Bool = { if case .ssh = f.computer?.transport { return true } else { return false } }()
                PhaseMessage(icon: "wifi.slash", title: L10n.t("phase_unreachable", f.computer?.name ?? ""),
                             detail: message + (retrying ? "\n\n" + L10n.t(isSSH ? "phase_unreachable_hint_ssh" : "phase_unreachable_hint") : ""),
                             action: L10n.t("retry"), showHelp: !isSSH) { f.connect() }
            case let .hostKeyUnknown(p):
                PhaseMessage(icon: "key", title: L10n.t("ssh_hostkey_title"),
                             detail: L10n.t("ssh_hostkey_body", p.host) + "\n\n" + p.fingerprint + "\n\n" + L10n.t("ssh_hostkey_verify"),
                             action: L10n.t("ssh_hostkey_trust")) { f.trustHostKey(p) }
            }
        } else {
            ScrollView {
                VStack(spacing: 16) {
                    Image(systemName: "desktopcomputer").font(.system(size: 48)).foregroundStyle(StatusColors.accent)
                    Text(L10n.t("computers_empty")).font(.title3).multilineTextAlignment(.center)
                    Button(L10n.t("computers_add")) { addRequest = AddRequest(link: nil) }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                    SetupHelp().frame(maxWidth: 560)
                }
                .padding(32)
                .frame(maxWidth: .infinity)
            }
        }
    }

    // ── selection ──────────────────────────────────────────────────────────────

    private func initialSelect() {
        guard fleet == nil else { return }
        let candidates = [storedComputerId, app.lastComputerId ?? ""]
        if let id = candidates.first(where: { id in app.computers.contains { $0.id == id } }) {
            select(id)
        } else if let first = app.computers.first {
            select(first.id)
        }
    }

    private func select(_ id: String) {
        if let f = fleet, f.computerId == id { return }
        fleet?.shutdown()
        storedComputerId = id
        app.lastComputerId = id
        fleet = FleetModel(computerId: id, app: app)
    }
}

private struct IdBox: Identifiable { let id: String }

private struct AddRequest: Identifiable {
    let id = UUID()
    let link: String?
}

struct PhaseMessage: View {
    let icon: String
    let title: String
    let detail: String?
    let action: String?
    var showHelp = false
    let onAction: (() -> Void)?

    init(icon: String, title: String, detail: String?, action: String?, showHelp: Bool = false, onAction: (() -> Void)?) {
        self.icon = icon
        self.title = title
        self.detail = detail
        self.action = action
        self.showHelp = showHelp
        self.onAction = onAction
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                Image(systemName: icon).font(.system(size: 42)).foregroundStyle(StatusColors.accent)
                Text(title).font(.title3.weight(.semibold)).multilineTextAlignment(.center)
                if let detail {
                    Text(detail).foregroundStyle(.secondary).textSelection(.enabled)
                        .frame(maxWidth: 560, alignment: .leading)
                }
                if let action, let onAction {
                    Button(action, action: onAction).buttonStyle(.borderedProminent)
                }
                if showHelp { SetupHelp().frame(maxWidth: 560) }
            }
            .padding(32)
            .frame(maxWidth: .infinity)
        }
    }
}

struct AddComputerAction {
    let run: () -> Void
}

struct AddComputerFocusKey: FocusedValueKey { typealias Value = AddComputerAction }

extension FocusedValues {
    var addComputer: AddComputerAction? {
        get { self[AddComputerFocusKey.self] }
        set { self[AddComputerFocusKey.self] = newValue }
    }
}

/// While a pane is open its title is drawn in the toolbar by PaneDetailView (light text on the
/// terminal-coloured bar); hide the system title there so the bar holds one title, readable.
private struct HideSystemTitle: ViewModifier {
    let active: Bool
    func body(content: Content) -> some View {
        if active, #available(macOS 15.0, *) {
            content.toolbar(removing: .title)
        } else {
            content
        }
    }
}

/// Forces overlay-style scrollers (transparent track, auto-hiding) on every scroll view of the
/// window. With a mouse attached macOS otherwise draws legacy scrollers with an opaque white track,
/// which glares next to the sidebar and the dark terminal. Re-applied on every SwiftUI update (new
/// lists appear lazily) and whenever the system's preferred scroller style changes.
private struct OverlayScrollers: NSViewRepresentable {
    final class Probe: NSView {
        private var observer: NSObjectProtocol?
        private var timer: Timer?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // Lists and their scroll views are created lazily (and rebuilt when a computer is
            // switched), so keep checking; only scroll views not yet in overlay style are touched.
            timer?.invalidate()
            timer = nil
            if window != nil {
                timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in self?.apply() }
            }
            if observer == nil {
                observer = NotificationCenter.default.addObserver(
                    forName: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil, queue: .main
                ) { [weak self] _ in
                    // The system resets styles after posting; apply on the next turn.
                    DispatchQueue.main.async { self?.apply() }
                }
            }
            DispatchQueue.main.async { [weak self] in self?.apply() }
        }

        deinit {
            timer?.invalidate()
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }

        func apply() {
            guard let root = window?.contentView else { return }
            var stack: [NSView] = [root]
            while let v = stack.popLast() {
                if let sv = v as? NSScrollView, sv.hasVerticalScroller || sv.hasHorizontalScroller {
                    // Scrollers that never paint a track: even when AppKit flips a scroll view back to
                    // the legacy style (mouse attached / detached, a list rebuilt), there is no white
                    // slot to flash before the next pass restores overlay style.
                    if sv.hasVerticalScroller, !(sv.verticalScroller is TracklessScroller) {
                        let s = TracklessScroller()
                        s.scrollerStyle = sv.scrollerStyle
                        sv.verticalScroller = s
                    }
                    if sv.hasHorizontalScroller, !(sv.horizontalScroller is TracklessScroller) {
                        let s = TracklessScroller()
                        s.scrollerStyle = sv.scrollerStyle
                        sv.horizontalScroller = s
                    }
                    if sv.scrollerStyle != .overlay || !sv.autohidesScrollers {
                        sv.scrollerStyle = .overlay
                        sv.autohidesScrollers = true
                    }
                }
                stack.append(contentsOf: v.subviews)
            }
        }
    }

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ nsView: Probe, context: Context) {
        DispatchQueue.main.async { nsView.apply() }
    }
}

/// Hands the hosting NSWindow to `onWindow` (on attach and on every update).
struct WindowReader: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    final class Probe: NSView {
        var onWindow: ((NSWindow?) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindow?(window)
        }
    }

    func makeNSView(context: Context) -> Probe {
        let p = Probe()
        p.onWindow = onWindow
        return p
    }

    func updateNSView(_ nsView: Probe, context: Context) {
        nsView.onWindow = onWindow
        DispatchQueue.main.async { [weak nsView] in nsView.map { $0.onWindow?($0.window) } }
    }
}

/// Gives a window's sidebar its intended width: a fresh window otherwise comes up ~120–148 pt wide
/// (NavigationSplitView's `navigationSplitViewColumnWidth` isn't applied to the first layout, and
/// that width is then autosaved). Finds the enclosing NSSplitView once the probe is in a window,
/// sets the sidebar item's thickness limits, and widens a too narrow sidebar to `idealWidth` once.
struct SidebarWidthFix: NSViewRepresentable {
    let minWidth: CGFloat
    let idealWidth: CGFloat
    let maxWidth: CGFloat

    final class Probe: NSView {
        var limits: (CGFloat, CGFloat, CGFloat) = (240, 300, 460)
        private var done = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil, !done else { return }
            // The split view lays out after the first SwiftUI pass: try now and a few times after.
            for delay in [0.0, 0.05, 0.2, 0.5] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.apply() }
            }
        }

        func apply() {
            guard !done, window != nil else { return }
            var v: NSView? = superview
            var found: NSSplitView?
            while let cur = v {
                if let s = cur as? NSSplitView, s.isVertical, s.arrangedSubviews.count >= 2 { found = s; break }
                v = cur.superview
            }
            guard let sv = found, let sidebar = sv.arrangedSubviews.first else { return }
            let (lo, ideal, hi) = limits
            if let svc = sv.delegate as? NSSplitViewController,
               let item = svc.splitViewItems.first(where: { $0.viewController.view === sidebar }) ?? svc.splitViewItems.first {
                item.minimumThickness = lo
                item.maximumThickness = hi
                if item.isCollapsed { done = true; return }
            }
            guard sv.bounds.width > ideal + 300 else { return }
            done = true
            if sidebar.frame.width < lo - 0.5 {
                sv.setPosition(ideal, ofDividerAt: 0)
            }
        }
    }

    func makeNSView(context: Context) -> Probe {
        let p = Probe()
        p.limits = (minWidth, idealWidth, maxWidth)
        return p
    }

    func updateNSView(_ nsView: Probe, context: Context) {}
}

/// A scroller that draws only its knob — no knob slot (the opaque white track of legacy scrollers).
final class TracklessScroller: NSScroller {
    override class var isCompatibleWithOverlayScrollers: Bool { true }
    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}
}

/// Opaque terminal-coloured background (and matching colour scheme) for the sidebar while a pane
/// is open, so it matches the opaque toolbar instead of the translucent sidebar material.
private struct TerminalChrome: ViewModifier {
    let active: Bool
    let theme: String
    let systemScheme: ColorScheme

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(active ? .hidden : .automatic)
            .background(active ? TerminalTheme.sidebarBackground(theme) : Color.clear)
            .environment(\.colorScheme, active ? (theme == "dark" ? .dark : .light) : systemScheme)
    }
}
