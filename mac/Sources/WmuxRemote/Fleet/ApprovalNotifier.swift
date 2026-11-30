import AppKit
import UserNotifications
import WmuxCore

/// Approvals outside the window: a local notification for each NEW pending approval of any
/// computer a window shows (title = pane name / alias, body = what is asked), with Approve / Deny
/// buttons for plain approve-or-deny approvals; clicking it brings that window forward and focuses
/// the pane. The notification goes away when the approval is answered or expires. The Dock tile
/// badge counts every pending approval.
///
/// Notifies only when it would otherwise be missed: the app is not frontmost, or the approval's
/// pane is not on screen. Permission is asked the first time a notification is needed.
@MainActor
final class ApprovalNotifier: NSObject {
    static let shared = ApprovalNotifier()

    private struct WeakFleet { weak var fleet: FleetModel? }
    private var fleets: [ObjectIdentifier: WeakFleet] = [:]
    /// Approval ids already seen per computer (nil until that computer's first answer: the
    /// approvals pending at connect are a baseline, not news).
    private var known: [String: Set<String>] = [:]
    /// Authorization: nil = not asked yet.
    private(set) var authorized: Bool? {
        didSet { if oldValue != authorized { updateBadge() } }
    }
    private(set) var lastError: String?
    private var asking = false
    private var waiting: [UNNotificationRequest] = []
    /// Notifications posted (ids), for the debug dump.
    private(set) var postedIds: [String] = []
    /// What happened to each new approval ("notify apr_1" / "skip apr_2"), for the debug dump.
    private(set) var decisions: [String] = []

    static let category = "wmux.approval.approveDeny"
    static let approveAction = "wmux.approve"
    static let denyAction = "wmux.deny"

    /// UNUserNotificationCenter needs a real app bundle (it traps for a bare `swift run` binary).
    private var center: UNUserNotificationCenter? {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil ? UNUserNotificationCenter.current() : nil
    }

    func setUp() {
        guard let c = center else { return }
        c.delegate = self
        let approve = UNNotificationAction(identifier: Self.approveAction, title: L10n.t("approval_approve"), options: [])
        let deny = UNNotificationAction(identifier: Self.denyAction, title: L10n.t("approval_deny"), options: [.destructive])
        c.setNotificationCategories([
            UNNotificationCategory(identifier: Self.category, actions: [approve, deny], intentIdentifiers: [], options: []),
        ])
        c.getNotificationSettings { s in
            let st = s.authorizationStatus
            Task { @MainActor in
                switch st {
                case .authorized, .provisional: ApprovalNotifier.shared.authorized = true
                case .denied: ApprovalNotifier.shared.authorized = false
                default: break
                }
            }
        }
    }

    func register(_ f: FleetModel) { fleets[ObjectIdentifier(f)] = WeakFleet(fleet: f) }

    func unregister(_ f: FleetModel) {
        fleets[ObjectIdentifier(f)] = nil
        updateBadge()
    }

    private var liveFleets: [FleetModel] { fleets.values.compactMap(\.fleet) }

    private static func noteId(_ computerId: String, _ approvalId: String) -> String { computerId + "|" + approvalId }

    /// A Fleet fetched (or optimistically changed) its pending approvals. Call on every fetch:
    /// the first one of a computer is the baseline (what was pending at connect is not news).
    func approvalsChanged(_ f: FleetModel) {
        let cid = f.computerId
        let now = Set(f.approvals.map(\.id))
        defer { updateBadge() }
        guard let before = known[cid] else {
            known[cid] = now
            return
        }
        known[cid] = now
        let gone = before.subtracting(now).map { Self.noteId(cid, $0) }
        if !gone.isEmpty, let c = center {
            c.removeDeliveredNotifications(withIdentifiers: gone)
            c.removePendingNotificationRequests(withIdentifiers: gone)
            postedIds.removeAll { gone.contains($0) }
        }
        for a in f.approvals where !before.contains(a.id) {
            let notify = shouldNotify(f, a)
            decisions.append((notify ? "notify " : "skip ") + a.id)
            if decisions.count > 20 { decisions.removeFirst() }
            if notify { post(f, a) }
        }
    }

    /// The user would miss it: the app is in the background, or the pane is not on screen.
    private func shouldNotify(_ f: FleetModel, _ a: Approval) -> Bool {
        guard NSApp.isActive, let w = f.window, w.isVisible, !w.isMiniaturized, w.occlusionState.contains(.visible) else { return true }
        return !f.visibleSessionIds.contains(a.sessionId)
    }

    private func post(_ f: FleetModel, _ a: Approval) {
        let content = UNMutableNotificationContent()
        content.title = f.row(a.sessionId).map { f.nameOf($0) } ?? a.sessionId
        content.subtitle = f.computer?.name ?? ""
        var body = a.title
        if let cmd = a.toolInputSummary?.trimmingCharacters(in: .whitespacesAndNewlines), !cmd.isEmpty, !body.contains(cmd) { body += "\n" + cmd }
        content.body = body
        content.sound = .default
        content.userInfo = ["computerId": f.computerId, "sessionId": a.sessionId, "approvalId": a.id]
        content.threadIdentifier = f.computerId
        if a.answerMode(f.config) == .approveDeny { content.categoryIdentifier = Self.category }
        let req = UNNotificationRequest(identifier: Self.noteId(f.computerId, a.id), content: content, trigger: nil)
        deliver(req)
    }

    private func deliver(_ req: UNNotificationRequest) {
        guard let c = center else { return }
        switch authorized {
        case true?:
            add(req, to: c)
        case false?:
            return
        case nil:
            waiting.append(req)
            guard !asking else { return }
            asking = true
            c.requestAuthorization(options: [.alert, .sound, .badge]) { ok, err in
                let msg = err.map { String(describing: $0) }
                Task { @MainActor in
                    let me = ApprovalNotifier.shared
                    me.asking = false
                    me.authorized = ok
                    me.lastError = msg
                    if let msg { NSLog("wmux Remote: notification permission: %@", msg) }
                    let queued = me.waiting
                    me.waiting = []
                    if ok, let center = me.center { for r in queued { me.add(r, to: center) } }
                }
            }
        }
    }

    private func add(_ req: UNNotificationRequest, to c: UNUserNotificationCenter) {
        let id = req.identifier
        c.add(req) { err in
            Task { @MainActor in
                if let err {
                    ApprovalNotifier.shared.lastError = String(describing: err)
                    NSLog("wmux Remote: notification not posted: %@", String(describing: err))
                } else {
                    ApprovalNotifier.shared.postedIds.append(id)
                }
            }
        }
    }

    /// Dock tile badge: every pending approval of every computer on screen (once per computer).
    func updateBadge() {
        var perComputer: [String: Int] = [:]
        for f in liveFleets { perComputer[f.computerId] = max(perComputer[f.computerId] ?? 0, f.approvals.count) }
        let total = perComputer.values.reduce(0, +)
        badgeCount = total
        let label = total > 0 ? String(total) : nil
        let tile = NSApp.dockTile
        if authorized == true {
            // The system badge (shown only while the app may badge).
            if tile.contentView != nil { tile.contentView = nil; tile.display() }
            if tile.badgeLabel != label { tile.badgeLabel = label }
        } else {
            // Notifications not allowed (or not asked yet): macOS hides the system badge then, so
            // draw it into the tile ourselves — the count must show regardless.
            if tile.badgeLabel != nil { tile.badgeLabel = nil }
            if let label {
                let v = (tile.contentView as? DockBadgeView) ?? DockBadgeView()
                v.label = label
                tile.contentView = v
            } else {
                tile.contentView = nil
            }
            tile.display()
        }
    }

    /// Total pending approvals (what the badge shows).
    private(set) var badgeCount = 0

    /// The system's current authorization status (debug dump): refreshed asynchronously.
    private(set) var statusText = "?"
    func refreshStatus() {
        center?.getNotificationSettings { s in
            let t: String
            switch s.authorizationStatus {
            case .notDetermined: t = "notDetermined"
            case .denied: t = "denied"
            case .authorized: t = "authorized"
            case .provisional: t = "provisional"
            default: t = "other"
            }
            let alert = s.alertSetting == .enabled ? "alert" : "no-alert"
            Task { @MainActor in ApprovalNotifier.shared.statusText = t + "/" + alert }
        }
    }

    // ── responses ──────────────────────────────────────────────────────────────

    /// A notification click / button (also driven by the test-only debug channel).
    func handle(action: String, info: [AnyHashable: Any]) {
        guard let cid = info["computerId"] as? String, let sid = info["sessionId"] as? String else { return }
        let aid = info["approvalId"] as? String
        let f = liveFleets.first { $0.computerId == cid }
        switch action {
        case Self.approveAction, Self.denyAction:
            guard let f, let a = f.approvals.first(where: { $0.id == aid }) else { return }
            if action == Self.approveAction { f.approve(a) } else { f.deny(a) }
        default:
            // Clicked: bring that window forward and focus the pane.
            NSApp.activate(ignoringOtherApps: true)
            if let f {
                f.window?.makeKeyAndOrderFront(nil)
                if f.window?.isMiniaturized == true { f.window?.deminiaturize(nil) }
                f.select(sid)
            }
        }
    }
}

extension ApprovalNotifier: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        // Only posted when the pane is not on screen: show it even while the app is frontmost.
        completionHandler([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let action = response.actionIdentifier
        let info = response.notification.request.content.userInfo
        let box = InfoBox(info)
        Task { @MainActor in
            ApprovalNotifier.shared.handle(action: action, info: box.info)
            completionHandler()
        }
    }
}

/// The app icon with a red count badge, for the Dock tile when the system badge is not allowed.
final class DockBadgeView: NSView {
    var label = "" { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        NSApp.applicationIconImage?.draw(in: bounds)
        let font = NSFont.systemFont(ofSize: bounds.height * 0.22, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
        let text = NSAttributedString(string: label, attributes: attrs)
        let ts = text.size()
        let h = bounds.height * 0.34
        let w = max(h, ts.width + h * 0.5)
        let r = NSRect(x: bounds.maxX - w - bounds.width * 0.02, y: bounds.maxY - h - bounds.height * 0.02, width: w, height: h)
        NSColor(red: 1.0, green: 0.23, blue: 0.19, alpha: 1).setFill()
        NSBezierPath(roundedRect: r, xRadius: h / 2, yRadius: h / 2).fill()
        text.draw(at: NSPoint(x: r.midX - ts.width / 2, y: r.midY - ts.height / 2))
    }
}

private final class InfoBox: @unchecked Sendable {
    let info: [AnyHashable: Any]
    init(_ i: [AnyHashable: Any]) { info = i }
}
