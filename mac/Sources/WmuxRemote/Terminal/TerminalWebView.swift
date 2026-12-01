import AppKit
import SwiftUI
import WebKit

/// Where the bundled terminal page lives (a copy of app/src/main/assets/terminal).
enum TerminalAssets {
    static let resourceBundleName = "WmuxRemote_WmuxRemote.bundle"

    /// The `terminal` directory: inside the SwiftPM resource bundle in Contents/Resources (the
    /// assembled .app) or next to the executable (`swift build` / `swift run`).
    static let directory: URL? = {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let res = Bundle.main.resourceURL {
            candidates.append(res.appendingPathComponent(resourceBundleName).appendingPathComponent("terminal"))
            candidates.append(res.appendingPathComponent("terminal"))
        }
        candidates.append(Bundle.main.bundleURL.appendingPathComponent(resourceBundleName).appendingPathComponent("terminal"))
        if let exe = Bundle.main.executableURL?.deletingLastPathComponent() {
            candidates.append(exe.appendingPathComponent(resourceBundleName).appendingPathComponent("terminal"))
        }
        for c in candidates where fm.fileExists(atPath: c.appendingPathComponent("index.html").path) {
            return c
        }
        // Not `Bundle.module`: its accessor only looks in the .app root (where a bundle would break
        // code signing) and then fatalErrors.
        return nil
    }()
}

/// Serves `wmux-asset://terminal/<path>` from [TerminalAssets.directory]. A custom scheme keeps the
/// page's CSP (`default-src 'self'`) meaningful: scripts, styles and fonts come from that origin only.
final class TerminalAssetSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "wmux-asset"

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, let root = TerminalAssets.directory else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        var path = url.path
        if path.isEmpty || path == "/" { path = "/index.html" }
        let comps = path.split(separator: "/").map(String.init)
        guard url.host == "terminal", !comps.contains(".."), !comps.contains(where: { $0.hasPrefix(".") }) else {
            respond(task, url: url, status: 403, mime: "text/plain", body: Data("forbidden".utf8))
            return
        }
        let file = comps.reduce(root) { $0.appendingPathComponent($1) }
        guard let data = try? Data(contentsOf: file) else {
            respond(task, url: url, status: 404, mime: "text/plain", body: Data("not found".utf8))
            return
        }
        respond(task, url: url, status: 200, mime: Self.mime(for: file.pathExtension), body: data)
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}

    private func respond(_ task: WKURLSchemeTask, url: URL, status: Int, mime: String, body: Data) {
        let headers = [
            "Content-Type": mime,
            "Content-Length": String(body.count),
            "Cache-Control": "no-cache",
            "Access-Control-Allow-Origin": "\(Self.scheme)://terminal",
        ]
        let resp = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        task.didReceive(resp)
        task.didReceive(body)
        task.didFinish()
    }

    static func mime(for ext: String) -> String {
        switch ext.lowercased() {
        case "html", "htm": return "text/html; charset=utf-8"
        case "js": return "text/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "woff2": return "font/woff2"
        case "woff": return "font/woff"
        case "ttf": return "font/ttf"
        case "json": return "application/json"
        case "svg": return "image/svg+xml"
        case "png": return "image/png"
        case "txt": return "text/plain; charset=utf-8"
        default: return "application/octet-stream"
        }
    }
}

/// The WKWebView that hosts the shared terminal page, plus the native side of its bridge.
@MainActor
final class TerminalWebHost: NSObject, TerminalPageHost, WKNavigationDelegate, WKScriptMessageHandler {
    let webView: TerminalWKWebView
    let controller: TerminalController
    private let onInput: (Data) -> Void
    private(set) var ready = false
    private(set) var destroyed = false
    var isPageReady: Bool { ready && !destroyed }
    private(set) var inputEnabled = false
    /// This terminal is the focused tile: it takes the keyboard (one terminal at a time).
    private(set) var wantsFocus = true

    init(controller: TerminalController, inputEnabled: Bool, wantsFocus: Bool = true, onInput: @escaping (Data) -> Void) {
        self.controller = controller
        self.onInput = onInput
        self.inputEnabled = inputEnabled
        self.wantsFocus = wantsFocus

        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(TerminalAssetSchemeHandler(), forURLScheme: TerminalAssetSchemeHandler.scheme)
        config.websiteDataStore = .nonPersistent()
        config.suppressesIncrementalRendering = false
        let ucc = WKUserContentController()
        // The page's fallback bridge (`WmuxAndroid.postMessage`) → webkit.messageHandlers.wmux.
        let bridge = """
        window.WmuxAndroid = { postMessage: function (m) { try { window.webkit.messageHandlers.wmux.postMessage(String(m)); } catch (e) {} } };
        """
        ucc.addUserScript(WKUserScript(source: bridge, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        config.userContentController = ucc
        config.preferences.javaScriptCanOpenWindowsAutomatically = false

        webView = TerminalWKWebView(frame: .zero, configuration: config)
        super.init()
        ucc.add(WeakScriptHandler(self), name: "wmux")
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = false
        webView.allowsMagnification = false
        webView.setValue(false, forKey: "drawsBackground")
        webView.underPageBackgroundColor = TerminalTheme.nsBackground(controller.theme)
        controller.onThemeChange = { [weak webView] name in webView?.underPageBackgroundColor = TerminalTheme.nsBackground(name) }
        if #available(macOS 13.3, *) { webView.isInspectable = true }

        controller.attach(self)
        load()
    }

    private func load() {
        let font = controller.fontSize
        let fontStr = font == font.rounded() ? String(Int(font)) : String(font)
        let url = URL(string: "\(TerminalAssetSchemeHandler.scheme)://terminal/index.html?font=\(fontStr)&platform=desktop&theme=\(controller.theme)")!
        webView.load(URLRequest(url: url))
    }

    func tearDown() {
        guard !destroyed else { return }
        destroyed = true
        ready = false
        controller.detach(self)
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "wmux")
        webView.navigationDelegate = nil
        webView.stopLoading()
    }

    // ── native → page ──────────────────────────────────────────────────────────

    func postToPage(_ messages: [String]) {
        guard !destroyed, ready, !messages.isEmpty else { return }
        var js = "(function(r){if(!r)return;"
        for m in messages { js += "r(" + Self.jsString(m) + ");" }
        js += "})(window.__wmuxRecv);"
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    private func post(_ msg: String) { postToPage([msg]) }

    static func jsString(_ s: String) -> String {
        if let d = try? JSONSerialization.data(withJSONObject: [s], options: [.fragmentsAllowed]),
           var str = String(data: d, encoding: .utf8) {
            str.removeFirst()
            str.removeLast()
            return str
        }
        return "\"\""
    }

    func setInputEnabled(_ on: Bool) {
        guard on != inputEnabled else { return }
        inputEnabled = on
        post(on ? "e1" : "e0")
        if on && wantsFocus { focus() }
    }

    /// The tile became (or stopped being) the focused one.
    func setWantsFocus(_ on: Bool) {
        guard on != wantsFocus else { return }
        wantsFocus = on
        if on { focus() }
    }

    func focus() {
        guard ready, inputEnabled, let w = webView.window else { return }
        w.makeFirstResponder(webView)
        post("o")
    }

    // ── page → native ──────────────────────────────────────────────────────────

    nonisolated func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated {
            if let msg = message.body as? String { self.onPageMessage(msg) }
        }
    }

    private func onPageMessage(_ msg: String) {
        guard !destroyed, let type = msg.first else { return }
        let body = String(msg.dropFirst())
        switch type {
        case "R":
            ready = true
            controller.onViewReady(self)
            post(inputEnabled ? "e1" : "e0")
            if inputEnabled && wantsFocus {
                DispatchQueue.main.async { [weak self] in self?.focus() }
            }
            if inputEnabled, let text = AppModel.shared.debugTypeText {
                AppModel.shared.debugTypeText = nil
                let js = "window.__wmuxTerm.input(" + Self.jsString(text) + ", true)"
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                    self?.webView.evaluateJavaScript(js, completionHandler: nil)
                }
            }
        case "d":
            if inputEnabled, let d = body.data(using: .utf8) { onInput(d) }
        case "b":
            if inputEnabled { onInput(Data(body.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) })) }
        case "g":
            let p = body.split(separator: ",")
            if p.count == 2, let c = Int(p[0]), let r = Int(p[1]), c > 0, r > 0 { controller.onGridSize(cols: c, rows: r) }
        case "C":
            if !body.isEmpty {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(body, forType: .string)
            }
        case "P":
            paste()
        case "f":
            if let px = Double(body) { controller.onFontFromView(px) }
        case "n":
            let p = body.split(separator: ",")
            if p.count == 2, let i = Int(p[0]), let c = Int(p[1]) { controller.onSearchResult(index: i, count: c) }
        case "l":
            #if DEBUG
            NSLog("terminal page: %@", body)
            #endif
        default:
            break   // t (tap), S/s (selection), h (haptic): touch-only
        }
    }

    /// Cmd+V / Edit ▸ Paste: the page applies bracketed paste.
    func paste() {
        guard inputEnabled, let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else { return }
        post("p" + text)
    }

    func copySelection() {
        // The page answers Cmd+C itself when it has focus; this is for the menu item.
        webView.evaluateJavaScript("(function(){var t=window.__wmuxTerm;return t&&t.hasSelection()?t.getSelection():''})()") { result, _ in
            if let s = result as? String, !s.isEmpty {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(s, forType: .string)
            }
        }
    }

    // ── navigation ─────────────────────────────────────────────────────────────

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                             decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        let ok = navigationAction.request.url?.scheme == TerminalAssetSchemeHandler.scheme
        decisionHandler(ok ? .allow : .cancel)
    }

    nonisolated func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        MainActor.assumeIsolated {
            guard !destroyed else { return }
            ready = false
            controller.attach(self)
            load()
        }
    }
}

/// Breaks the WKUserContentController → handler retain cycle.
private final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ t: WKScriptMessageHandler) { target = t }
    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(c, didReceive: message)
    }
}

/// WKWebView that routes Edit ▸ Copy / Paste to the terminal page (xterm's selection is not a DOM
/// selection) and accepts the first mouse click without an extra activation click.
final class TerminalWKWebView: WKWebView {
    weak var host: TerminalWebHost?
    /// A click (or keyboard focus) landed in this terminal: its tile becomes the focused one.
    var onActivate: (() -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        onActivate?()
        super.mouseDown(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        onActivate?()
        super.rightMouseDown(with: event)
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok, let f = onActivate { DispatchQueue.main.async { f() } }
        return ok
    }

    @objc func copy(_ sender: Any?) {
        MainActor.assumeIsolated { host?.copySelection() }
    }

    @objc func paste(_ sender: Any?) {
        MainActor.assumeIsolated { host?.paste() }
    }
}

/// SwiftUI wrapper. Re-created per pane (`.id(sessionId)`); the controller replays the output.
struct TerminalView: NSViewRepresentable {
    let controller: TerminalController
    let inputEnabled: Bool
    /// Only the focused tile's terminal takes the keyboard.
    var isFocused = true
    /// Bumped to give the keyboard back to this (focused) terminal, e.g. after the find bar closes.
    var focusToken = 0
    var onActivate: (() -> Void)? = nil
    let onInput: (Data) -> Void

    final class Coordinator {
        var host: TerminalWebHost?
        var focusToken = 0
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> TerminalWKWebView {
        let host = TerminalWebHost(controller: controller, inputEnabled: inputEnabled, wantsFocus: isFocused, onInput: onInput)
        host.webView.host = host
        host.webView.onActivate = onActivate
        context.coordinator.host = host
        context.coordinator.focusToken = focusToken
        return host.webView
    }

    func updateNSView(_ nsView: TerminalWKWebView, context: Context) {
        nsView.onActivate = onActivate
        context.coordinator.host?.setWantsFocus(isFocused)
        context.coordinator.host?.setInputEnabled(inputEnabled)
        if context.coordinator.focusToken != focusToken {
            context.coordinator.focusToken = focusToken
            if isFocused { context.coordinator.host?.focus() }
        }
    }

    static func dismantleNSView(_ nsView: TerminalWKWebView, coordinator: Coordinator) {
        coordinator.host?.tearDown()
        coordinator.host = nil
    }
}
