import Foundation
import WmuxCore

func obj(_ s: String) -> JSONObject { JSONValue.parse(s)!.objectValue! }

func testBaseURL() {
    T.begin("baseURL normalisation")
    func n(_ s: String) -> String? { try? normalizeBaseURLString(s) }
    T.eq(n("  mac.tail1234.ts.net  "), "https://mac.tail1234.ts.net")
    T.eq(n("http://100.64.0.2:7681/"), "http://100.64.0.2:7681")
    T.eq(n("https://mac.ts.net/pair?code=ABCD2345"), "https://mac.ts.net")
    T.eq(n("https://host///"), "https://host")
    T.eq(n("HTTPS://Mac.TS.net:8443/x#y"), "https://mac.ts.net:8443")
    T.eq(n("https://user:pw@host/"), "https://host")
    T.eq(n("   "), nil, "empty rejected")
    T.eq(n("ftp://host"), nil, "other scheme rejected")
    T.eq(normalizeBaseURL("mac.ts.net/pair")?.absoluteString, "https://mac.ts.net")
    T.eq(normalizeBaseURL("ftp://x"), nil)
}

func testJSONValue() {
    T.begin("JSONValue")
    let o = obj(#"{"b":true,"n":1,"f":1.5,"s":"x","q":"42","a":[1,"y"],"o":{"k":null}}"#)
    T.eq(o["b"], .bool(true))
    T.eq(o["n"], .number(1))
    T.eq(o["n"]?.boolValue, nil, "number is not a bool")
    T.eq(o["b"]?.int64Value, nil, "bool is not a number")
    T.eq(o["q"]?.intValue, 42, "numeric string reads as int")
    T.eq(o["f"]?.intValue, 1)
    T.eq(o["o"]?["k"], .null)
    T.eq(JSONValue.parse("not json"), nil)
    T.eq(JSONValue.object(["a": .number(3), "b": .string("x/y")]).jsonString, #"{"a":3,"b":"x/y"}"#)
}

func testSSE() {
    T.begin("SSE parser")
    do {
        let p = SSEParser()
        let evs = p.feed(": open\n\nid: e1:5\nevent: approval\ndata: {\"approvalId\":\"a\"}\n\n: ping\n\nevent: agent.liveness\ndata: {\"state\":\"idle\"}\n\n")
        T.eq(evs.count, 2)
        T.eq(evs[0].event, "approval")
        T.eq(evs[0].id, "e1:5")
        T.check(evs[0].hasOwnId, "first event has own id")
        T.eq(evs[1].event, "agent.liveness")
        T.eq(evs[1].id, "e1:5", "last-event-ID buffer persists")
        T.check(!evs[1].hasOwnId, "second event has no own id")
    }
    do {
        let p = SSEParser()
        T.check(p.feed("event: x\r\ndata: a\r").isEmpty, "no event yet (1)")
        T.check(p.feed("\ndata:b\r\n").isEmpty, "no event yet (2)")
        let evs = p.feed("\r\n")
        T.eq(evs.count, 1, "CRLF split across chunks")
        T.eq(evs.first?.event, "x")
        T.eq(evs.first?.data, "a\nb")
    }
    do {
        let p = SSEParser()
        T.eq(p.feedLine("event: nothing"), nil)
        T.eq(p.feedLine(""), nil, "empty data not dispatched")
        T.eq(p.feedLine("data: hi"), nil)
        let ev = p.feedLine("")
        T.eq(ev?.event, "message", "default type")
        T.eq(ev?.data, "hi")
    }
    do {
        let p = SSEParser()
        _ = p.feedLine("retry: 3000")
        T.eq(p.retryMs, 3000)
        // Lone CR terminators and a UTF-8 payload split mid-character.
        let bytes = Array("data: 中文\r\r".utf8)
        var evs = p.feedBytes(bytes[0..<8])
        evs += p.feedBytes(bytes[8...])
        T.eq(evs.map(\.data), ["中文"], "CR-only lines + split UTF-8")
        T.eq(p.feed("data:x\nid: bad\u{0}id\n\n").first?.id, nil, "id with NUL ignored")
    }
    T.check((0..<20).allSatisfy { a in let b = backoffMs(attempt: a); return b >= 250 && b <= 10_000 }, "backoff bounds")
}

func testEvents() {
    T.begin("event parsing")
    guard case .meta(let meta)? = EventParsers.pane(SSEEvent(event: "meta", data: #"{"cols":151,"rows":47,"truncated":true,"omittedBytes":12345,"inlineImages":true,"commandRunning":false}"#)) else {
        return T.check(false, "meta parsed")
    }
    T.eq(meta.cols, 151); T.eq(meta.rows, 47); T.check(meta.truncated); T.eq(meta.omittedBytes, 12345)
    T.eq(meta.commandRunning, false); T.eq(meta.resumeAgent, nil)
    T.check(meta.shouldDisarmMouse, "prompt → disarm"); T.check(!meta.resize)
    if case .meta(let r)? = EventParsers.pane(SSEEvent(event: "meta", data: #"{"cols":100,"rows":30,"resize":true}"#)) {
        T.check(r.resize, "resize meta"); T.check(!r.shouldDisarmMouse, "unknown commandRunning keeps mouse")
    } else { T.check(false, "resize meta parsed") }
    T.eq(EventParsers.pane(SSEEvent(event: "snapshot", data: "aGVsbG8=")), .snapshot(Data("hello".utf8)))
    T.eq(EventParsers.pane(SSEEvent(event: "data", data: "G1sxbQ")), .data(Data([0x1b, 0x5b, 0x31, 0x6d])), "base64 without padding")
    T.eq(EventParsers.pane(SSEEvent(event: "data", data: "aGVs\nbG8=")), .data(Data("hello".utf8)), "base64 with whitespace")
    T.eq(EventParsers.pane(SSEEvent(event: "exit", data: "1")), .exit)
    T.eq(EventParsers.pane(SSEEvent(event: "agent.liveness", data: #"{"sessionId":"s1","state":"awaiting_permission","agent":"claude","at":1700000000000}"#)),
         .liveness(state: "awaiting_permission", agent: "claude", at: 1_700_000_000_000))
    T.eq(EventParsers.pane(SSEEvent(event: "notify", data: "{}")), nil)
    if case .meta(let m)? = EventParsers.pane(SSEEvent(event: "meta", data: #"{"cols":80,"rows":24,"resumeAgent":"claude"}"#)) {
        T.check(m.shouldDisarmMouse, "dead resumed agent → disarm")
    }
    if case .meta(let m)? = EventParsers.pane(SSEEvent(event: "meta", data: #"{"cols":80,"rows":24,"resumeAgent":"claude","commandRunning":true}"#)) {
        T.check(!m.shouldDisarmMouse, "running command → keep mouse")
    }

    T.eq(EventParsers.fleet(kind: "reset", data: #"{"epoch":"9f1c","headId":42}"#), .reset(epoch: "9f1c", headId: 42))
    if case .approval(let a) = EventParsers.fleet(kind: "approval", data: #"{"sessionId":"s1","approvalId":"apr_1","phase":"create","state":"pending","agent":"claude","createdAt":1700,"risk":"critical","kind":"terminal_prompt","tier":"act","id":7,"epoch":"9f1c","future":{"x":1}}"#) {
        T.eq(a.approvalId, "apr_1"); T.eq(a.phase, "create"); T.eq(a.risk, "critical"); T.eq(a.kind, "terminal_prompt"); T.eq(a.id, 7)
    } else { T.check(false, "approval event") }
    if case .critical(let c) = EventParsers.fleet(kind: "critical", data: #"{"sessionId":"s2","action":"rm -rf","riskLevel":"critical","matchedLine":"rm -rf /tmp/x","id":8,"epoch":"9f1c"}"#) {
        T.eq(c.matchedLine, "rm -rf /tmp/x"); T.check(c.urgent, "critical without tier is urgent")
    } else { T.check(false, "critical event") }
    if case .notify(let n) = EventParsers.fleet(kind: "notify", data: #"{"sessionId":"s2","title":"Done","body":"built","id":9}"#) {
        T.check(!n.urgent, "notify without tier is info"); T.eq(n.title, "Done")
    } else { T.check(false, "notify event") }
    T.eq(EventParsers.fleet(kind: "transcript.nudge", data: #"{"sessionId":"s3"}"#), .transcriptNudge(sessionId: "s3"))
    T.eq(EventParsers.fleet(kind: "agent.liveness", data: #"{"sessionId":"s3","state":"tool","tool":"Bash","agent":"claude","at":5}"#),
         .liveness(sessionId: "s3", state: "tool", tool: "Bash", agent: "claude", at: 5))
    T.eq(EventParsers.fleet(kind: "gate.state", data: #"{"gateEnabled":false}"#), .gateState(false))
    if case .unknown(let k, _) = EventParsers.fleet(kind: "channel.mention", data: #"{"channelId":"c"}"#) { T.eq(k, "channel.mention") } else { T.check(false, "unknown kind") }
    if case .unknown = EventParsers.fleet(kind: "approval", data: "not json") {} else { T.check(false, "bad JSON → unknown") }
    if case .unknown = EventParsers.fleet(kind: "gate.state", data: #"{"gateEnabled":"yes"}"#) {} else { T.check(false, "bad gate → unknown") }
}

func testModels() {
    T.begin("model parsing")
    T.eq(PairResult.decode(#"{"deviceId":"d1","deviceSecret":"s3cr3t","token":"d1.s3cr3t"}"#)?.token, "d1.s3cr3t")
    T.eq(PairResult.decode(#"{"deviceId":"d1"}"#), nil, "pair without token")

    let c = ServerConfig.decode(#"{"allowInput":true,"allowUpload":false,"allowTranscript":true,"gatedTools":["Bash"],"protocolVersion":1,"minProtocolVersion":1,"serverVersion":"unknown","hostPlatform":"darwin","terminalPromptDecline":true,"decisionForms":["plan","questions"],"brandNew":{"a":1}}"#)!
    T.check(c.allowInput); T.eq(c.gatedTools, ["Bash"]); T.eq(c.gateEnabled, nil); T.check(!c.updateRequired)
    T.check(c.raw["brandNew"] != nil, "raw keeps unknown keys")
    let old = ServerConfig.decode("{}")!
    T.eq(old.protocolVersion, 0); T.check(!old.updateRequired)
    T.check(ServerConfig.decode(#"{"protocolVersion":3,"minProtocolVersion":2}"#)!.updateRequired, "updateRequired")
    // Codable path works too (JSONDecoder).
    T.eq((try? JSONDecoder().decode(ServerConfig.self, from: Data(#"{"allowInput":true}"#.utf8)))?.allowInput, true)

    let env = obj(#"""
    {"sessions":[
      {"id":"p1","cwd":"/Users/me/proj","cols":151,"rows":47,"state":"attached","agent":null,"lastActivity":"2026-11-29T10:00:00.000Z",
       "shell":"zsh","cwdLeaf":"proj","liveness":{"state":"idle","at":123},"agentAlive":false,"deferred":false,"role":"hq","paneId":3},
      {"id":"p2","cols":80,"rows":24,"state":"detached","agent":"claude","weird":[1,2],"lastActivity":1764410000000},
      {"cols":1},
      {"id":"p3","cols":"wide","agent":5,"liveness":"odd"}]}
    """#)
    let rows = env.list("sessions") { SessionRow(json: $0) } ?? []
    T.eq(rows.count, 3, "row without id skipped")
    T.eq(rows[0].displayName, "zsh"); T.eq(rows[0].liveness?.state, "idle"); T.eq(rows[0].paneId, JSONValue.number(3))
    T.eq(rows[1].displayName, "claude"); T.eq(rows[1].lastActivity, "1764410000000", "numeric lastActivity")
    T.eq(rows[2].cols, 80, "bad cols → default"); T.eq(rows[2].agent, nil, "wrong-typed agent → nil")
    T.eq(SessionRow(id: "a", surfaceTitle: "✳ app review", paneName: "w1-1").displayName, "✳ app review")
    T.eq(SessionRow(id: "a", paneName: "w1-1").displayName, "w1-1")
    T.eq(SessionRow(id: "a", cwdLeaf: "proj", surfaceTitle: "  ").displayName, "proj")
    T.eq(SessionRow(id: "a").displayName, "a")
    T.eq(SessionRow(id: "1", agent: "claude", agentAlive: true).agentChip, "claude")
    T.eq(SessionRow(id: "1", agent: "claude", agentAlive: false).agentChip, nil)
    T.eq(SessionRow(id: "1", agent: "codex", lastDetectedAgent: nil, agentAlive: nil).agentChip, "codex")
    T.check(SessionRow(id: "1", agent: "claude", agentAlive: true).runsClaude)
    T.check(SessionRow(id: "1", lastDetectedAgent: "Claude", agentAlive: true).runsClaude)
    T.check(!SessionRow(id: "1", agent: "claude", agentAlive: false).runsClaude)
    T.check(!SessionRow(id: "1", agent: "codex", agentAlive: true).runsClaude)

    T.begin("approvals")
    let list = ApprovalList.decode(#"""
    {"pending":[
      {"id":"a1","sessionId":"s1","agent":"claude","kind":"awaiting_input","state":"pending","createdAt":1700000000000,
       "question":"Which database?","options":["Postgres","SQLite"],"choices":[{"key":"1","label":"Postgres"},{"key":"2","label":"SQLite"}]},
      {"id":"a2","sessionId":"s2","agent":"claude","kind":"terminal_prompt","state":"pending","createdAt":1,
       "toolName":"Bash","summary":"rm -rf build","risk":"critical","question":"Do you want to proceed?",
       "choices":[{"key":"1","label":"Yes"},{"key":"3","label":"No, and tell Claude what to do differently (esc)"}],
       "promptFingerprint":"0123456789abcdef0123456789abcdef","hasDetail":true,"autoDenyAt":"2026-11-29T10:02:00Z"},
      {"id":"a3","sessionId":"s3","agent":"claude","kind":"terminal_prompt","state":"pending","createdAt":2,"toolName":"Edit","summary":"src/x.ts"},
      {"id":"a4","sessionId":"s4","agent":"claude","kind":"awaiting_input","state":"pending","createdAt":3,"question":"Pizza?",
       "form":{"v":1,"kind":"questions","questions":[
          {"id":"q0","header":"Size","text":"Which size?","multiSelect":false,"allowOther":true,"options":[{"key":"1","label":"Small","description":"Small size"},{"key":"2","label":"Medium"}]},
          {"id":"q1","header":"Toppings","text":"Which toppings?","multiSelect":true,"allowOther":true,"options":[{"key":"1","label":"Cheese"},{"key":"2","label":"Olives"}]}],
          "actions":[{"id":"submit","label":"Submit"},{"id":"deny","label":"Cancel"}],"otherMaxCells":68},
       "formFingerprint":"ffffffffffffffffffffffffffffffff"},
      {"id":"a5","sessionId":"s5","agent":"claude","kind":"terminal_prompt","state":"pending","createdAt":4,"toolName":"ExitPlanMode","summary":"Plan: refactor",
       "question":"Would you like to proceed?","hasDetail":true,
       "form":{"v":1,"kind":"plan","actions":[{"id":"approve-manual","label":"Yes, manually approve edits"},{"id":"feedback","label":"Tell Claude what to change","needsText":true}]},
       "formFingerprint":"eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"},
      {"id":"a6","sessionId":"s6","agent":"claude","kind":"awaiting_permission","state":"pending","createdAt":5,"toolName":"Bash","toolInputSummary":"git push",
       "newPackages":[{"ecosystem":"npm","name":"left-pad","checked":"package.json","via":"install"}]},
      {"id":"a7","sessionId":"s7","agent":"kiro","kind":"something_new","state":"pending","createdAt":6},
      {"id":"a8","sessionId":"s8","kind":"terminal_prompt","state":"pending","createdAt":7,"toolName":"Bash","summary":"ls","pressedAt":99}
    ],"recentlyResolved":[{"id":"r1","sessionId":"s1","kind":"awaiting_input","state":"resolved","createdAt":1,"decision":"approve","selectedChoiceKey":"2","resolvedBy":"device Pad (d1)","resolvedAt":2}]}
    """#)!
    let cfg = ServerConfig.decode(#"{"decisionForms":["plan","questions"],"terminalPromptDecline":true}"#)!
    let by = Dictionary(uniqueKeysWithValues: list.pending.map { ($0.id, $0) })
    T.eq(list.pending.count, 8)
    T.eq(by["a1"]!.answerMode(cfg), .choices); T.eq(by["a1"]!.title, "Which database?")
    let tp = by["a2"]!
    T.eq(tp.answerMode(cfg), .choices); T.check(tp.isCritical)
    T.eq(tp.decisionFor(tp.choices![0]), .approve); T.eq(tp.decisionFor(tp.choices![1]), .deny)
    T.check(tp.canDecline(cfg)); T.check(!tp.canDecline(nil))
    T.eq(by["a3"]!.answerMode(cfg), .info); T.eq(by["a3"]!.title, "Edit — src/x.ts")
    let q = by["a4"]!
    T.eq(q.answerMode(cfg), .form); T.eq(q.form?.questions.count, 2); T.check(q.form?.questions[1].multiSelect == true)
    T.eq(q.form?.questions[0].options[0].description, "Small size"); T.eq(q.form?.otherMaxCells, 68)
    T.eq(q.answerMode(ServerConfig.decode("{}")!), .denyOnly, "form not offered without the kind")
    T.eq(q.answerMode(nil), .form, "unknown config → form")
    let plan = by["a5"]!
    T.check(plan.isPlan); T.eq(plan.answerMode(cfg), .form); T.check(plan.form?.actions[1].needsText == true)
    let gate = by["a6"]!
    T.eq(gate.answerMode(cfg), .approveDeny); T.eq(gate.newPackages?[0].name, "left-pad")
    T.eq(by["a7"]!.answerMode(cfg), .info); T.eq(by["a8"]!.answerMode(cfg), .waiting)
    T.eq(by["a8"]!.answerableChoices, [])
    T.eq(list.recentlyResolved[0].answerMode(cfg), .settled)
    T.eq(list.recentlyResolved[0].selectedChoiceKey, "2")
    // Unknown enum-ish strings and odd types must not fail decoding.
    let odd = Approval.decode(#"{"id":"x","kind":42,"state":"brand-new","choices":[{"key":1,"label":"One"},{"nokey":true}],"form":{"kind":"wizard","questions":"no"}}"#)
    T.eq(odd?.choices?.map(\.key), ["1"]); T.eq(odd?.form?.kind, "wizard"); T.eq(odd?.answerMode(cfg), .settled)

    T.begin("decision text")
    T.eq(DecisionText.problem("use postgres"), nil)
    T.eq(DecisionText.problem("a\nb"), "unsafe-text")
    T.eq(DecisionText.problem("   "), "unsafe-text")
    T.eq(DecisionText.problem(String(repeating: "x", count: 2001)), "too-wide")
    T.eq(DecisionText.problem("한국어", maxCells: 5), "too-wide")
    T.eq(DecisionText.cellWidth("한국어"), 6)

    T.begin("API errors")
    let e = WmuxAPIError.from(status: 403, body: #"{"error":"invalid code","attemptsLeft":3}"#)
    T.eq(e.error, "invalid code"); T.eq(e.attemptsLeft, 3)
    let r = WmuxAPIError.from(status: 429, body: #"{"error":"resize-too-often","cols":151,"rows":47,"retryAfterMs":180}"#)
    T.eq(r.cols, 151); T.eq(r.rows, 47); T.eq(r.retryAfterMs, 180)
    T.eq(WmuxAPIError.from(status: 409, body: #"{"error":"desk-owns-size","cols":151,"rows":47,"owner":"desk"}"#).owner, "desk")
    let u = WmuxAPIError.from(status: 401, body: #"{"error":"unauthorized","reason":"revoked"}"#)
    T.check(u.isUnauthorized); T.check(u.isRevoked); T.eq(u.reason, "revoked")
    T.check(WmuxAPIError.from(status: 403, body: #"{"error":"read-only: this device cannot type"}"#).isReadOnly)
    let tpe = WmuxAPIError.from(status: 409, body: #"{"error":"prompt-changed","effect":"partial","step":{"index":2,"total":5,"status":"partial"}}"#)
    T.eq(tpe.effect, "partial"); T.eq(tpe.step?.index, 2); T.check(ApprovalFailure(from: tpe).stillPending)
    T.check(ApprovalFailure(from: tpe).message.contains("part-way"))
    let v2 = WmuxAPIError.from(status: 501, body: #"{"error":"answer-in-terminal","reason":"needs-v2"}"#)
    T.eq(v2.reason, "needs-v2"); T.check(ApprovalFailure(from: v2).message.contains("more than one key"))
    T.eq(WmuxAPIError.from(status: 403, body: #"{"error":"insecure-transport","detail":"Use wmux web --tailscale"}"#).detail, "Use wmux web --tailscale")
    let html = WmuxAPIError.from(status: 502, body: "<html>Bad gateway</html>")
    T.eq(html.error, nil); T.check(html.json == nil); T.check(html.message.contains("502")); T.check(html.message.contains("Bad gateway"))
    let ar = ApprovalFailure(from: WmuxAPIError.from(status: 409, body: #"{"error":"already-resolved","resolvedBy":"operator"}"#))
    T.check(!ar.stillPending && ar.refresh); T.check(ar.message.contains("operator"))
    T.check(ApprovalFailure(from: WmuxAPIError.from(status: 503, body: nil)).retryable)
    T.eq(WmuxAPIError.from(status: 400, body: "").json == nil, true)
}

func testPairLink() {
    T.begin("pair link")
    T.eq(PairLink.parse("https://mac.tail1234.ts.net/pair?code=ABCD2345"), .client(baseURL: URL(string: "https://mac.tail1234.ts.net"), code: "ABCD2345"))
    T.eq(PairLink.parse(" http://100.64.1.2:7681/pair?code=abcd2345 \n"), .client(baseURL: URL(string: "http://100.64.1.2:7681"), code: "ABCD2345"))
    T.eq(PairLink.parse("mac.ts.net"), .client(baseURL: URL(string: "https://mac.ts.net"), code: nil))
    T.eq(PairLink.parse("abcd 2345"), .client(baseURL: nil, code: "ABCD2345"))
    T.eq(PairLink.parse("https://h/pair?code=ABCD0O1I"), .client(baseURL: URL(string: "https://h"), code: nil))
    T.eq(PairLink.parse("https://h.ts.net/pair#wmux-desktop-code=ABCD2345"), .computerLink)
    T.eq(PairLink.parse(""), .invalid)
    T.eq(PairLink.parse("ftp://h/pair?code=ABCD2345"), .invalid)
    T.eq(PairLink.filterCodeInput("ab-cd 2345 99"), "ABCD2345")
    T.eq(PairLink.filterCodeInput("a0O1I2"), "A2")
    let p = parsePairLink("https://mac.tail1234.ts.net/pair?code=ABCD2345")
    T.eq(p?.baseURL.absoluteString, "https://mac.tail1234.ts.net"); T.eq(p?.code, "ABCD2345")
    T.check(parsePairLink("https://h.ts.net/pair#wmux-desktop-code=ABCD2345") == nil, "desktop link refused")
    T.check(parsePairLink("https://h.ts.net/") == nil, "no code → nil")
    T.check(PairLink.isValidCode("ABCD2345") && !PairLink.isValidCode("ABCD1234") && !PairLink.isValidCode("ABCD234"))
}

func row(_ id: String, _ ws: String?, title: String? = nil, pane: String? = nil) -> SessionRow {
    SessionRow(id: id, workspace: ws?.uppercased(), workspaceId: ws, surfaceTitle: title, paneName: pane)
}

func testOrdering() {
    T.begin("desktop order")
    do {
        let g = groupForFleet([row("a", "w1"), row("b", "w2"), row("c", "w1")], nil)
        T.eq(g.map(\.key), ["w1", "w2"]); T.eq(g[0].rows.map(\.id), ["a", "c"]); T.eq(g[0].name, "W1")
    }
    do {
        let ws = WorkspacesReply(workspaces: [
            WorkspaceRow(id: "w1", name: "One", panes: [WorkspacePane(sessionId: "a")], order: 2),
            WorkspaceRow(id: "w2", name: "Two", panes: [WorkspacePane(sessionId: "b")], order: 0),
            WorkspaceRow(id: "w3", name: "Three", panes: [WorkspacePane(sessionId: "c")], order: 5, pinned: true),
        ])
        let g = groupForFleet([row("a", "w1"), row("b", "w2"), row("c", "w3")], ws)
        T.eq(g.map(\.key), ["w3", "w2", "w1"]); T.eq(g.map(\.name), ["Three", "Two", "One"]); T.check(g[0].pinned)
    }
    do {
        let layout = obj(#"""
        {"root":{"kind":"split","direction":"horizontal","sizes":[50,50],"children":[
           {"kind":"leaf","paneId":"p2","surfaces":[{"surfaceId":"t3","kind":"terminal","ptyId":"s3"},{"surfaceId":"b","kind":"browser","title":"x"}]},
           {"kind":"leaf","paneId":"p1","surfaces":[{"surfaceId":"t1","kind":"terminal","ptyId":"s1"}]}]},
         "unplaced":["s4"]}
        """#)
        let w = WorkspaceRow(id: "w1", name: "W", panes: ["s1", "s2", "s3", "s4"].map { WorkspacePane(sessionId: $0) }, layout: layout)
        T.eq(w.sessionOrder(), ["s3", "s1", "s4", "s2"])
        let rows = ["s1", "s2", "s3", "s4"].map { row($0, "w1") }
        T.eq(groupForFleet(rows, WorkspacesReply(workspaces: [w]))[0].rows.map(\.id), ["s3", "s1", "s4", "s2"])
    }
    do {
        let ws = WorkspacesReply(workspaces: [
            WorkspaceRow(id: "own", name: "Owner", panes: [WorkspacePane(sessionId: "a")], order: 0),
            WorkspaceRow(id: "other", name: "Other", panes: [WorkspacePane(sessionId: "b")], order: 1),
            WorkspaceRow(id: "task", name: "wtask: fix login", panes: [WorkspacePane(sessionId: "t")], order: 2, nested: true, ownerWorkspaceId: "own"),
        ])
        let g = groupForFleet([row("a", "own"), row("b", "other"), row("t", "task")], ws)
        T.eq(g.map(\.key), ["own", "task", "other"]); T.eq(g[1].name, "fix login"); T.check(g[1].nested)
    }
    do {
        let ws = WorkspacesReply(workspaces: [WorkspaceRow(id: "w1", name: "W", panes: [WorkspacePane(sessionId: "a")])])
        let g = groupForFleet([row("a", "w1"), row("x", "w1"), row("y", nil)], ws)
        T.eq(g.map(\.key), ["w1", ""]); T.eq(g[0].rows.map(\.id), ["a", "x"]); T.eq(g[1].rows.map(\.id), ["y"])
    }
    do {
        let ws = WorkspacesReply.decode(#"{"workspaces":[{"id":"e","name":"Empty","empty":true,"order":0},{"id":"w","name":"","order":1,"panes":[{"sessionId":"a"}]}]}"#)!
        let g = groupForFleet([row("a", "w")], ws)
        T.eq(g.map(\.key), ["w"], "empty workspace skipped"); T.eq(g[0].name, "W", "blank name falls back to the row's workspace")
    }

    T.begin("fleet order")
    let server = groupByWorkspace([SessionRow(id: "a1", workspace: "A", workspaceId: "A"), SessionRow(id: "b1", workspace: "B", workspaceId: "B"),
                                   SessionRow(id: "a2", workspace: "A", workspaceId: "A"), SessionRow(id: "a3", workspace: "A", workspaceId: "A"),
                                   SessionRow(id: "c1", workspace: "C", workspaceId: "C")])
    func ids(_ g: [WorkspaceGroup]) -> [String] { g.map { $0.key + ":" + $0.rows.map(\.id).joined(separator: ",") } }
    T.eq(ids(applyOrder(server, PaneOrder())), ["A:a1,a2,a3", "B:b1", "C:c1"])
    let order = PaneOrder(groups: ["Z", "B", "A"], panes: ["x9", "a2", "a1", "b1"])
    T.eq(ids(applyOrder(server, order)), ["B:b1", "A:a2,a1,a3", "C:c1"])
    let saved = applyOrder(server, order).toPaneOrder()
    T.eq(saved.groups, ["B", "A", "C"]); T.eq(saved.panes, ["b1", "a2", "a1", "a3", "c1"])
    T.eq(ids(applyOrder(server, saved)), ids(applyOrder(server, order)), "round trip stable")
    T.eq(movePane(server, fromId: "a1", toId: "a3").map(ids), ["A:a2,a3,a1", "B:b1", "C:c1"])
    T.eq(movePane(server, fromId: "a3", toId: "a1").map(ids), ["A:a3,a1,a2", "B:b1", "C:c1"])
    T.check(movePane(server, fromId: "a1", toId: "b1") == nil, "cross-group move refused")
    T.check(movePane(server, fromId: "a1", toId: "a1") == nil, "self move refused")
    T.eq(moveGroup(server, fromKey: "A", toKey: "C").map(ids), ["B:b1", "C:c1", "A:a1,a2,a3"])
    T.eq(moveGroupBy(server, key: "C", delta: -1).map(ids), ["A:a1,a2,a3", "C:c1", "B:b1"])
    T.check(moveGroupBy(server, key: "A", delta: -1) == nil); T.check(moveGroupBy(server, key: "C", delta: 1) == nil)
    // Flat list moves (headers are rows): items = [hA a1 a2 a3 hB b1 hC c1] → indices 0..7
    T.eq(flattenFleet(server).map(\.listId), ["group:A", "a1", "a2", "a3", "group:B", "b1", "group:C", "c1"])
    T.eq(applyFleetMove(server, from: 0, to: 8).map(ids), ["B:b1", "C:c1", "A:a1,a2,a3"], "header to the end")
    T.eq(applyFleetMove(server, from: 6, to: 0).map(ids), ["C:c1", "A:a1,a2,a3", "B:b1"], "header to the top")
    T.eq(applyFleetMove(server, from: 6, to: 4).map(ids), ["A:a1,a2,a3", "C:c1", "B:b1"], "header before B")
    T.eq(applyFleetMove(server, from: 0, to: 6).map(ids), ["B:b1", "A:a1,a2,a3", "C:c1"], "header dropped before C")
    T.eq(applyFleetMove(server, from: 6, to: 2).map(ids), ["A:a1,a2,a3", "C:c1", "B:b1"], "drop inside A lands after A")
    T.check(applyFleetMove(server, from: 0, to: 1) == nil, "header no-op move")
    T.eq(applyFleetMove(server, from: 1, to: 4).map(ids), ["A:a2,a3,a1", "B:b1", "C:c1"], "pane to the end of its group")
    T.eq(applyFleetMove(server, from: 3, to: 1).map(ids), ["A:a3,a1,a2", "B:b1", "C:c1"], "pane to the top of its group")
    T.check(applyFleetMove(server, from: 1, to: 6) == nil, "pane into another group refused")
    T.check(applyFleetMove(server, from: 5, to: 0) == nil, "pane above the first header refused")
    T.eq(sanitizePaneName("  fix\nlogin\t\tbug \r"), "fix login bug")
    T.eq(sanitizePaneName(" \n "), "")
    T.eq(sanitizePaneName(String(repeating: "x", count: 200)).count, paneNameMax)
    T.eq(sanitizePaneName("修复\u{7}登录").replacingOccurrences(of: " ", with: ""), "修复登录")
    T.eq(sanitizePaneName(String(repeating: "a", count: 63) + "😀").utf16.count, 63, "no split surrogate pair")
    // PaneOrder is Codable and lenient.
    let po = try? JSONDecoder().decode(PaneOrder.self, from: Data(#"{"groups":["a"]}"#.utf8))
    T.eq(po, PaneOrder(groups: ["a"], panes: []))
}
