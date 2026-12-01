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
            game.throwHand(vx: Double(arg1) ?? 0, vy: Double(rest) ?? -600, force: true)
        case "solve":
            game.solve(rotation: Double(arg1) ?? Double.pi / 2)
        case "hold":
            // hold <x> <y>: pick up the waiting disc and hold its centre at (x, y) (field points).
            game.debugHold(x: Double(arg1) ?? DiscGame.width / 2, y: Double(rest) ?? DiscGame.height / 2)
        case "release":
            // release [<vx> <vy>]: let go of the held disc (pt/s; none = place it where it is).
            game.debugRelease(vx: Double(arg1) ?? 0, vy: Double(rest) ?? 0)
        case "place":
            // place <x> <y>: hold the waiting disc at (x, y) and let go without speed.
            game.debugHold(x: Double(arg1) ?? DiscGame.width / 2, y: Double(rest) ?? DiscGame.height / 2)
            game.debugRelease(vx: 0, vy: 0)
        case "eggslow":
            // eggslow <n>: run the game n× slower (1 = normal), for screenshots of the fall / wobble.
            let n = Double(arg1) ?? 1
            game.timeScale = n >= 1 && n <= 100 ? 1 / n : 1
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
