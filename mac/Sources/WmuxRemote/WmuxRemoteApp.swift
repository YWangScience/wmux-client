import AppKit
import SwiftUI
import WmuxCore

@main
struct WmuxRemoteApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup(L10n.t("app_name"), id: "main") {
            MainWindow()
                .frame(minWidth: 760, minHeight: 460)
        }
        .defaultSize(width: 1280, height: 800)
        .commands { AppCommands() }

        Settings {
            SettingsRoot()
        }

        // The app menu's About window, and the game hidden in it (five clicks on the version).
        Window(L10n.t("about_menu"), id: "about") {
            AboutView()
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .defaultPosition(.center)

        Window(L10n.t("egg_title"), id: "egg-game") {
            DiscGameView()
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Also when run as a bare executable (`swift run`), behave like a normal app.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        NSWindow.allowsAutomaticWindowTabbing = false
        MainActor.assumeIsolated {
            DebugCommands.install()
            ApprovalNotifier.shared.setUp()
            // The alternate icon chosen after winning the About window's game (Dock tile only).
            AppIcons.applyAtLaunch()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        // SSH tunnels are child `ssh` processes: never leave them behind.
        MainActor.assumeIsolated { AppModel.shared.tunnels.closeAll() }
    }
}

struct AppCommands: Commands {
    @FocusedValue(\.fleet) private var fleet
    @FocusedValue(\.addComputer) private var addComputer
    @AppStorage(TerminalTheme.storageKey) private var themePref = "auto"
    @AppStorage(PaneLayoutMode.storageKey) private var layoutMode = PaneLayoutMode.mirror.rawValue

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            AboutMenuItem()
        }
        CommandGroup(after: .newItem) {
            Button(L10n.t("computers_add")) { addComputer?.run() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(addComputer == nil)
            Divider()
            Button(L10n.t("fleet_new_pane")) { fleet?.createPane(workspaceId: nil, cwd: nil) }
                .keyboardShortcut("t", modifiers: .command)
                .disabled(fleet?.phase != .ready || fleet?.allowInput != true)
        }
        CommandGroup(after: .textEditing) {
            Divider()
            Button(L10n.t("find_open")) { fleet?.openFind() }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(fleet?.pane == nil || fleet?.readingSessionIds.contains(fleet?.selectedSessionId ?? "") == true)
            Button(L10n.t("find_next")) { fleet?.findStep(forward: true) }
                .keyboardShortcut("g", modifiers: .command)
                .disabled(fleet?.find == nil)
            Button(L10n.t("find_previous")) { fleet?.findStep(forward: false) }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(fleet?.find == nil)
        }
        CommandMenu(L10n.t("menu_go")) {
            let ids = fleet?.flatSessionIds ?? []
            ForEach(1...9, id: \.self) { n in
                let name = ids.count >= n ? fleet?.row(ids[n - 1]).map { fleet!.nameOf($0) } : nil
                Button(name ?? L10n.t("go_terminal_n", n)) { fleet?.selectNth(n) }
                    .keyboardShortcut(KeyEquivalent(Character(String(n))), modifiers: .command)
                    .disabled(name == nil)
            }
            Divider()
            Button(L10n.t("go_next_terminal")) { fleet?.selectStep(1) }
                .keyboardShortcut("]", modifiers: [.command, .shift])
                .disabled(ids.isEmpty)
            Button(L10n.t("go_previous_terminal")) { fleet?.selectStep(-1) }
                .keyboardShortcut("[", modifiers: [.command, .shift])
                .disabled(ids.isEmpty)
            Button(L10n.t("go_next_approval")) { fleet?.jumpToNextApproval() }
                .keyboardShortcut("j", modifiers: .command)
                .disabled(fleet?.hasPendingApproval != true)
            Divider()
            let tiles = (fleet?.layout?.tileCount ?? 0) > 1
            Button(L10n.t("go_tile_left")) { fleet?.moveFocus(.left) }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option]).disabled(!tiles)
            Button(L10n.t("go_tile_right")) { fleet?.moveFocus(.right) }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option]).disabled(!tiles)
            Button(L10n.t("go_tile_up")) { fleet?.moveFocus(.up) }
                .keyboardShortcut(.upArrow, modifiers: [.command, .option]).disabled(!tiles)
            Button(L10n.t("go_tile_down")) { fleet?.moveFocus(.down) }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option]).disabled(!tiles)
        }
        CommandGroup(before: .toolbar) {
            Button(L10n.t("pane_font_larger")) { adjustFont(+1) }
                .keyboardShortcut("=", modifiers: .command)
            Button(L10n.t("pane_font_smaller")) { adjustFont(-1) }
                .keyboardShortcut("-", modifiers: .command)
            Button(L10n.t("pane_font_reset")) { setFont(TerminalController.defaultFontSize) }
                .keyboardShortcut("0", modifiers: .command)
            Button(L10n.t("pane_fit_width")) { fleet?.pane?.controller.fitWidth() }
                .keyboardShortcut("0", modifiers: [.command, .option])
                .disabled(fleet?.pane == nil)
            Divider()
            Button(L10n.t("refresh")) { fleet?.refresh() }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(fleet == nil)
            Divider()
            Picker(L10n.t("terminal_theme"), selection: $themePref) {
                Text(L10n.t("terminal_theme_auto")).tag("auto")
                Text(L10n.t("terminal_theme_dark")).tag("dark")
                Text(L10n.t("terminal_theme_light")).tag("light")
            }
            // "Pane Layout" (分屏显示): a submenu of checkmark items.
            Menu(L10n.t("pane_layout")) {
                ForEach(PaneLayoutMode.allCases) { m in
                    Toggle(m.label, isOn: Binding(get: { layoutMode == m.rawValue },
                                                  set: { if $0 { layoutMode = m.rawValue } }))
                }
            }
            Divider()
        }
    }

    private func adjustFont(_ d: Double) {
        if let f = fleet, f.pane != nil {
            f.adjustFont(by: d)
        } else {
            MainActor.assumeIsolated {
                let app = AppModel.shared
                app.fontSize = min(max(app.fontSize + d, TerminalController.minFontSize), TerminalController.maxFontSize)
            }
        }
    }

    private func setFont(_ px: Double) {
        if let f = fleet, f.pane != nil {
            f.setFont(px)
        } else {
            MainActor.assumeIsolated { AppModel.shared.fontSize = px }
        }
    }
}
