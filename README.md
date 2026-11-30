# wmux Remote

A lightweight remote client for [wmux](https://www.wmux.app/en) — the workspace for AI coding agents —
for **Android** (phones and tablets) and **macOS**.

Run wmux on one computer and keep its panes with you everywhere else: wmux Remote shows the live
terminals of that computer and lets you type into them, so the agents (Claude Code, Codex, …) and
shells running there stay in sync across your devices. It does the simplest useful thing — mirror
and type — and adds what you need to keep agents moving: approvals, a readable chat view and
notifications.

> **iPhone / iPad:** use the official **wmux iOS app**
> ([App Store](https://apps.apple.com/app/wmux-workspace-for-ai-agents/id6797904556)), which offers
> similar features.

## Features

**Connect**
- Several computers, each paired once. Two ways in:
  - **Tailscale / URL** — `https://<computer>.<tailnet>.ts.net` (served by `wmux web --tailscale`),
    paired by scanning the QR code from wmux's "Pair a phone…" or typing the 8-character code.
  - **SSH by IP** — no Tailscale needed. The app logs in over SSH, runs `wmux web pair` on the
    computer and talks to wmux through an SSH tunnel. Android uses its own ed25519 key or a password;
    macOS uses the system `ssh` (your `~/.ssh/config`, keys and agent). Host keys are confirmed on
    first use.
- Reconnects quickly after sleep / wake and network changes.

**Mirror and type**
- Every pane of the computer, grouped by workspace, in the **same order and with the same titles as
  the wmux sidebar** (pinned workspaces, colours). Drag to reorder and rename locally if you like.
- Live terminal (xterm.js) with full TUI support: colours, mouse, alternate screen, CJK, symbols
  (bundled fonts, so glyphs like `⏵⏵` and `⎿` render everywhere).
- Typing from the soft keyboard (any IME), a hardware keyboard, or the extra-keys bar
  (Esc, Tab, Ctrl, Alt, arrows, PgUp/PgDn…). Copy and paste.
- Pane size negotiation with the computer: your view sizes the pane unless the desktop is showing
  it; a wider pane can be panned or fit to width.
- macOS: shows the workspace's **split layout like the computer** (or one pane per page — your
  choice), find in terminal (⌘F), keyboard shortcuts (⌘1–9, ⌘⇧[ ], ⌘J next approval).

**Keep agents moving**
- **Needs attention**: answer agent approvals and questions (yes/no, multiple choice, multi-select,
  free text, plan dialogs) from the app.
- **Chat view**: read a Claude Code conversation as a chat instead of the raw TUI.
- **Notifications**: macOS notifications and Dock badge for pending approvals; on Android an
  optional background service notifies you, with Approve / Deny right in the notification.
- Agent status at a glance: working, waiting for you, waiting for permission, idle.

**Also**
- Light / dark terminal palette (or follow the system).
- 10 languages, following the system: English, 简体中文, 繁體中文, 한국어, 日本語, Italiano,
  Русский, Français, Español, Português.
- Designed for tablets such as the OPPO Pad Mini (phones work too): list and terminal side by side,
  collapsible list.
- A small game is hidden somewhere in the About page.

## wmux version support

wmux Remote speaks the wmux phone client protocol, **version 1** (`protocolVersion` in `/api/config`).
It checks the version at connect; if the computer's wmux needs a newer client, the app says so.
Newer wmux releases that still accept protocol 1 keep working.

| wmux on the computer | What works |
|---|---|
| **4.5.0 or later** (recommended; tested with 4.17.0) | Everything, including pairing over SSH (`wmux web pair`) |
| 3.64.0 – 4.4.x | Everything except SSH pairing (pair with Tailscale / URL instead) |
| 3.51.0 – 3.63.x | As above, and no split-layout mirroring on macOS (one pane per page) |
| 3.38.7 – 3.50.x | As above, and panes are not shown in the sidebar's order |
| 3.37.2 – 3.38.6 | As above, and no chat view — mirroring, typing and approvals only (oldest supported) |

Features that need a flag on the computer:
- Typing into panes: `wmux web --allow-input` (otherwise read-only).
- Chat view: `wmux web --allow-transcript`.
- Sidebar order, titles and split layouts come from the wmux desktop app; with a headless
  `wmux web` the panes are grouped by workspace in the daemon's order.

## Setup

On the computer that runs wmux:

```bash
# Tailscale (HTTPS on your tailnet)
wmux web --tailscale --allow-input --allow-transcript

# or, for SSH access, the default loopback-only server is enough
wmux web --allow-input --allow-transcript
```

Then pair from the app: scan the QR code shown by wmux ("Pair a phone…"), enter the address and the
8-character code, or choose SSH and enter the host. Devices can be revoked from wmux's
"Paired devices…".

## Download

Get the latest build from [Releases](https://github.com/YWangScience/wmux-client/releases):

- **Android**: `wmux-Remote-<version>-android.apk` — allow "Install unknown apps" for your browser or
  file manager, then open the APK.
- **macOS** (Apple silicon, macOS 14+): `wmux-Remote-<version>-macOS-arm64.zip` — unzip and move
  `wmux Remote.app` to Applications. The app is not notarized: the first time, right-click → Open
  (or run `xattr -dr com.apple.quarantine "/Applications/wmux Remote.app"`).

## Build

**Android** (Android 8.0+, API 26; JDK 17, Android SDK 35):

```bash
./gradlew :app:assembleDebug
adb install -r app/build/outputs/apk/debug/app-debug.apk
```

A signed release APK: `./gradlew :app:assembleRelease -PwmuxKeystore=/path/to/key.jks
-PwmuxKeystorePassword=… -PwmuxKeyAlias=… -PwmuxKeyPassword=…` (without these properties the
release APK is unsigned).

**macOS** (macOS 14+, Apple silicon; Xcode Command Line Tools are enough):

```bash
mac/scripts/build-app.sh        # → ~/.cache/wmux-mac/wmux Remote.app (ad-hoc signed)
```


Tests: `./gradlew :app:testDebugUnitTest` and `swift run --package-path mac WmuxSelfTest`.

## Project layout

- `app/` — Android app (Kotlin, Jetpack Compose)
- `mac/` — macOS app (Swift, SwiftUI; `WmuxCore` client library, `WmuxRemote` app, `WmuxSelfTest`)
- `app/src/main/assets/terminal/` — the terminal page shared by both apps (xterm.js)
- `design/icons/` — app icon sources
- `docs/ARCHITECTURE.md` — how it fits together

## Credits

wmux Remote is an independent client for [wmux](https://github.com/openwong2kim/wmux) (MIT) and
follows its phone client protocol; parts of the mobile terminal handling are ported from wmux's web
client. Bundled: [xterm.js](https://github.com/xtermjs/xterm.js) and addons (MIT), JetBrains Mono,
Noto Sans Symbols / Symbols 2 / Math (SIL OFL 1.1), DejaVu Sans Mono (Bitstream Vera license),
Symbols Nerd Font (MIT). License texts are in `app/src/main/assets/terminal/licenses/`.
