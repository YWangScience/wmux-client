import Foundation

/// Lifecycle of one SSE stream.
public enum ConnState: String, Hashable, Sendable {
    /// First attempt in progress.
    case connecting
    /// 200 received — the stream is live (even before any event).
    case open
    /// Lost; waiting out backoff before the next attempt. The message says why.
    case reconnecting
    /// 401: device revoked / unknown. Message is the reason (`revoked` / `unknown`). Re-pair; the stream finishes.
    case unauthorized
    /// Terminal: pane exited, session not found, or an unrecoverable refusal. The stream finishes.
    case closed
}

/// Geometry + first-paint facts. Precedes every snapshot. A mid-stream meta with `resize == true`
/// has no snapshot behind it — just resize the grid.
public struct PaneMeta: Hashable, Sendable {
    public var cols: Int
    public var rows: Int
    public var truncated: Bool
    public var omittedBytes: Int64
    public var commandRunning: Bool?
    public var resumeAgent: String?
    public var resize: Bool
    public var inlineImages: Bool?

    public init(cols: Int, rows: Int, truncated: Bool = false, omittedBytes: Int64 = 0, commandRunning: Bool? = nil,
                resumeAgent: String? = nil, resize: Bool = false, inlineImages: Bool? = nil) {
        self.cols = cols; self.rows = rows; self.truncated = truncated; self.omittedBytes = omittedBytes
        self.commandRunning = commandRunning; self.resumeAgent = resumeAgent; self.resize = resize
        self.inlineImages = inlineImages
    }

    /// Contract §4: after painting the snapshot, disarm mouse + focus reporting when the shell is at
    /// its prompt (`commandRunning == false`) or the pane was recovered with a dead agent
    /// (`resumeAgent != nil` and `commandRunning != true`). Never bracketed paste.
    public var shouldDisarmMouse: Bool {
        commandRunning == false || (resumeAgent != nil && commandRunning != true)
    }
}

/// Events of `GET /api/stream?session=<id>` (one pane).
public enum PaneEvent: Hashable, Sendable {
    case meta(PaneMeta)
    /// Initial paint, base64-decoded. Reset the terminal before writing it.
    case snapshot(Data)
    /// Live PTY output, base64-decoded.
    case data(Data)
    /// The pane's process exited. The stream ends; no reconnect follows.
    case exit
    /// Activity header: `state` busy / tool / awaiting_permission / awaiting_input / idle (open set).
    case liveness(state: String, agent: String?, at: Int64)
    case connection(ConnState, String?)
}

/// Payload of an `approval` event (no question / choices — read the list for those).
public struct ApprovalEvent: JSONObjectDecodable, Hashable, Sendable {
    public var approvalId: String
    public var sessionId: String
    /// create / resolve / expire / supersede / press (open set).
    public var phase: String
    public var state: String
    public var agent: String?
    public var kind: String?
    public var createdAt: Int64?
    /// `act` (wants a person now) / `info`.
    public var tier: String?
    public var risk: String?
    public var workspaceId: String?
    public var toolName: String?
    public var toolInputSummary: String?
    public var decision: String?
    public var resolvedBy: String?
    public var resolvedAt: Int64?
    /// Attention log sequence number.
    public var id: Int64?
    public var epoch: String?

    public init?(json o: JSONObject) {
        approvalId = o.text("approvalId") ?? ""
        sessionId = o.text("sessionId") ?? ""
        phase = o.str("phase") ?? ""
        state = o.str("state") ?? ""
        agent = o.str("agent")
        kind = o.str("kind")
        createdAt = o.long("createdAt")
        tier = o.str("tier")
        risk = o.str("risk")
        workspaceId = o.text("workspaceId")
        toolName = o.str("toolName")
        toolInputSummary = o.str("toolInputSummary")
        decision = o.str("decision")
        resolvedBy = o.str("resolvedBy")
        resolvedAt = o.long("resolvedAt")
        id = o.long("id")
        epoch = o.str("epoch")
    }
}

/// Payload of `critical` / `notify`. Pane-authored text: render as text, never markup.
public struct AttentionEvent: Hashable, Sendable {
    public var kind: String
    public var sessionId: String?
    public var tier: String?
    public var id: Int64?
    public var epoch: String?
    /// critical: the matched pattern label (`rm -rf`, …).
    public var action: String?
    /// critical: `critical` / `review`.
    public var riskLevel: String?
    /// critical: the ANSI-stripped PTY line that matched (≤80 chars).
    public var matchedLine: String?
    /// notify: title / body when the pane sent them.
    public var title: String?
    public var body: String?
    public var json: JSONObject

    init(kind: String, o: JSONObject) {
        self.kind = kind
        sessionId = o.text("sessionId")
        tier = o.str("tier")
        id = o.long("id")
        epoch = o.str("epoch")
        action = o.str("action")
        riskLevel = o.str("riskLevel")
        matchedLine = o.str("matchedLine")
        title = o.str("title")
        body = o.str("body") ?? o.str("message")
        json = o
    }

    /// Server's urgency with the contract's defaults: missing/unknown tier is `info` on a notify
    /// and `act` on a critical (a destructive action must never arrive quietly).
    public var urgent: Bool {
        switch tier {
        case "act": return true
        case "info": return false
        default: return kind == "critical"
        }
    }
}

/// Fleet-wide attention events from `GET /api/events` (SSE).
public enum FleetEvent: Hashable, Sendable {
    /// Gap detected (new daemon process or cursor too old): drop local state and re-fetch.
    case reset(epoch: String, headId: Int64)
    /// An approval changed. A nudge only — re-fetch `approvalList()`.
    case approval(ApprovalEvent)
    /// Destructive-looking output on a pane. Notify-only — never an Approve button.
    case critical(AttentionEvent)
    /// OSC 9/777 style notification from a pane.
    case notify(AttentionEvent)
    /// The pane's turn view has new content.
    case transcriptNudge(sessionId: String)
    /// Agent activity for one pane (`state` is an open set; `tool` while a tool runs).
    case liveness(sessionId: String, state: String, tool: String?, agent: String?, at: Int64)
    /// Permission gate armed/disarmed from some device. Re-read `/api/config` for truth.
    case gateState(Bool)
    /// Stream lifecycle. On every `.open`, re-fetch approvals and config (the SSE is a nudge).
    case connection(ConnState, String?)
    /// Any other kind (`channel.mention`, `moa`, `chat.*`, future ones). `json` nil when not an object.
    case unknown(kind: String, json: JSONValue?)
}

/// `GET /api/events?since=` JSON backlog.
public struct EventsBacklog: Hashable, Sendable {
    public var epoch: String?
    public var headId: Int64?
    public var reset: Bool
    public var events: [FleetEvent]
}

/// Pure parsing of SSE frames into typed events.
public enum EventParsers {
    /// Map one `/api/stream` frame. Nil for events a pane view does not use.
    public static func pane(_ ev: SSEEvent) -> PaneEvent? {
        switch ev.event {
        case "meta":
            guard let o = obj(ev.data) else { return nil }
            return .meta(PaneMeta(
                cols: o.int("cols") ?? 80, rows: o.int("rows") ?? 24,
                truncated: o.bool("truncated") ?? false, omittedBytes: o.long("omittedBytes") ?? 0,
                commandRunning: o.bool("commandRunning"), resumeAgent: o.str("resumeAgent"),
                resize: o.bool("resize") ?? false, inlineImages: o.bool("inlineImages")
            ))
        case "snapshot": return .snapshot(decodeBase64(ev.data))
        case "data": return .data(decodeBase64(ev.data))
        case "exit": return .exit
        case "agent.liveness":
            guard let o = obj(ev.data) else { return nil }
            return .liveness(state: o.str("state") ?? "", agent: o.str("agent"), at: o.long("at") ?? 0)
        default: return nil
        }
    }

    /// Map one `/api/events` frame. Never fails; malformed payloads become `.unknown`.
    public static func fleet(_ ev: SSEEvent) -> FleetEvent { fleet(kind: ev.event, data: ev.data) }

    public static func fleet(kind: String, data: String) -> FleetEvent {
        guard let v = JSONValue.parse(data) else { return .unknown(kind: kind, json: nil) }
        guard let o = v.objectValue else { return .unknown(kind: kind, json: v) }
        return fleet(kind: kind, object: o)
    }

    static func fleet(kind: String, object o: JSONObject) -> FleetEvent {
        switch kind {
        case "reset": return .reset(epoch: o.str("epoch") ?? "", headId: o.long("headId") ?? 0)
        case "approval":
            if let a = ApprovalEvent(json: o) { return .approval(a) }
        case "critical": return .critical(AttentionEvent(kind: kind, o: o))
        case "notify": return .notify(AttentionEvent(kind: kind, o: o))
        case "transcript.nudge": return .transcriptNudge(sessionId: o.text("sessionId") ?? "")
        case "agent.liveness":
            return .liveness(sessionId: o.text("sessionId") ?? "", state: o.str("state") ?? "",
                             tool: o.str("tool"), agent: o.str("agent"), at: o.long("at") ?? 0)
        case "gate.state":
            if let g = o.bool("gateEnabled") { return .gateState(g) }
        default: break
        }
        return .unknown(kind: kind, json: .object(o))
    }

    /// Lenient base64: standard (or URL-safe) alphabet, tolerates missing padding and whitespace.
    public static func decodeBase64(_ s: String) -> Data {
        var clean = String(s.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.map(Character.init))
        if clean.isEmpty { return Data() }
        clean = clean.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let rem = clean.utf8.count % 4
        if rem == 2 { clean += "==" } else if rem == 3 { clean += "=" }
        return Data(base64Encoded: clean, options: .ignoreUnknownCharacters) ?? Data()
    }

    static func obj(_ data: String) -> JSONObject? { JSONValue.parse(data)?.objectValue }
}
