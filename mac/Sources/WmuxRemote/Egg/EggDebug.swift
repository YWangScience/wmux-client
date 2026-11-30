import AppKit
import Foundation
import WmuxCore

/// Test-only debug commands for the easter egg (see DebugCommands: enabled only with a separate
/// profile and `--debug-commands`), for driving it when synthetic mouse input is unavailable.
@MainActor
enum EggDebug {
    static func run(_ cmd: String, _ arg1: String, _ rest: String, stateFile: String?) {
        let game = DiscGame.shared
        switch cmd {
        case "about":
            NSApp.activate(ignoringOtherApps: true)
            EggCenter.showAbout()
        case "abouttap":
            AboutTaps.shared.tap()
        case "game":
            NSApp.activate(ignoringOtherApps: true)
            EggCenter.showGame()
        case "throw":
            // throw <vx> <vy>: release the waiting disc with this velocity (pt/s, y down).
            game.throwHand(vx: Double(arg1) ?? 0, vy: Double(rest) ?? -600)
        case "solve":
            game.solve(rotation: Double(arg1) ?? Double.pi / 2)
        case "eggreset":
            let d = UserDefaults.standard
            for k in [EggKeys.unlocked, EggKeys.best, EggKeys.icon, EggKeys.settingsTab] { d.removeObject(forKey: k) }
            AppIcons.applyCurrent()
            game.reset()
        case "icon":
            AppIcons.choose(arg1)
        case "iconpicker":
            EggCenter.showIconPicker()
        case "eggdump":
            guard let file = stateFile else { return }
            var out = game.stateDump()
            out["aboutTaps"] = AboutTaps.shared.count
            out["aboutHint"] = AboutTaps.shared.hint ?? NSNull()
            out["best"] = UserDefaults.standard.double(forKey: EggKeys.best)
            // The Dock tile shows the stored alternate (same image object as the picker's).
            let cur = AppIcons.current
            out["dockIcon"] = AppIcons.appliedId == cur ? cur : "MISMATCH applied=\(AppIcons.appliedId)"
            out["windows"] = NSApp.windows.filter(\.isVisible).map { "\($0.title) \(Int($0.frame.width))x\(Int($0.frame.height))" }
            if let d = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys]) {
                try? d.write(to: URL(fileURLWithPath: file + ".egg"))
            }
        default:
            break
        }
    }
}
