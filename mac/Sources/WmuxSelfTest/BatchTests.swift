import Foundation
import WmuxCore

/// Turn view parsing + merging, input coalescing, tile geometry, Go-menu navigation.
func testTurns() {
    T.begin("turn view")
    let snap = TurnsPage.decode(#"""
    {"available":true,"mode":"snapshot","cursor":"c1","hasMore":true,"events":[
      {"id":"e1","kind":"user_text","text":"fix the test","ts":1700000000000},
      {"id":"e2","kind":"assistant_text","text":"On it.\n```swift\nlet x = 1\n```","codeBlocks":[{"n":0,"lang":"swift","lines":1,"inline":"let x = 1"}],"turnComplete":false},
      {"id":"e3","kind":"tool_use","name":"Bash","argSummary":"npm test","toolUseId":"t1","input":{"n":1,"lines":3}},
      {"id":"e4","kind":"tool_result","toolUseId":"t1","ok":false,"bytes":2048,"output":{"n":2,"lines":40,"truncated":true}},
      {"id":"e5","kind":"hologram","label":"x"},
      {"kind":"user_text","text":"no id → skipped"}],
     "chat":{"binding":"terminal","agent":"claude","agentAlive":true}}
    """#)
    guard let snap else { return T.check(false, "snapshot parsed") }
    T.check(snap.available); T.eq(snap.mode, "snapshot"); T.eq(snap.cursor, "c1"); T.check(snap.hasMore)
    T.eq(snap.events.map(\.id), ["e1", "e2", "e3", "e4", "e5"], "row without id skipped, unknown kind kept")
    T.check(snap.events[0].isUser); T.check(snap.events[1].isAssistant); T.check(snap.events[2].isTool)
    T.eq(snap.events[1].codeBlocks.first?.lang, "swift"); T.eq(snap.events[1].codeBlocks.first?.inline, "let x = 1")
    T.eq(snap.events[2].name, "Bash"); T.eq(snap.events[2].argSummary, "npm test"); T.eq(snap.events[2].input?.lines, 3)
    T.eq(snap.events[3].ok, false); T.eq(snap.events[3].bytes, 2048); T.check(snap.events[3].output?.truncated == true)
    T.eq(snap.events[0].ts, 1_700_000_000_000)
    T.eq(snap.chat?.binding, "terminal"); T.eq(snap.chat?.agentAlive, true)
    let off = TurnsPage.decode(#"{"available":false,"reason":"not-claude"}"#)!
    T.check(!off.available); T.eq(off.reason, "not-claude"); T.eq(off.events.count, 0)
    T.check(WmuxAPIError.from(status: 403, body: #"{"error":"transcript-disabled: restart with --allow-transcript"}"#).isTranscriptDisabled)
    T.check(!WmuxAPIError.from(status: 403, body: #"{"error":"read-only: x"}"#).isTranscriptDisabled)

    var log = TurnLog()
    log.merge(snap)
    T.eq(log.events.count, 5); T.eq(log.cursor, "c1"); T.eq(log.olderCursor, "c1"); T.check(log.hasOlder)
    let delta = TurnsPage.decode(#"{"available":true,"mode":"delta","cursor":"c2","events":[{"id":"e2","kind":"assistant_text","text":"On it. Done.","turnComplete":true},{"id":"e6","kind":"user_text","text":"thanks"}]}"#)!
    log.merge(delta)
    T.eq(log.events.map(\.id), ["e1", "e2", "e3", "e4", "e5", "e6"], "delta upserts by id and appends")
    T.eq(log.events[1].text, "On it. Done.", "delta replaces the row, never concatenates")
    T.eq(log.cursor, "c2"); T.eq(log.olderCursor, "c1", "older cursor stays at the head")
    let older = TurnsPage.decode(#"{"available":true,"mode":"older","cursor":"c0","hasMore":false,"events":[{"id":"e0","kind":"user_text","text":"hi"},{"id":"e1","kind":"user_text","text":"dup"}]}"#)!
    log.merge(older)
    T.eq(log.events.map(\.id), ["e0", "e1", "e2", "e3", "e4", "e5", "e6"], "older prepends ids we do not have")
    T.eq(log.events[1].text, "fix the test", "older does not overwrite rows we have")
    T.eq(log.olderCursor, "c0"); T.check(!log.hasOlder); T.eq(log.cursor, "c2")
    let reset = TurnsPage.decode(#"{"available":true,"mode":"delta","reset":true,"cursor":"r1","events":[{"id":"x1","kind":"user_text","text":"new"}]}"#)!
    log.merge(reset)
    T.eq(log.events.map(\.id), ["x1"], "reset replaces"); T.eq(log.cursor, "r1")

    T.begin("input coalescing")
    func d(_ s: String) -> Data { Data(s.utf8) }
    var q = [d("a"), d("b"), d("c")]
    T.eq(InputCoalescer.takeBatch(&q), d("abc")); T.eq(q.count, 0)
    q = [d("ab"), d("\u{1b}"), d("cd"), d("\u{03}")]
    T.eq(InputCoalescer.takeBatch(&q), d("ab"), "stops before a lone Esc")
    T.eq(InputCoalescer.takeBatch(&q), d("\u{1b}"), "lone Esc goes alone")
    T.eq(InputCoalescer.takeBatch(&q), d("cd"))
    T.eq(InputCoalescer.takeBatch(&q), d("\u{03}"), "lone Ctrl-C goes alone")
    T.eq(InputCoalescer.takeBatch(&q), nil)
    q = [d("\u{1b}[A"), d("x")]
    T.eq(InputCoalescer.takeBatch(&q), d("\u{1b}[Ax"), "an escape sequence is not a lone Esc")
    q = [Data(count: 40), Data(count: 30), Data(count: 10)]
    T.eq(InputCoalescer.takeBatch(&q, maxBytes: 64)?.count, 40, "size cap")
    T.eq(InputCoalescer.takeBatch(&q, maxBytes: 64)?.count, 40)
    q = [Data(count: 100)]
    T.eq(InputCoalescer.takeBatch(&q, maxBytes: 64)?.count, 100, "one oversized chunk still goes")

    T.begin("tile geometry")
    func tile(_ id: String) -> LayoutNode { .tile(LayoutTile(id: id, tabs: [.terminal(id)])) }
    // V( top(0.4) , H( bl(0.65) , br(0.35) ) )
    let l = TileLayout(root: .split(LayoutSplit(id: "v", axis: .vertical, sizes: [0.4, 0.6], children: [
        tile("top"), .split(LayoutSplit(id: "h", axis: .horizontal, sizes: [0.65, 0.35], children: [tile("bl"), tile("br")])),
    ])))
    let r = l.tileRects
    T.check(abs(r["top"]!.h - 0.4) < 1e-9 && abs(r["bl"]!.y - 0.4) < 1e-9 && abs(r["br"]!.x - 0.65) < 1e-9, "rects from sizes")
    T.eq(l.neighbor(of: "top", toward: .down), "bl", "down from a wide tile → the larger overlap")
    T.eq(l.neighbor(of: "br", toward: .up), "top")
    T.eq(l.neighbor(of: "bl", toward: .right), "br")
    T.eq(l.neighbor(of: "br", toward: .left), "bl")
    T.eq(l.neighbor(of: "top", toward: .left), nil, "edge → nil")
    T.eq(l.neighbor(of: "bl", toward: .down), nil)
    T.eq(TileLayout(root: tile("solo")).neighbor(of: "solo", toward: .right), nil)

    T.begin("go menu navigation")
    let ids = ["a", "b", "c", "d"]
    T.eq(FleetNavigation.step(ids, from: "b", by: 1), "c")
    T.eq(FleetNavigation.step(ids, from: "d", by: 1), "a", "wraps forward")
    T.eq(FleetNavigation.step(ids, from: "a", by: -1), "d", "wraps back")
    T.eq(FleetNavigation.step(ids, from: "zz", by: 1), "a"); T.eq(FleetNavigation.step(ids, from: nil, by: -1), "d")
    T.eq(FleetNavigation.step([], from: "a", by: 1), nil)
    T.eq(FleetNavigation.next(ids, after: "b", where: { $0 == "a" || $0 == "d" }), "d")
    T.eq(FleetNavigation.next(ids, after: "d", where: { $0 == "a" || $0 == "d" }), "a", "wraps")
    T.eq(FleetNavigation.next(ids, after: "a", where: { $0 == "a" }), "a", "current itself last")
    T.eq(FleetNavigation.next(ids, after: nil, where: { _ in false }), nil)
}
