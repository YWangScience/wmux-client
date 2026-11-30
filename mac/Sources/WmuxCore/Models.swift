import Foundation

/// Where a daemon lives and the device credential to present (`deviceId.deviceSecret`).
public struct ServerEndpoint: Hashable, Sendable {
    /// e.g. `https://mac.tail1234.ts.net` or `http://127.0.0.1:52011` (SSH tunnel).
    public var baseURL: URL
    public var token: String?

    public init(baseURL: URL, token: String?) {
        self.baseURL = baseURL
        self.token = token
    }
}

/// `GET /api/pair?code=` 200. Store `token` and nothing else (contract §2).
public struct PairResult: JSONObjectDecodable, Hashable, Sendable {
    public var deviceId: String?
    public var deviceSecret: String?
    public var token: String

    public init(deviceId: String? = nil, deviceSecret: String? = nil, token: String) {
        self.deviceId = deviceId
        self.deviceSecret = deviceSecret
        self.token = token
    }

    public init?(json o: JSONObject) {
        guard let t = o.str("token") else { return nil }
        self.init(deviceId: o.str("deviceId"), deviceSecret: o.str("deviceSecret"), token: t)
    }
}

/// `GET /api/config` — the handshake and the feature flags. Every key is optional; absence
/// means "not known" (read as false / protocol 0). The full body is kept in `raw`.
public struct ServerConfig: JSONObjectDecodable, Hashable, Sendable {
    public var allowInput = false
    public var allowUpload = false
    public var allowTranscript = false
    public var inlineImages: Bool?
    public var inputReceipts: Bool?
    /// Tools whose calls wait for a remote answer.
    public var gatedTools: [String] = []
    /// Permission gate armed? ABSENT IS NOT FALSE — nil means unknown (gate defaults on).
    public var gateEnabled: Bool?
    /// `GET /api/approvals/<id>/detail` is open (server has `--allow-transcript`).
    public var terminalPromptDetail = false
    /// `POST /api/approvals/<id>/decline` exists for THIS caller (holds input grant).
    public var terminalPromptDecline = false
    /// Decision form kinds the daemon produces now: `permission`, `plan`, `questions`.
    public var decisionForms: [String] = []
    public var keepAwake: JSONValue?
    public var hostPlatform: String?
    /// Missing → protocol 0 (pre-handshake daemon); carry on.
    public var protocolVersion = 0
    public var minProtocolVersion = 0
    /// Display only; may be the literal `unknown`. Never compared.
    public var serverVersion: String?
    public var chatSend: Bool?
    public var chatCancel: Bool?
    /// The whole body, for keys not modelled here (e.g. `fleetSidebar`).
    public var raw: JSONObject = [:]

    public init() {}

    public init?(json o: JSONObject) {
        allowInput = o.bool("allowInput") ?? false
        allowUpload = o.bool("allowUpload") ?? false
        allowTranscript = o.bool("allowTranscript") ?? false
        inlineImages = o.bool("inlineImages")
        inputReceipts = o.bool("inputReceipts")
        gatedTools = o.strings("gatedTools") ?? []
        gateEnabled = o.bool("gateEnabled")
        terminalPromptDetail = o.bool("terminalPromptDetail") ?? false
        terminalPromptDecline = o.bool("terminalPromptDecline") ?? false
        decisionForms = o.strings("decisionForms") ?? []
        keepAwake = o["keepAwake"]
        hostPlatform = o.str("hostPlatform")
        protocolVersion = o.int("protocolVersion") ?? 0
        minProtocolVersion = o.int("minProtocolVersion") ?? 0
        serverVersion = o.text("serverVersion")
        chatSend = o.bool("chatSend")
        chatCancel = o.bool("chatCancel")
        raw = o
    }

    /// True when the daemon no longer serves this app's contract: show "update the app" and stop.
    public var updateRequired: Bool { clientProtocolVersion < minProtocolVersion }
}

/// `{state, at}` — last agent state; `state` is an open set (busy/tool/awaiting_permission/awaiting_input/idle).
public struct LivenessInfo: JSONObjectDecodable, Hashable, Sendable {
    public var state: String
    public var at: Int64?

    public init(state: String = "", at: Int64? = nil) {
        self.state = state
        self.at = at
    }

    public init?(json o: JSONObject) {
        self.init(state: o.str("state") ?? "", at: o.long("at"))
    }
}

/// One row of `GET /api/sessions` (also the 201 body of `POST /api/sessions`).
public struct SessionRow: JSONObjectDecodable, Hashable, Sendable, Identifiable {
    public var id: String
    public var cwd: String?
    public var spawnCwd: String?
    public var cols: Int = 80
    public var rows: Int = 24
    /// `attached` / `detached` / … (open set).
    public var state: String?
    /// Nil when the pane runs no agent. Sticky label, not presence — use `agentAlive`.
    public var agent: String?
    /// ISO string (or epoch ms rendered as text by some daemons).
    public var lastActivity: String?
    public var workspace: String?
    public var workspaceId: String?
    public var shell: String?
    public var lastDetectedAgent: String?
    /// true: agent process live; false: none; nil: unknown.
    public var agentAlive: Bool?
    public var cwdLeaf: String?
    public var liveness: LivenessInfo?
    public var lastFailure: JSONObject?
    public var lastAssistantText: String?
    public var surfaceTitle: String?
    public var paneName: String?
    public var paneId: JSONValue?
    public var role: JSONValue?
    /// Recovered after a daemon restart, no viewer attached yet. Missing → false.
    public var deferred = false

    public init(id: String, cwd: String? = nil, spawnCwd: String? = nil, cols: Int = 80, rows: Int = 24,
                state: String? = nil, agent: String? = nil, lastActivity: String? = nil,
                workspace: String? = nil, workspaceId: String? = nil, shell: String? = nil,
                lastDetectedAgent: String? = nil, agentAlive: Bool? = nil, cwdLeaf: String? = nil,
                liveness: LivenessInfo? = nil, lastFailure: JSONObject? = nil, lastAssistantText: String? = nil,
                surfaceTitle: String? = nil, paneName: String? = nil, paneId: JSONValue? = nil,
                role: JSONValue? = nil, deferred: Bool = false) {
        self.id = id; self.cwd = cwd; self.spawnCwd = spawnCwd; self.cols = cols; self.rows = rows
        self.state = state; self.agent = agent; self.lastActivity = lastActivity
        self.workspace = workspace; self.workspaceId = workspaceId; self.shell = shell
        self.lastDetectedAgent = lastDetectedAgent; self.agentAlive = agentAlive; self.cwdLeaf = cwdLeaf
        self.liveness = liveness; self.lastFailure = lastFailure; self.lastAssistantText = lastAssistantText
        self.surfaceTitle = surfaceTitle; self.paneName = paneName; self.paneId = paneId
        self.role = role; self.deferred = deferred
    }

    public init?(json o: JSONObject) {
        guard let id = o.text("id") else { return nil }
        self.init(
            id: id, cwd: o.str("cwd"), spawnCwd: o.str("spawnCwd"),
            cols: o.int("cols") ?? 80, rows: o.int("rows") ?? 24,
            state: o.str("state"), agent: o.str("agent"), lastActivity: o.text("lastActivity"),
            workspace: o.str("workspace"), workspaceId: o.text("workspaceId"), shell: o.str("shell"),
            lastDetectedAgent: o.str("lastDetectedAgent"), agentAlive: o.bool("agentAlive"),
            cwdLeaf: o.str("cwdLeaf"), liveness: o.obj("liveness").flatMap { LivenessInfo(json: $0) },
            lastFailure: o.obj("lastFailure"), lastAssistantText: o.str("lastAssistantText"),
            surfaceTitle: o.str("surfaceTitle"), paneName: o.str("paneName"),
            paneId: o["paneId"].flatMap { $0 == .null ? nil : $0 },
            role: o["role"].flatMap { $0 == .null ? nil : $0 },
            deferred: o.bool("deferred") ?? false
        )
    }

    /// Best label, as the desktop sidebar leads a row: tab title → pane name → agent → shell → cwdLeaf → id.
    public var displayName: String {
        for c in [surfaceTitle, paneName, agent, shell, cwdLeaf] {
            if let s = c, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return s }
        }
        return id
    }

    /// Agent name to show on a chip, or nil when no agent runs there (`agentAlive` is the presence signal).
    public var agentChip: String? {
        let name = lastDetectedAgent.nonBlank ?? agent.nonBlank
        guard let n = name else { return nil }
        switch agentAlive {
        case true?: return n
        case false?: return nil
        case nil: return agent.nonBlank
        }
    }

    /// A live Claude Code session runs in this pane (so `/rename` reaches Claude, not a shell).
    public var runsClaude: Bool {
        agentAlive == true && [agent, lastDetectedAgent].contains { $0?.lowercased() == "claude" }
    }
}

/// `POST /api/stream-ticket` 200: reusable for ~2 min; `expiresAt` is epoch ms.
public struct StreamTicket: JSONObjectDecodable, Hashable, Sendable {
    public var ticket: String
    public var expiresAt: Int64

    public init?(json o: JSONObject) {
        guard let t = o.str("ticket") else { return nil }
        ticket = t
        expiresAt = o.long("expiresAt") ?? 0
    }
}

/// Outcome of `POST /api/sessions/<id>/resize` (contract §5 "Resizing a pane").
public enum ResizeResult: Hashable, Sendable {
    /// 200: render at THESE numbers (what the daemon stored), not the ones you asked for.
    case ok(cols: Int, rows: Int)
    /// 409 desk-owns-size: the desk is showing the pane; render at its size, do not retry in a loop.
    case deskOwns(cols: Int, rows: Int)
    /// 429 resize-too-often: debounce; current size and when to try again.
    case tooOften(cols: Int?, rows: Int?, retryAfterMs: Int)
    /// 404: daemon predates the route (or the pane is gone) — stop asking this connection.
    case unsupported
    /// 400 bad-geometry / 409 resize-failed (dead, suspended, still recovering).
    case failed(String?)
}

/// Smallest geometry worth asking for (contract: cols 40..1000, rows 8..1000).
public let minResizeCols = 40
public let minResizeRows = 8
public let maxResizeDim = 1000

extension Optional where Wrapped == String {
    /// The string when it has non-whitespace content.
    var nonBlank: String? {
        guard let s = self, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return s
    }
}
