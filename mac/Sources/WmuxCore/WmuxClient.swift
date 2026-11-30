import Foundation

/// Client for one wmux daemon. Stateless apart from the fleet cursor; cheap to create.
/// Every async call throws `WmuxAPIError` for a non-2xx answer (401/403 included), `URLError`
/// for network errors and `WmuxClientError.unexpectedResponse` for an unreadable 2xx body.
///
/// Streams authenticate with `Authorization: Bearer` on the stream request itself (the daemon
/// accepts it on `/api/stream` and `/api/events`); the ticket flow is not used.
public final class WmuxClient: @unchecked Sendable {
    public let endpoint: ServerEndpoint
    public let session: URLSession
    public let caps: [String]
    private let base: URL
    private let lock = NSLock()
    private var _eventsCursor: String?

    /// - Parameter endpoint: its base URL is normalised (path / query / trailing slash dropped).
    public init(endpoint: ServerEndpoint, session: URLSession = WmuxHTTP.shared, caps: [String] = ClientCaps.default) {
        var ep = endpoint
        if let n = normalizeBaseURL(endpoint.baseURL.absoluteString) { ep.baseURL = n }
        self.endpoint = ep
        self.base = ep.baseURL
        self.session = session
        self.caps = caps
    }

    /// Last `/api/events` cursor (`<epoch>:<n>`) seen by `events`; persist it to resume after a cold start.
    public var eventsCursor: String? {
        get { lock.lock(); defer { lock.unlock() }; return _eventsCursor }
        set { lock.lock(); _eventsCursor = newValue; lock.unlock() }
    }

    // MARK: pairing / config

    /// `GET /api/pair?code=` — the only unauthenticated call. The code is upper-cased and stripped
    /// of anything but letters/digits. 403 `{error: invalid code, attemptsLeft}` / `expired` /
    /// `too many attempts` / `insecure-transport` (show `detail` verbatim).
    public func pair(code: String) async throws -> PairResult {
        let clean = String(code.uppercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) && $0.isASCII }.map(Character.init))
        var req = URLRequest(url: url(["api", "pair"], query: [("code", clean)]))
        req.httpMethod = "GET"
        return try decode(PairResult.self, try await send(req))
    }

    /// `GET /api/config`. Check `updateRequired` first.
    public func config() async throws -> ServerConfig {
        try decode(ServerConfig.self, try await send(get(["api", "config"])))
    }

    // MARK: panes

    /// `GET /api/sessions`.
    public func sessions() async throws -> [SessionRow] {
        let o = try parseObject(try await send(get(["api", "sessions"])))
        return o.list("sessions") { SessionRow(json: $0) } ?? []
    }

    /// `GET /api/workspaces` — workspaces with the desktop sidebar's order, names and layout.
    /// Throws `WmuxAPIError` (404 on a daemon that predates the route).
    public func workspaces() async throws -> WorkspacesReply {
        try decode(WorkspacesReply.self, try await send(get(["api", "workspaces"])))
    }

    /// `POST /api/input?session=<id>` with raw bytes. 403 without `--allow-input`; 409
    /// `terminal-prompt-active` while an answerable dialog is up (answer via approvals).
    /// - Parameter launch: only for typing a launch line (resume command); `human` when a person tapped it.
    public func sendInput(sessionId: String, bytes: Data, launch: String? = nil) async throws {
        var q = [("session", sessionId)]
        if let l = launch { q.append(("launch", l)) }
        var req = authed(url(["api", "input"], query: q))
        req.httpMethod = "POST"
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.httpBody = bytes
        _ = try await send(req)
    }

    /// `POST /api/sessions/<id>/resize`. Drive from settled layout only (≥250 ms apart).
    /// Never throws for the contract's 400/404/409/429 answers; 401/403/5xx and network errors
    /// come back as `.failed(message)` (use `resizeThrowing` to get them as errors).
    public func resize(sessionId: String, cols: Int, rows: Int) async -> ResizeResult {
        do {
            return try await resizeThrowing(sessionId: sessionId, cols: cols, rows: rows)
        } catch let e as WmuxAPIError {
            return .failed(e.detail ?? e.message)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// `resize` that throws for 401/403/5xx and network errors, like the Kotlin client.
    public func resizeThrowing(sessionId: String, cols: Int, rows: Int) async throws -> ResizeResult {
        var req = authed(url(["api", "sessions", sessionId, "resize"]))
        req.httpMethod = "POST"
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data("{\"cols\":\(cols),\"rows\":\(rows)}".utf8)
        let (status, data) = try await execute(req)
        if (200..<300).contains(status) {
            let o = JSONValue.parse(data)?.objectValue
            return .ok(cols: o?.int("cols") ?? cols, rows: o?.int("rows") ?? rows)
        }
        let e = WmuxAPIError.from(status: status, data: data)
        switch status {
        case 409 where e.error == "desk-owns-size": return .deskOwns(cols: e.cols ?? cols, rows: e.rows ?? rows)
        case 429 where e.error == "resize-too-often": return .tooOften(cols: e.cols, rows: e.rows, retryAfterMs: e.retryAfterMs ?? 250)
        case 404: return .unsupported
        case 400, 409: return .failed(e.detail ?? e.error)
        default: throw e
        }
    }

    /// `POST /api/sessions` → the new row. 403 without `--allow-input`; 400 `invalid-workspace-id`
    /// / `unknown-workspace-id`; 409 refused (show `detail`). Omit `cwd` for the home directory.
    public func createSession(workspaceId: String? = nil, cwd: String? = nil) async throws -> SessionRow {
        var body: JSONObject = [:]
        if let w = workspaceId { body["workspaceId"] = .string(w) }
        if let c = cwd { body["cwd"] = .string(c) }
        var req = authed(url(["api", "sessions"]))
        req.httpMethod = "POST"
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data(JSONValue.object(body).jsonString.utf8)
        return try decode(SessionRow.self, try await send(req))
    }

    /// `DELETE /api/sessions/<id>`. A 404 (already gone) counts as success.
    public func closeSession(_ sessionId: String) async throws {
        var req = authed(url(["api", "sessions", sessionId]))
        req.httpMethod = "DELETE"
        let (status, data) = try await execute(req)
        if (200..<300).contains(status) || status == 404 { return }
        throw WmuxAPIError.from(status: status, data: data)
    }

    // MARK: turn view (contract §5)

    /// `GET /api/sessions/<id>/turns` — read-only conversation view (needs `allowTranscript`).
    /// `available: false` returns normally; 403 `transcript-disabled:` throws
    /// (`WmuxAPIError.isTranscriptDisabled`).
    /// - Parameter dir: `forward` (default: what was appended after `cursor`) or `back` (older page).
    public func turns(sessionId: String, cursor: String? = nil, dir: String? = nil) async throws -> TurnsPage {
        var q: [(String, String)] = []
        if let cursor { q.append(("cursor", cursor)) }
        if let dir { q.append(("dir", dir)) }
        return try decode(TurnsPage.self, try await send(get(["api", "sessions", sessionId, "turns"], query: q, withCaps: true)))
    }

    // MARK: approvals (contract §6)

    /// `GET /api/approvals` — pending + recently resolved. Fetch on connect and on every approval event.
    public func approvalList() async throws -> ApprovalList {
        try decode(ApprovalList.self, try await send(get(["api", "approvals"], withCaps: true)))
    }

    /// Pending approvals only.
    public func approvals() async throws -> [Approval] { try await approvalList().pending }

    /// Approve. With `choice` (one of `answerableChoices`) that exact option is pressed; for a
    /// `terminal_prompt` the matching decision and `promptFingerprint` are sent automatically (a
    /// `No…` choice becomes a deny). Without a choice: a `terminal_prompt` presses its `Yes`
    /// choice; other kinds send a bare approve.
    public func approve(_ approval: Approval, choice: ApprovalChoice? = nil) async throws -> ApprovalResponse {
        if approval.isTerminalPrompt {
            guard let c = choice ?? approval.answerableChoices.first(where: { approval.decisionFor($0) == .approve }) else {
                throw WmuxClientError.invalidRequest("terminal_prompt \(approval.id) has no answerable Yes choice")
            }
            return try await resolveApproval(approval.id, decision: approval.decisionFor(c), choiceKey: c.key,
                                             promptFingerprint: approval.promptFingerprint)
        }
        return try await resolveApproval(approval.id, decision: .approve, choiceKey: choice?.key, promptFingerprint: nil)
    }

    /// Deny. A `terminal_prompt` with a `No` choice presses it; one without is declined with one
    /// Esc via `declineApproval`. Other kinds send `deny` (Esc).
    public func deny(_ approval: Approval) async throws -> ApprovalResponse {
        if approval.isTerminalPrompt {
            if let no = approval.answerableChoices.first(where: { approval.decisionFor($0) == .deny }),
               let fp = approval.promptFingerprint {
                return try await resolveApproval(approval.id, decision: .deny, choiceKey: no.key, promptFingerprint: fp)
            }
            return try await declineApproval(id: approval.id, fingerprint: approval.promptFingerprint)
        }
        return try await resolveApproval(approval.id, decision: .deny, choiceKey: nil, promptFingerprint: nil)
    }

    /// Raw `POST /api/approvals/<id>` `{decision, choiceKey?, promptFingerprint?}`.
    public func resolveApproval(_ approvalId: String, decision: Decision, choiceKey: String? = nil,
                                promptFingerprint: String? = nil) async throws -> ApprovalResponse {
        var body: JSONObject = ["decision": .string(decision.rawValue)]
        if let k = choiceKey { body["choiceKey"] = .string(k) }
        if let f = promptFingerprint { body["promptFingerprint"] = .string(f) }
        return try await postApproval(["api", "approvals", approvalId], body: Data(JSONValue.object(body).jsonString.utf8))
    }

    /// `POST /api/approvals/<id>/decline` — one Esc into a `terminal_prompt`. 409 `prompt-unverified`
    /// when the daemon cannot prove the dialog.
    public func declineApproval(id: String, fingerprint: String?) async throws -> ApprovalResponse {
        var body: JSONObject = [:]
        if let f = fingerprint { body["promptFingerprint"] = .string(f) }
        return try await postApproval(["api", "approvals", id, "decline"], body: Data(JSONValue.object(body).jsonString.utf8))
    }

    /// `GET /api/approvals/<id>/detail` — full command / plan text when `hasDetail`.
    public func approvalDetail(_ approvalId: String) async throws -> ApprovalDetail {
        try decode(ApprovalDetail.self, try await send(get(["api", "approvals", approvalId, "detail"], withCaps: true)))
    }

    /// `POST /api/approvals/<id>/answer` — answer a decision form (v2).
    /// - questions form: `answers` covering every question, `action` nil or `submit`; Cancel = `deny`.
    /// - plan form: `action = "approve-manual"`, or `action = "feedback"` with optional `text`.
    /// - permission form: `action = "approve"` / `"deny"`.
    /// Check free text with `DecisionText.problem` first. Keep `clientAnswerId` to retry idempotently.
    public func answerForm(_ approval: Approval, action: String? = nil, answers: [QuestionAnswer]? = nil,
                           text: String? = nil, clientAnswerId: String = UUID().uuidString) async throws -> ApprovalResponse {
        guard let fp = approval.formFingerprint else {
            throw WmuxClientError.invalidRequest("approval \(approval.id) has no form")
        }
        guard action != nil || !(answers ?? []).isEmpty else {
            throw WmuxClientError.invalidRequest("need an action or answers")
        }
        struct Body: Encodable {
            let formFingerprint: String
            let clientAnswerId: String
            let action: String?
            let answers: [QuestionAnswer]?
            let text: String?
        }
        let enc = JSONEncoder()
        enc.outputFormatting = [.withoutEscapingSlashes]
        let data = try enc.encode(Body(formFingerprint: fp, clientAnswerId: clientAnswerId, action: action, answers: answers, text: text))
        return try await postApproval(["api", "approvals", approval.id, "answer"], body: data)
    }

    /// `GET /api/approvals/<id>/answer/<clientAnswerId>` — this device's answer receipt.
    public func answerReceipt(approvalId: String, clientAnswerId: String) async throws -> AnswerReceipt {
        try decode(AnswerReceipt.self, try await send(get(["api", "approvals", approvalId, "answer", clientAnswerId], withCaps: true)))
    }

    // MARK: attention backlog

    /// `GET /api/events?since=` as JSON (not SSE): the retained window after `since`.
    public func eventsBacklog(since: String? = nil) async throws -> EventsBacklog {
        let o = try parseObject(try await send(get(["api", "events"], query: since.map { [("since", $0)] } ?? [], withCaps: true)))
        let events = (o.arr("events") ?? []).compactMap { el -> FleetEvent? in
            guard let e = el.objectValue else { return nil }
            return EventParsers.fleet(kind: e.str("kind") ?? "unknown", object: e)
        }
        return EventsBacklog(epoch: o.str("epoch"), headId: o.long("headId"), reset: o.bool("reset") ?? false, events: events)
    }

    // MARK: streams

    /// Live pane stream (`GET /api/stream?session=`). Each call opens its own connection; stop
    /// iterating (or cancel the consuming task) to close it. Yields `.connection` states, then
    /// meta → snapshot → data… (meta+snapshot again after every reconnect: reset the terminal on
    /// snapshot). Reconnects with backoff (0.5 s … 10 s) on network loss, 5xx, 429 and clean server
    /// close. Finishes after `.exit` (then `.connection(.closed, "exited")`), on 404 / 403 / 400
    /// (`.closed`) and on 401 (`.unauthorized` — re-pair).
    public func paneStream(sessionId: String) -> AsyncStream<PaneEvent> {
        AsyncStream(PaneEvent.self, bufferingPolicy: .unbounded) { cont in
            let task = Task { [self] in
                await self.runPaneStream(sessionId, cont)
                cont.finish()
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }

    private func runPaneStream(_ sessionId: String, _ cont: AsyncStream<PaneEvent>.Continuation) async {
        var attempt = 0
        cont.yield(.connection(.connecting, nil))
        while !Task.isCancelled {
            let req = streamRequest(url(["api", "stream"], query: [("session", sessionId)]), lastEventId: nil, withCaps: false)
            var exited = false
            var terminal: (ConnState, String?)?
            var why = "network error"
            await sseConnect(session, req) { sig in
                switch sig {
                case .open:
                    attempt = 0
                    cont.yield(.connection(.open, nil))
                case .frame(let ev):
                    if let pe = EventParsers.pane(ev) {
                        cont.yield(pe)
                        if case .exit = pe { exited = true; return false }
                    }
                case .httpError(let e):
                    switch e.status {
                    case 401: terminal = (.unauthorized, e.reason ?? e.error)
                    case 404: terminal = (.closed, e.error ?? "session not found")
                    case 400, 403: terminal = (.closed, e.error)
                    default: why = e.error ?? "HTTP \(e.status)"
                    }
                case .ended: why = "stream closed"
                case .failed(let err): why = err.localizedDescription
                }
                return true
            }
            if Task.isCancelled { return }
            if exited { cont.yield(.connection(.closed, "exited")); return }
            if let t = terminal { cont.yield(.connection(t.0, t.1)); return }
            cont.yield(.connection(.reconnecting, why))
            let delay = backoffMs(attempt: attempt)
            attempt += 1
            try? await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000)
        }
    }

    /// Fleet attention stream (`GET /api/events`, `Accept: text/event-stream`). Tracks the
    /// `<epoch>:<n>` cursor (`eventsCursor`) and resumes with `Last-Event-ID` on every reconnect.
    /// On `.reset` drop local state and re-fetch. On every `.connection(.open, _)` re-fetch
    /// approvals and config. Finishes only on 401 (`.unauthorized`) / 403 (`.closed`) or when the
    /// consumer stops iterating.
    /// - Parameter since: cursor persisted from an earlier run (cold start); nil keeps `eventsCursor`.
    public func events(since: String? = nil) -> AsyncStream<FleetEvent> {
        if let s = since { eventsCursor = s }
        return AsyncStream(FleetEvent.self, bufferingPolicy: .unbounded) { cont in
            let task = Task { [self] in
                await self.runEvents(cont)
                cont.finish()
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }

    private func runEvents(_ cont: AsyncStream<FleetEvent>.Continuation) async {
        var attempt = 0
        cont.yield(.connection(.connecting, nil))
        while !Task.isCancelled {
            let req = streamRequest(url(["api", "events"]), lastEventId: eventsCursor, withCaps: true)
            var terminal: (ConnState, String?)?
            var why = "network error"
            await sseConnect(session, req) { sig in
                switch sig {
                case .open:
                    attempt = 0
                    cont.yield(.connection(.open, nil))
                case .frame(let ev):
                    let fe = EventParsers.fleet(ev)
                    if case .reset(let epoch, let head) = fe, !epoch.isEmpty { self.eventsCursor = "\(epoch):\(head)" }
                    if ev.hasOwnId, let id = ev.id, !id.isEmpty { self.eventsCursor = id }
                    cont.yield(fe)
                case .httpError(let e):
                    switch e.status {
                    case 401: terminal = (.unauthorized, e.reason ?? e.error)
                    case 403: terminal = (.closed, e.error)
                    default: why = e.error ?? "HTTP \(e.status)"
                    }
                case .ended: why = "stream closed"
                case .failed(let err): why = err.localizedDescription
                }
                return true
            }
            if Task.isCancelled { return }
            if let t = terminal { cont.yield(.connection(t.0, t.1)); return }
            cont.yield(.connection(.reconnecting, why))
            let delay = backoffMs(attempt: attempt)
            attempt += 1
            try? await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000)
        }
    }

    // MARK: plumbing

    private func streamRequest(_ u: URL, lastEventId: String?, withCaps: Bool) -> URLRequest {
        var req = authed(u, withCaps: withCaps)
        req.httpMethod = "GET"
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        if let id = lastEventId { req.setValue(id, forHTTPHeaderField: "Last-Event-ID") }
        req.timeoutInterval = 90
        return req
    }

    /// Characters left unescaped in a path segment or query component (RFC 3986 unreserved).
    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    static func escape(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: unreserved) ?? s
    }

    func url(_ segments: [String], query: [(String, String)] = []) -> URL {
        var s = base.absoluteString
        while s.hasSuffix("/") { s.removeLast() }
        for seg in segments { s += "/" + Self.escape(seg) }
        if !query.isEmpty {
            s += "?" + query.map { Self.escape($0.0) + "=" + Self.escape($0.1) }.joined(separator: "&")
        }
        return URL(string: s) ?? base
    }

    private func authed(_ u: URL, withCaps: Bool = false) -> URLRequest {
        var req = URLRequest(url: u)
        if let t = endpoint.token { req.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization") }
        if withCaps && !caps.isEmpty { req.setValue(caps.joined(separator: ", "), forHTTPHeaderField: clientCapsHeader) }
        return req
    }

    private func get(_ segments: [String], query: [(String, String)] = [], withCaps: Bool = false) -> URLRequest {
        var req = authed(url(segments, query: query), withCaps: withCaps)
        req.httpMethod = "GET"
        return req
    }

    private func postApproval(_ segments: [String], body: Data) async throws -> ApprovalResponse {
        var req = authed(url(segments), withCaps: true)
        req.httpMethod = "POST"
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = body
        let (status, data) = try await execute(req)
        guard (200..<300).contains(status) else { throw WmuxAPIError.from(status: status, data: data) }
        var r = JSONValue.parse(data)?.objectValue.flatMap { ApprovalResponse(json: $0) } ?? ApprovalResponse()
        r.httpStatus = status
        return r
    }

    /// Execute; return the body on 2xx, throw `WmuxAPIError` otherwise.
    private func send(_ req: URLRequest) async throws -> Data {
        let (status, data) = try await execute(req)
        guard (200..<300).contains(status) else { throw WmuxAPIError.from(status: status, data: data) }
        return data
    }

    private func execute(_ req: URLRequest) async throws -> (Int, Data) {
        var r = req
        if r.timeoutInterval > 30 { r.timeoutInterval = 30 }
        let (data, resp) = try await session.data(for: r)
        return ((resp as? HTTPURLResponse)?.statusCode ?? 0, data)
    }

    private func decode<T: JSONObjectDecodable>(_ t: T.Type, _ data: Data) throws -> T {
        guard let v = T.decode(data) else {
            throw WmuxClientError.unexpectedResponse("\(T.self): " + String(String(decoding: data.prefix(200), as: UTF8.self)))
        }
        return v
    }

    private func parseObject(_ data: Data) throws -> JSONObject {
        guard let o = JSONValue.parse(data)?.objectValue else {
            throw WmuxClientError.unexpectedResponse(String(String(decoding: data.prefix(200), as: UTF8.self)))
        }
        return o
    }
}
