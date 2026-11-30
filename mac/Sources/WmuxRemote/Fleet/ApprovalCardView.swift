import SwiftUI
import WmuxCore

/// One pending approval with every answer mode (form / choices / approve-deny / deny-only / info /
/// waiting). Port of the Android `ApprovalCard`. A critical request asks once more before approving.
struct ApprovalCardView: View {
    let approval: Approval
    let paneLabel: String?
    let fleet: FleetModel
    let onOpenPane: (() -> Void)?

    @State private var showTail = false
    @State private var pendingConfirm: (() -> Void)?

    private var critical: Bool { approval.isCritical }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(critical ? StatusColors.danger : StatusColors.input)
                let head = [approval.agent, paneLabel].compactMap { $0 }.joined(separator: " · ")
                Text(head.isEmpty ? L10n.t("approval_generic") : head)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if critical { StatusChip(L10n.t("approval_critical"), StatusColors.danger) }
                if let open = onOpenPane {
                    Button(action: open) {
                        Label(L10n.t("approval_open_pane"), systemImage: "arrow.up.forward.square")
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                }
            }
            Text(approval.title).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if let sub = approval.toolInputSummary, !sub.isEmpty, !approval.title.contains(sub) {
                Text(sub)
                    .font(.system(.caption, design: .monospaced))
                    .lineLimit(8)
                    .textSelection(.enabled)
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.black.opacity(0.2), in: RoundedRectangle(cornerRadius: 5))
            }
            if let tail = approval.screenTail, !tail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button(L10n.t(showTail ? "approval_hide_screen" : "approval_show_screen")) { showTail.toggle() }
                    .buttonStyle(.link)
                    .font(.caption)
                if showTail {
                    ScrollView(.horizontal) {
                        Text(tail).font(.system(.caption2, design: .monospaced)).textSelection(.enabled).padding(6)
                    }
                    .background(Color.black.opacity(0.2), in: RoundedRectangle(cornerRadius: 5))
                }
            }
            if let r = approval.reason, !r.isEmpty {
                Text(r).font(.caption).foregroundStyle(.secondary)
            }
            if fleet.busyApprovals.contains(approval.id) {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(L10n.t("approval_sending")).font(.caption)
                }
            } else {
                answers
            }
        }
        .padding(10)
        .background(
            (critical ? StatusColors.danger : StatusColors.input).opacity(0.12),
            in: RoundedRectangle(cornerRadius: 8)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder((critical ? StatusColors.danger : StatusColors.input).opacity(0.35))
        )
        .alert(
            L10n.t("approval_confirm_title"),
            isPresented: Binding(get: { pendingConfirm != nil }, set: { if !$0 { pendingConfirm = nil } })
        ) {
            Button(L10n.t("approval_approve"), role: .destructive) {
                let go = pendingConfirm
                pendingConfirm = nil
                go?()
            }
            Button(L10n.t("cancel"), role: .cancel) { pendingConfirm = nil }
        } message: {
            Text(approval.title)
        }
    }

    /// Approve, with a second confirmation for a critical request (never for a "no" choice).
    private func approve(_ choice: ApprovalChoice? = nil) {
        let go = { fleet.approve(approval, choice: choice) }
        if critical && !(choice.map { approval.decisionFor($0) == .deny } ?? false) {
            pendingConfirm = go
        } else {
            go()
        }
    }

    @ViewBuilder
    private var answers: some View {
        switch approval.answerMode(fleet.config) {
        case .form:
            if let form = approval.form {
                DecisionFormView(approval: approval, form: form, fleet: fleet)
            }
        case .choices:
            FlowLayout(spacing: 6) {
                ForEach(approval.answerableChoices) { ch in
                    let isNo = approval.isTerminalPrompt && approval.decisionFor(ch) == .deny
                    if isNo {
                        Button(choiceLabel(ch)) { approve(ch) }
                    } else {
                        Button(choiceLabel(ch)) { approve(ch) }.buttonStyle(.borderedProminent)
                    }
                }
                if !approval.isTerminalPrompt {
                    Button(L10n.t("approval_dismiss")) { fleet.deny(approval) }
                } else if approval.canDecline(fleet.config) {
                    Button(L10n.t("approval_decline")) { fleet.decline(approval) }.buttonStyle(.link)
                }
            }
        case .approveDeny:
            HStack(spacing: 8) {
                Button(L10n.t("approval_approve")) { approve() }.buttonStyle(.borderedProminent)
                Button(L10n.t("approval_deny"), role: .destructive) { fleet.deny(approval) }
            }
        case .denyOnly:
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.t("approval_answer_at_computer")).font(.caption)
                Button(L10n.t("approval_dismiss")) { fleet.deny(approval) }
            }
        case .info:
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.t("approval_answer_at_computer")).font(.caption)
                if approval.canDecline(fleet.config) {
                    Button(L10n.t("approval_decline")) { fleet.decline(approval) }
                }
            }
        case .waiting:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                if let step = approval.step, step.total > 0 {
                    Text(L10n.t("approval_step", step.index, step.total)).font(.caption)
                } else {
                    Text(L10n.t("approval_waiting")).font(.caption)
                }
            }
        case .settled:
            EmptyView()
        }
    }

    private func choiceLabel(_ c: ApprovalChoice) -> String {
        c.label.trimmingCharacters(in: .whitespaces).isEmpty ? c.key : "\(c.key). \(c.label)"
    }
}

/// Decision form (v2): questions with options (+ "other"), or a list of actions (plan / permission).
private struct DecisionFormView: View {
    let approval: Approval
    let form: DecisionForm
    let fleet: FleetModel

    @State private var picked: [String: Set<String>] = [:]
    @State private var other: [String: String] = [:]
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(form.questions) { q in
                VStack(alignment: .leading, spacing: 4) {
                    if let h = q.header, !h.isEmpty { Text(h).font(.caption.weight(.semibold)) }
                    if !q.text.isEmpty { Text(q.text).font(.callout) }
                    FlowLayout(spacing: 5) {
                        ForEach(q.options) { opt in
                            let sel = picked[q.id, default: []].contains(opt.key)
                            Button {
                                toggle(q, opt.key)
                            } label: {
                                Label(opt.label.isEmpty ? opt.key : opt.label,
                                      systemImage: sel ? (q.multiSelect ? "checkmark.square.fill" : "largecircle.fill.circle")
                                                       : (q.multiSelect ? "square" : "circle"))
                            }
                            .buttonStyle(.bordered)
                            .tint(sel ? Color.accentColor : nil)
                            .help(opt.description ?? "")
                        }
                    }
                    if q.allowOther {
                        TextField(L10n.t("approval_other"), text: Binding(
                            get: { other[q.id] ?? "" },
                            set: { v in
                                other[q.id] = v
                                if !q.multiSelect && !v.isEmpty { picked[q.id] = nil }
                            }
                        ))
                        .textFieldStyle(.roundedBorder)
                    }
                }
            }
            if !form.questions.isEmpty {
                let complete = form.questions.allSatisfy { q in
                    !(picked[q.id] ?? []).isEmpty || !(other[q.id] ?? "").trimmingCharacters(in: .whitespaces).isEmpty
                }
                HStack(spacing: 8) {
                    Button(L10n.t("approval_submit")) {
                        let answers = form.questions.map { q in
                            QuestionAnswer(questionId: q.id, keys: Array(picked[q.id] ?? []).sorted(),
                                           other: (other[q.id]?.trimmingCharacters(in: .whitespaces).isEmpty ?? true) ? nil : other[q.id])
                        }
                        let action = form.actions.contains { $0.id == "submit" } ? "submit" : nil
                        fleet.answerForm(approval, action: action, answers: answers, text: nil)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!complete)
                    Button(L10n.t("cancel")) { fleet.answerForm(approval, action: "deny", answers: nil, text: nil) }
                }
            } else {
                if form.actions.contains(where: \.needsText) {
                    TextField(L10n.t("approval_feedback"), text: $text, axis: .vertical)
                        .lineLimit(2 ... 6)
                        .textFieldStyle(.roundedBorder)
                }
                FlowLayout(spacing: 6) {
                    ForEach(form.actions) { act in
                        let deny = act.id == "deny" || act.id == "reject"
                        let label = act.label.isEmpty ? act.id : act.label
                        if deny {
                            Button(label) { fleet.answerForm(approval, action: act.id, answers: nil, text: nil) }
                        } else {
                            Button(label) {
                                let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
                                fleet.answerForm(approval, action: act.id, answers: nil, text: act.needsText && !t.isEmpty ? t : nil)
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                }
            }
        }
    }

    private func toggle(_ q: FormQuestion, _ key: String) {
        var sel = picked[q.id] ?? []
        if q.multiSelect {
            if sel.contains(key) { sel.remove(key) } else { sel.insert(key) }
        } else {
            other[q.id] = nil
            sel = [key]
        }
        picked[q.id] = sel
    }
}
