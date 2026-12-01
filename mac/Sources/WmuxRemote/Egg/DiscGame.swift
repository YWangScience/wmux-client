import AppKit
import Foundation
import Observation
import QuartzCore
import WmuxCore

/// "Cover the circle": the game state and its 60 Hz simulation (physics and maths in WmuxCore).
/// Field coordinates are points, origin top-left, y down; the field has a fixed size.
@MainActor
@Observable
final class DiscGame {
    static let shared = DiscGame()

    enum Phase: Equatable { case aiming, sliding, finished }

    struct Thrown: Identifiable {
        let id: Int
        var body: DiscBody
    }

    struct Result: Equatable {
        let score: Double        // shown value (rounded up to 0.1 %)
        let best: Double
        let newBest: Bool
        let perfect: Bool
    }

    struct Particle {
        var x, y, vx, vy, angle, spin, size: Double
        var color: Int
        var shape: Int
        var age: Double = 0
        var life: Double
    }

    // Geometry.
    static let width = 520.0
    static let height = 740.0
    let bounds = FieldBounds(left: 0, top: 0, right: DiscGame.width, bottom: DiscGame.height)
    /// Target radius: its diameter is 60 % of the field's short side.
    var targetR: Double { min(Self.width, Self.height) * 0.30 }
    var discR: Double { targetR * Coverage.discRatio }
    var centerX: Double { Self.width / 2 }
    var centerY: Double { Self.height * 0.38 }
    var handRestX: Double { Self.width / 2 }
    var handRestY: Double { Self.height - discR - 14 }
    static let discCount = 3
    /// A drag that moved the held disc less than this (points) puts it back in the hand.
    static let slop = 6.0

    // State.
    private(set) var phase: Phase = .aiming
    private(set) var thrown: [Thrown] = []
    /// The waiting disc ("hand"), nil while one slides or after the last one.
    private(set) var hand: DiscBody?
    /// 0 → 1 while a new disc slides into the hand.
    private(set) var handAppear = 1.0
    private(set) var dragging = false
    /// Recent pointer samples while dragging (seconds, field points) — the throw's velocity and the
    /// aim trail.
    private(set) var samples: [(t: Double, x: Double, y: Double)] = []
    private(set) var coverage = 0.0          // exact percent of the target covered
    private(set) var result: Result?
    private(set) var confetti: [Particle] = []
    /// Bumped on every reset (views restart their entrance animations).
    private(set) var round = 0

    @ObservationIgnored private var grabDX = 0.0
    @ObservationIgnored private var grabDY = 0.0
    @ObservationIgnored private var dragStartX = 0.0
    @ObservationIgnored private var dragStartY = 0.0
    /// Test only (`eggslow <n>` debug command): run the game n× slower, for screenshots.
    @ObservationIgnored var timeScale = 1.0
    @ObservationIgnored private var ignoringGesture = false
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastTick: CFTimeInterval?

    private init() { reset() }

    var shownCoverage: Double { Coverage.displayPercent(coverage) }
    var discsLeft: Int { Self.discCount - thrown.count }

    // MARK: game flow

    func reset() {
        thrown = []
        coverage = 0
        result = nil
        confetti = []
        dragging = false
        samples = []
        phase = .aiming
        round += 1
        newHand()
    }

    private func newHand() {
        hand = DiscBody(x: handRestX, y: handRestY, r: discR)
        handAppear = 0
        startTicking()
    }

    // MARK: pointer (field coordinates, time in seconds)

    func dragChanged(start: CGPoint, location: CGPoint, time: Double) {
        if !dragging {
            if ignoringGesture { return }
            guard phase == .aiming, let h = hand,
                  hypot(start.x - h.x, start.y - h.y) <= h.r * 1.08 else {
                ignoringGesture = true
                return
            }
            dragging = true
            handAppear = 1
            grabDX = h.x - start.x
            grabDY = h.y - start.y
            dragStartX = h.x
            dragStartY = h.y
            samples = []
        }
        guard var h = hand else { return }
        // Anywhere on the field: placing a disc is allowed, so is throwing it.
        h.x = min(max(location.x + grabDX, discR), Self.width - discR)
        h.y = min(max(location.y + grabDY, discR), Self.height - discR)
        hand = h
        samples.append((time, location.x, location.y))
        // Keep ~0.25 s of samples (the trail and the release velocity).
        if let last = samples.last { samples.removeAll { last.t - $0.t > 0.25 } }
    }

    func dragEnded(time: Double) {
        defer {
            ignoringGesture = false
            dragging = false
        }
        guard dragging, hand != nil else { return }
        let v = DiscPhysics.releaseVelocity(samples: samples, releaseTime: time)
        samples = []
        throwHand(vx: v.vx, vy: v.vy)
    }

    /// Release the held disc with a velocity (pt/s): it drops onto the board where it is and slides
    /// with that velocity (a slow release simply places it, a flick throws it). A drag that barely
    /// moved the disc puts it back in the hand.
    func throwHand(vx: Double, vy: Double, force: Bool = false) {
        guard phase == .aiming, var h = hand else { return }
        if !force, hypot(h.x - dragStartX, h.y - dragStartY) < Self.slop {
            h.x = handRestX
            h.y = handRestY
            hand = h
            handAppear = 0.6
            startTicking()
            return
        }
        DiscPhysics.launch(&h, vx: vx, vy: vy, bounds: bounds)
        h.releaseAge = 0
        h.restAge = -1
        h.seed = Double.random(in: 0..<(2 * Double.pi))
        thrown.append(Thrown(id: thrown.count, body: h))
        hand = nil
        phase = .sliding
        startTicking()
    }

    /// Current pointer velocity while dragging (for the aim arrow).
    var aimVelocity: (vx: Double, vy: Double) {
        guard dragging, let last = samples.last else { return (0, 0) }
        return DiscPhysics.releaseVelocity(samples: samples, releaseTime: last.t)
    }

    // MARK: test hooks

    /// Drop all three discs on the best symmetric arrangement (`Coverage.optimalThree`; test-only
    /// debug command). They fall, land and settle like placed discs.
    func solve(rotation: Double = Double.pi / 2) {
        let opt = Coverage.optimalThree(targetR: targetR, r: discR, rotation: rotation)
        thrown = opt.enumerated().map { i, d in
            var b = DiscBody(x: centerX + d.x, y: centerY + d.y, r: discR)
            b.releaseAge = 0
            b.seed = Double.random(in: 0..<(2 * Double.pi))
            return Thrown(id: i, body: b)
        }
        hand = nil
        dragging = false
        phase = .sliding
        updateCoverage()
        startTicking()
    }

    /// Test only: pick up the waiting disc and hold it with its centre at (x, y) (field points).
    func debugHold(x: Double, y: Double) {
        guard phase == .aiming, let h = hand else { return }
        if !dragging {
            dragging = true
            handAppear = 1
            dragStartX = h.x
            dragStartY = h.y
            grabDX = 0
            grabDY = 0
            samples = []
        }
        dragChanged(start: CGPoint(x: h.x, y: h.y), location: CGPoint(x: x, y: y), time: CACurrentMediaTime())
    }

    /// Test only: let go of a held disc with a velocity (pt/s); 0 0 places it.
    func debugRelease(vx: Double, vy: Double) {
        guard dragging else { return }
        dragging = false
        ignoringGesture = false
        samples = []
        throwHand(vx: vx, vy: vy)
    }

    func stateDump() -> [String: Any] {
        [
            "phase": "\(phase)",
            "coverage": coverage,
            "shown": shownCoverage,
            "thrown": thrown.map { t -> [String: Any] in
                let p = DiscFx.pose(held: false, releaseAge: t.body.releaseAge, restAge: t.body.restAge, seed: t.body.seed)
                return ["x": t.body.x, "y": t.body.y, "resting": t.body.resting, "height": p.height,
                        "tilt": p.tilt, "settled": p.settled]
            },
            "hand": hand.map { ["x": $0.x, "y": $0.y] } ?? NSNull(),
            "result": result.map { ["score": $0.score, "best": $0.best, "newBest": $0.newBest, "perfect": $0.perfect] } ?? NSNull(),
            "confetti": confetti.count,
            "unlocked": UserDefaults.standard.bool(forKey: EggKeys.unlocked),
            "icon": AppIcons.current,
        ]
    }

    // MARK: simulation

    private func startTicking() {
        guard timer == nil else { return }
        lastTick = nil
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { _ in
            MainActor.assumeIsolated { DiscGame.shared.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopTicking() {
        timer?.invalidate()
        timer = nil
        lastTick = nil
    }

    /// Stop the clock (window closed).
    func pause() { stopTicking() }

    private func tick() {
        let now = CACurrentMediaTime()
        let dt = (lastTick.map { min(now - $0, 0.05) } ?? (1.0 / 60)) * timeScale
        lastTick = now
        var busy = false

        if handAppear < 1 {
            handAppear = min(1, handAppear + dt / 0.35)
            busy = true
        }

        // Every thrown disc: its fall / wobble clock and, while it slides, its physics.
        var moved = false
        var landed = true
        var settled = true
        if phase != .finished {
            var all = thrown
            for i in all.indices {
                var b = all[i].body
                if b.releaseAge >= 0 { b.releaseAge += dt }
                if !b.resting {
                    DiscPhysics.advance(&b, dt: dt, bounds: bounds)
                    moved = true
                }
                if b.resting { b.restAge = b.restAge < 0 ? 0 : b.restAge + dt }
                if !b.resting || b.releaseAge < DiscFx.fallTime { landed = false }
                if !DiscFx.pose(held: false, releaseAge: b.releaseAge, restAge: b.restAge, seed: b.seed).settled { settled = false }
                all[i].body = b
            }
            if !all.isEmpty { thrown = all }
            if moved { updateCoverage() }
            if !settled { busy = true }
        }

        // The next disc comes as soon as the last one has landed and stopped; the round is scored
        // only once every disc has finished wobbling.
        if phase == .sliding {
            busy = true
            if landed {
                if thrown.count < Self.discCount {
                    phase = .aiming
                    newHand()
                } else if settled {
                    finish()
                    busy = !confetti.isEmpty
                }
            }
        }

        if !confetti.isEmpty {
            let g = 420.0 // light paper: low gravity, strong air drag (terminal speed ≈ 190 pt/s)
            for i in confetti.indices {
                confetti[i].vy += g * dt
                confetti[i].vx *= exp(-2.2 * dt)
                confetti[i].vy *= exp(-2.2 * dt)
                confetti[i].x += confetti[i].vx * dt
                confetti[i].y += confetti[i].vy * dt
                confetti[i].angle += confetti[i].spin * dt
                confetti[i].age += dt
            }
            confetti.removeAll { $0.age > $0.life || $0.y > Self.height + 40 }
            busy = busy || !confetti.isEmpty
        }

        if !busy { stopTicking() }
    }

    private func updateCoverage() {
        let discs = thrown.map { Disc(x: $0.body.x - centerX, y: $0.body.y - centerY, r: $0.body.r) }
        coverage = Coverage.percent(targetR: targetR, discs: discs)
    }

    private func finish() {
        phase = .finished
        updateCoverage()
        let score = shownCoverage
        let d = UserDefaults.standard
        let old = d.double(forKey: EggKeys.best)
        let newBest = score > old
        if newBest { d.set(score, forKey: EggKeys.best) }
        let perfect = Coverage.isPerfect(coverage)
        if perfect { d.set(true, forKey: EggKeys.unlocked) }
        result = Result(score: score, best: max(old, score), newBest: newBest && old > 0, perfect: perfect)
        if perfect { celebrate() }
    }

    private func celebrate() {
        var parts: [Particle] = []
        // A burst from the target, and a shower from the top edge.
        for _ in 0..<110 {
            let a = Double.random(in: 0..<(2 * Double.pi))
            let s = Double.random(in: 220...560)
            parts.append(Particle(x: centerX, y: centerY, vx: cos(a) * s, vy: sin(a) * s - 260,
                                  angle: Double.random(in: 0..<6.3), spin: Double.random(in: -9...9),
                                  size: Double.random(in: 5...10), color: Int.random(in: 0..<6),
                                  shape: Int.random(in: 0..<3), life: Double.random(in: 2.8...4.0)))
        }
        for _ in 0..<90 {
            parts.append(Particle(x: Double.random(in: 0...Self.width), y: Double.random(in: -360 ... -10),
                                  vx: Double.random(in: -60...60), vy: Double.random(in: 20...120),
                                  angle: Double.random(in: 0..<6.3), spin: Double.random(in: -7...7),
                                  size: Double.random(in: 5...9), color: Int.random(in: 0..<6),
                                  shape: Int.random(in: 0..<3), life: Double.random(in: 4.0...5.5)))
        }
        confetti = parts
        startTicking()
    }
}
