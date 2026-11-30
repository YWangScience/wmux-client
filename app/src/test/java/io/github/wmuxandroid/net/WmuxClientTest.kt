package io.github.wmuxandroid.net

import kotlinx.coroutines.flow.take
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test
import java.util.concurrent.TimeUnit

class WmuxClientTest {
    private lateinit var server: MockWebServer
    private val token = "dev1.secret"

    @Before fun setUp() {
        server = MockWebServer(); server.start()
    }

    @After fun tearDown() = server.shutdown()

    private fun client(auth: StreamAuth = StreamAuth.HEADER) =
        WmuxClient(ServerEndpoint(server.url("/pair").toString(), token), streamAuth = auth)

    private fun json(code: Int, body: String) =
        MockResponse().setResponseCode(code).setHeader("Content-Type", "application/json").setBody(body)

    private fun sse(body: String) =
        MockResponse().setResponseCode(200).setHeader("Content-Type", "text/event-stream").setBody(body)

    private fun take() = server.takeRequest(5, TimeUnit.SECONDS)!!

    @Test fun pairSendsNoAuthAndNormalisesCode() = runBlocking {
        server.enqueue(json(200, """{"deviceId":"d","deviceSecret":"s","token":"d.s"}"""))
        val r = client().pair(" abcd-2345 ")
        assertEquals("d.s", r.token)
        val req = take()
        assertEquals("/api/pair?code=ABCD2345", req.path)
        assertNull(req.getHeader("Authorization"))
    }

    @Test fun pairErrorThrowsWithAttempts() = runBlocking {
        server.enqueue(json(403, """{"error":"invalid code","attemptsLeft":2}"""))
        try {
            client().pair("XXXXXXXX"); fail()
        } catch (e: WmuxApiException) {
            assertEquals(403, e.status); assertEquals(2, e.attemptsLeft)
        }
    }

    @Test fun bearerOnEverythingAnd401Throws() = runBlocking {
        server.enqueue(json(401, """{"error":"unauthorized","reason":"revoked"}"""))
        try {
            client().sessions(); fail()
        } catch (e: WmuxApiException) {
            assertTrue(e.isRevoked)
        }
        val req = take()
        assertEquals("Bearer $token", req.getHeader("Authorization"))
        assertEquals("/api/sessions", req.path)
    }

    @Test fun configKeepsRaw() = runBlocking {
        server.enqueue(json(200, """{"allowInput":true,"protocolVersion":1,"minProtocolVersion":1,"fleetSidebar":true}"""))
        val c = client().config()
        assertTrue(c.allowInput)
        assertTrue(c.raw.containsKey("fleetSidebar"))
    }

    @Test fun sendInputPostsRawBytes() = runBlocking {
        server.enqueue(MockResponse().setResponseCode(204))
        client().sendInput("pty/1", byteArrayOf(0x1b, 0x5b, 0x41))
        val req = take()
        assertEquals("POST", req.method)
        assertEquals("/api/input?session=pty%2F1", req.path)
        assertTrue(req.getHeader("Content-Type")!!.startsWith("application/octet-stream"))
        assertArrayEquals(byteArrayOf(0x1b, 0x5b, 0x41), req.body.readByteArray())
    }

    @Test fun sendInputConflictThrows() = runBlocking {
        server.enqueue(json(409, """{"error":"terminal-prompt-active","effect":"none"}"""))
        try {
            client().sendInput("s", "1".toByteArray()); fail()
        } catch (e: WmuxApiException) {
            assertEquals("terminal-prompt-active", e.error)
        }
    }

    @Test fun resizeMapping() = runBlocking {
        val c = client()
        server.enqueue(json(200, """{"cols":100,"rows":40,"owner":"caller"}"""))
        assertEquals(ResizeResult.Ok(100, 40), c.resize("s", 101, 41))
        assertEquals("""{"cols":101,"rows":41}""", take().body.readUtf8())
        server.enqueue(json(409, """{"error":"desk-owns-size","cols":151,"rows":47,"owner":"desk"}"""))
        assertEquals(ResizeResult.DeskOwns(151, 47), c.resize("s", 80, 24))
        server.enqueue(json(429, """{"error":"resize-too-often","cols":151,"rows":47,"retryAfterMs":120}"""))
        assertEquals(ResizeResult.TooOften(151, 47, 120), c.resize("s", 80, 24))
        server.enqueue(json(404, """{"error":"not found"}"""))
        assertEquals(ResizeResult.Unsupported, c.resize("s", 80, 24))
        server.enqueue(json(409, """{"error":"resize-failed","detail":"still recovering"}"""))
        assertEquals(ResizeResult.Failed("still recovering"), c.resize("s", 80, 24))
        server.enqueue(json(401, """{"error":"unauthorized","reason":"unknown"}"""))
        try {
            c.resize("s", 80, 24); fail()
        } catch (e: WmuxApiException) {
            assertEquals(401, e.status)
        }
    }

    @Test fun createAndCloseSession() = runBlocking {
        val c = client()
        server.enqueue(json(201, """{"id":"new","cols":80,"rows":24,"state":"detached","agent":null}"""))
        assertEquals("new", c.createSession(cwd = "/tmp").id)
        assertEquals("""{"cwd":"/tmp"}""", take().body.readUtf8())
        server.enqueue(json(404, """{"error":"session not found"}"""))
        c.closeSession("gone") // 404 is success
        assertEquals("DELETE", take().method)
    }

    @Test fun approveTerminalPromptSendsFingerprintAndCaps() = runBlocking {
        val a = WmuxHttp.json.decodeFromString(
            Approval.serializer(),
            """{"id":"apr_1","sessionId":"s","kind":"terminal_prompt","state":"pending","createdAt":1,
               "choices":[{"key":"1","label":"Yes"},{"key":"2","label":"No"}],"promptFingerprint":"0123456789abcdef0123456789abcdef"}""",
        )
        server.enqueue(json(200, """{"state":"pending","pressedAt":5,"durable":true}"""))
        val r = client().approve(a)
        assertEquals(5L, r.pressedAt)
        val req = take()
        assertEquals("/api/approvals/apr_1", req.path)
        assertEquals("""{"decision":"approve","choiceKey":"1","promptFingerprint":"0123456789abcdef0123456789abcdef"}""", req.body.readUtf8())
        assertTrue(req.getHeader(CLIENT_CAPS_HEADER)!!.contains("terminal-prompt-answer"))

        server.enqueue(json(200, """{"state":"pending","pressedAt":6,"durable":true}"""))
        client().deny(a)
        assertEquals("""{"decision":"deny","choiceKey":"2","promptFingerprint":"0123456789abcdef0123456789abcdef"}""", take().body.readUtf8())
    }

    @Test fun denyWithoutNoChoiceDeclines() = runBlocking {
        val a = WmuxHttp.json.decodeFromString(
            Approval.serializer(),
            """{"id":"apr_2","kind":"terminal_prompt","state":"pending","createdAt":1,"choices":[{"key":"1","label":"Yes"}],"promptFingerprint":"0123456789abcdef0123456789abcdef"}""",
        )
        server.enqueue(json(200, """{"state":"pending","pressedAt":7,"via":"escape","durable":true}"""))
        assertEquals("escape", client().deny(a).via)
        val req = take()
        assertEquals("/api/approvals/apr_2/decline", req.path)
        assertEquals("""{"promptFingerprint":"0123456789abcdef0123456789abcdef"}""", req.body.readUtf8())
    }

    @Test fun askUserQuestionChoiceAndFormAnswer() = runBlocking {
        val a = WmuxHttp.json.decodeFromString(
            Approval.serializer(),
            """{"id":"q1","kind":"awaiting_input","state":"pending","createdAt":1,"question":"DB?","choices":[{"key":"1","label":"PG"},{"key":"2","label":"SQLite"}],
               "form":{"v":1,"kind":"questions","questions":[{"id":"q0","text":"DB?","options":[{"key":"1","label":"PG"}]}],"actions":[{"id":"submit"},{"id":"deny"}]},
               "formFingerprint":"ffffffffffffffffffffffffffffffff"}""",
        )
        server.enqueue(json(200, """{"state":"resolved","durable":true}"""))
        client().approve(a, a.choices!![1])
        assertEquals("""{"decision":"approve","choiceKey":"2"}""", take().body.readUtf8())

        server.enqueue(json(200, """{"state":"resolved","effect":"complete","durable":true}"""))
        val r = client().answerForm(a, answers = listOf(QuestionAnswer("q0", other = "MySQL")), clientAnswerId = "abcdefghij-0123456")
        assertEquals("complete", r.effect)
        val req = take()
        assertEquals("/api/approvals/q1/answer", req.path)
        assertEquals(
            """{"formFingerprint":"ffffffffffffffffffffffffffffffff","clientAnswerId":"abcdefghij-0123456","answers":[{"questionId":"q0","keys":[],"other":"MySQL"}]}""",
            req.body.readUtf8(),
        )
    }

    @Test fun approvalRefusalThrowsTyped() = runBlocking {
        server.enqueue(json(409, """{"error":"already-resolved","resolvedBy":"operator"}"""))
        try {
            client().resolveApproval("x", Decision.APPROVE); fail()
        } catch (e: WmuxApiException) {
            val f = ApprovalFailure.from(e)
            assertTrue(!f.stillPending && f.refresh)
            assertTrue(f.message.contains("operator"))
        }
    }

    @Test fun paneStreamPaintsThenCompletesOnExit() = runBlocking {
        server.enqueue(json(500, """{"error":"boom"}"""))
        server.enqueue(sse(": ping\n\nevent: meta\ndata: {\"cols\":80,\"rows\":24,\"truncated\":false,\"omittedBytes\":0}\n\nevent: snapshot\ndata: aGk=\n\nevent: data\ndata: IQ==\n\nevent: exit\ndata: 1\n\n"))
        val events = withTimeout(10_000) { client().paneStream("s1").toList() }
        val states = events.filterIsInstance<PaneEvent.Connection>().map { it.state }
        assertEquals(listOf(ConnState.CONNECTING, ConnState.RECONNECTING, ConnState.OPEN, ConnState.CLOSED), states)
        val content = events.filter { it !is PaneEvent.Connection }
        assertTrue(content[0] is PaneEvent.Meta)
        assertArrayEquals("hi".toByteArray(), (content[1] as PaneEvent.Snapshot).bytes)
        assertArrayEquals("!".toByteArray(), (content[2] as PaneEvent.Data).bytes)
        assertEquals(PaneEvent.Exit, content[3])
        take()
        val req = take()
        assertEquals("/api/stream?session=s1", req.path)
        assertEquals("Bearer $token", req.getHeader("Authorization"))
    }

    @Test fun cancellingCollectorClosesOpenStream() = runBlocking {
        val frame = "event: meta\ndata: {\"cols\":80,\"rows\":24}\n\n"
        // First frame arrives at once; the rest of the body would trickle in 2 s later.
        server.enqueue(sse(frame + "event: data\ndata: IQ==\n\n").throttleBody(frame.length.toLong(), 2, TimeUnit.SECONDS))
        val started = System.currentTimeMillis()
        val events = withTimeout(5_000) { client().paneStream("s").take(3).toList() }
        assertTrue(events[2] is PaneEvent.Meta)
        assertTrue(System.currentTimeMillis() - started < 1_500)
    }

    @Test fun paneStream404Closes() = runBlocking {
        server.enqueue(json(404, """{"error":"session not found"}"""))
        val events = withTimeout(5_000) { client().paneStream("nope").toList() }
        assertEquals(PaneEvent.Connection(ConnState.CLOSED, "session not found"), events.last())
    }

    @Test fun ticketModeRenewsOn401() = runBlocking {
        val far = System.currentTimeMillis() + 120_000
        server.enqueue(json(200, """{"ticket":"t1","expiresAt":$far}"""))
        server.enqueue(json(401, """{"error":"unauthorized","reason":"unknown"}"""))
        server.enqueue(json(200, """{"ticket":"t2","expiresAt":$far}"""))
        server.enqueue(sse("event: exit\ndata: 1\n\n"))
        val events = withTimeout(5_000) { client(StreamAuth.TICKET).paneStream("s").toList() }
        assertEquals(PaneEvent.Exit, events.first { it !is PaneEvent.Connection })
        assertEquals("/api/stream-ticket", take().path)
        val first = take()
        assertEquals("/api/stream?session=s&ticket=t1", first.path)
        assertNull(first.getHeader("Authorization"))
        assertEquals("/api/stream-ticket", take().path)
        assertEquals("/api/stream?session=s&ticket=t2", take().path)
    }

    @Test fun ticketsAreForDevicesFallsBackToHeader() = runBlocking {
        server.enqueue(json(403, """{"error":"tickets-are-for-devices"}"""))
        server.enqueue(sse("event: exit\ndata: 1\n\n"))
        withTimeout(5_000) { client(StreamAuth.TICKET).paneStream("s").toList() }
        take()
        val req = take()
        assertEquals("/api/stream?session=s", req.path)
        assertEquals("Bearer $token", req.getHeader("Authorization"))
    }

    @Test fun eventsTrackCursorAndResume() = runBlocking {
        server.enqueue(sse(": open\n\nid: ep:1\nevent: approval\ndata: {\"approvalId\":\"a\",\"phase\":\"create\",\"state\":\"pending\"}\n\nevent: agent.liveness\ndata: {\"sessionId\":\"s\",\"state\":\"idle\",\"at\":1}\n\nid: ep:2\nevent: notify\ndata: {\"sessionId\":\"s\",\"title\":\"t\"}\n\n"))
        server.enqueue(json(401, """{"error":"unauthorized","reason":"revoked"}"""))
        val c = client()
        val events = withTimeout(10_000) { c.events().toList() }
        assertEquals(FleetEvent.Connection(ConnState.UNAUTHORIZED, "revoked"), events.last())
        assertTrue(events.any { it is FleetEvent.Approval })
        assertTrue(events.any { it is FleetEvent.Liveness })
        assertEquals("ep:2", c.eventsCursor)
        val first = take()
        assertEquals("text/event-stream", first.getHeader("Accept"))
        assertNull(first.getHeader("Last-Event-ID"))
        assertTrue(first.getHeader(CLIENT_CAPS_HEADER)!!.contains("decision-v2"))
        assertEquals("ep:2", take().getHeader("Last-Event-ID"))
    }

    @Test fun eventsResetMovesCursorToHead() = runBlocking {
        server.enqueue(sse("event: reset\ndata: {\"epoch\":\"new\",\"headId\":9}\n\nevent: gate.state\ndata: {\"gateEnabled\":true}\n\n"))
        server.enqueue(json(401, """{"error":"unauthorized","reason":"unknown"}"""))
        val c = client()
        val events = withTimeout(10_000) { c.events(since = "old:3").toList() }
        assertTrue(events.contains(FleetEvent.Reset("new", 9)))
        assertTrue(events.contains(FleetEvent.GateState(true)))
        assertEquals("old:3", take().getHeader("Last-Event-ID"))
        assertEquals("new:9", take().getHeader("Last-Event-ID"))
    }

    @Test fun eventsBacklogJson() = runBlocking {
        server.enqueue(json(200, """{"epoch":"ep","headId":3,"reset":false,"events":[{"kind":"approval","approvalId":"a","phase":"create","id":3,"at":1,"tier":"act"},{"kind":"critical","sessionId":"s","action":"rm -rf","id":2}]}"""))
        val b = client().eventsBacklog("ep:1")
        assertEquals(2, b.events.size)
        assertTrue(b.events[0] is FleetEvent.Approval)
        assertTrue(b.events[1] is FleetEvent.Critical)
        val req = take()
        assertEquals("/api/events?since=ep%3A1", req.path)
        assertNull(req.getHeader("Accept")?.takeIf { it.contains("event-stream") })
    }
}
