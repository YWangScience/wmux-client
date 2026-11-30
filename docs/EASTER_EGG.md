# Easter egg: disc game + alternate app icons (Android + Mac)

## About page
- New "About wmux Remote" screen/window: app icon, name, version (versionName / CFBundleShortVersionString
  + build), one line "A remote client for wmux", link to https://github.com/openwong2kim/wmux, open-source
  credits (xterm.js MIT, JetBrains Mono / Noto / DejaVu OFL, Symbols Nerd Font MIT, wmux MIT — the files in
  app/src/main/assets/terminal/licenses/), and (once unlocked) the best game score.
- Android: reachable from the Settings dialog ("About"). Mac: replaces the standard "About wmux Remote" item
  of the app menu with this window.
- **Tapping the version 5 times** (within ~3 s between taps) starts the game. After the 2nd tap show a
  transient hint like Android's developer options: "3 more taps…" (localized). Taps are counted again from
  zero after the game closes.

## Game: "Cover the circle" (盖圆)
- A target circle of radius R in the middle of the play field (≈ 60 % of the field's short side in diameter).
- Three identical discs of radius **r = 0.89 R** (the minimum for 3 equal discs to be able to cover a circle is
  √3/2 ≈ 0.866 R, so 100 % is possible but needs precision). Discs are semi-transparent (≈ 55 % opacity,
  three distinct pleasant colours) so overlap is visible; the uncovered part of the target stays visible.
- Throw: the next disc waits at the bottom edge ("hand"). The player drags it and releases (flick): the disc
  slides with the release velocity, decelerates with friction (exponential, stops in ~0.6–1.5 s), bounces
  softly off the field edges, and rests. A landed disc cannot be moved. Mouse drag on the Mac, finger on
  Android. A small "aim" trail is fine. Discs may overlap each other.
- Coverage is shown live while discs move and after each throw: percentage of the target's area covered by
  the union of the discs, computed **exactly** (not by pixel counting): integrate in polar coordinates around
  the target centre — for N_θ ≥ 2048 angles, intersect the ray with each disc (a chord interval), take the
  union of intervals clipped to [0, R], and accumulate ∫ ρ dρ; area = Σ Δθ · Σ (b²−a²)/2. Put this in a pure,
  unit-tested function (both platforms; same test vectors: no discs → 0 %, one disc of radius ≥ 2R centred →
  100 %, one disc r = 0.89 R centred → 79.21 %, the optimal 3-disc arrangement with r = √3/2·R+ε → ≥ 99.99 %).
- **Display rule:** one decimal, always rounded **up** to the next 0.1 % (ceil): 99.91 % → 100.0 %,
  42.01 % → 42.1 %, exactly 42.0 % → 42.0 % (use a tiny epsilon, e.g. ceil((p − 1e-9) · 10) / 10).
- After the 3rd disc rests: result card (score, best score, "Again"). Best score persisted.
- **100.0 % (after rounding)**: celebration (confetti / sparkles, haptic on Android), message
  "App icons unlocked!", button "Choose an icon" → icon picker. The unlock is persisted forever.
- Polished look in light and dark (follow the app's palette setting), fun sounds not required.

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
