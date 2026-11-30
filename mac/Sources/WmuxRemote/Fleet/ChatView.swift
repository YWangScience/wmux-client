import SwiftUI
import WmuxCore

/// The reading view of a terminal ("Chat"): the agent conversation from the turn view — user and
/// assistant messages, tool calls collapsed (expand for input / output), code blocks monospace.
/// Refreshes on `transcript.nudge` and on reconnect (FleetModel); "Load older" pages back.
struct ChatView: View {
    let fleet: FleetModel
    let sessionId: String
    let theme: String
    @State private var expanded: Set<String> = []

    var body: some View {
        let feed = fleet.feed(for: sessionId)
        Group {
            if !fleet.allowTranscript || feed.disabled {
                notice(icon: "lock.doc", title: L10n.t("chat_disabled_title"), detail: L10n.t("chat_disabled_body"))
            } else if let reason = feed.unavailableReason {
                notice(icon: "text.bubble", title: L10n.t("chat_unavailable_title"), detail: L10n.t("chat_unavailable_body", reason))
            } else if !feed.loaded {
                VStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    if let e = feed.error { Text(e).font(.callout).foregroundStyle(.secondary) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                transcript(feed)
            }
        }
        .background(TerminalTheme.background(theme))
        // Shown without a read in flight (e.g. a tile scrolled back into view): read the tail.
        .task(id: sessionId) { if !feed.loaded && !feed.loading { feed.refresh() } }
    }

    private func notice(icon: String, title: String, detail: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 34)).foregroundStyle(.tertiary)
            Text(title).font(.headline)
            Text(detail).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .textSelection(.enabled).frame(maxWidth: 420)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func transcript(_ feed: TurnFeed) -> some View {
        let events = feed.log.events
        // Results attach to their tool call; a result whose call is not loaded stands alone.
        var results: [String: TurnEvent] = [:]
        let useIds = Set(events.filter { $0.kind == "tool_use" }.compactMap(\.toolUseId))
        for e in events where e.kind == "tool_result" { if let t = e.toolUseId { results[t] = e } }
        let rows = events.filter { !($0.kind == "tool_result" && $0.toolUseId.map(useIds.contains) == true) }
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if feed.log.hasOlder {
                        Button {
                            feed.loadOlder()
                        } label: {
                            if feed.loadingOlder { ProgressView().controlSize(.small) } else { Text(L10n.t("chat_load_older")) }
                        }
                        .buttonStyle(.borderless)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                    }
                    ForEach(rows) { e in
                        row(e, result: e.toolUseId.flatMap { results[$0] })
                            .id(e.id)
                    }
                    if let e = feed.error {
                        Text(e).font(.caption).foregroundStyle(StatusColors.danger)
                    }
                    Color.clear.frame(height: 4).id("bottom")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .textSelection(.enabled)
            }
            .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
            .onChange(of: feed.appendEpoch) { _, _ in
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
        }
    }

    @ViewBuilder
    private func row(_ e: TurnEvent, result: TurnEvent?) -> some View {
        switch e.kind {
        case "user_text":
            HStack {
                Spacer(minLength: 60)
                messageBody(e.text ?? "", user: true)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(userBubble, in: RoundedRectangle(cornerRadius: 10))
            }
        case "assistant_text":
            VStack(alignment: .leading, spacing: 4) {
                if e.thinking {
                    Text(L10n.t("chat_thinking")).font(.caption.italic()).foregroundStyle(.secondary)
                }
                messageBody(e.text ?? "", user: false)
                    .opacity(e.thinking ? 0.7 : 1)
            }
        case "tool_use":
            toolRow(e, result: result)
        case "tool_result":
            toolResultOnly(e)
        default:
            HStack {
                Spacer()
                Text(e.label ?? e.subtype ?? e.kind)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10).padding(.vertical, 3)
                    .background(Color.primary.opacity(0.06), in: Capsule())
                Spacer()
            }
        }
    }

    private var userBubble: Color { theme == "dark" ? Color(red: 0.24, green: 0.30, blue: 0.42) : Color(red: 0.86, green: 0.91, blue: 0.98) }
    private var codeBackground: Color { theme == "dark" ? Color.white.opacity(0.06) : Color.black.opacity(0.05) }

    /// Markdown-ish text: fenced code blocks monospace in a box, the rest inline markdown.
    private func messageBody(_ text: String, user: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(ChatText.segments(text).enumerated()), id: \.offset) { _, seg in
                switch seg {
                case let .prose(s):
                    Text(ChatText.inline(s))
                        .font(.system(size: 13.5))
                        .fixedSize(horizontal: false, vertical: true)
                case let .code(lang, body):
                    VStack(alignment: .leading, spacing: 2) {
                        if let lang, !lang.isEmpty {
                            Text(lang).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
                        }
                        ScrollView(.horizontal, showsIndicators: false) {
                            Text(body).font(.system(size: 12, design: .monospaced)).fixedSize()
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(codeBackground, in: RoundedRectangle(cornerRadius: 6))
                }
            }
        }
    }

    private func toolRow(_ e: TurnEvent, result: TurnEvent?) -> some View {
        let open = expanded.contains(e.id)
        return VStack(alignment: .leading, spacing: 6) {
            Button {
                if open { expanded.remove(e.id) } else { expanded.insert(e.id) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary).frame(width: 10)
                    Image(systemName: "wrench.and.screwdriver").font(.system(size: 10)).foregroundStyle(.secondary)
                    Text(e.name ?? L10n.t("chat_tool")).font(.system(size: 12, weight: .semibold))
                    if let a = e.argSummary {
                        Text(a).font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 4)
                    if let r = result { resultMark(r) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                if let inline = e.input?.inline { codeBox(inline) }
                if let r = result {
                    if let out = r.output?.inline {
                        codeBox(out + (r.output?.truncated == true ? "\n…" : ""))
                    } else {
                        Text(L10n.t("chat_tool_output", formatBytes(r.bytes ?? 0)))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Text(L10n.t("chat_tool_running")).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(codeBackground, in: RoundedRectangle(cornerRadius: 6))
    }

    private func toolResultOnly(_ e: TurnEvent) -> some View {
        HStack(spacing: 6) {
            resultMark(e)
            Text(L10n.t("chat_tool_output", formatBytes(e.bytes ?? 0))).font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func resultMark(_ r: TurnEvent) -> some View {
        if r.ok == false {
            Image(systemName: "xmark.circle.fill").foregroundStyle(StatusColors.danger).font(.system(size: 11))
        } else {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(StatusColors.ok).font(.system(size: 11))
        }
    }

    private func codeBox(_ s: String) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Text(s).font(.system(size: 11.5, design: .monospaced)).fixedSize()
        }
        .padding(6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 5))
    }
}

/// Splitting message text into prose and fenced code blocks.
enum ChatText {
    enum Segment: Equatable {
        case prose(String)
        case code(lang: String?, body: String)
    }

    static func segments(_ text: String) -> [Segment] {
        var out: [Segment] = []
        var prose: [Substring] = []
        var code: [Substring]?
        var lang: String?
        func flushProse() {
            let s = prose.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !s.isEmpty { out.append(.prose(s)) }
            prose = []
        }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") {
                if let c = code {
                    out.append(.code(lang: lang, body: c.joined(separator: "\n")))
                    code = nil
                    lang = nil
                } else {
                    flushProse()
                    code = []
                    let l = t.dropFirst(3).trimmingCharacters(in: .whitespaces)
                    lang = l.isEmpty ? nil : l
                }
            } else if code != nil {
                code!.append(line)
            } else {
                prose.append(line)
            }
        }
        if let c = code { out.append(.code(lang: lang, body: c.joined(separator: "\n"))) }
        flushProse()
        return out
    }

    static func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}
