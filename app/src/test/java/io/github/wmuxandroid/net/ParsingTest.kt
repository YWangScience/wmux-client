package io.github.wmuxandroid.net

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class BaseUrlTest {
    private fun n(s: String) = WmuxHttp.normalizeBaseUrl(s)

    @Test fun addsHttpsWhenNoScheme() = assertEquals("https://mac.tail1234.ts.net", n("  mac.tail1234.ts.net  "))
    @Test fun keepsHttpAndPort() = assertEquals("http://100.64.0.2:7681", n("http://100.64.0.2:7681/"))
    @Test fun stripsPairPathAndQuery() = assertEquals("https://mac.ts.net", n("https://mac.ts.net/pair?code=ABCD2345"))
    @Test fun stripsTrailingSlashes() = assertEquals("https://host", n("https://host///"))
    @Test fun lowercasesSchemeAndHost() = assertEquals("https://mac.ts.net:8443", n("HTTPS://Mac.TS.net:8443/x#y"))
    @Test fun dropsUserInfo() = assertEquals("https://host", n("https://user:pw@host/"))
    @Test(expected = IllegalArgumentException::class) fun rejectsEmpty() { n("   ") }
    @Test(expected = IllegalArgumentException::class) fun rejectsOtherScheme() { n("ftp://host") }
}

class SseParserTest {
    @Test fun parsesEventsAndIgnoresComments() {
        val p = SseParser()
        val text = ": open\n\nid: e1:5\nevent: approval\ndata: {\"approvalId\":\"a\"}\n\n: ping\n\nevent: agent.liveness\ndata: {\"state\":\"idle\"}\n\n"
        val evs = p.feed(text)
        assertEquals(2, evs.size)
        assertEquals("approval", evs[0].event)
        assertEquals("e1:5", evs[0].id)
        assertTrue(evs[0].hasOwnId)
        assertEquals("agent.liveness", evs[1].event)
        // last-event-ID buffer persists, but the event did not carry its own id
        assertEquals("e1:5", evs[1].id)
        assertFalse(evs[1].hasOwnId)
    }

    @Test fun multiLineDataAndCrlfAcrossChunks() {
        val p = SseParser()
        assertTrue(p.feed("event: x\r\ndata: a\r").isEmpty())
        assertTrue(p.feed("\ndata:b\r\n").isEmpty())
        val evs = p.feed("\r\n")
        assertEquals(1, evs.size)
        assertEquals("x", evs[0].event)
        assertEquals("a\nb", evs[0].data)
    }

    @Test fun defaultTypeIsMessageAndEmptyDataNotDispatched() {
        val p = SseParser()
        assertNull(p.feedLine("event: nothing"))
        assertNull(p.feedLine(""))
        assertNull(p.feedLine("data: hi"))
        val ev = p.feedLine("")!!
        assertEquals("message", ev.event)
        assertEquals("hi", ev.data)
    }

    @Test fun retryField() {
        val p = SseParser()
        p.feedLine("retry: 3000")
        assertEquals(3000L, p.retryMs)
    }
}

class EventParsersTest {
    @Test fun paneMetaSnapshotDataExitLiveness() {
        val meta = EventParsers.pane(SseEvent("meta", """{"cols":151,"rows":47,"truncated":true,"omittedBytes":12345,"inlineImages":true,"commandRunning":false}""", null))
        meta as PaneEvent.Meta
        assertEquals(151, meta.cols); assertEquals(47, meta.rows)
        assertTrue(meta.truncated); assertEquals(12345L, meta.omittedBytes)
        assertEquals(false, meta.commandRunning); assertNull(meta.resumeAgent)
        assertTrue(meta.shouldDisarmMouse); assertFalse(meta.resize)

        val resize = EventParsers.pane(SseEvent("meta", """{"cols":100,"rows":30,"resize":true}""", null)) as PaneEvent.Meta
        assertTrue(resize.resize); assertFalse(resize.shouldDisarmMouse)

        val snap = EventParsers.pane(SseEvent("snapshot", "aGVsbG8=", null)) as PaneEvent.Snapshot
        assertArrayEquals("hello".toByteArray(), snap.bytes)
        val data = EventParsers.pane(SseEvent("data", "G1sxbQ", null)) as PaneEvent.Data // no padding
        assertArrayEquals(byteArrayOf(0x1b, '['.code.toByte(), '1'.code.toByte(), 'm'.code.toByte()), data.bytes)
        assertEquals(PaneEvent.Exit, EventParsers.pane(SseEvent("exit", "1", null)))
        val live = EventParsers.pane(SseEvent("agent.liveness", """{"sessionId":"s1","state":"awaiting_permission","agent":"claude","at":1700000000000}""", null))
        assertEquals(PaneEvent.Liveness("awaiting_permission", "claude", 1700000000000), live)
        assertNull(EventParsers.pane(SseEvent("notify", "{}", null)))
    }

    @Test fun resumeAgentDisarmsUnlessCommandRunning() {
        val m = EventParsers.pane(SseEvent("meta", """{"cols":80,"rows":24,"resumeAgent":"claude"}""", null)) as PaneEvent.Meta
        assertTrue(m.shouldDisarmMouse)
        val m2 = EventParsers.pane(SseEvent("meta", """{"cols":80,"rows":24,"resumeAgent":"claude","commandRunning":true}""", null)) as PaneEvent.Meta
        assertFalse(m2.shouldDisarmMouse)
    }

    @Test fun fleetKinds() {
        val reset = EventParsers.fleet("reset", """{"epoch":"9f1c","headId":42}""")
        assertEquals(FleetEvent.Reset("9f1c", 42), reset)

        val appr = EventParsers.fleet("approval", """{"sessionId":"s1","approvalId":"apr_1","phase":"create","state":"pending","agent":"claude","createdAt":1700,"risk":"critical","kind":"terminal_prompt","tier":"act","id":7,"epoch":"9f1c","future":{"x":1}}""")
        appr as FleetEvent.Approval
        assertEquals("apr_1", appr.info.approvalId); assertEquals("create", appr.info.phase)
        assertEquals("critical", appr.info.risk); assertEquals("terminal_prompt", appr.info.kind)
        assertEquals(7L, appr.info.id)

        val crit = EventParsers.fleet("critical", """{"sessionId":"s2","action":"rm -rf","riskLevel":"critical","matchedLine":"rm -rf /tmp/x","id":8,"epoch":"9f1c"}""")
        crit as FleetEvent.Critical
        assertEquals("rm -rf /tmp/x", crit.info.matchedLine)
        assertTrue(crit.info.urgent) // missing tier on a critical → act

        val notify = EventParsers.fleet("notify", """{"sessionId":"s2","title":"Done","body":"built","id":9}""") as FleetEvent.Notify
        assertFalse(notify.info.urgent) // missing tier on a notify → info
        assertEquals("Done", notify.info.title)

        assertEquals(FleetEvent.TranscriptNudge("s3"), EventParsers.fleet("transcript.nudge", """{"sessionId":"s3"}"""))
        val live = EventParsers.fleet("agent.liveness", """{"sessionId":"s3","state":"tool","tool":"Bash","agent":"claude","at":5}""") as FleetEvent.Liveness
        assertEquals("Bash", live.tool); assertNull(live.failure)
        assertEquals(FleetEvent.GateState(false), EventParsers.fleet("gate.state", """{"gateEnabled":false}"""))

        val unk = EventParsers.fleet("channel.mention", """{"channelId":"c"}""")
        assertTrue(unk is FleetEvent.Unknown && unk.kind == "channel.mention")
        val bad = EventParsers.fleet("approval", "not json")
        assertTrue(bad is FleetEvent.Unknown)
    }
}

class ModelParsingTest {
    private val json = WmuxHttp.json

    @Test fun pairResult() {
        val r = json.decodeFromString(PairResult.serializer(), """{"deviceId":"d1","deviceSecret":"s3cr3t","token":"d1.s3cr3t"}""")
        assertEquals("d1.s3cr3t", r.token)
    }

    @Test fun configHandshakeAndMissingKeys() {
        val c = json.decodeFromString(ServerConfig.serializer(), """{"allowInput":true,"allowUpload":false,"allowTranscript":true,"gatedTools":["Bash"],"protocolVersion":1,"minProtocolVersion":1,"serverVersion":"unknown","hostPlatform":"darwin","terminalPromptDecline":true,"decisionForms":["plan","questions"],"brandNew":{"a":1}}""")
        assertTrue(c.allowInput); assertEquals(listOf("Bash"), c.gatedTools)
        assertNull(c.gateEnabled); assertFalse(c.updateRequired)
        val old = json.decodeFromString(ServerConfig.serializer(), "{}")
        assertEquals(0, old.protocolVersion); assertFalse(old.updateRequired)
        val future = json.decodeFromString(ServerConfig.serializer(), """{"protocolVersion":3,"minProtocolVersion":2}""")
        assertTrue(future.updateRequired)
    }

    @Test fun sessionsRow() {
        val env = json.decodeFromString(SessionsEnvelope.serializer(), """{"sessions":[
            {"id":"p1","cwd":"/Users/me/proj","cols":151,"rows":47,"state":"attached","agent":null,"lastActivity":"2026-11-29T10:00:00.000Z",
             "shell":"zsh","cwdLeaf":"proj","liveness":{"state":"idle","at":123},"agentAlive":false,"deferred":false,"role":"hq","paneId":3},
            {"id":"p2","cols":80,"rows":24,"state":"detached","agent":"claude","weird":[1,2]}]}""")
        assertEquals(2, env.sessions.size)
        assertEquals("zsh", env.sessions[0].displayName)
        assertEquals("idle", env.sessions[0].liveness?.state)
        assertEquals("claude", env.sessions[1].displayName)
    }

    @Test fun approvalsListAllKinds() {
        val body = """{"pending":[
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
        ],"recentlyResolved":[{"id":"r1","sessionId":"s1","kind":"awaiting_input","state":"resolved","createdAt":1,"decision":"approve","selectedChoiceKey":"2","resolvedBy":"device Pad (d1)","resolvedAt":2}]}"""
        val list = json.decodeFromString(ApprovalList.serializer(), body)
        val cfg = json.decodeFromString(ServerConfig.serializer(), """{"decisionForms":["plan","questions"],"terminalPromptDecline":true}""")
        val byId = list.pending.associateBy { it.id }
        assertEquals(AnswerMode.CHOICES, byId.getValue("a1").answerMode(cfg))
        assertEquals("Which database?", byId.getValue("a1").title)

        val tp = byId.getValue("a2")
        assertEquals(AnswerMode.CHOICES, tp.answerMode(cfg))
        assertTrue(tp.isCritical)
        assertEquals(Decision.APPROVE, tp.decisionFor(tp.choices!![0]))
        assertEquals(Decision.DENY, tp.decisionFor(tp.choices!![1]))
        assertTrue(tp.canDecline(cfg))

        assertEquals(AnswerMode.INFO, byId.getValue("a3").answerMode(cfg))
        assertEquals("Edit — src/x.ts", byId.getValue("a3").title)

        val q = byId.getValue("a4")
        assertEquals(AnswerMode.FORM, q.answerMode(cfg))
        assertEquals(2, q.form!!.questions.size)
        assertTrue(q.form!!.questions[1].multiSelect)
        assertEquals("Small size", q.form!!.questions[0].options[0].description)
        assertEquals(68, q.form!!.otherMaxCells)
        // Without the kind advertised the form is not offered
        val noForms = json.decodeFromString(ServerConfig.serializer(), "{}")
        assertEquals(AnswerMode.DENY_ONLY, q.answerMode(noForms))

        val plan = byId.getValue("a5")
        assertTrue(plan.isPlan)
        assertEquals(AnswerMode.FORM, plan.answerMode(cfg))
        assertTrue(plan.form!!.actions[1].needsText)

        val gate = byId.getValue("a6")
        assertEquals(AnswerMode.APPROVE_DENY, gate.answerMode(cfg))
        assertEquals("left-pad", gate.newPackages!![0].name)

        assertEquals(AnswerMode.INFO, byId.getValue("a7").answerMode(cfg))
        assertEquals(AnswerMode.WAITING, byId.getValue("a8").answerMode(cfg))
        assertEquals(AnswerMode.SETTLED, list.recentlyResolved[0].answerMode(cfg))
    }

    @Test fun turnsPage() {
        val p = json.decodeFromString(TurnsPage.serializer(), """{"available":true,"mode":"snapshot","cursor":"abc","hasMore":true,"events":[
            {"id":"u1","kind":"user_text","text":"hi","ts":1},
            {"id":"a1","kind":"assistant_text","text":"hello","codeBlocks":[{"n":0,"lang":"kotlin","lines":3}]},
            {"id":"t1","kind":"tool_use","toolUseId":"x","name":"Bash","argSummary":"ls","input":{"n":1,"bytes":2}},
            {"id":"t2","kind":"tool_result","toolUseId":"x","ok":true,"bytes":10},
            {"id":"m1","kind":"meta","subtype":"pr_link","label":"https://github.com/o/r/pull/1","url":"https://github.com/o/r/pull/1","number":1,"repo":"o/r"},
            {"id":"z","kind":"from_the_future"}],
            "chat":{"binding":"terminal","agent":"claude","capabilities":{"send":true}}}""")
        assertEquals(6, p.events.size)
        assertEquals("Bash", p.events[2].name)
        assertEquals("o/r", p.events[4].repo)
        assertEquals("terminal", p.chat?.binding)
        val un = json.decodeFromString(TurnsPage.serializer(), """{"available":false,"reason":"no-hook"}""")
        assertFalse(un.available); assertEquals("no-hook", un.reason)
    }

    @Test fun decisionText() {
        assertNull(DecisionText.problem("use postgres"))
        assertEquals("unsafe-text", DecisionText.problem("a\nb"))
        assertEquals("unsafe-text", DecisionText.problem("   "))
        assertEquals("too-wide", DecisionText.problem("x".repeat(2001)))
        assertEquals("too-wide", DecisionText.problem("한국어", maxCells = 5))
        assertEquals(6, DecisionText.cellWidth("한국어"))
    }
}

class ApiErrorTest {
    @Test fun parsesErrorFields() {
        val e = WmuxApiException.from(403, """{"error":"invalid code","attemptsLeft":3}""")
        assertEquals("invalid code", e.error); assertEquals(3, e.attemptsLeft)

        val r = WmuxApiException.from(429, """{"error":"resize-too-often","cols":151,"rows":47,"retryAfterMs":180}""")
        assertEquals(151, r.cols); assertEquals(47, r.rows); assertEquals(180L, r.retryAfterMs)

        val d = WmuxApiException.from(409, """{"error":"desk-owns-size","cols":151,"rows":47,"owner":"desk"}""")
        assertEquals("desk", d.owner)

        val u = WmuxApiException.from(401, """{"error":"unauthorized","reason":"revoked"}""")
        assertTrue(u.isUnauthorized); assertTrue(u.isRevoked); assertEquals("revoked", u.reason)

        val ro = WmuxApiException.from(403, """{"error":"read-only: this device cannot type"}""")
        assertTrue(ro.isReadOnly)

        val tp = WmuxApiException.from(409, """{"error":"prompt-changed","effect":"partial","step":{"index":2,"total":5,"status":"partial"}}""")
        assertEquals("partial", tp.effect); assertEquals(2, tp.step?.index)
        assertTrue(ApprovalFailure.from(tp).stillPending)

        val v2 = WmuxApiException.from(501, """{"error":"answer-in-terminal","reason":"needs-v2"}""")
        assertEquals("needs-v2", v2.reason)
        assertTrue(ApprovalFailure.from(v2).message.contains("more than one key"))

        val ins = WmuxApiException.from(403, """{"error":"insecure-transport","detail":"Use wmux web --tailscale"}""")
        assertEquals("Use wmux web --tailscale", ins.detail)

        val html = WmuxApiException.from(502, "<html>Bad gateway</html>")
        assertNull(html.error); assertNull(html.json)
        assertTrue(html.message!!.contains("502"))
    }
}
