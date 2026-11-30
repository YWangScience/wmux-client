import SwiftUI
import WmuxCore

/// Status colours (Android `StatusColors`).
enum StatusColors {
    static let busy = Color(red: 0.43, green: 0.61, blue: 0.77)
    static let tool = Color(red: 0.37, green: 0.71, blue: 0.79)
    static let permission = Color(red: 0.91, green: 0.64, blue: 0.24)
    static let input = Color(red: 0.62, green: 0.55, blue: 1.0)
    static let idle = Color.secondary
    static let ok = Color(red: 0.36, green: 0.72, blue: 0.43)
    static let danger = Color(red: 0.88, green: 0.33, blue: 0.30)
    static let accent = Color(red: 0.91, green: 0.64, blue: 0.24)
}

/// Liveness `state` → (label, colour). The set is open on the wire: unknown reads as "working".
func livenessLabel(_ state: String, tool: String? = nil) -> (String, Color) {
    switch state {
    case "busy": return (L10n.t("live_busy"), StatusColors.busy)
    case "tool": return (tool.map { L10n.t("live_tool_named", $0) } ?? L10n.t("live_tool"), StatusColors.tool)
    case "awaiting_permission": return (L10n.t("live_awaiting_permission"), StatusColors.permission)
    case "awaiting_input": return (L10n.t("live_awaiting_input"), StatusColors.input)
    case "idle": return (L10n.t("live_idle"), StatusColors.idle)
    default: return (L10n.t("live_busy"), StatusColors.busy)
    }
}

struct StatusChip: View {
    let text: String
    let color: Color
    /// Text only, no tinted background — for places that already draw a container (the toolbar's
    /// glass group), where a second rounded background would collide with the group's edge.
    let plain: Bool

    init(_ text: String, _ color: Color, plain: Bool = false) {
        self.text = text
        self.color = color
        self.plain = plain
    }

    var body: some View {
        if plain {
            Text(text)
                .font(.caption.weight(.medium))
                .lineLimit(1)
                .foregroundStyle(color)
        } else {
            Text(text)
                .font(.caption2.weight(.medium))
                .lineLimit(1)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .foregroundStyle(color)
                .background(color.opacity(0.16), in: RoundedRectangle(cornerRadius: 4))
        }
    }
}

struct Banner: View {
    let systemImage: String
    let text: String
    let color: Color
    var progress = false

    var body: some View {
        HStack(spacing: 8) {
            if progress {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: systemImage).foregroundStyle(color)
            }
            Text(text).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.14))
    }
}

/// The desktop's colour tag ids (contract: Desktop sidebar fields); unknown ids are untagged.
func workspaceColor(_ id: String?) -> Color? {
    let hex: UInt32
    switch id {
    case "red": hex = 0xE5484D
    case "orange": hex = 0xF76B15
    case "yellow": hex = 0xFFC53D
    case "green": hex = 0x30A46C
    case "teal": hex = 0x12A594
    case "blue": hex = 0x0090FF
    case "purple": hex = 0x8E4EC6
    case "pink": hex = 0xD6409F
    case "amber": hex = 0xFFB224
    case "lime": hex = 0xBDEE63
    case "mint": hex = 0x86EAD4
    case "cyan": hex = 0x00A2C7
    case "indigo": hex = 0x3E63DD
    case "magenta": hex = 0xC83FA6
    case "rose": hex = 0xE54666
    default: return nil
    }
    return Color(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
}

func formatBytes(_ n: Int64) -> String {
    if n >= 1_048_576 { return String(format: "%.1f MB", Double(n) / 1_048_576) }
    if n >= 1024 { return String(format: "%.1f KB", Double(n) / 1024) }
    return "\(n) B"
}

/// A shell command shown in help text.
struct CommandText: View {
    let cmd: String
    var body: some View {
        Text("$ " + cmd)
            .font(.system(.callout, design: .monospaced))
            .textSelection(.enabled)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
    }
}

/// How to prepare a computer (Tailscale + `wmux web --tailscale --allow-input` + pair link).
struct SetupHelp: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.t("help_title")).font(.headline)
            // Each text wraps to its full height (SwiftUI otherwise cuts the last line of some
            // CJK paragraphs with "…").
            Group {
                Text(L10n.t("help_step1"))
                Text(L10n.t("help_step2"))
            }
            .fixedSize(horizontal: false, vertical: true)
            CommandText(cmd: "wmux web --tailscale --allow-input")
            Group {
                Text(L10n.t("help_step2_note")).font(.callout).foregroundStyle(.secondary)
                Text(L10n.t("help_step3"))
                Text(L10n.t("help_step4"))
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }
}

/// Transient messages, bottom of the window.
struct ToastOverlay: View {
    let toasts: [Toast]
    let dismiss: (Toast) -> Void

    var body: some View {
        VStack(spacing: 6) {
            ForEach(toasts) { t in
                HStack(spacing: 8) {
                    Text(t.text).font(.callout).fixedSize(horizontal: false, vertical: true)
                    Button { dismiss(t) } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                .shadow(radius: 4)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(maxWidth: 520)
        .padding(14)
        .animation(.easeOut(duration: 0.2), value: toasts)
    }
}
