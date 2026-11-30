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
            let target = Path(ellipseIn: CGRect(x: cx - R, y: cy - R, width: 2 * R, height: 2 * R))
            // The target: a soft fill whose uncovered part stays visible, and a dashed rim.
            ctx.fill(target, with: .color(EggPalette.target.opacity(dark ? 0.22 : 0.20)))
            ctx.stroke(target, with: .color(EggPalette.target.opacity(0.9)),
                       style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
            var cross = Path()
            cross.move(to: CGPoint(x: cx - 6, y: cy)); cross.addLine(to: CGPoint(x: cx + 6, y: cy))
            cross.move(to: CGPoint(x: cx, y: cy - 6)); cross.addLine(to: CGPoint(x: cx, y: cy + 6))
            ctx.stroke(cross, with: .color(EggPalette.target.opacity(0.7)), lineWidth: 1.2)

            for t in g.thrown {
                drawDisc(&ctx, x: t.body.x, y: t.body.y, r: t.body.r, color: EggPalette.disc(t.id, dark: dark),
                         lifted: !t.body.resting)
            }
            if let h = g.hand {
                // Slides up into the hand when it appears.
                let ease = 1 - pow(1 - g.handAppear, 3)
                let y = h.y + (1 - ease) * (h.r * 1.6)
                if g.dragging { drawAim(&ctx, from: CGPoint(x: h.x, y: y)) }
                drawDisc(&ctx, x: h.x, y: y, r: h.r, color: EggPalette.disc(g.thrown.count, dark: dark), lifted: g.dragging)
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

    private func drawDisc(_ ctx: inout GraphicsContext, x: Double, y: Double, r: Double, color: Color, lifted: Bool) {
        let rect = CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)
        let disc = Path(ellipseIn: rect)
        if lifted {
            var shadow = ctx
            shadow.addFilter(.blur(radius: 10))
            shadow.fill(Path(ellipseIn: rect.offsetBy(dx: 0, dy: 8)), with: .color(.black.opacity(dark ? 0.45 : 0.18)))
        }
        ctx.fill(disc, with: .color(color.opacity(0.55)))
        ctx.stroke(disc, with: .color(color.opacity(0.95)), lineWidth: 1.6)
        // A small sheen so the discs read as objects.
        let sheen = Path(ellipseIn: CGRect(x: x - r * 0.55, y: y - r * 0.78, width: r * 0.7, height: r * 0.34))
        ctx.fill(sheen, with: .color(.white.opacity(dark ? 0.10 : 0.16)))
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
