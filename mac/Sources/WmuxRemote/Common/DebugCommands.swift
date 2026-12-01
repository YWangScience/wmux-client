import AppKit
import Foundation
import UserNotifications
import WmuxCore

/// Test-only remote control, for driving a test instance when synthetic mouse / keyboard input is
/// unavailable (e.g. the screen is locked). Enabled only with a separate profile
/// (`WMUX_REMOTE_DATA_DIR`) and `--debug-commands <state-file>`; commands arrive as distributed
/// notifications named `wmux-remote.debug.<pid>` whose `object` is the command line:
///   select <sessionId> | focus <tileId> | tab <tileId> <tabId> | mode mirror|single |
///   type <text> (key events to the key window's first responder) | key | font <delta> | dump
///   | settings | menu <n> [seconds] (pop up a main-menu submenu, for screenshots)
///   | about | abouttap | game | throw <vx> <vy> | solve [rot] | hold <x> <y> | release [<vx> <vy>] | place <x> <y>
///   | eggslow <n> | eggdump | icon <id> | iconpicker | eggreset
/// `dump` writes the window / layout / stream state as JSON to the state file.
@MainActor
enum DebugCommands {
    static weak var fleet: FleetModel?
    private static var stateFile: String?
    private static var observer: NSObjectProtocol?

    static func install() {
        guard ProcessInfo.processInfo.environment["WMUX_REMOTE_DATA_DIR"]?.isEmpty == false,
              let file = AppModel.argument("--debug-commands") else { return }
        stateFile = file
        let name = Notification.Name("wmux-remote.debug.\(ProcessInfo.processInfo.processIdentifier)")
        observer = DistributedNotificationCenter.default().addObserver(forName: name, object: nil, queue: .main) { note in
            let line = (note.object as? String) ?? ""
            MainActor.assumeIsolated { run(line) }
        }
    }

    private static func run(_ line: String) {
        let parts = line.split(separator: " ", maxSplits: 2).map(String.init)
        guard let cmd = parts.first else { return }
        let arg1 = parts.count > 1 ? parts[1] : ""
        let rest = parts.count > 2 ? parts[2] : ""
        switch cmd {
        case "select": fleet?.select(arg1)
        case "focus": fleet?.focusTile(arg1)
        case "tab": fleet?.activateTab(tile: arg1, tab: rest)
        case "mode": fleet?.setLayoutMode(PaneLayoutMode(rawValue: arg1) ?? .mirror)
        case "font": fleet?.adjustFont(by: Double(arg1) ?? 0)
        case "key":
            NSApp.activate(ignoringOtherApps: true)
            mainWindow?.makeKeyAndOrderFront(nil)
        case "type":
            type(parts.dropFirst().joined(separator: " "))
        case "dump":
            dump()
        case "buffer":
            buffers()
        case "notif":
            // notif click|approve|deny <approvalId>: what a notification click / button does.
            guard let f = fleet, let a = f.approvals.first(where: { $0.id == rest }) else { return }
            let action = arg1 == "approve" ? ApprovalNotifier.approveAction
                : arg1 == "deny" ? ApprovalNotifier.denyAction : UNNotificationDefaultActionIdentifier
            ApprovalNotifier.shared.handle(action: action, info: ["computerId": f.computerId, "sessionId": a.sessionId, "approvalId": a.id])
        case "findq":
            // findq <text> | findq !case <text>: what typing into the find bar does.
            let all = parts.dropFirst().joined(separator: " ")
            let cs = all.hasPrefix("!case ")
            fleet?.updateFind(query: cs ? String(all.dropFirst(6)) : all, caseSensitive: cs)
        case "read":
            fleet?.setReading(arg1 == "on")
        case "hide":
            NSApp.hide(nil)
        case "settings":
            // settings: open the Settings window (as the app menu's "Settings…" does).
            NSApp.activate(ignoringOtherApps: true)
            if let appMenu = NSApp.mainMenu?.item(at: 0)?.submenu,
               let i = appMenu.items.firstIndex(where: { $0.keyEquivalent == "," }) {
                appMenu.performActionForItem(at: i)
            }
        case "menu":
            // menu <n> [seconds]: pop up the n-th main-menu submenu (0 = app menu) for a screenshot.
            popUpMenu(Int(arg1) ?? 1, seconds: Double(rest) ?? 4)
        default:
            // about | abouttap | game | throw <vx> <vy> | solve [rotation] | eggdump | icon <id> |
            // iconpicker | eggreset — the About window's easter egg (EggDebug).
            EggDebug.run(cmd, arg1, rest, stateFile: stateFile)
        }
    }

    /// Every terminal view in the window: its session and the last lines of xterm's buffer
    /// (written to `<state-file>.buf`). Reads the emulator's state, so it works while the
    /// window is not painted (screen locked).
    private static func buffers() {
        guard let file = stateFile, let root = mainWindow?.contentView else { return }
        var webs: [TerminalWKWebView] = []
        var stack: [NSView] = [root]
        while let v = stack.popLast() {
            if let w = v as? TerminalWKWebView { webs.append(w) }
            stack.append(contentsOf: v.subviews)
        }
        var out: [String: Any] = [:]
        var left = webs.count
        let js = "(function(){var t=window.__wmuxTerm;if(!t)return '';var b=t.buffer.active,o=[];" +
            "for(var i=Math.max(0,b.length-6);i<b.length;i++){var l=b.getLine(i);o.push(l?l.translateToString(true):'')}" +
            "var rs=t._core&&t._core._renderService;var info=' vis '+document.visibilityState+' paused '+(rs&&rs._isPaused)+' renderer '+(rs&&rs._renderer&&rs._renderer.value&&rs._renderer.value.constructor.name)+' canvases '+document.querySelectorAll('canvas').length+' vp '+b.viewportY+'/'+b.baseY+'/'+b.length+' wrap '+document.body.clientWidth+'x'+document.body.clientHeight;" +
            "return t.cols+'x'+t.rows+' font '+t.options.fontSize+' bg '+t.options.theme.background+info+'\\n'+o.join('\\n')})()"
        func finish() {
            if let d = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys]) {
                try? d.write(to: URL(fileURLWithPath: file + ".buf"))
            }
        }
        if webs.isEmpty { finish() }
        for (i, w) in webs.enumerated() {
            let sid = fleet?.panes.first(where: { $0.value.controller === w.host?.controller })?.key ?? "view\(i)"
            let frame = w.convert(w.bounds, to: nil)
            w.evaluateJavaScript(js) { result, _ in
                MainActor.assumeIsolated {
                    let bridge = (w.host.map { "hostReady=\($0.ready) destroyed=\($0.destroyed) " + $0.controller.debugState($0) }) ?? "no host"
                    out[sid] = ["frame": "\(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height))",
                                "bridge": bridge,
                                "text": (result as? String) ?? ""]
                    left -= 1
                    if left == 0 { finish() }
                }
            }
        }
    }

    private static var mainWindow: NSWindow? {
        NSApp.windows.first { $0.isVisible && $0.contentView != nil && !($0 is NSPanel) && $0.frame.width > 600 }
    }

    /// Shows a main-menu submenu as a pop-up below the window's top-left corner and closes it
    /// after `seconds` (menu tracking runs a nested loop; the timer fires in its common modes).
    private static func popUpMenu(_ index: Int, seconds: Double) {
        guard let main = NSApp.mainMenu, index >= 0, index < main.numberOfItems,
              let menu = main.item(at: index)?.submenu, let w = mainWindow, let cv = w.contentView else { return }
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        menu.update()
        let timer = Timer(timeInterval: seconds, repeats: false) { _ in menu.cancelTracking() }
        RunLoop.main.add(timer, forMode: .common)
        let top = NSPoint(x: 40, y: cv.isFlipped ? 10 : cv.bounds.height - 10)
        let t0 = Date()
        let shown = menu.popUp(positioning: nil, at: top, in: cv)
        // The menu bar's titles and this menu's items, for checking localization as text too.
        if let file = stateFile {
            let titles = (0..<main.numberOfItems).compactMap { main.item(at: $0)?.title }
            let items = menu.items.map { $0.isSeparatorItem ? "—" : $0.title }
            let obj: [String: Any] = ["menuBar": titles, "menu": menu.title, "items": items,
                                      "shown": shown, "seconds": Date().timeIntervalSince(t0)]
            if let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted]) {
                try? data.write(to: URL(fileURLWithPath: file + ".menu\(index)"))
            }
        }
    }

    /// Key events through the window, so they reach whatever is first responder (the focused tile).
    private static func type(_ text: String) {
        guard let w = mainWindow else { return }
        for ch in text {
            let s = String(ch)
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                if let ev = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: w.windowNumber, context: nil, characters: s,
                                             charactersIgnoringModifiers: s, isARepeat: false, keyCode: 0) {
                    // Through the app's event loop, like a real keystroke (NSApp.sendEvent → key
                    // window → first responder / its input context).
                    NSApp.postEvent(ev, atStart: false)
                }
            }
        }
    }

    private static func dump() {
        guard let file = stateFile else { return }
        var out: [String: Any] = [:]
        if let f = fleet {
            out["mode"] = f.layoutMode.rawValue
            out["shownKey"] = f.shownKey ?? NSNull()
            out["focusedTileId"] = f.focusedTileId ?? NSNull()
            out["selected"] = f.selectedSessionId ?? NSNull()
            out["visible"] = f.visibleSessionIds.sorted()
            out["livePanes"] = f.panes.keys.sorted()
            out["title"] = f.focusedTitle ?? NSNull()
            out["approvals"] = f.approvals.map { "\($0.id)@\($0.sessionId)" }
            out["reading"] = f.readingSessionIds.sorted()
            out["find"] = f.find.map { "\($0.query)|case=\($0.caseSensitive)|\($0.sessionId ?? "")" } ?? NSNull()
            if let r = f.pane?.controller.searchResult { out["findResult"] = "\(r.index)/\(r.count)" }
            if let sid = f.selectedSessionId, let feed = f.feeds[sid] {
                out["feed"] = "rows=\(feed.log.events.count) cursor=\(feed.log.cursor ?? "-") older=\(feed.log.olderCursor ?? "-") hasOlder=\(feed.log.hasOlder) disabled=\(feed.disabled) reason=\(feed.unavailableReason ?? "-")"
            }
            let n = ApprovalNotifier.shared
            n.refreshStatus()
            out["notifyStatus"] = n.statusText
            out["notifyDecisions"] = n.decisions
            out["notify"] = "authorized=\(n.authorized.map(String.init) ?? "nil") posted=\(n.postedIds) err=\(n.lastError ?? "-") badge=\(NSApp.dockTile.badgeLabel ?? "")"
            out["appActive"] = NSApp.isActive
            out["tiles"] = (f.layout?.tiles ?? []).map { t -> [String: Any] in
                var d: [String: Any] = ["id": t.id, "tabs": t.tabs.map(\.id), "active": t.activeTab?.id ?? ""]
                if let sid = t.activeSessionId, let p = f.panes[sid] {
                    d["session"] = sid
                    d["pty"] = p.cols.map { "\($0)x\(p.rows ?? 0)" } ?? ""
                    d["grid"] = p.controller.gridSize.map { "\($0.cols)x\($0.rows)" } ?? ""
                    d["font"] = p.controller.fontSize
                    d["theme"] = p.controller.theme
                }
                return d
            }
        }
        if let w = mainWindow {
            out["windowKey"] = w.isKeyWindow
            let fr = w.firstResponder
            out["firstResponder"] = fr.map { String(describing: Swift.type(of: $0)) } ?? ""
            if let web = fr as? TerminalWKWebView, let sid = fleet?.panes.first(where: { $0.value.controller === web.host?.controller })?.key { out["firstResponderSession"] = sid }
        }
        if let d = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys]) {
            try? d.write(to: URL(fileURLWithPath: file))
        }
    }
}
