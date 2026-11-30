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
    let game = Coverage.percent(targetR: R, discs: Coverage.optimalThree(targetR: R, r: Coverage.discRatio * R))
    T.eq(Coverage.displayPercent(game), 100, "optimal with the game's r = 0.89R shows 100.0")
    let rotated = Coverage.percent(targetR: R, discs: Coverage.optimalThree(targetR: R, r: Coverage.discRatio * R, rotation: 0.3))
    T.check(Coverage.isPerfect(rotated), "rotation does not matter")
    // Too small discs cannot cover it, wherever they are.
    let small = Coverage.percent(targetR: R, discs: Coverage.optimalThree(targetR: R, r: 0.8 * R))
    T.check(small < 99.5, "r = 0.8R cannot reach 100 % (got \(small))")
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
        var b = DiscBody(x: 260, y: 600, r: 0.89 * 156)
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
