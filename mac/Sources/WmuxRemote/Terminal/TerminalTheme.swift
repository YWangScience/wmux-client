import AppKit
import SwiftUI

/// The terminal palette: follow the system appearance, or force dark / light. A pane whose agent
/// picked a light theme on its computer (Claude Code `theme: auto` on a light Mac) paints light
/// panels that glare on a dark terminal, so the default follows this Mac's appearance.
enum TerminalTheme {
    static let storageKey = "terminalTheme"          // "auto" | "dark" | "light"
    static let choices = ["auto", "dark", "light"]

    /// The system appearance, read from the global setting: the window's own colour scheme can't be
    /// used to resolve "auto", because MainWindow sets the window's scheme from the palette.
    static var systemScheme: ColorScheme {
        UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark" ? .dark : .light
    }

    /// The palette for a stored preference, resolving "auto" against the system appearance.
    static func effective(_ pref: String) -> String { effective(pref, systemScheme) }

    /// The palette to use for a stored preference under the current colour scheme.
    static func effective(_ pref: String, _ scheme: ColorScheme) -> String {
        switch pref {
        case "dark", "light": return pref
        default: return scheme == .dark ? "dark" : "light"
        }
    }

    /// Page background of each palette (keep in sync with terminal.js THEME / LIGHT_THEME).
    static func background(_ name: String) -> Color {
        name == "light" ? Color(red: 0xFA / 255, green: 0xFA / 255, blue: 0xFA / 255)
                        : Color(red: 0x15 / 255, green: 0x15 / 255, blue: 0x17 / 255)
    }

    /// Sidebar background while a pane is open: the terminal's own colour in light mode; in dark
    /// mode a step lighter than the terminal so the two areas stay distinguishable.
    static func sidebarBackground(_ name: String) -> Color {
        name == "light" ? background(name)
                        : Color(red: 0x22 / 255, green: 0x22 / 255, blue: 0x26 / 255)
    }

    /// Hairline between split tiles and under a tile's tab bar.
    static func divider(_ name: String) -> Color {
        name == "light" ? Color.black.opacity(0.12) : Color.white.opacity(0.12)
    }

    static func nsBackground(_ name: String) -> NSColor {
        name == "light" ? NSColor(red: 0xFA / 255.0, green: 0xFA / 255.0, blue: 0xFA / 255.0, alpha: 1)
                        : NSColor(red: 0x15 / 255.0, green: 0x15 / 255.0, blue: 0x17 / 255.0, alpha: 1)
    }
}
