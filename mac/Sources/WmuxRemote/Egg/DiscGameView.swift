import SwiftUI
import WmuxCore

/// The "Cover the circle" window: the field (Canvas), a live coverage readout, the result card
/// and confetti. Colours follow the terminal palette setting (auto / dark / light).
struct DiscGameView: View {
    private var game: DiscGame { DiscGame.shared }
    @AppStorage(TerminalTheme.storageKey) private var themePref = "auto"
    @AppStorage(EggKeys.best) private var best = 0.0
    @Environment(\.colorScheme) private var colorScheme

    private var theme: String { EggPalette.theme(themePref, colorScheme) }
    private var dark: Bool { theme == "dark" }

    var body: some View {
        ZStack {
            TerminalTheme.background(theme)
            field
            hud
            if let r = game.result {
                VStack {
                    Spacer()
                    ResultCard(result: r, dark: dark) { game.reset() }
                        .padding(.horizontal, 36)
                        .padding(.bottom, 26)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            confetti.allowsHitTesting(false)
        }
        .frame(width: DiscGame.width, height: DiscGame.height)
        .animation(.spring(response: 0.42, dampingFraction: 0.82), value: game.result)
        .preferredColorScheme(EggPalette.scheme(themePref))
        .modifier(OneOffWindow(id: "egg-game"))
        .onAppear { game.reset() }
        .onDisappear { game.pause() }
    }

    // MARK: field

    private var field: some View {
        let g = game
        return Canvas { ctx, _ in
            let cx = g.centerX, cy = g.centerY, R = g.targetR
            let skin = DiscSkin.shared(dark: dark)
            let target = Path(ellipseIn: CGRect(x: cx - R, y: cy - R, width: 2 * R, height: 2 * R))
            // The target, printed on the board: a soft fill lit from the top left (its uncovered part
            // stays visible), faint print rings, a little inner shadow and a dashed rim.
            ctx.fill(target, with: .radialGradient(skin.targetFill, center: CGPoint(x: cx - 0.25 * R, y: cy - 0.3 * R),
                                                    startRadius: 0, endRadius: 1.35 * R))
            for k in [1.0 / 3, 2.0 / 3] {
                let rr = R * k
                ctx.stroke(Path(ellipseIn: CGRect(x: cx - rr, y: cy - rr, width: 2 * rr, height: 2 * rr)),
                           with: .color(EggPalette.target.opacity(0.18)), lineWidth: 1)
            }
            ctx.fill(target, with: .radialGradient(skin.targetInner, center: CGPoint(x: cx, y: cy), startRadius: 0, endRadius: R))
            ctx.stroke(target, with: .color(EggPalette.target.opacity(0.9)),
                       style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
            var cross = Path()
            cross.move(to: CGPoint(x: cx - 6, y: cy)); cross.addLine(to: CGPoint(x: cx + 6, y: cy))
            cross.move(to: CGPoint(x: cx, y: cy - 6)); cross.addLine(to: CGPoint(x: cx, y: cy + 6))
            ctx.stroke(cross, with: .color(EggPalette.target.opacity(0.7)), lineWidth: 1.2)

            // Thrown discs: shadows first (they follow each disc's height and tilt), then the discs.
            let short = g.bounds.shortSide
            for t in g.thrown {
                let pose = DiscFx.pose(held: false, releaseAge: t.body.releaseAge, restAge: t.body.restAge, seed: t.body.seed)
                drawShadow(&ctx, skin, x: t.body.x, y: t.body.y, r: t.body.r, pose: pose)
            }
            for t in g.thrown {
                let pose = DiscFx.pose(held: false, releaseAge: t.body.releaseAge, restAge: t.body.restAge, seed: t.body.seed)
                drawDisc(&ctx, skin, index: t.id, x: t.body.x, y: t.body.y, r: t.body.r, pose: pose,
                         vxN: t.body.vx / short, vyN: t.body.vy / short)
            }
            if let h = g.hand {
                // Slides up into the hand when it appears; floats above the board while held.
                let ease = 1 - pow(1 - g.handAppear, 3)
                let y = h.y + (1 - ease) * (h.r * 1.6)
                if g.dragging { drawAim(&ctx, from: CGPoint(x: h.x, y: y)) }
                let pose = DiscFx.pose(held: g.dragging, releaseAge: -1, restAge: -1, seed: 0)
                drawShadow(&ctx, skin, x: h.x, y: y, r: h.r, pose: pose)
                drawDisc(&ctx, skin, index: g.thrown.count, x: h.x, y: y, r: h.r, pose: pose, vxN: 0, vyN: 0)
                if !g.dragging, g.thrown.isEmpty {
                    // A hint chevron: drag up.
                    var chev = Path()
                    chev.move(to: CGPoint(x: h.x - 14, y: y - 2))
                    chev.addLine(to: CGPoint(x: h.x, y: y - 16))
                    chev.addLine(to: CGPoint(x: h.x + 14, y: y - 2))
                    ctx.stroke(chev, with: .color(.white.opacity(0.85)),
                               style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
                }
            }
        }
        .frame(width: DiscGame.width, height: DiscGame.height)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { v in
                    g.dragChanged(start: v.startLocation, location: v.location,
                                  time: v.time.timeIntervalSinceReferenceDate)
                }
                .onEnded { v in g.dragEnded(time: v.time.timeIntervalSinceReferenceDate) }
        )
    }

    /// The context in a disc's own frame: origin at its centre, scaled by the pose and squashed by
    /// its tilt along the (precessing) tilt axis. The true centre never moves.
    private func discFrame(_ ctx: GraphicsContext, x: Double, y: Double, pose: DiscPose) -> GraphicsContext {
        var c = ctx
        c.translateBy(x: x, y: y)
        c.rotate(by: .radians(pose.axis))
        c.scaleBy(x: pose.scale * (1 - abs(pose.tilt)), y: pose.scale)
        c.rotate(by: .radians(-pose.axis))
        return c
    }

    /// A disc's drop shadow: offset away from the light by its height, leaning with its tilt; a tight
    /// shadow on the board cross-faded with a wide faint one from height.
    private func drawShadow(_ ctx: inout GraphicsContext, _ skin: DiscSkin, x: Double, y: Double, r: Double, pose: DiscPose) {
        let h = pose.height
        let off = r * (DiscFx.shadowRestOffset + (DiscFx.shadowHeldOffset - DiscFx.shadowRestOffset) * h)
        let lean = pose.tilt * r * DiscFx.shadowTiltShift
        let sx = x - DiscFx.lightX * off + cos(pose.axis) * lean
        let sy = y - DiscFx.lightY * off + sin(pose.axis) * lean
        let a = skin.shadowAlpha * (1 + (DiscFx.shadowHeldAlpha - 1) * h)
        var c = discFrame(ctx, x: sx, y: sy, pose: pose)
        if h < 1 {
            let sr = r * (1 + DiscFx.shadowRestBlur)
            c.opacity = a * (1 - h)
            c.fill(Path(ellipseIn: CGRect(x: -sr, y: -sr, width: 2 * sr, height: 2 * sr)),
                   with: .radialGradient(skin.shadowSharp, center: .zero, startRadius: 0, endRadius: sr))
        }
        if h > 0 {
            let sr = r * (1 + DiscFx.shadowHeldBlur)
            c.opacity = a * h
            c.fill(Path(ellipseIn: CGRect(x: -sr, y: -sr, width: 2 * sr, height: 2 * sr)),
                   with: .radialGradient(skin.shadowSoft, center: .zero, startRadius: 0, endRadius: sr))
        }
    }

    /// A disc: translucent lit body, inner rim shadow, coloured edge, rim light and a specular glint
    /// that swings with the tilt and streaks along the motion (`vxN`, `vyN`: velocity in short sides
    /// per second).
    private func drawDisc(_ ctx: inout GraphicsContext, _ skin: DiscSkin, index: Int, x: Double, y: Double, r: Double,
                          pose: DiscPose, vxN: Double, vyN: Double) {
        let ci = ((index % 3) + 3) % 3
        let c = discFrame(ctx, x: x, y: y, pose: pose)
        let disc = Path(ellipseIn: CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r))
        var body = c
        body.opacity = DiscFx.discAlpha
        body.fill(disc, with: .radialGradient(skin.base[ci], center: CGPoint(x: -0.35 * r, y: -0.45 * r),
                                              startRadius: 0, endRadius: 1.5 * r))
        c.fill(disc, with: .radialGradient(skin.inner, center: .zero, startRadius: 0, endRadius: r))
        let e = r - 0.75
        c.stroke(Path(ellipseIn: CGRect(x: -e, y: -e, width: 2 * e, height: 2 * e)),
                 with: .color(skin.colors[ci].opacity(0.95)), lineWidth: 1.5)
        let rl = r - 1.6
        c.stroke(Path(ellipseIn: CGRect(x: -rl, y: -rl, width: 2 * rl, height: 2 * rl)),
                 with: .linearGradient(skin.rimLight, startPoint: CGPoint(x: -0.7 * r, y: -0.7 * r),
                                       endPoint: CGPoint(x: 0.7 * r, y: 0.7 * r)), lineWidth: 1.1)
        // Specular glint.
        let speed = (vxN * vxN + vyN * vyN).squareRoot()
        let streak = min(1, speed / DiscFx.glintStreakSpeed)
        let shift = pose.tilt * DiscFx.glintTiltShift * r
        var gx = DiscFx.glintX * r + cos(pose.axis) * shift
        var gy = DiscFx.glintY * r + sin(pose.axis) * shift
        var angle = 0.0
        if speed > 1e-4 {
            gx += vxN / speed * DiscFx.glintLead * r * streak
            gy += vyN / speed * DiscFx.glintLead * r * streak
            angle = atan2(vyN, vxN)
        }
        var gl = c
        gl.clip(to: disc)
        gl.translateBy(x: gx, y: gy)
        gl.rotate(by: .radians(angle))
        gl.scaleBy(x: 1 + DiscFx.glintStreak * streak, y: 1 - 0.35 * streak)
        let gr = DiscFx.glintR * r
        gl.fill(Path(ellipseIn: CGRect(x: -gr, y: -gr, width: 2 * gr, height: 2 * gr)),
                with: .radialGradient(skin.glint, center: .zero, startRadius: 0, endRadius: gr))
    }

    /// The drag trail and an arrow showing the direction and strength of the throw.
    private func drawAim(_ ctx: inout GraphicsContext, from p: CGPoint) {
        let g = game
        let s = g.samples
        if s.count > 1, let last = s.last {
            for i in 1..<s.count {
                let age = last.t - s[i].t
                let alpha = max(0, 0.45 - age * 2)
                var seg = Path()
                seg.move(to: CGPoint(x: s[i - 1].x, y: s[i - 1].y))
                seg.addLine(to: CGPoint(x: s[i].x, y: s[i].y))
                ctx.stroke(seg, with: .color(EggPalette.disc(g.thrown.count, dark: dark).opacity(alpha)),
                           style: StrokeStyle(lineWidth: 5, lineCap: .round))
            }
        }
        let v = g.aimVelocity
        let speed = hypot(v.vx, v.vy)
        guard speed > 60 else { return }
        let len = min(130, speed * 0.09)
        let ux = v.vx / speed, uy = v.vy / speed
        let tip = CGPoint(x: p.x + ux * len, y: p.y + uy * len)
        var arrow = Path()
        arrow.move(to: p)
        arrow.addLine(to: tip)
        let back = 12.0, wing = 7.0
        arrow.move(to: CGPoint(x: tip.x - ux * back - uy * wing, y: tip.y - uy * back + ux * wing))
        arrow.addLine(to: tip)
        arrow.addLine(to: CGPoint(x: tip.x - ux * back + uy * wing, y: tip.y - uy * back - ux * wing))
        let c: Color = dark ? .white.opacity(0.8) : .black.opacity(0.55)
        ctx.stroke(arrow, with: .color(c), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
    }

    // MARK: HUD

    private var hud: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.t("egg_title")).font(.title3.weight(.bold))
                    Text(game.thrown.isEmpty && game.phase == .aiming ? L10n.t("egg_instructions") : L10n.t("egg_goal"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                    // Discs still in hand.
                    HStack(spacing: 6) {
                        ForEach(0..<DiscGame.discCount, id: \.self) { i in
                            let left = i >= game.thrown.count
                            Circle()
                                .fill(EggPalette.disc(i, dark: dark).opacity(left ? 0.85 : 0.15))
                                .overlay(Circle().stroke(EggPalette.disc(i, dark: dark).opacity(left ? 1 : 0.5), lineWidth: 1))
                                .frame(width: 11, height: 11)
                        }
                    }
                    .padding(.top, 2)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 0) {
                    Text(Coverage.format(game.shownCoverage))
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .foregroundStyle(game.result?.perfect == true ? StatusColors.ok : Color.primary)
                    Text(L10n.t("egg_coverage")).font(.caption).foregroundStyle(.secondary)
                }
                .fixedSize()
            }
            Spacer()
        }
        .padding(.horizontal, 22)
        .padding(.top, 14)
        .allowsHitTesting(false)
    }

    // MARK: confetti

    private var confetti: some View {
        let g = game
        return Canvas { ctx, _ in
            let colors: [Color] = [EggPalette.disc(0, dark: dark), EggPalette.disc(1, dark: dark), EggPalette.disc(2, dark: dark),
                                   StatusColors.accent, StatusColors.ok, Color(red: 1, green: 0.85, blue: 0.3)]
            for p in g.confetti {
                let fade = max(0, min(1, (p.life - p.age) / 0.6))
                var c = ctx
                c.translateBy(x: p.x, y: p.y)
                c.rotate(by: .radians(p.angle))
                c.opacity = fade
                let rect = CGRect(x: -p.size / 2, y: -p.size / 4, width: p.size, height: p.size / 2)
                let path: Path
                switch p.shape {
                case 0: path = Path(rect)
                case 1: path = Path(ellipseIn: CGRect(x: -p.size / 3, y: -p.size / 3, width: p.size * 0.66, height: p.size * 0.66))
                default: path = Path(roundedRect: rect.insetBy(dx: 0, dy: -p.size / 6), cornerRadius: 1.5)
                }
                c.fill(path, with: .color(colors[p.color % colors.count]))
            }
        }
        .frame(width: DiscGame.width, height: DiscGame.height)
    }
}

/// After the third disc rests: score, best, and — at 100.0 % — the unlock.
private struct ResultCard: View {
    let result: DiscGame.Result
    let dark: Bool
    let again: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Text(L10n.t(result.perfect ? "egg_perfect" : "egg_result"))
                .font(.headline)
                .foregroundStyle(result.perfect ? StatusColors.ok : .secondary)
            Text(Coverage.format(result.score))
                .font(.system(size: 44, weight: .heavy, design: .rounded))
                .monospacedDigit()
            if result.newBest {
                Text(L10n.t("egg_new_best")).font(.subheadline.weight(.semibold)).foregroundStyle(StatusColors.accent)
            } else {
                Text(L10n.t("egg_best", Coverage.format(result.best))).font(.subheadline).foregroundStyle(.secondary)
            }
            if result.perfect {
                Text(L10n.t("egg_unlocked")).font(.body.weight(.semibold)).padding(.top, 2)
            }
            HStack(spacing: 10) {
                Button(L10n.t("egg_again"), action: again)
                    .keyboardShortcut(result.perfect ? nil : .defaultAction)
                if result.perfect {
                    Button(L10n.t("egg_choose_icon")) { EggCenter.showIconPicker() }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                }
            }
            .controlSize(.large)
            .padding(.top, 4)
        }
        .padding(.vertical, 16)
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
            .stroke(Color.primary.opacity(dark ? 0.12 : 0.08), lineWidth: 1))
        .shadow(color: .black.opacity(dark ? 0.4 : 0.15), radius: 18, y: 6)
    }
}

/// Everything the discs and the target are drawn with, built once per palette (light / dark).
/// Gradients are in fractions of the radius they are drawn at, so one set serves every size.
private struct DiscSkin {
    let colors: [Color]
    let base: [Gradient]
    let inner: Gradient
    let rimLight: Gradient
    let glint: Gradient
    let shadowSharp: Gradient
    let shadowSoft: Gradient
    let shadowAlpha: Double
    let targetFill: Gradient
    let targetInner: Gradient

    private static let light = DiscSkin(dark: false)
    private static let darkSkin = DiscSkin(dark: true)
    static func shared(dark: Bool) -> DiscSkin { dark ? darkSkin : light }

    private init(dark: Bool) {
        func mix(_ a: (Double, Double, Double), _ b: Double, _ t: Double) -> Color {
            Color(red: a.0 + (b - a.0) * t, green: a.1 + (b - a.1) * t, blue: a.2 + (b - a.2) * t)
        }
        let rgb = (0..<3).map { EggPalette.discRGB($0, dark: dark) }
        colors = rgb.map { Color(red: $0.0, green: $0.1, blue: $0.2) }
        base = rgb.map { c in
            Gradient(stops: [
                .init(color: mix(c, 1, dark ? 0.26 : 0.34), location: 0),
                .init(color: Color(red: c.0, green: c.1, blue: c.2), location: 0.5),
                .init(color: mix(c, 0, dark ? 0.34 : 0.22), location: 1),
            ])
        }
        inner = Gradient(stops: [
            .init(color: .clear, location: 0),
            .init(color: .clear, location: 0.78),
            .init(color: .black.opacity(dark ? 0.30 : 0.16), location: 1),
        ])
        rimLight = Gradient(stops: [
            .init(color: .white.opacity(dark ? 0.55 : 0.85), location: 0),
            .init(color: .white.opacity(0), location: 0.45),
            .init(color: .white.opacity(dark ? 0.08 : 0.12), location: 1),
        ])
        glint = Gradient(stops: [
            .init(color: .white.opacity(dark ? 0.42 : 0.62), location: 0),
            .init(color: .white.opacity(dark ? 0.14 : 0.22), location: 0.4),
            .init(color: .white.opacity(0), location: 1),
        ])
        func shadow(_ blur: Double) -> Gradient {
            Gradient(stops: [
                .init(color: .black, location: 0),
                .init(color: .black, location: (1 - 0.3 * blur) / (1 + blur)),
                .init(color: .black.opacity(0), location: 1),
            ])
        }
        shadowSharp = shadow(DiscFx.shadowRestBlur)
        shadowSoft = shadow(DiscFx.shadowHeldBlur)
        shadowAlpha = dark ? 0.50 : 0.22
        let t = EggPalette.target
        targetFill = Gradient(stops: [
            .init(color: t.opacity(dark ? 0.16 : 0.10), location: 0),
            .init(color: t.opacity(dark ? 0.24 : 0.24), location: 1),
        ])
        targetInner = Gradient(stops: [
            .init(color: .clear, location: 0),
            .init(color: .clear, location: 0.84),
            .init(color: .black.opacity(dark ? 0.28 : 0.10), location: 1),
        ])
    }
}
