import SwiftUI
import WmuxCore

/// The find bar's state (one per window: it sits over the focused tile).
struct FindState: Equatable {
    var query: String
    var caseSensitive = false
    /// The terminal being searched.
    var sessionId: String?
    /// Bumped to put the cursor back in the field (⌘F while open).
    var focusToken = 0
}

/// ⌘F bar over the focused terminal: query, previous / next (⌘⇧G / ⌘G, ⇧↩ / ↩), case toggle,
/// match count; Esc closes.
struct FindBar: View {
    let fleet: FleetModel
    let pane: PaneSession
    @State private var text = ""
    @State private var caseSensitive = false
    @FocusState private var fieldFocused: Bool

    var body: some View {
        let result = pane.controller.searchResult
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).font(.system(size: 12))
            TextField(L10n.t("find_placeholder"), text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .frame(width: 180)
                .focused($fieldFocused)
                .onSubmit { fleet.findStep(forward: !NSEvent.modifierFlags.contains(.shift)) }
                .onExitCommand { fleet.closeFind() }
            Text(countText(result))
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(result?.index == -1 && !text.isEmpty ? StatusColors.danger : .secondary)
                .frame(minWidth: 54, alignment: .trailing)
            Toggle(isOn: $caseSensitive) { Text("Aa").font(.system(size: 11, weight: .semibold)) }
                .toggleStyle(.button)
                .help(L10n.t("find_case"))
            Button { fleet.findStep(forward: false) } label: { Image(systemName: "chevron.up") }
                .help(L10n.t("find_previous"))
                .disabled(text.isEmpty)
            Button { fleet.findStep(forward: true) } label: { Image(systemName: "chevron.down") }
                .help(L10n.t("find_next"))
                .disabled(text.isEmpty)
            Button { fleet.closeFind() } label: { Image(systemName: "xmark") }
                .help(L10n.t("find_close"))
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.12)))
        .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
        .padding(.top, 8)
        .padding(.trailing, 14)
        .onAppear {
            text = fleet.find?.query ?? ""
            caseSensitive = fleet.find?.caseSensitive ?? false
            fieldFocused = true
        }
        .onChange(of: text) { _, v in fleet.updateFind(query: v, caseSensitive: caseSensitive) }
        .onChange(of: caseSensitive) { _, v in fleet.updateFind(query: text, caseSensitive: v) }
        .onChange(of: fleet.find?.focusToken) { _, _ in fieldFocused = true }
        .onChange(of: fleet.find?.query) { _, q in if let q, q != text { text = q } }
        .onChange(of: fleet.find?.caseSensitive) { _, c in if let c, c != caseSensitive { caseSensitive = c } }
        .task(id: pane.sessionId) { fleet.findFollowFocus() }
    }

    private func countText(_ r: (index: Int, count: Int)?) -> String {
        guard !text.isEmpty, let r else { return "" }
        if r.index < 0 { return L10n.t("find_none") }
        if r.count < 0 { return "\(r.index + 1) / 1000+" }
        return "\(r.index + 1) / \(r.count)"
    }
}
