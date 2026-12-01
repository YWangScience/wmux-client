# Easter egg: disc game + alternate app icons (Android + Mac)

## About page
- New "About wmux Remote" screen/window: app icon, name, version (versionName / CFBundleShortVersionString
  + build), one line "A remote client for wmux", a "Source code" link (localized in the 10 languages) to
  this project's repository https://github.com/YWangScience/wmux-client (URL shown underneath), open-source
  credits (xterm.js MIT, JetBrains Mono / Noto / DejaVu OFL, Symbols Nerd Font MIT, wmux MIT with its link
  https://github.com/openwong2kim/wmux as a secondary line — the files in app/src/main/assets/terminal/licenses/),
  and (once unlocked) the best game score.
- Android: reachable from the Settings dialog ("About"). Mac: replaces the standard "About wmux Remote" item
  of the app menu with this window.
- **Tapping the version 5 times** (within ~3 s between taps) starts the game. After the 2nd tap show a
  transient hint like Android's developer options: "3 more taps…" (localized). Taps are counted again from
  zero after the game closes.

## Game: "Cover the circle" (盖圆)
- A target circle of radius R in the middle of the play field (≈ 60 % of the field's short side in diameter).
- Three identical discs of radius **r = 0.846 R** (`Coverage.DISC_RATIO` on Android, `Coverage.discRatio` on
  the Mac). Covering the circle completely needs √3/2 ≈ 0.866 R, so with 0.846 R the target can never be
  covered 100 % exactly; the best layout (symmetric: centres 120° apart at ≈ 0.511 R from the centre, found
  by `Coverage.bestDistanceRatio`) covers ≈ 99.913 %, just above the 99.9 % that the display rule shows as
  100.0 %. The difficulty comes from the radius alone (see the table below). Discs are semi-transparent
  (55 % opacity, three distinct pleasant colours) so overlap is visible; the uncovered part of the target
  stays visible.
- Place or throw: the next disc waits at the bottom edge ("hand"). The player drags it anywhere on the field
  (kept inside the field bounds) and lets go. **Placing is allowed**: a slow release simply drops the disc
  where it is; a flick makes it slide with the release velocity, decelerating with friction (exponential
  4.2/s plus a constant drag of 0.25 × short side/s², launch speed capped at 5 × short side/s; stops in
  ~0.6–1.5 s), bouncing softly off the field edges (restitution 0.45), and resting. A drag that moved the
  disc less than ~6 dp / 6 pt puts it back in the hand. A landed disc cannot be moved. Mouse drag on the
  Mac, finger on Android. A small "aim" trail is fine. Discs may overlap each other.
- Difficulty (Monte-Carlo study of the symmetric optimum with a Gaussian placement error σ per disc, in
  units of R; "success" = shown 100.0 %):

  | r / R | best coverage | σ = 0.006 | σ = 0.010 | σ = 0.015 |
  |-------|---------------|-----------|-----------|-----------|
  | 0.850 | 99.944 %      | 100 %     | 98.7 %    | 76.7 %    |
  | 0.845 | 99.904 %      | 62.7 %    | 26 %      | 8.7 %     |
  | 0.840 | 99.853 %      | 100.0 % impossible |  |           |

  0.846 R (best 99.913 %) sits just above the threshold (≈ 0.845 R): on a phone (R ≈ 300 px) every disc has
  to land within a few pixels of its spot; a single disc 3 % of R sideways already drops below 99.9 %.
  Unit tests (Android `CoverageTest`, Mac `WmuxSelfTest` "egg coverage") check that the best layout with
  0.846 R reaches ≥ 99.9 % and that 0.84 R cannot.
- Coverage is shown live while discs move and after each throw: percentage of the target's area covered by
  the union of the discs, computed **exactly** (not by pixel counting): integrate in polar coordinates around
  the target centre — for N_θ ≥ 2048 angles, intersect the ray with each disc (a chord interval), take the
  union of intervals clipped to [0, R], and accumulate ∫ ρ dρ; area = Σ Δθ · Σ (b²−a²)/2. Put this in a pure,
  unit-tested function (both platforms; same test vectors: no discs → 0 %, one disc of radius ≥ 2R centred →
  100 %, one disc r = 0.89 R centred → 79.21 %, one disc r = 0.846 R centred → 71.5716 %, the optimal 3-disc
  arrangement with r = √3/2·R+ε → ≥ 99.99 %, the best symmetric layout with r = 0.846 R → 99.9…99.92 %
  (shows 100.0 %), with r = 0.84 R → < 99.9 %).
- **Display rule:** one decimal, always rounded **up** to the next 0.1 % (ceil): 99.91 % → 100.0 %,
  42.01 % → 42.1 %, exactly 42.0 % → 42.0 % (use a tiny epsilon, e.g. ceil((p − 1e-9) · 10) / 10).
- After the 3rd disc has landed, stopped and finished wobbling: result card (score, best score, "Again").
  Best score persisted. Live coverage and the score always use the discs' true centres and radius (the
  look below is purely visual).
- **100.0 % (after rounding)**: celebration (confetti / sparkles, haptic on Android), message
  "App icons unlocked!", button "Choose an icon" → icon picker. The unlock is persisted forever.
- Polished look in light and dark (follow the app's palette setting), fun sounds not required.

## Look and feel (identical on both platforms)
Constants live next to the disc radius: Android `egg/Coverage.kt` `DiscFx`, Mac `WmuxCore/Egg/Coverage.swift`
`DiscFx`; `DiscFx.pose(held, releaseAge, restAge, seed)` is a pure, unit-tested function giving each disc's
height, scale, tilt and tilt axis. Lengths are in units of the disc radius r.
- **Drop from height:** a held disc floats above the board: drawn 1.08× with a wide (blur 0.42 r), faint
  (×0.45) shadow offset 0.20 r away from the light (down-right). On release it falls for 0.26 s with a
  gravity ease-in (height = 1 − u²): scale → 1.0, shadow tightens (blur 0.10 r), darkens and moves under the
  disc (offset 0.04 r). On impact the scale undershoots to 0.97 and returns over 0.16 s (Android: a light
  haptic tick).
- **Wobble, then settle:** once a disc has landed and stopped sliding (a placed disc at impact, a flicked one
  when it stops) it wobbles like a settling coin: tilt = 0.09 · e^(−2.2 t) · (1 − (t/1 s)⁴) · cos(2π·4 Hz·t)
  over 1 s (4 wobbles), drawn as a squash by |tilt| along an axis that precesses at 7.5 rad/s; the glint
  (×2.2) and the shadow (×0.6) shift with the tilt. The next disc comes when the previous one has landed
  and stopped; the round is scored only once every disc has settled.
- **Surface:** 55 % translucent body with a radial colour gradient lit from the top left, a subtle inner
  shadow at the rim, a coloured edge, a thin rim light (bright top-left), and a soft elliptical specular
  glint (radius 0.34 r at (−0.36 r, −0.42 r)) that streaks along the motion (up to 1.9× long at 2 short
  sides/s, leaning 0.12 r forward) while the disc slides and is static at rest. The drop shadow follows
  height and tilt.
- **Target:** printed on the board: fill lit from the top left, faint print rings at ⅓ and ⅔ R, a slight
  inner shadow at the rim, the dashed outline and centre cross.
- 60 fps: brushes / gradients are built once per size and palette; Android draws in each disc's own frame
  with cached brushes and reusable paths (no per-frame allocation in the draw loop).
- Test hooks (debug / test builds only): Android `adb shell setprop debug.wmux.eggslow 10` (10× slow motion,
  read when a round starts) and `debug.wmux.eggsolve 1` (long-press the readout to drop the best layout;
  `throw`: long-press flicks the waiting disc, for emulators whose injected swipes are too sparse);
  Mac debug commands `eggslow <n>`, `hold <x> <y>`, `release [<vx> <vy>]`, `place <x> <y>`, `solve`.

## Alternate app icons (unlocked by 100 %)
- Settings gets an "App Icon" row only after unlocking: a grid of the default icon + 16 alternates, each with
  its localized name; tapping one applies it immediately; current one checked.
- The 16 alternates (id — name EN / 中文):
  1. cute — Cute / 可爱  2. cool — Cool / 酷  3. gold — Gold / 黄金  4. silver — Silver / 白银
  5. macaron — Macaron / 马卡龙  6. minimal — Minimal / 简洁  7. sparkle — Sparkle / 闪光  8. neon — Neon / 霓虹
  9. flower — Flower / 花朵  10. fruit — Fruit / 水果  11. robot — Robot / 机器人  12. otter — Otter / 小水獭
  13. wheat — Wheat / 麦穗  14. pixel — Pixel / 像素  15. galaxy — Galaxy / 星空  16. ocean — Ocean / 海洋
- Art: `design/icons/` (SVG sources) rendered to `design/icons/out/` (PNG). All keep the wmux Remote motif
  (a terminal prompt `>_` on a rounded tile) restyled per theme.
- Android: one `<activity-alias>` per icon (default + 16) targeting MainActivity with its own launcher icon;
  switching enables the chosen alias and disables the others (PackageManager.setComponentEnabledSetting,
  DONT_KILL_APP). Note in the UI that the launcher may take a few seconds to refresh. Shortcuts/notification
  PendingIntents must still target MainActivity (not an alias).
- Mac: `NSApplication.shared.applicationIconImage` set at launch from the stored choice (Dock icon while
  running); do NOT modify the signed app bundle on disk.
- All strings localized in the app's 10 languages (en, zh-Hans, zh-Hant, ko, ja, it, ru, fr, es, pt).
