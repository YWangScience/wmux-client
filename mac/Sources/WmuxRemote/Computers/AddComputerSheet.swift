import AppKit
import SwiftUI
import WmuxCore

/// Add (or re-pair) a computer: "Tailscale / URL" (address + 8-char code, or a pasted pair link)
/// or "SSH" (host / ~/.ssh/config alias via the system ssh). Port of the Android PairScreen.
struct AddComputerSheet: View {
    /// Re-pair this computer instead of adding one.
    let existingId: String?
    /// A pair link to apply on open (pairs right away when it carries address and code).
    var initialLink: String? = nil
    /// Called with the new / re-paired computer id.
    let onDone: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    private var app: AppModel { AppModel.shared }

    enum Tab: Hashable { case url, ssh }
    @State private var tab: Tab = .url

    // URL form
    @State private var url = ""
    @State private var code = ""
    @State private var name = ""
    @State private var urlError: String?
    @State private var urlErrorDetail: String?

    // SSH form
    @State private var host = ""
    @State private var port = ""
    @State private var remotePort = ""
    @State private var deviceName = DeviceNames.defaultForThisMac
    @State private var sshName = ""
    @State private var sshError: String?
    @State private var hostKey: HostKeyPrompt?

    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.t(existingId == nil ? "pair_title" : "pair_title_repair")).font(.title2.weight(.semibold))
            Picker("", selection: $tab) {
                Text(L10n.t("pair_tab_url")).tag(Tab.url)
                Text(L10n.t("pair_tab_ssh")).tag(Tab.ssh)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .disabled(busy)

            Group {
                switch tab {
                case .url: urlForm
                case .ssh: sshForm
                }
            }
            .disabled(busy)

            HStack {
                if busy {
                    ProgressView().controlSize(.small)
                    if tab == .ssh { Text(L10n.t("ssh_pairing")).font(.callout).foregroundStyle(.secondary) }
                }
                Spacer()
                Button(L10n.t("cancel"), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(L10n.t(tab == .url ? "pair_button" : "ssh_pair_button")) {
                    if tab == .url { pairURL() } else { pairSSH() }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(busy)
            }
        }
        .padding(22)
        .frame(width: 560)
        .onAppear(perform: prefill)
        .alert(L10n.t("ssh_hostkey_title"), isPresented: Binding(get: { hostKey != nil }, set: { if !$0 { hostKey = nil } }),
               presenting: hostKey) { _ in
            Button(L10n.t("ssh_hostkey_trust")) { trustAndRetry() }
            Button(L10n.t("cancel"), role: .cancel) { hostKey = nil }
        } message: { p in
            Text(L10n.t("ssh_hostkey_body", p.host) + "\n\n" + p.fingerprint + "\n\n" + L10n.t("ssh_hostkey_verify"))
        }
    }

    // ── Tailscale / URL ────────────────────────────────────────────────────────

    private var urlForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.t("pair_link_hint")).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(L10n.t("pair_paste_link"), systemImage: "doc.on.clipboard") { pasteLink() }
                Spacer()
            }
            labeled(L10n.t("pair_url"), hint: L10n.t("pair_url_hint")) {
                TextField("https://my-mac.tail1234.ts.net", text: $url)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: url) { _, v in
                        urlError = nil
                        // A whole pair link typed / pasted into the address: split it.
                        if v.contains("code=") { applyLink(v) }
                    }
            }
            labeled(L10n.t("pair_code"), hint: L10n.t("pair_code_hint")) {
                TextField("ABCD2345", text: $code)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .onChange(of: code) { _, v in
                        let f = PairLink.filterCodeInput(v)
                        if f != v { code = f }
                        urlError = nil
                    }
            }
            labeled(L10n.t("pair_name"), hint: L10n.t("pair_name_hint")) {
                TextField("", text: $name).textFieldStyle(.roundedBorder)
            }
            errorView(urlError, detail: urlErrorDetail)
            Text(L10n.t("pair_security_note")).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func pasteLink() {
        guard let s = NSPasteboard.general.string(forType: .string) else {
            urlError = L10n.t("pair_scan_invalid")
            return
        }
        applyLink(s)
    }

    /// A pasted link (or bare code). Pairs right away when it carried both address and code.
    private func applyLink(_ raw: String) {
        switch PairLink.parse(raw) {
        case let .client(baseURL, c):
            if let b = baseURL { url = b.absoluteString }
            if let c { code = c }
            urlError = c == nil ? L10n.t("pair_scan_no_code") : nil
            urlErrorDetail = nil
        case .computerLink:
            urlError = L10n.t("pair_scan_computer_link")
        case .invalid:
            urlError = L10n.t("pair_scan_invalid")
        }
    }

    private func pairURL() {
        guard let base = normalizeBaseURL(url) else {
            urlError = L10n.t("pair_err_bad_url")
            return
        }
        guard let c = PairLink.normalizeCode(code) else {
            urlError = L10n.t("pair_err_bad_code")
            return
        }
        url = base.absoluteString
        busy = true
        urlError = nil
        urlErrorDetail = nil
        Task {
            defer { busy = false }
            do {
                let id = try await app.pairDirect(baseURL: base, code: c, name: name, existingId: existingId)
                onDone(id)
                dismiss()
            } catch {
                let (msg, detail) = ErrorText.pairError(error)
                urlError = msg
                urlErrorDetail = detail
            }
        }
    }

    // ── SSH ────────────────────────────────────────────────────────────────────

    private var sshForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.t("ssh_intro")).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            labeled(L10n.t("ssh_host"), hint: L10n.t("ssh_host_hint")) {
                TextField("user@192.168.1.20", text: $host).textFieldStyle(.roundedBorder)
                    .onChange(of: host) { _, _ in sshError = nil }
            }
            HStack(alignment: .top, spacing: 12) {
                labeled(L10n.t("ssh_port"), hint: nil) {
                    TextField("22", text: $port).textFieldStyle(.roundedBorder)
                }
                labeled(L10n.t("ssh_remote_port"), hint: L10n.t("ssh_remote_port_hint")) {
                    TextField("", text: $remotePort).textFieldStyle(.roundedBorder)
                }
            }
            labeled(L10n.t("ssh_device_name"), hint: L10n.t("ssh_device_name_hint")) {
                TextField("", text: $deviceName).textFieldStyle(.roundedBorder)
            }
            labeled(L10n.t("pair_name"), hint: L10n.t("pair_name_hint")) {
                TextField("", text: $sshName).textFieldStyle(.roundedBorder)
            }
            errorView(sshError, detail: nil)
            Text(L10n.t("ssh_requirements")).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func sshTarget() -> SSHTarget? {
        let h = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !h.isEmpty, !h.contains(" ") else {
            sshError = L10n.t("ssh_err_need_host")
            return nil
        }
        func parsePort(_ s: String) -> (ok: Bool, value: Int?) {
            let t = s.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { return (true, nil) }
            guard let v = Int(t), (1 ... 65535).contains(v) else { return (false, nil) }
            return (true, v)
        }
        let p = parsePort(port), rp = parsePort(remotePort)
        guard p.ok, rp.ok else {
            sshError = L10n.t("ssh_err_bad_port")
            return nil
        }
        return SSHTarget(host: h, port: p.value, remoteWebPort: rp.value)
    }

    private func pairSSH() {
        guard let target = sshTarget() else { return }
        busy = true
        sshError = nil
        Task {
            defer { busy = false }
            do {
                let dev = DeviceNames.sanitize(deviceName.trimmingCharacters(in: .whitespaces), fallback: DeviceNames.defaultForThisMac)
                let (id, _) = try await app.pairSSH(target: target, deviceName: dev, name: sshName, existingId: existingId)
                onDone(id)
                dismiss()
            } catch {
                if case let .hostKeyUnknown(fp) = ErrorText.classify(error) {
                    hostKey = HostKeyPrompt(host: target.displayLabel, fingerprint: fp)
                } else {
                    sshError = ErrorText.describe(error)
                }
            }
        }
    }

    private func trustAndRetry() {
        guard let target = sshTarget() else { return }
        hostKey = nil
        Task {
            do {
                try await app.trustHost(target)
                pairSSH()
            } catch {
                sshError = ErrorText.describe(error)
            }
        }
    }

    // ── helpers ────────────────────────────────────────────────────────────────

    private func prefill() {
        if let link = initialLink {
            tab = .url
            applyLink(link)
            if urlError == nil, normalizeBaseURL(url) != nil, PairLink.normalizeCode(code) != nil { pairURL() }
            return
        }
        guard let id = existingId, let c = app.computer(id) else { return }
        switch c.transport {
        case let .direct(u):
            tab = .url
            url = u.absoluteString
            name = c.name
        case let .ssh(t):
            tab = .ssh
            host = t.host
            port = t.port.map(String.init) ?? ""
            remotePort = t.remoteWebPort.map(String.init) ?? ""
            sshName = c.name
        }
    }

    private func labeled<V: View>(_ title: String, hint: String?, @ViewBuilder _ field: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.callout.weight(.medium))
            field()
            if let hint { Text(hint).font(.caption).foregroundStyle(.secondary) }
        }
    }

    @ViewBuilder
    private func errorView(_ error: String?, detail: String?) -> some View {
        if let error {
            VStack(alignment: .leading, spacing: 4) {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(StatusColors.danger)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail, !detail.isEmpty {
                    Text(detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
        }
    }
}
