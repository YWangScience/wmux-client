import SwiftUI
import WmuxCore

/// Settings: the Computers page, plus an "App Icon" tab once the game has been won.
struct SettingsRoot: View {
    @AppStorage(EggKeys.unlocked) private var unlocked = false
    @AppStorage(EggKeys.settingsTab) private var tab = "computers"

    var body: some View {
        if unlocked {
            TabView(selection: $tab) {
                ComputersSettingsView()
                    .tabItem { Label(L10n.t("computers_title"), systemImage: "desktopcomputer") }
                    .tag("computers")
                AppIconPicker()
                    .tabItem { Label(L10n.t("app_icon"), systemImage: "app.badge") }
                    .tag("icons")
            }
        } else {
            ComputersSettingsView()
        }
    }
}

/// Settings ▸ App Icon: the default icon and the 16 alternates; a click applies one at once.
struct AppIconPicker: View {
    @AppStorage(EggKeys.icon) private var iconId = "default"
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 6)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.t("app_icon")).font(.title3.weight(.semibold))
            ScrollView {
                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach(AppIconCatalog.ids, id: \.self) { id in
                        IconCell(id: id, selected: current == id) { AppIcons.choose(id) }
                    }
                }
                .padding(.vertical, 4)
            }
            Text(L10n.t("app_icon_help")).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(width: 560, height: 470)
    }

    private var current: String { AppIconCatalog.ids.contains(iconId) ? iconId : "default" }
}

private struct IconCell: View {
    let id: String
    let selected: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(nsImage: AppIcons.image(id))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 64, height: 64)
                    .overlay(alignment: .bottomTrailing) {
                        if selected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 18, weight: .bold))
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, Color.accentColor)
                                .background(Circle().fill(.white).padding(2))
                                .offset(x: -2, y: -2)
                        }
                    }
                Text(L10n.t(AppIconCatalog.nameKey(id)))
                    .font(.caption)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .foregroundStyle(selected ? Color.primary : Color.secondary)
            }
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(selected ? Color.accentColor.opacity(0.16) : (hover ? Color.primary.opacity(0.06) : .clear))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(selected ? Color.accentColor.opacity(0.7) : .clear, lineWidth: 1.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
