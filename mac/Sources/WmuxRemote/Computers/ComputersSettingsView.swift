import SwiftUI
import WmuxCore

/// Settings ▸ Computers: rename, pair again, remove, add.
struct ComputersSettingsView: View {
    private var app: AppModel { AppModel.shared }
    @State private var selection: String?
    @State private var showAdd = false
    @State private var repairId: String?
    @State private var renaming: Computer?
    @State private var renameText = ""
    @State private var removing: Computer?
    @AppStorage(PaneLayoutMode.storageKey) private var layoutMode = PaneLayoutMode.mirror.rawValue

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.t("computers_title")).font(.title3.weight(.semibold))
            List(selection: $selection) {
                ForEach(app.computers) { c in
                    HStack(spacing: 10) {
                        Image(systemName: "desktopcomputer").foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(c.name).font(.body.weight(.medium))
                            Text(describe(c)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        if !app.hasToken(c.id) {
                            StatusChip(L10n.t("phase_needs_pairing"), StatusColors.permission)
                        }
                    }
                    .padding(.vertical, 3)
                    .tag(c.id)
                    .contextMenu { menu(c) }
                }
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))
            .overlay {
                if app.computers.isEmpty {
                    Text(L10n.t("computers_empty")).foregroundStyle(.secondary).padding()
                }
            }
            HStack {
                Button(L10n.t("computers_add")) { showAdd = true }
                Spacer()
                if let id = selection, let c = app.computer(id) {
                    Button(L10n.t("computer_rename")) { startRename(c) }
                    Button(L10n.t("computer_repair")) { repairId = c.id }
                    Button(L10n.t("computer_remove"), role: .destructive) { removing = c }
                }
            }
            Divider().padding(.vertical, 4)
            Picker(L10n.t("pane_layout"), selection: $layoutMode) {
                ForEach(PaneLayoutMode.allCases) { m in Text(m.label).tag(m.rawValue) }
            }
            .pickerStyle(.radioGroup)
            .horizontalRadioGroupLayout()
            Text(L10n.t("pane_layout_help")).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(width: 560, height: 470)
        .sheet(isPresented: $showAdd) { AddComputerSheet(existingId: nil) { selection = $0 } }
        .sheet(item: Binding(get: { repairId.map(SettingsIdBox.init) }, set: { repairId = $0?.id })) { box in
            AddComputerSheet(existingId: box.id) { _ in }
        }
        .alert(L10n.t("computer_rename_title"), isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("", text: $renameText)
            Button(L10n.t("pane_rename_save")) {
                if let c = renaming { app.rename(c.id, to: renameText) }
                renaming = nil
            }
            Button(L10n.t("cancel"), role: .cancel) { renaming = nil }
        }
        .alert(L10n.t("computer_remove_title", removing?.name ?? ""),
               isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { c in
            Button(L10n.t("computer_remove_confirm"), role: .destructive) {
                app.remove(c.id)
                if selection == c.id { selection = nil }
            }
            Button(L10n.t("cancel"), role: .cancel) {}
        } message: { _ in
            Text(L10n.t("computer_remove_body"))
        }
    }

    @ViewBuilder
    private func menu(_ c: Computer) -> some View {
        Button(L10n.t("computer_rename")) { startRename(c) }
        Button(L10n.t("computer_repair")) { repairId = c.id }
        Divider()
        Button(L10n.t("computer_remove"), role: .destructive) { removing = c }
    }

    private func startRename(_ c: Computer) {
        renameText = c.name
        renaming = c
    }

    private func describe(_ c: Computer) -> String {
        switch c.transport {
        case let .direct(u): return u.absoluteString
        case let .ssh(t):
            var s = t.host
            if let p = t.port { s += ":\(p)" }
            return L10n.t("computer_via_ssh", s)
        }
    }
}

private struct SettingsIdBox: Identifiable { let id: String }
