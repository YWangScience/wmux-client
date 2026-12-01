import AppKit
import SwiftUI
import WmuxCore

/// UserDefaults keys of the easter egg (read by views through @AppStorage).
enum EggKeys {
    /// Bool: the game was won with 100.0 % once — the alternate icons stay unlocked forever.
    static let unlocked = "eggUnlocked"
    /// Double: best shown score (already rounded up to 0.1 %).
    static let best = "eggBestScore"
    /// String: chosen app icon id (AppIconCatalog.ids).
    static let icon = "appIcon"
    /// String: Settings tab ("computers" | "icons").
    static let settingsTab = "settingsTab"
}

/// The alternate app icons: PNGs in the resource bundle's `icons` directory (copied from
/// design/icons/out/mac by mac/scripts/sync-app-icons.sh). The chosen one is shown through
/// `NSApplication.applicationIconImage` (the Dock tile while the app runs); the signed bundle on
/// disk is never modified, so Finder and Launchpad keep the original icon.
@MainActor
enum AppIcons {
    static let directory: URL? = {
        let fm = FileManager.default
        let name = TerminalAssets.resourceBundleName
        var candidates: [URL] = []
        if let res = Bundle.main.resourceURL {
            candidates.append(res.appendingPathComponent(name).appendingPathComponent("icons"))
            candidates.append(res.appendingPathComponent("icons"))
        }
        candidates.append(Bundle.main.bundleURL.appendingPathComponent(name).appendingPathComponent("icons"))
        if let exe = Bundle.main.executableURL?.deletingLastPathComponent() {
            candidates.append(exe.appendingPathComponent(name).appendingPathComponent("icons"))
        }
        return candidates.first { fm.fileExists(atPath: $0.appendingPathComponent("cute.png").path) }
    }()

    /// The bundle's own icon (AppIcon.icns), captured before any alternate is applied.
    static let bundleIcon: NSImage = {
        if let img = Bundle.main.image(forResource: "AppIcon") { return img }
        if Bundle.main.bundleURL.pathExtension == "app" { return NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath) }
        return NSApp.applicationIconImage ?? NSImage(size: NSSize(width: 512, height: 512))
    }()

    private static var cache: [String: NSImage] = [:]

    /// The image of an icon id; the bundle icon for "default" or an unknown / missing one.
    static func image(_ id: String) -> NSImage {
        if id == "default" { return bundleIcon }
        if let img = cache[id] { return img }
        guard AppIconCatalog.ids.contains(id), let dir = directory,
              let img = NSImage(contentsOf: dir.appendingPathComponent("\(id).png")) else { return bundleIcon }
        cache[id] = img
        return img
    }

    /// The id in use (only once unlocked; "default" otherwise).
    static var current: String {
        let d = UserDefaults.standard
        guard d.bool(forKey: EggKeys.unlocked), let id = d.string(forKey: EggKeys.icon),
              AppIconCatalog.ids.contains(id) else { return "default" }
        return id
    }

    /// Persist `id` and show it in the Dock right away.
    static func choose(_ id: String) {
        guard AppIconCatalog.ids.contains(id) else { return }
        UserDefaults.standard.set(id, forKey: EggKeys.icon)
        applyCurrent()
    }

    /// The id last applied to the Dock tile (for the test-only state dump).
    private(set) static var appliedId = "default"

    /// Show the stored choice (at launch and after a change). nil restores the bundle's icon.
    static func applyCurrent() {
        _ = bundleIcon // capture the original before replacing it
        let id = current
        NSApp.applicationIconImage = id == "default" ? nil : image(id)
        appliedId = id
    }

    /// At launch: AppKit / SwiftUI reset the Dock tile to the bundle icon while the first windows
    /// come up, so apply now and again once launching has settled.
    static func applyAtLaunch() {
        applyCurrent()
        for delay in [0.3, 1.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { applyCurrent() } }
        }
    }
}

/// Window / Settings openers captured from SwiftUI environments, for code outside a view (the
/// test-only debug commands, the game's "Choose an icon").
@MainActor
enum EggCenter {
    static var openWindow: OpenWindowAction?
    static var openSettings: OpenSettingsAction?

    /// Windows the app opened on purpose (restored ones close themselves: OneOffWindow).
    static var requested: Set<String> = []

    static func open(_ id: String, with action: OpenWindowAction? = nil) {
        requested.insert(id)
        (action ?? openWindow)?(id: id)
    }

    static func showAbout() { open("about") }
    static func showGame() { open("egg-game") }

    static func showIconPicker() {
        UserDefaults.standard.set("icons", forKey: EggKeys.settingsTab)
        NSApp.activate(ignoringOtherApps: true)
        if let openSettings {
            openSettings()
        } else if let appMenu = NSApp.mainMenu?.item(at: 0)?.submenu,
                  let i = appMenu.items.firstIndex(where: { $0.keyEquivalent == "," }) {
            appMenu.performActionForItem(at: i)
        }
    }
}

/// Captures the environment's openers into EggCenter (attach to any long-lived view).
struct EggCenterCapture: ViewModifier {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    func body(content: Content) -> some View {
        content.onAppear {
            EggCenter.openWindow = openWindow
            EggCenter.openSettings = openSettings
        }
    }
}

/// About and the game are one-off windows: SwiftUI's scene restoration (which ignores
/// `NSWindow.isRestorable`; `restorationBehavior` needs macOS 15) must not bring them back at the
/// next launch. A window of `id` that appears without the app having asked for it closes itself.
struct OneOffWindow: ViewModifier {
    let id: String
    @Environment(\.dismissWindow) private var dismissWindow

    func body(content: Content) -> some View {
        content
            .background(WindowReader { $0?.isRestorable = false })
            .onAppear {
                if !EggCenter.requested.contains(id) {
                    dismissWindow(id: id)
                }
            }
            .onDisappear { EggCenter.requested.remove(id) }
    }
}

/// The app menu's "About wmux Remote" item (replaces the standard About panel).
struct AboutMenuItem: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button(L10n.t("about_menu")) {
            NSApp.activate(ignoringOtherApps: true)
            EggCenter.open("about", with: openWindow)
        }
    }
}

/// The disc / theme colours shared by the About window and the game.
enum EggPalette {
    /// The terminal palette ("dark" | "light") for a stored preference and the window's scheme.
    static func theme(_ pref: String, _ scheme: ColorScheme) -> String { TerminalTheme.effective(pref, scheme) }

    /// The forced colour scheme of a palette preference (nil = follow the system).
    static func scheme(_ pref: String) -> ColorScheme? {
        switch pref {
        case "dark": return .dark
        case "light": return .light
        default: return nil
        }
    }

    static func disc(_ i: Int, dark: Bool) -> Color {
        let c = discRGB(i, dark: dark)
        return Color(red: c.0, green: c.1, blue: c.2)
    }

    /// The i-th disc colour as sRGB components (for the shading gradients).
    static func discRGB(_ i: Int, dark: Bool) -> (Double, Double, Double) {
        let light: [(Double, Double, Double)] = [(0.95, 0.40, 0.40), (0.10, 0.68, 0.64), (0.47, 0.40, 0.94)]
        let darkC: [(Double, Double, Double)] = [(1.00, 0.48, 0.46), (0.24, 0.82, 0.76), (0.62, 0.56, 1.00)]
        return (dark ? darkC : light)[((i % 3) + 3) % 3]
    }

    static let target = StatusColors.accent
}
