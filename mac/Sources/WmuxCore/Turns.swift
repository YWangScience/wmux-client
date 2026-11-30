import Foundation

// Read-only turn view — contract §5 "What did this agent say?" / "Native chat / Reading".
// `GET /api/sessions/<id>/turns[?cursor=][&dir=forward|back]`, gated on `ServerConfig.allowTranscript`.
// Merge by `TurnsPage.mode`: `snapshot` replaces, `delta` upserts by id + appends, `older`
// prepends; `reset: true` replaces. The cursor is opaque: store it, send it back verbatim.
// Port of the Android net/Turns.kt.

/// A collapsed code block / tool body handle (bodies are fetched via `/turns/block`, not modelled).
public struct TurnBlockRef: JSONObjectDecodable, Hashable, Sendable {
    public var n: Int
    public var lang: String?
    public var lines: Int?
    public var path: String?
    public var bytes: Int64?
    /// The body itself when the daemon sent it inline (small blocks).
    public var inline: String?
    public var truncated: Bool

    public init(n: Int = 0, lang: String? = nil, lines: Int? = nil, path: String? = nil, bytes: Int64? = nil,
                inline: String? = nil, truncated: Bool = false) {
        self.n = n; self.lang = lang; self.lines = lines; self.path = path; self.bytes = bytes
        self.inline = inline; self.truncated = truncated
    }

    public init?(json o: JSONObject) {
        self.init(n: o.int("n") ?? 0, lang: o.str("lang"), lines: o.int("lines"), path: o.str("path"),
                  bytes: o.long("bytes"), inline: o.str("inline"), truncated: o.bool("truncated") ?? false)
    }
}

/// One conversation row, flattened over all kinds. `kind`: `user_text`, `assistant_text`,
/// `tool_use`, `tool_result`, `meta` (open set — render unknown kinds as a neutral meta row).
public struct TurnEvent: JSONObjectDecodable, Hashable, Sendable, Identifiable {
    public var id: String
    public var kind: String
    public var turnId: String?
    public var ts: Int64?
    public var truncated: Bool
    public var folded: Bool
    // user_text / assistant_text
    public var text: String?
    public var hasImage: Bool
    public var pasted: Bool
    public var codeBlocks: [TurnBlockRef]
    public var thinking: Bool
    public var turnComplete: Bool
    // tool_use / tool_result
    public var toolUseId: String?
    public var name: String?
    public var argSummary: String?
    public var input: TurnBlockRef?
    public var ok: Bool?
    public var bytes: Int64?
    public var output: TurnBlockRef?
    public var diffLike: Bool
    // meta
    public var subtype: String?
    public var label: String?
    public var url: String?

    public init(id: String, kind: String, text: String? = nil, name: String? = nil, argSummary: String? = nil) {
        self.id = id; self.kind = kind; self.text = text; self.name = name; self.argSummary = argSummary
        truncated = false; folded = false; hasImage = false; pasted = false; codeBlocks = []; thinking = false
        turnComplete = false; diffLike = false
    }

    public init?(json o: JSONObject) {
        guard let id = o.text("id"), !id.isEmpty else { return nil }
        self.init(id: id, kind: o.str("kind") ?? "meta", text: o.str("text"), name: o.str("name"), argSummary: o.str("argSummary"))
        turnId = o.text("turnId")
        ts = o.long("ts")
        truncated = o.bool("truncated") ?? false
        folded = o.bool("folded") ?? false
        hasImage = o.bool("hasImage") ?? false
        pasted = o.bool("pasted") ?? false
        codeBlocks = o.list("codeBlocks") { TurnBlockRef(json: $0) } ?? []
        thinking = o.bool("thinking") ?? false
        turnComplete = o.bool("turnComplete") ?? false
        toolUseId = o.text("toolUseId")
        input = o.obj("input").flatMap { TurnBlockRef(json: $0) }
        ok = o.bool("ok")
        bytes = o.long("bytes")
        output = o.obj("output").flatMap { TurnBlockRef(json: $0) }
        diffLike = o.bool("diffLike") ?? false
        subtype = o.str("subtype")
        label = o.str("label")
        url = o.str("url")
    }

    public var isUser: Bool { kind == "user_text" }
    public var isAssistant: Bool { kind == "assistant_text" }
    public var isTool: Bool { kind == "tool_use" || kind == "tool_result" }
}

/// The `chat` object (native chat binding). Decide by capability, never by agent name.
public struct ChatInfo: JSONObjectDecodable, Hashable, Sendable {
    /// `terminal` | `managed` | `none` (open set).
    public var binding: String?
    public var agent: String?
    public var agentStatus: String?
    public var agentAlive: Bool?
    public var historyTruncated: Bool

    public init?(json o: JSONObject) {
        binding = o.str("binding"); agent = o.str("agent"); agentStatus = o.str("agentStatus")
        agentAlive = o.bool("agentAlive"); historyTruncated = o.bool("historyTruncated") ?? false
    }
}

/// `GET /api/sessions/<id>/turns` 200 body. `available: false` is a normal answer — see `reason`.
public struct TurnsPage: JSONObjectDecodable, Hashable, Sendable {
    public var available: Bool
    /// When unavailable: `no-hook`, `stale-session`, `no-transcript-path`, `not-claude`,
    /// `unsupported-agent`, … (open set).
    public var reason: String?
    public var events: [TurnEvent]
    public var cursor: String?
    public var hasMore: Bool
    public var truncatedHead: Bool
    /// Present only on answers to a read that carried a cursor.
    public var reset: Bool
    /// One oversized row was skipped on purpose — render a "content omitted" seam.
    public var budgetDropped: Bool
    /// `snapshot` | `delta` | `older`.
    public var mode: String?
    public var chat: ChatInfo?

    public init(available: Bool = true, events: [TurnEvent] = [], cursor: String? = nil, hasMore: Bool = false,
                reset: Bool = false, mode: String? = nil) {
        self.available = available; self.events = events; self.cursor = cursor; self.hasMore = hasMore
        self.reset = reset; self.mode = mode
        reason = nil; truncatedHead = false; budgetDropped = false; chat = nil
    }

    public init?(json o: JSONObject) {
        available = o.bool("available") ?? false
        reason = o.str("reason")
        events = o.list("events") { TurnEvent(json: $0) } ?? []
        cursor = o.text("cursor")
        hasMore = o.bool("hasMore") ?? false
        truncatedHead = o.bool("truncatedHead") ?? false
        reset = o.bool("reset") ?? false
        budgetDropped = o.bool("budgetDropped") ?? false
        mode = o.str("mode")
        chat = o.obj("chat").flatMap { ChatInfo(json: $0) }
    }
}

/// A session's conversation as read so far: the rows, the forward cursor (for deltas) and the
/// back cursor (for older pages).
public struct TurnLog: Hashable, Sendable {
    public var events: [TurnEvent] = []
    /// Send with `dir=forward` (or no dir) to get what is new.
    public var cursor: String?
    /// Send with `dir=back` to get the page before the oldest row; nil = nothing older.
    public var olderCursor: String?
    public var hasOlder = false

    public init() {}

    /// Merge one page into the log (contract: snapshot / delta / older, `reset` → replace).
    public mutating func merge(_ p: TurnsPage) {
        let mode = p.reset ? "snapshot" : (p.mode ?? "snapshot")
        switch mode {
        case "older":
            let have = Set(events.map(\.id))
            events = p.events.filter { !have.contains($0.id) } + events
            olderCursor = p.cursor
            hasOlder = p.hasMore
        case "delta":
            for e in p.events {
                if let i = events.firstIndex(where: { $0.id == e.id }) { events[i] = e } else { events.append(e) }
            }
            if let c = p.cursor { cursor = c }
        default:   // snapshot (and unknown modes)
            events = p.events
            cursor = p.cursor
            olderCursor = p.cursor
            hasOlder = p.hasMore || p.truncatedHead
        }
    }
}
