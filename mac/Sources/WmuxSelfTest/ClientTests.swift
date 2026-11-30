import Foundation
import WmuxCore

/// Port of WmuxClientTest against a scripted HTTP server.
func testClientMock() async {
    T.begin("client (mock server)")
    let server = MockServer()
    defer { server.shutdown() }
    let token = "dev1.secret"
    func client() -> WmuxClient {
        WmuxClient(endpoint: ServerEndpoint(baseURL: server.baseURL.appendingPathComponent("pair"), token: token))
    }

    await T.run("pair") {
        server.enqueue(.json(200, #"{"deviceId":"d","deviceSecret":"s","token":"d.s"}"#))
        T.eq(try await client().pair(code: " abcd-2345 ").token, "d.s")
        let r = server.take()
        T.eq(r?.path, "/api/pair?code=ABCD2345")
        T.eq(r?.header("Authorization"), nil, "pair sends no auth")
    }
    server.enqueue(.json(403, #"{"error":"invalid code","attemptsLeft":2}"#))
    await T.expectThrow("pair error", { try await client().pair(code: "XXXXXXXX") }) {
        ($0 as? WmuxAPIError).map { $0.status == 403 && $0.attemptsLeft == 2 } ?? false
    }
    _ = server.take()

    server.enqueue(.json(401, #"{"error":"unauthorized","reason":"revoked"}"#))
    await T.expectThrow("401", { try await client().sessions() }) { ($0 as? WmuxAPIError)?.isRevoked ?? false }
    let r401 = server.take()
    T.eq(r401?.header("Authorization"), "Bearer \(token)"); T.eq(r401?.path, "/api/sessions")

    await T.run("config keeps raw") {
        server.enqueue(.json(200, #"{"allowInput":true,"protocolVersion":1,"minProtocolVersion":1,"fleetSidebar":true}"#))
        let c = try await client().config()
        T.check(c.allowInput); T.check(c.raw["fleetSidebar"] != nil)
        _ = server.take()
    }
    server.enqueue(.json(200, "<html>proxy</html>"))
    await T.expectThrow("non-JSON 2xx", { try await client().config() }) { ($0 as? WmuxClientError).map { if case .unexpectedResponse = $0 { return true }; return false } ?? false }
    _ = server.take()

    await T.run("sendInput") {
        server.enqueue(MockServer.Response(status: 204, body: ""))
        try await client().sendInput(sessionId: "pty/1", bytes: Data([0x1b, 0x5b, 0x41]))
        let r = server.take()
        T.eq(r?.method, "POST"); T.eq(r?.path, "/api/input?session=pty%2F1")
        T.check(r?.header("Content-Type")?.hasPrefix("application/octet-stream") == true, "octet-stream")
        T.eq(r?.body, Data([0x1b, 0x5b, 0x41]))
    }
    server.enqueue(.json(409, #"{"error":"terminal-prompt-active","effect":"none"}"#))
    await T.expectThrow("input conflict", { try await client().sendInput(sessionId: "s", bytes: Data("1".utf8)) }) {
        ($0 as? WmuxAPIError)?.error == "terminal-prompt-active"
    }
    _ = server.take()

    do {
        let c = client()
        server.enqueue(.json(200, #"{"cols":100,"rows":40,"owner":"caller"}"#))
        T.eq(await c.resize(sessionId: "s", cols: 101, rows: 41), .ok(cols: 100, rows: 40))
        let rb = server.take()
        T.eq(rb.flatMap { JSONValue.parse($0.body) }, JSONValue.parse(#"{"cols":101,"rows":41}"#))
        T.eq(rb?.path, "/api/sessions/s/resize")
        server.enqueue(.json(409, #"{"error":"desk-owns-size","cols":151,"rows":47,"owner":"desk"}"#))
        T.eq(await c.resize(sessionId: "s", cols: 80, rows: 24), .deskOwns(cols: 151, rows: 47)); _ = server.take()
        server.enqueue(.json(429, #"{"error":"resize-too-often","cols":151,"rows":47,"retryAfterMs":120}"#))
        T.eq(await c.resize(sessionId: "s", cols: 80, rows: 24), .tooOften(cols: 151, rows: 47, retryAfterMs: 120)); _ = server.take()
        server.enqueue(.json(404, #"{"error":"not found"}"#))
        T.eq(await c.resize(sessionId: "s", cols: 80, rows: 24), .unsupported); _ = server.take()
        server.enqueue(.json(409, #"{"error":"resize-failed","detail":"still recovering"}"#))
        T.eq(await c.resize(sessionId: "s", cols: 80, rows: 24), .failed("still recovering")); _ = server.take()
        server.enqueue(.json(401, #"{"error":"unauthorized","reason":"unknown"}"#))
        await T.expectThrow("resize 401 (throwing)", { try await c.resizeThrowing(sessionId: "s", cols: 80, rows: 24) }) { ($0 as? WmuxAPIError)?.status == 401 }
        _ = server.take()
    }

    await T.run("create/close session") {
        let c = client()
        server.enqueue(.json(201, #"{"id":"new","cols":80,"rows":24,"state":"detached","agent":null}"#))
        T.eq(try await c.createSession(cwd: "/tmp").id, "new")
        T.eq(server.take()?.bodyText, #"{"cwd":"/tmp"}"#)
        server.enqueue(.json(404, #"{"error":"session not found"}"#))
        try await c.closeSession("gone")
        T.eq(server.take()?.method, "DELETE")
    }

    let tp = Approval.decode(#"{"id":"apr_1","sessionId":"s","kind":"terminal_prompt","state":"pending","createdAt":1,"choices":[{"key":"1","label":"Yes"},{"key":"2","label":"No"}],"promptFingerprint":"0123456789abcdef0123456789abcdef"}"#)!
    await T.run("approve terminal prompt") {
        server.enqueue(.json(200, #"{"state":"pending","pressedAt":5,"durable":true}"#))
        T.eq(try await client().approve(tp).pressedAt, 5)
        let r = server.take()
        T.eq(r?.path, "/api/approvals/apr_1")
        T.eq(r.flatMap { JSONValue.parse($0.body) }, JSONValue.parse(#"{"decision":"approve","choiceKey":"1","promptFingerprint":"0123456789abcdef0123456789abcdef"}"#))
        T.check(r?.header(clientCapsHeader)?.contains("terminal-prompt-answer") == true, "caps header on approvals")
        server.enqueue(.json(200, #"{"state":"pending","pressedAt":6,"durable":true}"#))
        _ = try await client().deny(tp)
        T.eq(server.take().flatMap { JSONValue.parse($0.body) }, JSONValue.parse(#"{"decision":"deny","choiceKey":"2","promptFingerprint":"0123456789abcdef0123456789abcdef"}"#))
    }
    await T.run("deny without No declines") {
        let a = Approval.decode(#"{"id":"apr_2","kind":"terminal_prompt","state":"pending","createdAt":1,"choices":[{"key":"1","label":"Yes"}],"promptFingerprint":"0123456789abcdef0123456789abcdef"}"#)!
        server.enqueue(.json(200, #"{"state":"pending","pressedAt":7,"via":"escape","durable":true}"#))
        T.eq(try await client().deny(a).via, "escape")
        let r = server.take()
        T.eq(r?.path, "/api/approvals/apr_2/decline")
        T.eq(r?.bodyText, #"{"promptFingerprint":"0123456789abcdef0123456789abcdef"}"#)
    }
    await T.run("choice + form answer") {
        let a = Approval.decode(#"{"id":"q1","kind":"awaiting_input","state":"pending","createdAt":1,"question":"DB?","choices":[{"key":"1","label":"PG"},{"key":"2","label":"SQLite"}],"form":{"v":1,"kind":"questions","questions":[{"id":"q0","text":"DB?","options":[{"key":"1","label":"PG"}]}],"actions":[{"id":"submit"},{"id":"deny"}]},"formFingerprint":"ffffffffffffffffffffffffffffffff"}"#)!
        server.enqueue(.json(200, #"{"state":"resolved","durable":true}"#))
        _ = try await client().approve(a, choice: a.choices![1])
        T.eq(server.take().flatMap { JSONValue.parse($0.body) }, JSONValue.parse(#"{"decision":"approve","choiceKey":"2"}"#))
        server.enqueue(.json(202, #"{"state":"resolved","effect":"complete","durable":true}"#))
        let r = try await client().answerForm(a, answers: [QuestionAnswer(questionId: "q0", other: "MySQL")], clientAnswerId: "abcdefghij-0123456")
        T.eq(r.effect, "complete"); T.eq(r.httpStatus, 202)
        let req = server.take()
        T.eq(req?.path, "/api/approvals/q1/answer")
        T.eq(req.flatMap { JSONValue.parse($0.body) }, JSONValue.parse(#"{"formFingerprint":"ffffffffffffffffffffffffffffffff","clientAnswerId":"abcdefghij-0123456","answers":[{"questionId":"q0","keys":[],"other":"MySQL"}]}"#))
    }
    server.enqueue(.json(409, #"{"error":"already-resolved","resolvedBy":"operator"}"#))
    await T.expectThrow("approval refusal", { try await client().resolveApproval("x", decision: .approve) }) { e in
        guard let api = e as? WmuxAPIError else { return false }
        let f = ApprovalFailure(from: api)
        return !f.stillPending && f.refresh && f.message.contains("operator")
    }
    _ = server.take()
    await T.run("approval list sends caps") {
        server.enqueue(.json(200, #"{"pending":[{"id":"a","kind":"awaiting_permission","state":"pending"}],"recent":[]}"#))
        T.eq(try await client().approvalList().pending.first?.answerMode(nil), .approveDeny)
        T.check(server.take()?.header(clientCapsHeader)?.contains("decision-v2") == true, "caps on GET approvals")
    }

    // Pane stream: 500 → reconnect → paint → exit.
    do {
        server.enqueue(.json(500, #"{"error":"boom"}"#))
        server.enqueue(.sse(": ping\n\nevent: meta\ndata: {\"cols\":80,\"rows\":24,\"truncated\":false,\"omittedBytes\":0}\n\nevent: snapshot\ndata: aGk=\n\nevent: data\ndata: IQ==\n\nevent: exit\ndata: 1\n\n"))
        let evs = await collect(client().paneStream(sessionId: "s1"), seconds: 10)
        let states = evs.compactMap { e -> ConnState? in if case .connection(let s, _) = e { return s }; return nil }
        T.eq(states, [.connecting, .reconnecting, .open, .closed], "pane stream states")
        let content = evs.filter { if case .connection = $0 { return false }; return true }
        T.eq(content.count, 4)
        if content.count == 4 {
            if case .meta = content[0] {} else { T.check(false, "meta first") }
            T.eq(content[1], .snapshot(Data("hi".utf8))); T.eq(content[2], .data(Data("!".utf8))); T.eq(content[3], .exit)
        }
        _ = server.take()
        let r = server.take()
        T.eq(r?.path, "/api/stream?session=s1"); T.eq(r?.header("Authorization"), "Bearer \(token)")
        T.eq(r?.header("Accept"), "text/event-stream")
    }
    // Stopping early closes promptly even while the server trickles.
    do {
        let frame = "event: meta\ndata: {\"cols\":80,\"rows\":24}\n\n"
        server.enqueue(MockServer.Response(status: 200, body: frame + "event: data\ndata: IQ==\n\n", contentType: "text/event-stream",
                                           throttleAfter: frame.utf8.count, delay: 2))
        let t0 = Date()
        let evs = await collect(client().paneStream(sessionId: "s"), max: 3, seconds: 5)
        if evs.count == 3, case .meta = evs[2] {} else { T.check(false, "third event is meta: \(evs)") }
        T.check(Date().timeIntervalSince(t0) < 1.5, "early stop is prompt")
        _ = server.take()
    }
    do {
        server.enqueue(.json(404, #"{"error":"session not found"}"#))
        let evs = await collect(client().paneStream(sessionId: "nope"), seconds: 5)
        T.eq(evs.last, .connection(.closed, "session not found"))
        _ = server.take()
        server.enqueue(.json(401, #"{"error":"unauthorized","reason":"revoked"}"#))
        T.eq(await collect(client().paneStream(sessionId: "x"), seconds: 5).last, .connection(.unauthorized, "revoked"))
        _ = server.take()
    }

    // Fleet events: cursor tracking + Last-Event-ID resume.
    do {
        server.enqueue(.sse(": open\n\nid: ep:1\nevent: approval\ndata: {\"approvalId\":\"a\",\"phase\":\"create\",\"state\":\"pending\"}\n\nevent: agent.liveness\ndata: {\"sessionId\":\"s\",\"state\":\"idle\",\"at\":1}\n\nid: ep:2\nevent: notify\ndata: {\"sessionId\":\"s\",\"title\":\"t\"}\n\n"))
        server.enqueue(.json(401, #"{"error":"unauthorized","reason":"revoked"}"#))
        let c = client()
        let evs = await collect(c.events(), seconds: 10)
        T.eq(evs.last, .connection(.unauthorized, "revoked"))
        T.check(evs.contains { if case .approval = $0 { return true }; return false }, "approval event")
        T.check(evs.contains { if case .liveness = $0 { return true }; return false }, "liveness event")
        T.eq(c.eventsCursor, "ep:2")
        let first = server.take()
        T.eq(first?.header("Accept"), "text/event-stream"); T.eq(first?.header("Last-Event-ID"), nil)
        T.check(first?.header(clientCapsHeader)?.contains("decision-v2") == true, "caps on events")
        T.eq(server.take()?.header("Last-Event-ID"), "ep:2")
    }
    do {
        server.enqueue(.sse("event: reset\ndata: {\"epoch\":\"new\",\"headId\":9}\n\nevent: gate.state\ndata: {\"gateEnabled\":true}\n\n"))
        server.enqueue(.json(401, #"{"error":"unauthorized","reason":"unknown"}"#))
        let evs = await collect(client().events(since: "old:3"), seconds: 10)
        T.check(evs.contains(.reset(epoch: "new", headId: 9)), "reset event")
        T.check(evs.contains(.gateState(true)), "gate event")
        T.eq(server.take()?.header("Last-Event-ID"), "old:3")
        T.eq(server.take()?.header("Last-Event-ID"), "new:9")
    }
    await T.run("events backlog") {
        server.enqueue(.json(200, #"{"epoch":"ep","headId":3,"reset":false,"events":[{"kind":"approval","approvalId":"a","phase":"create","id":3,"at":1,"tier":"act"},{"kind":"critical","sessionId":"s","action":"rm -rf","id":2}]}"#))
        let b = try await client().eventsBacklog(since: "ep:1")
        T.eq(b.events.count, 2)
        if case .approval = b.events[0] {} else { T.check(false, "backlog approval") }
        if case .critical = b.events[1] {} else { T.check(false, "backlog critical") }
        let r = server.take()
        T.eq(r?.path, "/api/events?since=ep%3A1")
        T.check(r?.header("Accept")?.contains("event-stream") != true, "backlog is JSON")
    }
}
