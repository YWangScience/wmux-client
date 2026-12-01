import Foundation
import WmuxCore

/// "Cover the circle": coverage maths (the spec's shared test vectors), the display rounding rule,
/// slide physics and the icon catalogue.
func testEgg() {
    T.begin("egg coverage")
    let R = 100.0
    T.eq(Coverage.percent(targetR: R, discs: []), 0, "no discs → 0 %")
    T.check(abs(Coverage.percent(targetR: R, discs: [Disc(x: 0, y: 0, r: 2 * R)]) - 100) < 1e-9, "one disc r = 2R centred → 100 %")
    T.check(abs(Coverage.percent(targetR: R, discs: [Disc(x: 0, y: 0, r: 3 * R)]) - 100) < 1e-9, "one disc r = 3R centred → 100 %")
    let one = Coverage.percent(targetR: R, discs: [Disc(x: 0, y: 0, r: 0.89 * R)])
    T.check(abs(one - 79.21) < 1e-6, "one disc r = 0.89R centred → 79.21 % (got \(one))")
    let eps = 1e-4
    let opt = Coverage.percent(targetR: R, discs: Coverage.optimalThree(targetR: R, r: 3.0.squareRoot() / 2 * R + eps))
    T.check(opt >= 99.99, "optimal 3 discs, r = √3/2·R + ε → ≥ 99.99 % (got \(opt))")
    T.check(Coverage.isPerfect(opt), "optimal arrangement reads 100.0 %")
    T.eq(Coverage.discRatio, 0.846, "game disc radius r = 0.846 R")
    let centred = Coverage.percent(targetR: R, discs: [Disc(x: 0, y: 0, r: 0.846 * R)])
    T.check(abs(centred - 71.5716) < 1e-6, "one disc r = 0.846R centred → 71.5716 % (got \(centred))")
    let bestD = Coverage.bestDistanceRatio(Coverage.discRatio)
    T.check(bestD > 0.505 && bestD < 0.517, "best centre distance for r = 0.846R ≈ 0.511R (got \(bestD))")
    let rr = Coverage.discRatio * R
    let game = Coverage.percent(targetR: R, discs: Coverage.optimalThree(targetR: R, r: rr))
    T.check(game >= 99.9 && game < 99.92, "best layout with r = 0.846R covers 99.9…99.92 % (got \(game))")
    T.eq(Coverage.displayPercent(game), 100, "best layout with the game's r = 0.846R shows 100.0")
    for dd in [bestD - 0.01, bestD + 0.01, 0.5] {
        let p = Coverage.percent(targetR: R, discs: Coverage.optimalThree(targetR: R, r: rr, distance: dd * R))
        T.check(p <= game + 1e-9, "distance \(dd)R is not better than the best (\(p))")
    }
    let rotated = Coverage.percent(targetR: R, discs: Coverage.optimalThree(targetR: R, r: rr, rotation: 0.3))
    T.check(abs(rotated - game) < 1e-3 && Coverage.isPerfect(rotated), "rotation does not matter")
    var off = Coverage.optimalThree(targetR: R, r: rr)
    off[0].x += 0.03 * R
    T.check(!Coverage.isPerfect(Coverage.percent(targetR: R, discs: off)), "one disc 3 % of R sideways → not 100.0")
    // Too small discs cannot reach the shown 100.0 %, wherever they are.
    let small = Coverage.percent(targetR: R, discs: Coverage.optimalThree(targetR: R, r: 0.84 * R))
    T.check(small < 99.9 && !Coverage.isPerfect(small), "r = 0.84R cannot reach 100.0 % (got \(small))")
    let smallHalf = Coverage.percent(targetR: R, discs: Coverage.optimalThree(targetR: R, r: 0.84 * R, distance: R / 2))
    T.check(!Coverage.isPerfect(smallHalf), "r = 0.84R at distance R/2 cannot either (got \(smallHalf))")
    let tiny = Coverage.percent(targetR: R, discs: Coverage.optimalThree(targetR: R, r: 0.8 * R))
    T.check(tiny < 99.5, "r = 0.8R cannot reach 100 % (got \(tiny))")
    // A disc entirely outside the target covers nothing; half-plane-ish overlap is in between.
    T.eq(Coverage.percent(targetR: R, discs: [Disc(x: 300, y: 0, r: 50)]), 0, "disc outside → 0 %")
    let half = Coverage.percent(targetR: R, discs: [Disc(x: 0, y: 1e6, r: 1e6)])
    T.check(abs(half - 50) < 0.05, "huge disc tangent at the centre covers half (got \(half))")
    // Overlapping identical discs count once.
    let twice = Coverage.percent(targetR: R, discs: [Disc(x: 10, y: 0, r: 40), Disc(x: 10, y: 0, r: 40)])
    T.check(abs(twice - 16) < 0.01, "identical discs count once (got \(twice))")
    // Scale invariance.
    let a = Coverage.percent(targetR: 1, discs: [Disc(x: 0.3, y: -0.2, r: 0.7)])
    let b = Coverage.percent(targetR: 250, discs: [Disc(x: 75, y: -50, r: 175)])
    T.check(abs(a - b) < 1e-9, "scale invariant")

    T.begin("egg display rounding")
    T.eq(Coverage.displayPercent(99.91), 100.0, "99.91 → 100.0")
    T.eq(Coverage.displayPercent(42.01), 42.1, "42.01 → 42.1")
    T.eq(Coverage.displayPercent(42.0), 42.0, "42.0 → 42.0")
    T.eq(Coverage.displayPercent(0), 0, "0 → 0")
    T.eq(Coverage.displayPercent(100), 100, "100 → 100")
    T.eq(Coverage.displayPercent(99.9), 99.9, "99.9 → 99.9")
    T.check(!Coverage.isPerfect(99.9), "99.9 is not perfect")
    T.check(Coverage.isPerfect(99.90001), "99.90001 is perfect")
    T.eq(Coverage.format(42.1, .en), "42.1%", "format en")
    T.eq(Coverage.format(100, .en), "100.0%", "format 100 en")
    T.eq(Coverage.format(Coverage.displayPercent(0), .en), "0.0%", "format 0 en (no -0.0)")
    T.check(Coverage.format(42.1, .fr).contains("42,1"), "format fr: \(Coverage.format(42.1, .fr))")

    T.begin("egg physics")
    let field = FieldBounds(left: 0, top: 0, right: 520, bottom: 740)
    // A typical flick stops in ~0.6–1.5 s.
    for v in [600.0, 1200.0, 2000.0] {
        var b = DiscBody(x: 260, y: 600, r: Coverage.discRatio * 156)
        DiscPhysics.launch(&b, vx: 0, vy: -v, bounds: field)
        var t = 0.0
        while DiscPhysics.advance(&b, dt: 1.0 / 60, bounds: field), t < 5 { t += 1.0 / 60 }
        T.check(t >= 0.4 && t <= 1.6, "flick \(Int(v)) pt/s stops after \(String(format: "%.2f", t)) s")
        T.check(b.y - b.r >= field.top - 0.5 && b.y + b.r <= field.bottom + 0.5, "flick \(Int(v)) rests inside")
    }
    // A hard throw into a wall bounces back softly and rests inside.
    var w = DiscBody(x: 260, y: 400, r: 100)
    DiscPhysics.launch(&w, vx: 5000, vy: 300, bounds: field)
    T.check(w.speed <= DiscPhysics.maxSpeed * field.shortSide + 1e-6, "launch speed capped")
    var sawBounce = false
    var steps = 0
    while DiscPhysics.advance(&w, dt: 1.0 / 60, bounds: field), steps < 600 {
        if w.vx < 0 { sawBounce = true }
        steps += 1
    }
    T.check(sawBounce, "bounced off the right edge")
    T.check(w.resting, "rests after the bounce")
    T.check(w.x + w.r <= field.right + 0.5 && w.x - w.r >= field.left - 0.5, "rests inside after the bounce (x \(w.x))")
    // Release velocity from drag samples.
    let samples: [(t: Double, x: Double, y: Double)] = [(0.00, 0, 0), (0.10, 0, -10), (0.15, 0, -40), (0.20, 0, -80)]
    let v = DiscPhysics.releaseVelocity(samples: samples, releaseTime: 0.21)
    T.check(abs(v.vy - (-40.0 / 0.05)) < 1e-6 && v.vx == 0, "release velocity from the last 80 ms (got \(v))")
    let held = DiscPhysics.releaseVelocity(samples: samples, releaseTime: 0.5)
    T.check(held.vx == 0 && held.vy == 0, "held still before release → no throw")
    let none = DiscPhysics.releaseVelocity(samples: [], releaseTime: 0)
    T.check(none.vx == 0 && none.vy == 0, "no samples → no throw")

    T.begin("egg look (drop, bounce, wobble)")
    var p = DiscFx.pose(held: true, releaseAge: -1, restAge: -1, seed: 0)
    T.check(p.height == 1 && abs(p.scale - DiscFx.heldScale) < 1e-12 && p.tilt == 0 && !p.settled, "held disc floats at 1.08×")
    p = DiscFx.pose(held: false, releaseAge: -1, restAge: -1, seed: 0)
    T.check(p.height == 0 && p.scale == 1, "disc in the hand lies on the board")
    var lastH = 2.0
    var fallOK = true
    var t = 0.0
    while t < DiscFx.fallTime {
        let q = DiscFx.pose(held: false, releaseAge: t, restAge: 0, seed: 0)
        if !(q.height < lastH && q.height >= 0 && q.scale >= 1 && q.scale <= DiscFx.heldScale && q.tilt == 0) { fallOK = false }
        lastH = q.height
        t += 0.01
    }
    T.check(fallOK, "fall: height decreases, scale 1…1.08, no wobble")
    T.check(abs(DiscFx.pose(held: false, releaseAge: DiscFx.fallTime / 2, restAge: 0, seed: 0).height - 0.75) < 1e-9,
            "fall is a gravity ease-in (half time → 3/4 height)")
    var minScale = 2.0
    t = 0
    while t < DiscFx.bounceTime + 0.05 {
        minScale = min(minScale, DiscFx.pose(held: false, releaseAge: DiscFx.fallTime + t, restAge: -1, seed: 0).scale)
        t += 0.002
    }
    T.check(abs(minScale - DiscFx.bounceScale) < 1e-3, "impact undershoots to 0.97 (got \(minScale))")
    var changes = 0, lastSign = 0, maxTilt = 0.0, visible = 0.0, settledEarly = false
    t = 0
    while t < DiscFx.wobbleTime {
        let q = DiscFx.pose(held: false, releaseAge: DiscFx.fallTime + t, restAge: 0.5 + t, seed: 1)
        if q.settled { settledEarly = true }
        maxTilt = max(maxTilt, abs(q.tilt))
        if abs(q.tilt) > 0.004 { visible = t }
        let sgn = q.tilt > 0 ? 1 : (q.tilt < 0 ? -1 : 0)
        if sgn != 0, lastSign != 0, sgn != lastSign { changes += 1 }
        if sgn != 0 { lastSign = sgn }
        t += 0.002
    }
    T.check(!settledEarly, "not settled while wobbling")
    T.check(maxTilt <= DiscFx.wobbleTilt + 1e-9 && maxTilt > 0.8 * DiscFx.wobbleTilt, "wobble amplitude ≤ 0.09")
    T.check((3...5).contains(changes / 2), "3–5 wobbles (got \(changes / 2))")
    T.check(visible >= 0.6 && visible <= 1.2, "wobble visible for 0.6–1.2 s (got \(visible))")
    p = DiscFx.pose(held: false, releaseAge: DiscFx.fallTime + DiscFx.wobbleTime + 0.01, restAge: 5, seed: 1)
    T.check(p.settled && p.tilt == 0, "settled after the wobble")
    let a0 = DiscFx.pose(held: false, releaseAge: DiscFx.fallTime + 0.1, restAge: 1, seed: 0.5).axis
    let a1 = DiscFx.pose(held: false, releaseAge: DiscFx.fallTime + 0.3, restAge: 1, seed: 0.5).axis
    T.check(abs(a1 - a0 - 0.2 * DiscFx.wobblePrecess) < 1e-9, "tilt axis precesses")
    p = DiscFx.pose(held: false, releaseAge: 3, restAge: -1, seed: 0)
    T.check(p.tilt == 0 && !p.settled, "a sliding disc does not wobble yet")
    p = DiscFx.pose(held: false, releaseAge: 3, restAge: 0, seed: 0)
    T.check(abs(p.tilt - DiscFx.wobbleTilt) < 1e-12, "wobble starts when the slide stops")
    p = DiscFx.pose(held: false, releaseAge: DiscFx.fallTime, restAge: DiscFx.fallTime, seed: 0)
    T.check(abs(p.tilt - DiscFx.wobbleTilt) < 1e-12, "a placed disc wobbles from impact")

    T.begin("egg icons")
    T.eq(AppIconCatalog.ids.count, 17, "default + 16 alternates")
    T.eq(AppIconCatalog.ids.first, "default", "default first")
    T.eq(Set(AppIconCatalog.ids).count, 17, "unique ids")
    for id in AppIconCatalog.ids {
        T.check(L10n.has(AppIconCatalog.nameKey(id)), "name for icon \(id)")
    }
    T.eq(L10n.string("icon_otter", .zhHans), "小水獭", "otter zh-Hans")
    T.eq(L10n.string("icon_wheat", .en), "Wheat", "wheat en")
}
