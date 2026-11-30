import Foundation

/*
 * Approvals — contract §6. `GET /api/approvals` → {pending, recentlyResolved}. Each record has a
 * `kind` (open set): `awaiting_input` (AskUserQuestion: question + choices, or a v2 `questions`
 * form), `awaiting_permission` (permission gate: approve / deny), `terminal_prompt` (the agent's
 * own dialog; answerable only with `choices` + `promptFingerprint`; `/decline` sends one Esc;
 * ExitPlanMode comes with a `plan` form), anything else (an unanswerable card).
 * Use `Approval.answerMode(_:)` to pick the UI. The SSE `approval` event is only a nudge.
 */

/// One structured option: `key` is the TUI digit ('1', '2', …), `label` the sanitized text.
public struct ApprovalChoice: JSONObjectDecodable, Hashable, Sendable, Identifiable {
    public var key: String
    public var label: String
    public var id: String { key }

    public init(key: String, label: String = "") {
        self.key = key
        self.label = label
    }

    public init?(json o: JSONObject) {
        guard let k = o.text("key") else { return nil }
        self.init(key: k, label: o.str("label") ?? "")
    }
}

/// A package an install command names that the project lacks — one quiet informational line.
public struct NewPackageNote: JSONObjectDecodable, Hashable, Sendable {
    public var ecosystem: String?
    public var name: String
    public var checked: String?
    /// `install` | `run`
    public var via: String?

    public init?(json o: JSONObject) {
        ecosystem = o.str("ecosystem")
        name = o.str("name") ?? ""
        checked = o.str("checked")
        via = o.str("via")
    }
}

/// Decision form (v2). Every string is agent-authored: render as plain text.
public struct DecisionForm: JSONObjectDecodable, Hashable, Sendable {
    public var v: Int
    /// `permission` | `plan` | `questions` (open set).
    public var kind: String
    public var questions: [FormQuestion]
    public var actions: [FormAction]
    /// Widest `other` text the pane can take now, in terminal cells (wide char = 2).
    public var otherMaxCells: Int?

    public init?(json o: JSONObject) {
        v = o.int("v") ?? 1
        kind = o.str("kind") ?? ""
        questions = o.list("questions") { FormQuestion(json: $0) } ?? []
        actions = o.list("actions") { FormAction(json: $0) } ?? []
        otherMaxCells = o.int("otherMaxCells")
    }
}

public struct FormQuestion: JSONObjectDecodable, Hashable, Sendable, Identifiable {
    /// `q0`, `q1`, … — echo back as `QuestionAnswer.questionId`.
    public var id: String
    public var header: String?
    public var text: String
    public var multiSelect: Bool
    /// Offer a free-text "Other" field (`QuestionAnswer.other`).
    public var allowOther: Bool
    /// Claude preview layout: single-select, no free text.
    public var preview: Bool
    public var options: [FormOption]

    public init?(json o: JSONObject) {
        guard let id = o.text("id") else { return nil }
        self.id = id
        header = o.str("header")
        text = o.str("text") ?? ""
        multiSelect = o.bool("multiSelect") ?? false
        allowOther = o.bool("allowOther") ?? false
        preview = o.bool("preview") ?? false
        options = o.list("options") { FormOption(json: $0) } ?? []
    }
}

public struct FormOption: JSONObjectDecodable, Hashable, Sendable, Identifiable {
    public var key: String
    public var label: String
    public var description: String?
    public var id: String { key }

    public init?(json o: JSONObject) {
        guard let k = o.text("key") else { return nil }
        key = k
        label = o.str("label") ?? ""
        description = o.str("description")
    }
}

/// `approve`, `deny`, `submit`, `approve-manual`, `feedback`, … `needsText`: show a text field.
public struct FormAction: JSONObjectDecodable, Hashable, Sendable, Identifiable {
    public var id: String
    public var label: String
    public var needsText: Bool

    public init?(json o: JSONObject) {
        guard let id = o.text("id") else { return nil }
        self.id = id
        label = o.str("label") ?? ""
        needsText = o.bool("needsText") ?? false
    }
}

/// Progress of a multi-key (stepwise) answer. status: `running` | `partial` | `done`.
public struct DecisionStep: JSONObjectDecodable, Hashable, Sendable {
    public var index: Int
    public var total: Int
    public var status: String

    public init?(json o: JSONObject) {
        index = o.int("index") ?? 0
        total = o.int("total") ?? 0
        status = o.str("status") ?? ""
    }
}

/// How the UI should present an `Approval`.
public enum AnswerMode: String, Hashable, Sendable {
    /// Render `Approval.form`; submit with `WmuxClient.answerForm`.
    case form
    /// One button per `Approval.answerableChoices`; submit with `WmuxClient.approve(_:choice:)`. Also offer Deny.
    case choices
    /// Plain Approve / Deny.
    case approveDeny
    /// Cannot be answered with one key — offer Deny (Esc) and "answer at the computer".
    case denyOnly
    /// Informational: "answer on the computer" (plus Decline if `canDecline`).
    case info
    /// An answer is in flight / was pressed; show a spinner until the record settles.
    case waiting
    /// No longer pending (history row).
    case settled
}

public enum Decision: String, Hashable, Sendable {
    case approve
    case deny
}

/// One approval record from `GET /api/approvals`. All but the identity fields are optional.
public struct Approval: JSONObjectDecodable, Hashable, Sendable, Identifiable {
    public static let kindAwaitingInput = "awaiting_input"
    public static let kindAwaitingPermission = "awaiting_permission"
    public static let kindTerminalPrompt = "terminal_prompt"

    public var id: String
    public var sessionId: String
    public var agent: String?
    /// `awaiting_input` | `awaiting_permission` | `terminal_prompt` | unknown (open set).
    public var kind: String
    /// `pending` | `resolved` | `expired` | `superseded` (open set).
    public var state: String
    public var createdAt: Int64
    public var workspaceId: String?
    /// Agent's own question text — render it.
    public var question: String?
    /// Legacy label list (AskUserQuestion). Prefer `choices`.
    public var options: [String]?
    public var choices: [ApprovalChoice]?
    /// Only `critical` today: step UP (confirm tap, red colour). Absence is NOT "safe".
    public var risk: String?
    /// Last rows of the pane for context (raw text).
    public var screenTail: String?
    public var toolName: String?
    /// awaiting_permission: what the gated tool will do.
    public var toolInputSummary: String?
    /// terminal_prompt: the command / path / URL, ≤200 chars.
    public var summary: String?
    /// terminal_prompt: the dialog's reason row(s).
    public var reason: String?
    public var newPackages: [NewPackageNote]?
    /// ISO-8601: when Claude auto-denies the dialog. Display only.
    public var autoDenyAt: String?
    /// terminal_prompt: 32-hex dialog hash; must accompany a terminal_prompt answer.
    public var promptFingerprint: String?
    public var hasDetail: Bool
    /// An answer was already pressed; waiting for the dialog to close.
    public var pressedAt: Int64?
    /// v2 form (only with the `decision-v2` capability).
    public var form: DecisionForm?
    public var formFingerprint: String?
    public var step: DecisionStep?
    /// `approve` | `deny` once settled.
    public var decision: String?
    public var selectedChoiceKey: String?
    public var resolvedBy: String?
    public var resolvedAt: Int64?

    public init?(json o: JSONObject) {
        guard let id = o.text("id") else { return nil }
        self.id = id
        sessionId = o.text("sessionId") ?? ""
        agent = o.str("agent")
        kind = o.str("kind") ?? ""
        state = o.str("state") ?? ""
        createdAt = o.long("createdAt") ?? 0
        workspaceId = o.text("workspaceId")
        question = o.str("question")
        options = o.strings("options")
        choices = o.list("choices") { ApprovalChoice(json: $0) }
        risk = o.str("risk")
        screenTail = o.str("screenTail")
        toolName = o.str("toolName")
        toolInputSummary = o.str("toolInputSummary")
        summary = o.str("summary")
        reason = o.str("reason")
        newPackages = o.list("newPackages") { NewPackageNote(json: $0) }
        autoDenyAt = o.text("autoDenyAt")
        promptFingerprint = o.str("promptFingerprint")
        hasDetail = o.bool("hasDetail") ?? false
        pressedAt = o.long("pressedAt")
        form = o.obj("form").flatMap { DecisionForm(json: $0) }
        formFingerprint = o.str("formFingerprint")
        step = o.obj("step").flatMap { DecisionStep(json: $0) }
        decision = o.str("decision")
        selectedChoiceKey = o.text("selectedChoiceKey")
        resolvedBy = o.str("resolvedBy")
        resolvedAt = o.long("resolvedAt")
    }

    public var isPending: Bool { state == "pending" }
    public var isCritical: Bool { risk == "critical" }
    public var isTerminalPrompt: Bool { kind == Self.kindTerminalPrompt }
    public var isPlan: Bool { toolName == "ExitPlanMode" || form?.kind == "plan" }

    /// Best one-line title: question, else `toolName — summary`, else tool input, else kind.
    public var title: String {
        if let q = question.nonBlank { return q }
        let joined = [toolName, summary ?? toolInputSummary].compactMap { $0 }.joined(separator: " — ")
        return joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? kind : joined
    }

    /// Choices only make sense while pending and nobody pressed yet.
    public var answerableChoices: [ApprovalChoice] {
        (isPending && pressedAt == nil && step == nil) ? (choices ?? []) : []
    }

    /// Which UI to show for this record. `config` gates `decisionForms`; nil = unknown.
    public func answerMode(_ config: ServerConfig?) -> AnswerMode {
        if !isPending { return .settled }
        if pressedAt != nil || step != nil { return .waiting }
        if let f = form, formFingerprint != nil, config == nil || config!.decisionForms.contains(f.kind) {
            return .form
        }
        switch kind {
        case Self.kindAwaitingInput: return answerableChoices.isEmpty ? .denyOnly : .choices
        case Self.kindAwaitingPermission: return .approveDeny
        case Self.kindTerminalPrompt:
            return (!answerableChoices.isEmpty && promptFingerprint != nil) ? .choices : .info
        default: return .info
        }
    }

    /// terminal_prompt only: may a "Decline (Esc)" button be offered?
    public func canDecline(_ config: ServerConfig?) -> Bool {
        isPending && pressedAt == nil && step == nil && isTerminalPrompt && (config?.terminalPromptDecline == true)
    }

    /// The decision that goes with a choice: for `terminal_prompt` a plain `No…` option is a deny.
    public func decisionFor(_ choice: ApprovalChoice) -> Decision {
        guard isTerminalPrompt else { return .approve }
        let l = choice.label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return (l == "no" || l.hasPrefix("no,") || l.hasPrefix("no ")) ? .deny : .approve
    }
}

/// `GET /api/approvals`. `recentlyResolved` is newest-first.
public struct ApprovalList: JSONObjectDecodable, Hashable, Sendable {
    public var pending: [Approval]
    public var recentlyResolved: [Approval]

    public init(pending: [Approval] = [], recentlyResolved: [Approval] = []) {
        self.pending = pending
        self.recentlyResolved = recentlyResolved
    }

    public init?(json o: JSONObject) {
        pending = o.list("pending") { Approval(json: $0) } ?? []
        recentlyResolved = o.list("recentlyResolved") { Approval(json: $0) } ?? []
    }
}

/// 2xx body of the approval write routes. `durable:false` means the key landed but history will
/// not show it — do NOT retry.
public struct ApprovalResponse: JSONObjectDecodable, Hashable, Sendable {
    public var state: String?
    public var durable: Bool?
    public var pressedAt: Int64?
    /// `/decline`: `escape` or `native`.
    public var via: String?
    /// `/answer`: `complete`.
    public var effect: String?
    public var replayed: Bool?
    public var step: DecisionStep?
    /// HTTP status it came with (200 / 202).
    public var httpStatus: Int = 200

    public init() {}

    public init?(json o: JSONObject) {
        state = o.str("state")
        durable = o.bool("durable")
        pressedAt = o.long("pressedAt")
        via = o.str("via")
        effect = o.str("effect")
        replayed = o.bool("replayed")
        step = o.obj("step").flatMap { DecisionStep(json: $0) }
    }
}

/// `GET /api/approvals/<id>/detail` — the full command / path / URL (or plan).
public struct ApprovalDetail: JSONObjectDecodable, Hashable, Sendable {
    public var id: String
    public var toolName: String?
    public var command: String
    public var commandHash: String?
    public var commandBytes: Int64?
    public var truncated: Bool

    public init?(json o: JSONObject) {
        id = o.text("id") ?? ""
        toolName = o.str("toolName")
        command = o.str("command") ?? ""
        commandHash = o.str("commandHash")
        commandBytes = o.long("commandBytes")
        truncated = o.bool("truncated") ?? false
    }
}

/// One answer inside a `questions` form. A single-select question takes exactly one key or `other`.
public struct QuestionAnswer: Encodable, Hashable, Sendable {
    public var questionId: String
    /// Always sent (the daemon requires the array, empty when only `other` is given).
    public var keys: [String]
    public var other: String?

    public init(questionId: String, keys: [String] = [], other: String? = nil) {
        self.questionId = questionId
        self.keys = keys
        self.other = other
    }

    enum CodingKeys: String, CodingKey { case questionId, keys, other }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(questionId, forKey: .questionId)
        try c.encode(keys, forKey: .keys)
        try c.encodeIfPresent(other, forKey: .other)
    }
}

/// `GET /api/approvals/<id>/answer/<clientAnswerId>` — state: inFlight|done|partial|refused|uncertain.
public struct AnswerReceipt: JSONObjectDecodable, Hashable, Sendable {
    public var clientAnswerId: String
    public var approvalId: String
    public var state: String
    public var effect: String?
    public var status: Int?
    public var result: JSONValue?

    public init?(json o: JSONObject) {
        clientAnswerId = o.str("clientAnswerId") ?? ""
        approvalId = o.str("approvalId") ?? ""
        state = o.str("state") ?? ""
        effect = o.str("effect")
        status = o.int("status")
        result = o["result"]
    }
}

/// Local checks mirroring the daemon's free-text rules for `text` / `other` (contract §6 /answer).
public enum DecisionText {
    public static let maxUTF16Units = 2000

    /// Nil when acceptable, else the `invalid-text` reason the daemon would give (`unsafe-text`, `too-wide`).
    public static func problem(_ text: String, maxCells: Int? = nil) -> String? {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "unsafe-text" }
        if text.utf16.count > maxUTF16Units { return "too-wide" }
        for u in text.utf16 {
            if u < 0x20 || u == 0x7f || (0x80...0x9f).contains(u) || u == 0x2028 || u == 0x2029 { return "unsafe-text" }
        }
        if let m = maxCells, cellWidth(text) > m { return "too-wide" }
        return nil
    }

    /// Approximate terminal width: East-Asian wide / fullwidth / emoji count two cells.
    public static func cellWidth(_ text: String) -> Int {
        text.unicodeScalars.reduce(0) { $0 + (isWide($1.value) ? 2 : 1) }
    }

    private static func isWide(_ cp: UInt32) -> Bool {
        (0x1100...0x115F).contains(cp) || (0x2E80...0xA4CF).contains(cp) || (0xAC00...0xD7A3).contains(cp) ||
            (0xF900...0xFAFF).contains(cp) || (0xFE30...0xFE4F).contains(cp) || (0xFF00...0xFF60).contains(cp) ||
            (0xFFE0...0xFFE6).contains(cp) || (0x1F300...0x1F64F).contains(cp) || (0x1F900...0x1F9FF).contains(cp) ||
            (0x20000...0x3FFFD).contains(cp)
    }
}

/// User-facing interpretation of a refused approval write.
public struct ApprovalFailure: Hashable, Sendable {
    /// The record is still waiting — keep the card (and re-fetch the list).
    public var stillPending: Bool
    /// Re-fetch `/api/approvals` (a fresh record may have replaced this one).
    public var refresh: Bool
    /// The same request may be sent again shortly (425, 503, 429 busy).
    public var retryable: Bool
    /// Short English copy for an inline error.
    public var message: String

    public init(stillPending: Bool, refresh: Bool, retryable: Bool, message: String) {
        self.stillPending = stillPending
        self.refresh = refresh
        self.retryable = retryable
        self.message = message
    }

    public init(from e: WmuxAPIError) {
        let err = e.error ?? ""
        func f(_ p: Bool, _ r: Bool, _ t: Bool, _ m: String) -> ApprovalFailure {
            ApprovalFailure(stillPending: p, refresh: r, retryable: t, message: m)
        }
        if e.status == 401 { self = f(true, false, false, "Not authorized — re-pair this device."); return }
        if e.isReadOnly { self = f(true, false, false, "This device is view-only; answer at the computer."); return }
        if e.status == 404 { self = f(false, true, false, "This request no longer exists."); return }
        if e.status == 410 { self = f(false, true, false, "The prompt is gone."); return }
        switch err {
        case "already-resolved":
            self = f(false, true, false, "Already answered" + (e.resolvedBy.map { " by \($0)" } ?? "") + ".")
        case "already-answered":
            self = f(true, true, false, "An answer is already in progress.")
        case "prompt-changed":
            self = f(true, true, false, e.effect == "partial"
                ? "Answer stopped part-way; finish it at the computer."
                : "The prompt changed on screen. Check it and answer again.")
        case "prompt-unverified":
            self = f(true, false, false, "Cannot verify the dialog remotely; answer at the computer.")
        case "answer-uncertain":
            self = f(true, true, false, "The answer may or may not have landed. Check the pane.")
        case "answer-too-soon":
            self = f(true, false, true, "Too soon — try again in a moment.")
        case "invalid-choice-key", "invalid-choice":
            self = f(true, true, false, "That option is no longer valid.")
        case "invalid-text":
            switch e.reason {
            case "too-wide": self = f(true, false, false, "Text is too long for the pane.")
            case "matches-placeholder": self = f(true, false, false, "Text reads like the placeholder; rephrase it.")
            default: self = f(true, false, false, "Text contains characters that cannot be typed.")
            }
        default:
            if err == "agent-unavailable" || e.status == 503 {
                self = f(true, false, true, "The agent could not be reached. Retry.")
            } else if e.status == 501 {
                switch e.reason {
                case "needs-v2": self = f(true, false, false, "This question needs more than one key; answer it at the computer or cancel it.")
                case "screen-unreadable": self = f(true, false, false, "The pane cannot be read right now; answer at the computer.")
                default: self = f(true, false, false, "wmux cannot answer this agent remotely. Open the pane on the computer.")
                }
            } else {
                self = f(true, true, e.status >= 500, e.detail ?? e.message)
            }
        }
    }
}
