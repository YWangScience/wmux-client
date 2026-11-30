import Foundation
import WmuxCore

/// Split view: the typed layout tree and its pure edits.
func testLayouts() {
    T.begin("layout tree")
    func tabsOf(_ l: TileLayout?) -> [String] {
        (l?.tiles ?? []).map { t in t.id + ":" + t.tabs.map { ($0.sessionId ?? $0.kind) + (t.activeTab?.id == $0.id ? "*" : "") }.joined(separator: ",") }
    }
    func shape(_ n: LayoutNode) -> String {
        switch n {
        case .tile(let t): return t.id
        case .split(let s): return (s.axis == .horizontal ? "H(" : "V(") + s.children.map(shape).joined(separator: " ") + ")"
        }
    }

    // The user's real shapes: a 2-way split, a 3-tab leaf, a nested split with a browser tab.
    let software = obj(#"""
    {"root":{"kind":"split","direction":"horizontal","sizes":[60,40],"children":[
      {"kind":"leaf","paneId":"pA","surfaces":[{"surfaceId":"a","kind":"terminal","ptyId":"s1"}],"activeIndex":0},
      {"kind":"leaf","paneId":"pB","surfaces":[{"surfaceId":"b","kind":"terminal","ptyId":"s2"}],"activeIndex":0}]},
     "activePaneId":"pB","unplaced":[]}
    """#)
    guard let d = DesktopLayout(json: software) else { return T.check(false, "parse 2-way split") }
    T.eq(shape(d.root), "H(pA pB)")
    T.eq(d.activePaneId, "pB")
    if case .split(let s) = d.root {
        T.check(abs(s.sizes[0] - 0.6) < 1e-9 && abs(s.sizes[1] - 0.4) < 1e-9, "percent sizes → fractions")
        T.eq(s.id, "split:0", "split id from its position")
    }

    let threeTabs = obj(#"""
    {"root":{"kind":"leaf","paneId":"p1","surfaces":[
      {"surfaceId":"t1","kind":"terminal","ptyId":"a"},{"surfaceId":"t2","kind":"browser","title":"Docs"},
      {"surfaceId":"t3","kind":"terminal","ptyId":"b"},{"surfaceId":"t4","kind":"terminal","ptyId":"c"}],"activeIndex":2},
     "unplaced":["z"]}
    """#)
    let tl = DesktopLayout(json: threeTabs)!
    T.eq(tabsOf(TileLayout(root: tl.root)), ["p1:a,browser,b*,c"], "activeIndex on a terminal is kept")
    T.eq(tl.unplaced, ["z"])
    T.eq(tl.root.tiles[0].tabs[1].title, "Docs")

    // activeIndex on a browser tab → first terminal; unknown kind → other; tab without ptyId = slot.
    let browserActive = obj(#"""
    {"root":{"kind":"split","direction":"vertical","sizes":[50,50],"children":[
      {"kind":"leaf","paneId":"p1","surfaces":[{"surfaceId":"w","kind":"browser","title":"x"},{"surfaceId":"t","kind":"terminal","ptyId":"a"}],"activeIndex":0},
      {"kind":"split","direction":"horizontal","sizes":[30,70],"children":[
        {"kind":"leaf","paneId":"p2","surfaces":[{"surfaceId":"q","kind":"hologram"}],"activeIndex":0},
        {"kind":"leaf","paneId":"p3","surfaces":[{"surfaceId":"r","kind":"terminal"}],"activeIndex":0}]}]},"unplaced":[]}
    """#)
    let ba = DesktopLayout(json: browserActive)!
    T.eq(shape(ba.root), "V(p1 H(p2 p3))", "nested split")
    T.eq(ba.root.tiles[0].activeSessionId, "a", "browser active → first terminal shown")
    T.eq(ba.root.tiles[1].tabs[0].kind, "other", "unknown kind reads as other")
    T.eq(ba.root.tiles[2].tabs[0].sessionId, nil, "terminal slot without ptyId kept as placeholder")
    T.eq(ba.root.tiles[2].activeSessionId, nil)
    if case .split(let s) = ba.root, case .split(let inner) = s.children[1] { T.eq(inner.id, "split:0.1") }
    T.check(DesktopLayout(json: obj(#"{"unplaced":["a"]}"#)) == nil, "no root → nil")
    T.check(DesktopLayout(json: obj(#"{"root":{"kind":"split","direction":"horizontal","sizes":[100],"children":[]}}"#)) == nil, "empty split → nil")
    let badSizes = DesktopLayout(json: obj(#"{"root":{"kind":"split","direction":"horizontal","sizes":[10],"children":[{"kind":"leaf","paneId":"a","surfaces":[{"surfaceId":"1","kind":"terminal","ptyId":"x"}]},{"kind":"leaf","paneId":"b","surfaces":[{"surfaceId":"2","kind":"terminal","ptyId":"y"}]}]}}"#))!
    if case .split(let s) = badSizes.root { T.eq(s.sizes, [0.5, 0.5], "mismatched sizes → equal split") }
    let dup = DesktopLayout(json: obj(#"{"root":{"kind":"split","direction":"horizontal","sizes":[50,50],"children":[{"kind":"leaf","paneId":"a","surfaces":[{"surfaceId":"1","kind":"terminal","ptyId":"x"}]},{"kind":"leaf","paneId":"b","surfaces":[{"surfaceId":"2","kind":"terminal","ptyId":"x"}]}]}}"#))!
    T.eq(TileLayout(root: dup.root).sessionIds, ["x"], "a session appears at most once")
    T.check(WorkspaceRow(id: "w", layout: software).desktopLayout != nil, "WorkspaceRow.desktopLayout")

    // ── mirror ──
    T.begin("layout mirror")
    let m1 = mirrorLayout(desktop: d, sessions: ["s1", "s2"], fallbackTileId: "flat")
    T.eq(tabsOf(m1), ["pA:s1*", "pB:s2*"], "2-way split mirrored")
    let m2 = mirrorLayout(desktop: tl, sessions: ["a", "b", "c", "z", "d"], fallbackTileId: "flat")
    T.eq(tabsOf(m2), ["p1:a,browser,b*,c,z,d"], "unplaced + daemon-only sessions appended to the last tile")
    let m3 = mirrorLayout(desktop: d, sessions: ["s2"], fallbackTileId: "flat")
    T.eq(tabsOf(m3), ["pB:s2*"], "a session that is gone drops its tile; the split collapses")
    T.eq(m3.map { shape($0.root) }, "pB")
    let m4 = mirrorLayout(desktop: nil, sessions: ["x", "y"], fallbackTileId: "flat")
    T.eq(tabsOf(m4), ["flat:x*,y"], "no layout → one tile, sessions as tabs")
    T.check(mirrorLayout(desktop: nil, sessions: [], fallbackTileId: "flat") == nil, "nothing to show → nil")
    let m5 = mirrorLayout(desktop: d, sessions: ["q"], fallbackTileId: "flat")
    T.eq(tabsOf(m5), ["flat:q*"], "tree left empty → new tile for the rest")
    let m6 = mirrorLayout(desktop: ba, sessions: ["a", "n"], fallbackTileId: "flat")
    T.eq(tabsOf(m6), ["p1:browser,a*", "p2:other*", "p3:terminal,n*"], "appended terminal shown in a tile that showed none")


    // ── operations the mirror uses ──
    T.begin("layout operations")
    func tile(_ id: String, _ s: String...) -> LayoutNode { .tile(LayoutTile(id: id, tabs: s.map(LayoutTab.terminal))) }
    let down = TileLayout(root: .split(LayoutSplit(id: "S", axis: .horizontal, sizes: [0.5, 0.5], children: [
        tile("t1", "a"),
        .split(LayoutSplit(id: "S2", axis: .vertical, sizes: [0.5, 0.5], children: [tile("t2", "b"), tile("t3", "c")])),
    ])))
    T.eq(shape(down.root), "H(t1 V(t2 t3))")
    T.eq(down.shownSessionIds, ["a", "b", "c"])
    T.eq(down.tileContaining(session: "c")?.id, "t3")
    T.eq(down.tileCount, 3)

    // drop missing + collapse
    T.eq(down.droppingMissing(["a", "c"]).map { shape($0.root) }, "H(t1 t3)", "missing session's tile collapses")
    if case .split(let s)? = down.droppingMissing(["a", "c"])?.root { T.eq(s.sizes, [0.5, 0.5], "collapsed split keeps its share") }
    T.check(down.droppingMissing([]) == nil, "all gone → nil")
    let tabbed = TileLayout(root: .tile(LayoutTile(id: "t", tabs: [.terminal("a"), LayoutTab(id: "w", kind: "browser"), .terminal("b")], activeIndex: 2)))
    T.eq(tabsOf(tabbed.droppingMissing(["a"])), ["t:a*,browser"], "shown tab gone → first terminal shown")
    T.eq(tabsOf(tabbed.droppingMissing(["b"])), ["t:browser,b*"], "active index follows its tab")
    let slot = TileLayout(root: .tile(LayoutTile(id: "t", tabs: [LayoutTab(id: "x", kind: "terminal")])))
    T.eq(tabsOf(slot.droppingMissing([])), ["t:terminal*"], "placeholder slot kept")

    // tabs
    T.eq(tabsOf(tabbed.activating(tile: "t", tab: "pty:a")), ["t:a*,browser,b"], "activate tab")
    T.eq(tabsOf(tabbed.activating(tile: "t", tab: "nope")), ["t:a,browser,b*"], "unknown tab → unchanged")
    T.eq(tabsOf(tabbed.activating(session: "a")), ["t:a*,browser,b"])
    T.eq(tabbed.tile("t")?.activeSessionId, "b")
    T.eq(tabbed.activating(tile: "t", tab: "w").tile("t")?.activeSessionId, nil, "browser tab shows no session")

    // ratio
    let sized = down.settingSizes(split: "S", [3, 1])
    if case .split(let s) = sized.root { T.eq(s.sizes, [0.75, 0.25], "set ratio (normalised)") }
    let clamped = down.settingSizes(split: "S2", [1, 0])
    if case .split(let s) = clamped.root, case .split(let inner) = s.children[1] {
        T.check(inner.sizes[1] >= 0.05 - 1e-9 && abs(inner.sizes.reduce(0, +) - 1) < 1e-9, "ratio clamped to a minimum share")
    }
    T.eq(down.settingSizes(split: "S", [1]), down, "wrong count → unchanged")

    // collapse merges a same-axis child split
    let nested = TileLayout(root: .split(LayoutSplit(id: "o", axis: .horizontal, sizes: [0.5, 0.5], children: [
        tile("a", "1"),
        .split(LayoutSplit(id: "i", axis: .horizontal, sizes: [0.5, 0.5], children: [tile("b", "2"), .tile(LayoutTile(id: "c", tabs: []))])),
    ])))
    let col = nested.collapsed()!
    T.eq(shape(col.root), "H(a b)", "empty tile collapses, then the single-child split")
    if case .split(let s) = col.root { T.eq(s.sizes, [0.5, 0.5]) }
    let threeWay = TileLayout(root: .split(LayoutSplit(id: "o", axis: .horizontal, sizes: [0.5, 0.5], children: [
        tile("a", "1"),
        .split(LayoutSplit(id: "i", axis: .horizontal, sizes: [0.5, 0.5], children: [tile("b", "2"), tile("c", "3")])),
    ]))).collapsed()!
    T.eq(shape(threeWay.root), "H(a b c)", "same-axis child split merges")
    if case .split(let s) = threeWay.root { T.eq(s.sizes, [0.5, 0.25, 0.25], "merged shares") }
}
