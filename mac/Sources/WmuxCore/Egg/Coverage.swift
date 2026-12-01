import Foundation

// "Cover the circle" (the About window's hidden game): pure maths and physics, no UI. Mirrors the
// Android app's egg/Coverage.kt and egg/DiscPhysics.kt so both platforms score and feel the same.

/// A disc in the target's frame: centre (`x`, `y`) relative to the target centre, radius `r`.
public struct Disc: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var r: Double
    public init(x: Double, y: Double, r: Double) {
        self.x = x
        self.y = y
        self.r = r
    }
}

public enum Coverage {
    /// Angles sampled around the target centre (the spec asks for at least 2048).
    public static let defaultAngles = 2048

    /// The game's disc radius relative to the target's. Three discs need at least ≈ 0.845 R to be
    /// able to reach the shown 100.0 % (≥ 99.9 % exactly, see `displayPercent`); at 0.846 R the best
    /// symmetric layout covers ≈ 99.913 %, so a perfect score needs every disc within ~0.5 % of R of
    /// its ideal spot (√3/2 ≈ 0.866 R would be needed to cover the circle completely).
    /// Same value as the Android app's `Coverage.DISC_RATIO`.
    public static let discRatio = 0.846

    /// Fraction (0…1) of the target circle of radius `targetR` (centred at the origin) covered by the
    /// union of `discs`. Exact along each ray, integrated over `angles` rays in polar coordinates:
    /// every ray from the centre meets each disc in one chord interval [a, b]; the union of those
    /// intervals, clipped to [0, R], contributes ∫ρ dρ = Σ (b² − a²) / 2, and
    /// area = Σ_θ Δθ · Σ (b² − a²) / 2 (midpoint rule in θ).
    public static func fraction(targetR: Double, discs: [Disc], angles: Int = defaultAngles) -> Double {
        guard targetR > 0, !discs.isEmpty, angles > 0 else { return 0 }
        let n = discs.count
        var lo = [Double](repeating: 0, count: n)
        var hi = [Double](repeating: 0, count: n)
        var order = [Int](repeating: 0, count: n)
        let dTheta = 2 * Double.pi / Double(angles)
        var integral = 0.0
        for k in 0..<angles {
            let theta = (Double(k) + 0.5) * dTheta
            let ux = cos(theta), uy = sin(theta)
            // Chord of the ray p(ρ) = ρ·u (ρ ≥ 0) through each disc: |ρu − c|² ≤ r².
            var m = 0
            for d in discs {
                let proj = d.x * ux + d.y * uy
                let dist2 = d.x * d.x + d.y * d.y
                let disc = proj * proj - (dist2 - d.r * d.r)
                if disc < 0 { continue }
                let s = disc.squareRoot()
                let a = max(0, proj - s)
                let b = min(targetR, proj + s)
                if b <= a { continue }
                lo[m] = a
                hi[m] = b
                m += 1
            }
            if m == 0 { continue }
            // Insertion-sort the (few) intervals by start, then merge.
            for i in 0..<m { order[i] = i }
            if m > 1 {
                for i in 1..<m {
                    let cur = order[i]
                    var j = i - 1
                    while j >= 0, lo[order[j]] > lo[cur] {
                        order[j + 1] = order[j]
                        j -= 1
                    }
                    order[j + 1] = cur
                }
            }
            var sum = 0.0
            var curA = lo[order[0]], curB = hi[order[0]]
            if m > 1 {
                for i in 1..<m {
                    let idx = order[i]
                    if lo[idx] <= curB {
                        if hi[idx] > curB { curB = hi[idx] }
                    } else {
                        sum += (curB * curB - curA * curA) / 2
                        curA = lo[idx]
                        curB = hi[idx]
                    }
                }
            }
            sum += (curB * curB - curA * curA) / 2
            integral += sum
        }
        let area = integral * dTheta
        return min(1, max(0, area / (Double.pi * targetR * targetR)))
    }

    /// Coverage in percent (0…100).
    public static func percent(targetR: Double, discs: [Disc], angles: Int = defaultAngles) -> Double {
        fraction(targetR: targetR, discs: discs, angles: angles) * 100
    }

    /// The shown value: one decimal, always rounded **up** to the next 0.1 % (99.91 → 100.0,
    /// 42.01 → 42.1), with a tiny epsilon so an exact 42.0 stays 42.0 despite floating-point noise.
    public static func displayPercent(_ percent: Double) -> Double {
        let v = (((percent - 1e-9) * 10).rounded(.up)) / 10
        return v <= 0 ? 0 : min(100, v) // never -0.0 ("-0.0%")
    }

    /// True when the shown value reads 100.0 %: the unlock condition.
    public static func isPerfect(_ percent: Double) -> Bool { displayPercent(percent) >= 100 }

    /// A shown value (already rounded by `displayPercent`) as "42.1%" / "42,1 %" for the UI language.
    public static func format(_ shown: Double, _ lang: L10n.Lang = L10n.lang) -> String {
        let f = NumberFormatter()
        f.locale = Locale(identifier: lang.rawValue)
        f.numberStyle = .percent
        f.minimumFractionDigits = 1
        f.maximumFractionDigits = 1
        return f.string(from: NSNumber(value: shown / 100)) ?? String(format: "%.1f%%", shown)
    }

    /// The best symmetric way to cover a circle of radius `targetR` with three equal discs of radius
    /// `r`: centres 120° apart at `distance` from the target centre. For r ≥ √3/2·R the classic
    /// layout (distance R/2, the midpoints of the inscribed triangle's sides) covers everything; for
    /// the game's smaller discs the best distance is found by `bestDistanceRatio` (≈ 0.511 R for
    /// r = 0.846 R). Used by tests and the test-only "solve" debug command.
    public static func optimalThree(targetR: Double, r: Double, rotation: Double = Double.pi / 2,
                                    distance: Double? = nil) -> [Disc] {
        let d = distance ?? targetR * bestDistanceRatio(r / targetR)
        return (0..<3).map { i in
            let a = rotation + Double(i) * 2 * Double.pi / 3
            return Disc(x: d * cos(a), y: d * sin(a), r: r)
        }
    }

    /// The centre distance (in units of R) that maximises the coverage of the symmetric 3-disc
    /// layout with discs of radius `ratio`·R: a golden-section search over [0.3, 0.7] using `percent`.
    public static func bestDistanceRatio(_ ratio: Double) -> Double {
        func f(_ d: Double) -> Double {
            percent(targetR: 1, discs: (0..<3).map { i in
                let a = Double.pi / 2 + Double(i) * 2 * Double.pi / 3
                return Disc(x: d * cos(a), y: d * sin(a), r: ratio)
            })
        }
        let g = (5.0.squareRoot() - 1) / 2
        var lo = 0.3, hi = 0.7
        var a = hi - g * (hi - lo), b = lo + g * (hi - lo)
        var fa = f(a), fb = f(b)
        for _ in 0..<40 {
            if fa < fb {
                lo = a; a = b; fa = fb; b = lo + g * (hi - lo); fb = f(b)
            } else {
                hi = b; b = a; fb = fa; a = hi - g * (hi - lo); fa = f(a)
            }
        }
        return (lo + hi) / 2
    }
}

// MARK: - Look

/// A disc's look at one instant (purely cosmetic: coverage always uses the true centre and radius).
public struct DiscPose: Equatable, Sendable {
    /// 0 = on the board, 1 = held above it.
    public var height = 0.0
    /// Drawn size relative to the true radius (held discs float larger, impact undershoots).
    public var scale = 1.0
    /// Signed tilt while settling: the disc is squashed by |tilt| along `axis`; the sign says which side dips.
    public var tilt = 0.0
    /// Tilt axis direction in radians (precesses while the disc wobbles).
    public var axis = 0.0
    /// Released, landed, stopped and done wobbling: only then is the round scored.
    public var settled = false
    public init() {}
}

/// "Cover the circle" look and feel, shared constants (same values as the Android app's
/// egg/Coverage.kt `DiscFx`). Lengths are fractions of the disc radius r, times in seconds.
///
/// A held disc floats above the board (`heldScale`, wide faint shadow). On release it falls for
/// `fallTime` (gravity ease-in, height = 1 − u²), lands with a small undershoot to `bounceScale`
/// over `bounceTime`, and once it has stopped sliding it wobbles like a settling coin: a damped tilt
/// oscillation at `wobbleFreq` Hz decaying at `wobbleDecay`/s and faded out over `wobbleTime`,
/// drawn as a squash along an axis that precesses at `wobblePrecess` rad/s.
public enum DiscFx {
    public static let discAlpha = 0.55
    public static let heldScale = 1.08
    public static let fallTime = 0.26
    public static let bounceTime = 0.16
    public static let bounceScale = 0.97
    public static let wobbleTime = 1.0
    public static let wobbleFreq = 4.0
    public static let wobbleTilt = 0.09
    public static let wobbleDecay = 2.2
    public static let wobblePrecess = 7.5

    /// Light comes from the top left (unit vector towards the light, y down).
    public static let lightX = -0.6
    public static let lightY = -0.8

    /// Drop shadow: offset away from the light, blur and strength, on the board → held.
    public static let shadowRestOffset = 0.04
    public static let shadowHeldOffset = 0.20
    public static let shadowRestBlur = 0.10
    public static let shadowHeldBlur = 0.42
    public static let shadowHeldAlpha = 0.45
    /// How far the shadow follows the tilt (× tilt × r).
    public static let shadowTiltShift = 0.6

    /// Specular glint: rest position (towards the light), radius, shift with tilt, streak with speed.
    public static let glintX = -0.36
    public static let glintY = -0.42
    public static let glintR = 0.34
    public static let glintTiltShift = 2.2
    /// Glint elongation at full streak; full streak at `glintStreakSpeed` × short side per second.
    public static let glintStreak = 0.9
    public static let glintStreakSpeed = 2.0
    /// How far a moving glint leans into the motion (× r at full streak).
    public static let glintLead = 0.12

    /// The pose of a disc. `held`: being dragged (only while `releaseAge` < 0). `releaseAge`: seconds
    /// since it left the hand (< 0 while still in the hand). `restAge`: seconds since its slide
    /// stopped (< 0 while sliding). `seed`: initial tilt axis (radians), random per throw.
    public static func pose(held: Bool, releaseAge: Double, restAge: Double, seed: Double) -> DiscPose {
        var out = DiscPose()
        out.axis = seed
        if releaseAge < 0 {
            out.height = held ? 1 : 0
            out.scale = 1 + (heldScale - 1) * out.height
            return out
        }
        if releaseAge < fallTime {
            let u = releaseAge / fallTime
            out.height = 1 - u * u
            out.scale = 1 + (heldScale - 1) * out.height
            return out
        }
        out.height = 0
        let impact = releaseAge - fallTime
        out.scale = impact < bounceTime ? 1 - (1 - bounceScale) * sin(Double.pi * impact / bounceTime) : 1
        if restAge < 0 { return out }
        let w = min(impact, restAge)
        if w >= wobbleTime {
            out.axis = seed + wobblePrecess * wobbleTime
            out.settled = impact >= bounceTime
            return out
        }
        let f = w / wobbleTime
        let env = exp(-wobbleDecay * w) * (1 - f * f * f * f)
        out.tilt = wobbleTilt * env * cos(2 * Double.pi * wobbleFreq * w)
        out.axis = seed + wobblePrecess * w
        return out
    }
}

// MARK: - Physics

/// A thrown disc in field points (y grows downward, like the screen).
public struct DiscBody: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var r: Double
    public var vx: Double = 0
    public var vy: Double = 0
    public var resting = true
    public var speed: Double { (vx * vx + vy * vy).squareRoot() }
    // Look only (see DiscFx): seconds since release (< 0 while in the hand), seconds since the
    // slide stopped (< 0 while sliding), and the initial wobble axis.
    public var releaseAge = -1.0
    public var restAge = -1.0
    public var seed = 0.0
    public init(x: Double, y: Double, r: Double) {
        self.x = x
        self.y = y
        self.r = r
    }
}

/// Play-field bounds the discs bounce off (their edge, not their centre).
public struct FieldBounds: Equatable, Sendable {
    public var left, top, right, bottom: Double
    public init(left: Double, top: Double, right: Double, bottom: Double) {
        self.left = left
        self.top = top
        self.right = right
        self.bottom = bottom
    }
    public var shortSide: Double { min(right - left, bottom - top) }
}

/// Slide physics for a released disc:
/// - exponential friction (`friction` per second) plus a small constant drag (`drag` × short side
///   per second²) so a slide ends crisply instead of creeping: a typical flick stops in ~0.6–1.2 s;
/// - a launch speed cap of `maxSpeed` × short side per second;
/// - soft edges: crossing a field edge reflects the outward velocity with `restitution` and eases
///   the disc back inside at `softness` per second (no hard snap);
/// - the disc rests when slower than `stopSpeed` × short side per second and fully inside.
public enum DiscPhysics {
    public static let friction = 4.2
    public static let drag = 0.25
    public static let maxSpeed = 5.0
    public static let restitution = 0.45
    public static let softness = 14.0
    public static let stopSpeed = 0.02
    /// Fixed sub-step for stable integration whatever the display refresh rate.
    public static let step = 1.0 / 240

    public static func launch(_ b: inout DiscBody, vx: Double, vy: Double, bounds: FieldBounds) {
        let cap = maxSpeed * bounds.shortSide
        let s = (vx * vx + vy * vy).squareRoot()
        let k = s > cap && s > 0 ? cap / s : 1
        b.vx = vx * k
        b.vy = vy * k
        b.resting = false
    }

    /// Advance `b` by `dt` seconds (internally sub-stepped). Returns true while it still moves.
    @discardableResult
    public static func advance(_ b: inout DiscBody, dt: Double, bounds: FieldBounds) -> Bool {
        if b.resting { return false }
        var left = min(dt, 0.1)
        while left > 0, !b.resting {
            let h = min(step, left)
            stepOnce(&b, h, bounds)
            left -= h
        }
        return !b.resting
    }

    private static func stepOnce(_ b: inout DiscBody, _ h: Double, _ bounds: FieldBounds) {
        let short = bounds.shortSide
        // Friction: exponential decay, then a constant drag opposite to the motion.
        let decay = exp(-friction * h)
        b.vx *= decay
        b.vy *= decay
        let s = b.speed
        if s > 0 {
            let drop = drag * short * h
            let k = s > drop ? (s - drop) / s : 0
            b.vx *= k
            b.vy *= k
        }
        b.x += b.vx * h
        b.y += b.vy * h

        // Soft edges.
        let ease = min(1, softness * h)
        var outside = false
        let penL = bounds.left - (b.x - b.r)
        let penR = (b.x + b.r) - bounds.right
        let penT = bounds.top - (b.y - b.r)
        let penB = (b.y + b.r) - bounds.bottom
        if penL > 0 { if b.vx < 0 { b.vx = -b.vx * restitution }; b.x += penL * ease; outside = true }
        if penR > 0 { if b.vx > 0 { b.vx = -b.vx * restitution }; b.x -= penR * ease; outside = true }
        if penT > 0 { if b.vy < 0 { b.vy = -b.vy * restitution }; b.y += penT * ease; outside = true }
        if penB > 0 { if b.vy > 0 { b.vy = -b.vy * restitution }; b.y -= penB * ease; outside = true }
        // Inside (within half a point) and slow: rest.
        if b.speed < stopSpeed * short, !outside || max(penL, penR, penT, penB) < 0.5 {
            b.vx = 0
            b.vy = 0
            b.resting = true
        }
    }

    /// Release velocity of a drag from its recent samples (time in seconds, positions in points):
    /// the displacement over the last `window` seconds before the last sample, divided by its
    /// duration. A pointer held still for more than `holdLimit` before release throws nothing.
    public static func releaseVelocity(samples: [(t: Double, x: Double, y: Double)], releaseTime: Double,
                                       window: Double = 0.08, holdLimit: Double = 0.07) -> (vx: Double, vy: Double) {
        guard let last = samples.last, releaseTime - last.t <= holdLimit else { return (0, 0) }
        var first = last
        for s in samples.reversed() {
            if last.t - s.t > window { break }
            first = s
        }
        let dt = last.t - first.t
        guard dt > 0.004 else { return (0, 0) }
        return ((last.x - first.x) / dt, (last.y - first.y) / dt)
    }
}

/// The alternate app icons the game unlocks ("default" = the bundle's own icon).
public enum AppIconCatalog {
    public static let ids = ["default", "cute", "cool", "gold", "silver", "macaron", "minimal", "sparkle", "neon",
                             "flower", "fruit", "robot", "otter", "wheat", "pixel", "galaxy", "ocean"]
    /// L10n key of an icon's name.
    public static func nameKey(_ id: String) -> String { "icon_\(id)" }
}
