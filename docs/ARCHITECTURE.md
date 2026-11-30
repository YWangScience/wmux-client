# Architecture

wmux Remote talks to the wmux daemon's web server (`wmux web`) using the protocol the daemon
documents for phone clients (`docs/phone-client-contract.md` in the wmux repository). Both apps
implement the same client logic; the terminal itself is one shared web page.

```
            ┌──────────────── wmux daemon (another computer) ────────────────┐
            │ wmux web  ── REST: /api/config, /api/sessions, /api/workspaces, │
            │             /api/input, resize, approvals, /turns               │
            │           ── SSE:  /api/stream?session= (one pane),             │
            │                    /api/events (fleet attention)                │
            └──────────────▲───────────────────────────────▲─────────────────┘
          HTTPS via Tailscale serve                 HTTP over an SSH tunnel
                           │                               │ (-L 127.0.0.1:x → 127.0.0.1:7681)
            ┌──────────────┴───────────────┐ ┌─────────────┴───────────────┐
            │ Android (Kotlin, Compose)     │ │ macOS (Swift, SwiftUI)      │
            │  net/  ssh/  data/  ui/       │ │  WmuxCore/   WmuxRemote/    │
            │  terminal/ → WebView ─┐       │ │  Terminal/ → WKWebView ─┐   │
            └───────────────────────┼───────┘ └─────────────────────────┼───┘
                                    └── assets/terminal (xterm.js page) ─┘
```

## Repository layout

| Path | What |
|---|---|
| `app/` | Android app (single Gradle module). Package `io.github.wmuxandroid`. |
| `app/src/main/assets/terminal/` | The shared terminal page: `index.html`, `terminal.js`, `terminal.css`, bundled xterm.js 5.5 + addons, fonts, licenses. The Mac build copies it in (`mac/scripts/sync-terminal-assets.sh`). |
| `mac/` | macOS app, a Swift package (no Xcode project needed). |
| `mac/Sources/WmuxCore/` | Foundation-only client library: models, REST + SSE client, events, approvals, workspaces/layout, ordering, SSH (system `ssh`), storage, localization, game maths. |
| `mac/Sources/WmuxRemote/` | The SwiftUI app. |
| `mac/Sources/WmuxSelfTest/` | Self-test executable (the Command Line Tools have no XCTest). |
| `design/icons/` | App icon sources (SVG) and the render script for both platforms. |
| `docs/` | This document and the easter-egg design. |

## Android (`app/src/main/java/io/github/wmuxandroid`)

- `net/` — pure JVM client: `WmuxClient` (REST with `Authorization: Bearer`, typed errors), `Sse`
  (WHATWG line parser over OkHttp), `paneStream()` / `events()` (cold flows with reconnect +
  backoff, `Last-Event-ID` cursor, `reset` handling), approvals and decision forms, turns,
  workspaces. Keystrokes never use OkHttp's transparent retry (a doubled key is worse than a lost one).
- `ssh/` — JSch (+ BouncyCastle for ed25519): `SshTunnelManager` keeps one local port per computer,
  keepalive 15 s, reconnect with backoff; tunnels are kicked on network changes and when the app
  returns from the background. `pairOverSsh` runs `wmux web pair --name <device> --json` on the
  computer and redeems the code through the tunnel. Host keys are trusted on first use, with
  confirmation.
- `data/` — computers (prefs), tokens and SSH secrets (EncryptedSharedPreferences), local pane
  order and aliases, app settings.
- `terminal/` — `TerminalController` (output batching, replay buffer, fixed grid, font, theme) and
  `TerminalPane` (WebView + extra-keys bar). Soft keyboard input uses the app's own
  `InputConnection`; the keyboard opens on a tap only.
- `ui/` — computers, pairing (QR / code / SSH), Fleet (sidebar in the computer's order, approvals,
  rename / reorder), pane view (terminal / chat), settings, about + game, icon picker.
- `notify/` — opt-in background approval notifications (foreground service on `/api/events`).

Maintainer notes:
- **Palette**: Match system / Dark / Light. Compose scheme and terminal follow it (`theme=light`
  URL param on load, `T<dark|light>` message for live changes).
- **Open panes LRU**: the open pane and the two before it keep their stream, emulator and WebView,
  so switching back is instant and keeps the scroll position.
- **Input**: one POST at a time; keys typed meanwhile go as one body next. A lone Esc / Ctrl-C is
  never merged. With `inputReceipts` the request carries `X-Wmux-Input-Request-ID` and is retried
  once after a network error.
- **Resize**: driven from the settled grid (debounced), clamped to 40…1000 × 8…1000, never below
  10 × 4; `409 desk-owns-size` means "render at the desk's size" (the terminal pans).

## macOS (`mac/`)

- `WmuxCore` mirrors the Android `net` / `ssh` / `data` logic in Swift. SSH uses the system
  `/usr/bin/ssh` (so `~/.ssh/config`, keys, the agent and `known_hosts` apply) for both
  `wmux web pair --json` and the `-N -L` tunnel; wake from sleep and network changes restart
  tunnels on the same local port. Tokens are stored in
  `~/Library/Application Support/wmux Remote/tokens.json` (mode 0600).
- `WmuxRemote` — `MainWindow` (sidebar + detail, one toolbar), `FleetModel` (polling, events,
  approvals, notifications, Dock badge), `PaneSession` (stream, input, resize), `SplitLayoutView`
  (mirrors the desktop's split layout from `/api/workspaces` → `layout`; setting "Pane Layout":
  Like the Computer / One Pane per Page), `TerminalWebView` (WKWebView + custom URL scheme for the
  bundled page), find bar, chat view, About window, game, icon picker.
- Build: `mac/scripts/build-app.sh` builds a release binary and assembles an ad-hoc signed
  `wmux Remote.app` in `~/.cache/wmux-mac/`. `WMUX_TEST_BUILD=1` builds a separate
  "wmux Remote Test" app (own bundle id and preferences) for automated runs, and
  `WMUX_REMOTE_DATA_DIR` points an instance at a separate data directory.

## The terminal page (`app/src/main/assets/terminal/terminal.js`)

One ordered string channel between the page and the app (`WmuxAndroid.postMessage` / `__wmuxRecv`);
the message types are documented at the top of the file. Notable rules:
- Output is written in ≤16 ms batches; the snapshot replay re-arms modes, and mouse/focus reporting
  is disarmed after a snapshot when the pane sits at a prompt.
- Touch (Android): vertical swipes scroll local scrollback; on the alternate screen they become
  wheel events in the negotiated encoding (or PgUp/PgDn); long-press selects; a tap raises the
  keyboard and, when the app reports the mouse, is also the app's click.
- Desktop (`platform=desktop`): xterm owns keyboard/IME/mouse; a plain drag selects locally, a click
  goes to an app that reports the mouse, Option+drag goes to the app; Cmd+F find (addon-search).
- Fonts: JetBrains Mono plus symbol fallbacks (DejaVu Sans Mono, Noto Sans Symbols/Symbols 2/Math,
  Symbols Nerd Font), preloaded before the first paint.

## Localization

English, Simplified Chinese, Traditional Chinese, Korean, Japanese, Italian, Russian, French,
Spanish, Portuguese. Android: `res/values-*/strings.xml` (+ `localeConfig`). macOS:
`WmuxCore/L10n/L10nStrings.swift`, one struct per key with every language as a field, so a missing
translation does not compile; the self-test checks format specifiers.

## Tests

- Android: `./gradlew :app:testDebugUnitTest` (JVM tests for parsing, SSE, the client against
  MockWebServer, SSH end-to-end against an in-process Apache MINA server, ordering, input
  coalescing, game maths).
- macOS: `swift run --package-path mac WmuxSelfTest` (unit checks, a scripted HTTP server, an
  end-to-end run against `mac/Fixtures/fake-wmux.mjs` when it is running, and SSH to localhost when
  key login is set up).
