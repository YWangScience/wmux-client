import AppKit
import Observation
import SwiftUI
import WmuxCore

/// Clicks on the About window's version line: five in a row (each within 3 s of the last) open the
/// game; from the second one a transient hint counts down. Counting restarts when the game opens.
@MainActor
@Observable
final class AboutTaps {
    static let shared = AboutTaps()
    static let needed = 5
    static let gap: TimeInterval = 3

    private(set) var count = 0
    private(set) var hint: String?
    @ObservationIgnored private var last: Date?
    @ObservationIgnored private var hintTask: Task<Void, Never>?

    func tap(now: Date = Date()) {
        if let last, now.timeIntervalSince(last) > Self.gap { count = 0 }
        last = now
        count += 1
        if count >= Self.needed {
            count = 0
            last = nil
            showHint(nil)
            EggCenter.showGame()
            return
        }
        if count >= 2 {
            let left = Self.needed - count
            showHint(L10n.t(left == 1 ? "about_clicks_left_one" : "about_clicks_left_other", left))
        }
    }

    private func showHint(_ text: String?) {
        hintTask?.cancel()
        hint = text
        guard text != nil else { return }
        hintTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if !Task.isCancelled { self?.hint = nil }
        }
    }
}

/// The app menu's About window: icon, name, version, link, credits, and the best game score once
/// the icons are unlocked. Clicking the version five times starts "Cover the circle".
struct AboutView: View {
    @AppStorage(EggKeys.unlocked) private var unlocked = false
    @AppStorage(EggKeys.best) private var best = 0.0
    @AppStorage(EggKeys.icon) private var iconId = "default"
    @AppStorage(TerminalTheme.storageKey) private var themePref = "auto"
    @State private var showLicenses = false
    private var taps: AboutTaps { AboutTaps.shared }

    /// This app's source repository (the "Source code" link).
    static let sourceURL = URL(string: "https://github.com/YWangScience/wmux-client")!
    /// wmux itself, credited under "Open-source software".
    static let wmuxURL = URL(string: "https://github.com/openwong2kim/wmux")!

    private var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let short = info["CFBundleShortVersionString"] as? String ?? "dev"
        let build = info["CFBundleVersion"] as? String ?? "-"
        return L10n.t("about_version", short, build)
    }

    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: AppIcons.image(unlocked ? iconId : "default"))
                .resizable()
                .interpolation(.high)
                .frame(width: 112, height: 112)
                .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
            Text(L10n.t("app_name"))
                .font(.system(size: 22, weight: .bold))
                .padding(.top, 4)
            Text(version)
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .contentShape(Rectangle())
                .onTapGesture { taps.tap() }
                .padding(.top, 4)
                .accessibilityAddTraits(.isButton)
            ZStack {
                if let hint = taps.hint {
                    Text(hint)
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(StatusColors.accent.opacity(0.18)))
                        .foregroundStyle(StatusColors.accent)
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }
            .frame(height: 24)
            .animation(.easeOut(duration: 0.18), value: taps.hint)

            Text(L10n.t("about_tagline"))
                .font(.body)
            Link(destination: Self.sourceURL) {
                Label(L10n.t("about_source"), systemImage: "arrow.up.right.square")
            }
            .font(.callout.weight(.medium))
            .padding(.top, 6)
            .help(Self.sourceURL.absoluteString)
            Text(Self.sourceURL.host.map { $0 + Self.sourceURL.path } ?? Self.sourceURL.absoluteString)
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .padding(.top, 1)

            if unlocked {
                Label(L10n.t("about_best", Coverage.format(best)), systemImage: "trophy.fill")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(StatusColors.accent)
                    .padding(.top, 10)
            }

            Divider().padding(.vertical, 14)

            Text(L10n.t("about_credits")).font(.subheadline.weight(.semibold))
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 3) {
                ForEach(Self.credits, id: \.0) { name, license in
                    GridRow {
                        Text(name)
                        Text(license).foregroundStyle(.secondary)
                    }
                    if name == "wmux" {
                        GridRow {
                            Link("github.com/openwong2kim/wmux", destination: Self.wmuxURL)
                                .lineLimit(1)
                                .gridCellColumns(2)
                                .padding(.leading, 10)
                        }
                    }
                }
            }
            .font(.caption)
            .padding(.top, 6)
            Button(L10n.t("about_licenses")) { showLicenses = true }
                .buttonStyle(.link)
                .font(.caption)
                .padding(.top, 8)
        }
        .padding(.horizontal, 28)
        .padding(.top, 22)
        .padding(.bottom, 20)
        .frame(width: 380)
        .fixedSize(horizontal: false, vertical: true)
        .preferredColorScheme(EggPalette.scheme(themePref))
        .sheet(isPresented: $showLicenses) { LicensesSheet() }
        .modifier(EggCenterCapture())
        .modifier(OneOffWindow(id: "about"))
    }

    static let credits: [(String, String)] = [
        ("xterm.js", "MIT"),
        ("JetBrains Mono", "OFL 1.1"),
        ("Noto Sans Symbols", "OFL 1.1"),
        ("DejaVu Sans Mono", "Bitstream Vera"),
        ("Symbols Nerd Font", "MIT"),
        ("wmux", "MIT"),
    ]
}

/// The license texts bundled with the terminal page (Resources/terminal/licenses).
private struct LicensesSheet: View {
    @Environment(\.dismiss) private var dismiss

    private var files: [(String, String)] {
        guard let dir = TerminalAssets.directory?.appendingPathComponent("licenses"),
              let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return [] }
        return names.filter { $0.hasSuffix(".txt") && !$0.hasPrefix(".") }.sorted().compactMap { n in
            guard let text = try? String(contentsOf: dir.appendingPathComponent(n), encoding: .utf8) else { return nil }
            return (n.replacingOccurrences(of: ".txt", with: ""), text)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(files, id: \.0) { name, text in
                        Text(name).font(.headline)
                        Text(text).font(.system(size: 10.5, design: .monospaced)).textSelection(.enabled)
                    }
                }
                .padding(18)
            }
            Divider()
            HStack {
                Spacer()
                Button(L10n.t("ok")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 560, height: 480)
    }
}
