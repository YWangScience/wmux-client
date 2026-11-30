import Foundation

/// A non-2xx answer from the daemon. Every refusal in the contract is `{error, …}`; the commonly
/// used extra keys are typed properties, everything else is in `json`.
///
/// 401 and 403 ALWAYS surface as this error — never as a silent success (contract §5).
public struct WmuxAPIError: Error, LocalizedError, Equatable, Sendable {
    /// HTTP status code.
    public let status: Int
    /// The `error` tag (`unauthorized`, `desk-owns-size`, `read-only: …`, …).
    public let error: String?
    /// The `reason` tag (`revoked` / `unknown` on 401; 501 reasons on approvals).
    public let reason: String?
    /// The raw response body (may be nil / non-JSON for proxies).
    public let body: String?
    /// Parsed JSON body, or nil when the body was not a JSON object.
    public let json: JSONObject?

    public init(status: Int, error: String?, reason: String?, body: String?) {
        self.status = status
        self.error = error
        self.reason = reason
        self.body = body
        self.json = Self.parseObject(body)
    }

    /// Build from a status and a raw body, pulling `error` and `reason` out of a JSON object body.
    public static func from(status: Int, body: String?) -> WmuxAPIError {
        let o = parseObject(body)
        return WmuxAPIError(status: status, error: o?.text("error"), reason: o?.text("reason"), body: body)
    }

    public static func from(status: Int, data: Data?) -> WmuxAPIError {
        from(status: status, body: data.map { String(decoding: $0, as: UTF8.self) })
    }

    static func parseObject(_ body: String?) -> JSONObject? {
        guard let b = body, !b.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return JSONValue.parse(b)?.objectValue
    }

    /// Operator-facing prose (`detail`) — show verbatim (e.g. insecure-transport, resize-failed).
    public var detail: String? { json?.str("detail") }
    /// Pairing: guesses left on a wrong code.
    public var attemptsLeft: Int? { json?.int("attemptsLeft") }
    public var cols: Int? { json?.int("cols") }
    public var rows: Int? { json?.int("rows") }
    public var retryAfterMs: Int? { json?.int("retryAfterMs") }
    public var owner: String? { json?.str("owner") }
    /// Approvals: `none` | `partial` | `uncertain` — what the refused call did to the pane.
    public var effect: String? { json?.str("effect") }
    /// Approvals 409 already-resolved: who won (`operator`, `device <name> (<id>)`).
    public var resolvedBy: String? { json?.str("resolvedBy") }
    /// Approvals 410: the record's final state, when given.
    public var state: String? { json?.str("state") }
    /// Approvals v2 partial answers: how far the stepwise answer got.
    public var step: DecisionStep? { json?.obj("step").flatMap { DecisionStep(json: $0) } }

    /// 401: re-pair. `reason` is `revoked` (operator removed this device) or `unknown`.
    public var isUnauthorized: Bool { status == 401 }
    public var isRevoked: Bool { status == 401 && reason == "revoked" }
    /// 403 `read-only: …` — this device has no input grant (match by prefix; prose may change).
    public var isReadOnly: Bool { status == 403 && (error?.hasPrefix("read-only") ?? false) }
    /// 403 `transcript-disabled: …` — server lacks `--allow-transcript`.
    public var isTranscriptDisabled: Bool { status == 403 && (error?.hasPrefix("transcript-disabled") ?? false) }

    /// `HTTP 403: invalid code (reason)` / `HTTP 502: <body excerpt>`.
    public var message: String {
        var s = "HTTP \(status)"
        if let e = error { s += ": \(e)" }
        if let r = reason { s += " (\(r))" }
        if error == nil, let b = body, !b.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            s += ": " + String(b.prefix(200))
        }
        return s
    }

    public var errorDescription: String? { message }

    public static func == (a: WmuxAPIError, b: WmuxAPIError) -> Bool {
        a.status == b.status && a.error == b.error && a.reason == b.reason && a.body == b.body
    }
}
