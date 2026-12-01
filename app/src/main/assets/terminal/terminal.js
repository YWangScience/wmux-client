/* wmux Android terminal page — xterm.js inside an Android WebView.
 *
 * Talks to TerminalWebView.kt over a single ordered string channel:
 *   - preferred: `wmuxNative` (androidx.webkit addWebMessageListener, origin-restricted),
 *     Kotlin replies through the same object's onmessage (strings, or ArrayBuffer for output);
 *   - fallback:  `WmuxAndroid.postMessage` (@JavascriptInterface) + `window.__wmuxRecv(msg)`
 *     driven by evaluateJavascript.
 *
 * Kotlin -> JS messages (first char = type):
 *   d<base64> output bytes (or a raw ArrayBuffer)   r reset            z<c>,<r> fixed grid / z = fit
 *   F<px> font size        e0|e1 input enabled      u0|u1 CSI-u ok     i<m><text> soft-kbd text
 *   k<m><name> special key p<text> paste            c<text> IME composition preview
 *   x clear selection      o focus input            O blur input       a select all
 * JS -> Kotlin messages:
 *   R ready   d<utf16 str> user data   b<binary str> user binary   g<c>,<r> fitted grid
 *   t tap (raise the IME)  S<text> selection made   s selection gone   C<text> copy
 *   P paste request        f<px> font changed by pinch                 h haptic   l<log>
 * <m> is one digit of modifier bits: 1 = Ctrl, 2 = Alt, 4 = Shift.
 *
 * `?platform=desktop` (wmux Remote for macOS, WKWebView; bridge = the `WmuxAndroid` fallback):
 * xterm owns keyboard / IME / mouse selection / wheel, no touch layer; Cmd+C posts 'C', Cmd+V
 * posts 'P' (the app answers with 'p'). With mouse reporting on, a click goes to the app and a drag
 * selects locally; Option+click/drag goes to the app (onDesktopMouseDown). `theme=light` and the
 * 'T<dark|light>' message pick the palette.
 * Find (desktop only, @xterm/addon-search): 'Q<json>' searches — {q, prev?, caseSensitive?,
 * incremental?}; an empty q clears — and 'q' ends the search (highlights + selection cleared).
 * The page answers each search with 'n<index>,<count>' (index -1 = no match; count -1 = more
 * than the highlight limit).
 * Without the parameter the page behaves as on Android (the search addon is loaded, never used).
 *
 * Portions are ported from the wmux web client, MIT License, Copyright (c) 2025 openwong2kim
 * (see licenses/wmux-LICENSE.txt):
 *   - touch scrolling arithmetic        src/daemon/web/frontend/touchScroll.js
 *   - kitty / win32 keyboard negotiation src/daemon/web/frontend/keyboardProtocol.js
 *   - copy / paste / newline key table  src/daemon/web/frontend/copyPasteKeys.js
 *   - user-input gate                   src/shared/terminal/userInputGate.ts
 *   - stale-replay mode resets          src/shared/terminal/staleReplayModeReset.ts
 *   - prompt-time mouse reset (#1792)   src/shared/terminal/shellPromptModeReset.ts (simplified)
 *   - theme and Ctrl/Alt mapping        src/daemon/web/frontend/app.js
 */
/* global Terminal, FitAddon, Unicode11Addon, WebglAddon, CanvasAddon, SearchAddon, wmuxNative, WmuxAndroid */
(function () {
  'use strict';

  // ── bridge ───────────────────────────────────────────────────────────────
  var nativeObj = (typeof wmuxNative !== 'undefined') ? wmuxNative : null;
  var fallbackObj = (!nativeObj && typeof WmuxAndroid !== 'undefined') ? WmuxAndroid : null;

  function post(msg) {
    try {
      if (nativeObj) nativeObj.postMessage(msg);
      else if (fallbackObj) fallbackObj.postMessage(msg);
    } catch (e) { /* bridge gone: the view is being torn down */ }
  }
  function log(s) { post('l' + s); }

  var inbox = [];         // messages that arrived before the terminal exists
  var started = false;
  function receive(data) {
    if (!started) { inbox.push(data); return; }
    try { handle(data); } catch (e) { log('handle failed: ' + (e && e.stack || e)); }
  }
  if (nativeObj) nativeObj.onmessage = function (ev) { receive(ev.data); };
  window.__wmuxRecv = receive;

  // ── constants ────────────────────────────────────────────────────────────
  var THEME = {   // from upstream app.js THEME
    background: '#151517', foreground: '#EFEEEC', cursor: '#E8A33D', cursorAccent: '#151517',
    selectionBackground: '#4A4A55', selectionInactiveBackground: '#3A3A42',
    black: '#151517', red: '#E08A57', green: '#8FBF7F', yellow: '#E8A33D', blue: '#6E9BC4',
    magenta: '#9E8CFF', cyan: '#5FB6C9', white: '#EFEEEC',
    brightBlack: '#66645F', brightRed: '#F0A070', brightGreen: '#A6D394', brightYellow: '#F2BC64',
    brightBlue: '#8DB5DA', brightMagenta: '#B6A8FF', brightCyan: '#7ACBDC', brightWhite: '#FFFFFF'
  };
  // Light palette. A pane shared with a light-themed computer (Claude Code's `theme: auto` follows
  // the terminal it was started in) paints light backgrounds (#EEEEEE panels, prompt rows) that
  // glare on the dark palette; the light one shows such panes as they look on that computer.
  var LIGHT_THEME = {
    background: '#FAFAFA', foreground: '#1F1F1F', cursor: '#C77A00', cursorAccent: '#FAFAFA',
    selectionBackground: '#B9D3F2', selectionInactiveBackground: '#D6E2F0',
    black: '#1F1F1F', red: '#C4432B', green: '#2F8A3A', yellow: '#9A6700', blue: '#2F6FB3',
    magenta: '#8B57C7', cyan: '#127F8F', white: '#D4D4D4',
    brightBlack: '#6E6E6E', brightRed: '#D9573D', brightGreen: '#3E9E4A', brightYellow: '#B07C00',
    brightBlue: '#3D85D1', brightMagenta: '#A06BE0', brightCyan: '#1597AA', brightWhite: '#FFFFFF'
  };
  var THEMES = { dark: THEME, light: LIGHT_THEME };
  // Bundled fonts first (terminal.css), then the system for CJK / emoji / anything else.
  var FONT_FAMILY = '"JetBrains Mono", "WM DejaVu Symbols", "WM Noto Symbols 2", "WM Noto Symbols", ' +
    '"WM Noto Math", "WM Nerd Symbols", "Droid Sans Mono", "Noto Sans Mono", "Noto Sans Mono CJK SC", monospace';
  // One sample glyph per bundled face, so document.fonts.load() actually fetches it (a face with a
  // unicode-range loads only when text in that range is asked for).
  var FONT_SAMPLES = [['JetBrains Mono', 'M'], ['WM DejaVu Symbols', '✳'], ['WM Noto Symbols 2', '⏵'],
    ['WM Noto Symbols', '⎿'], ['WM Noto Math', '⟳'], ['WM Nerd Symbols', '\ue0b0']];
  var MIN_USER_FONT = 6, MAX_USER_FONT = 40;   // CSS px (pinch range)
  var SETTLE_MS = 150;

  // touchScroll.js constants
  var AXIS_THRESHOLD = 8;
  var MAX_KEYS_PER_MOVE = 24;
  var CELL_EPSILON = 0.1;
  var LONG_PRESS_MS = 450;
  var MAX_FALLBACK_PAGES = 3;

  // staleReplayModeReset.ts — mouse + focus, never ?2004 (the live shell owns it).
  var MOUSE_FOCUS_RESETS = '\x1b[?9l\x1b[?1000l\x1b[?1002l\x1b[?1003l\x1b[?1006l\x1b[?1004l';

  var params = new URLSearchParams(location.search);
  var themeName = params.get('theme') === 'light' ? 'light' : 'dark';
  /** 'T<dark|light>' — switch the palette live (the page background follows). */
  function applyTheme(name) {
    themeName = THEMES[name] ? name : 'dark';
    document.documentElement.style.setProperty('--bg', THEMES[themeName].background);
    if (term) {
      term.options.theme = THEMES[themeName];
      try { term.clearTextureAtlas(); } catch (e) { /* renderer gone */ }
      term.refresh(0, term.rows - 1);
    }
  }
  var userFont = clamp(Number(params.get('font')) || 14, MIN_USER_FONT, MAX_USER_FONT);
  // `platform=desktop` (the macOS app): a real keyboard, mouse and trackpad. xterm owns keys, IME,
  // selection and wheel scrolling itself; the touch layer below is not installed. Absent = Android.
  var desktop = params.get('platform') === 'desktop';

  // ── state ────────────────────────────────────────────────────────────────
  var term = null, fitAddon = null, webgl = null, search = null;
  var wrapEl = document.getElementById('wrap');
  var termEl = document.getElementById('term');
  var imeEl = document.getElementById('ime');
  var inputEnabled = false;
  var remoteCsiU = false;
  var fixed = null;                  // {cols, rows} when the daemon dictates the grid
  var lastReported = '';
  var settleTimer = null;
  var kb = { kitty: false, modifyOtherKeys: 0, win32Input: false };
  var userInputPending = false;
  var gated = false;
  var composing = '';

  function clamp(v, lo, hi) { return Math.max(lo, Math.min(hi, v)); }

  // ── keyboardProtocol.js (ported) ─────────────────────────────────────────
  var KITTY_PUSH_OR_SET = /\x1b\[[>=](\d*)(?:;\d+)?u/g;   // eslint-disable-line no-control-regex
  var KITTY_POP = /\x1b\[<\d*u/g;                           // eslint-disable-line no-control-regex
  var MODIFY_OTHER_KEYS = /\x1b\[>4;([0-2])m/g;             // eslint-disable-line no-control-regex
  var DECSET_PRIVATE = /\x1b\[\?([\d;]+)([hl])/g;           // eslint-disable-line no-control-regex
  var latin1 = new TextDecoder('latin1');

  function hasCsi(u8) {
    for (var i = 0, n = u8.length - 1; i < n; i++) if (u8[i] === 0x1b && u8[i + 1] === 0x5b) return true;
    return false;
  }
  function foldKeyboardState(u8) {
    if (!hasCsi(u8)) return;
    var chunk = latin1.decode(u8);
    var events = [];
    var m;
    KITTY_PUSH_OR_SET.lastIndex = 0;
    while ((m = KITTY_PUSH_OR_SET.exec(chunk)) !== null) {
      (function (flags, idx) { events.push({ i: idx, f: function () { kb.kitty = flags > 0; } }); })(m[1] === '' ? 0 : Number(m[1]), m.index);
    }
    KITTY_POP.lastIndex = 0;
    while ((m = KITTY_POP.exec(chunk)) !== null) {
      events.push({ i: m.index, f: function () { kb.kitty = false; } });
    }
    MODIFY_OTHER_KEYS.lastIndex = 0;
    while ((m = MODIFY_OTHER_KEYS.exec(chunk)) !== null) {
      (function (level, idx) { events.push({ i: idx, f: function () { kb.modifyOtherKeys = level; } }); })(Number(m[1]), m.index);
    }
    DECSET_PRIVATE.lastIndex = 0;
    while ((m = DECSET_PRIVATE.exec(chunk)) !== null) {
      if (m[1].split(';').indexOf('9001') < 0) continue;
      (function (on, idx) { events.push({ i: idx, f: function () { kb.win32Input = on; } }); })(m[2] === 'h', m.index);
    }
    events.sort(function (a, b) { return a.i - b.i; });
    for (var k = 0; k < events.length; k++) events[k].f();
  }

  // ── output ───────────────────────────────────────────────────────────────
  function b64ToBytes(s) {
    var bin = atob(s);
    var n = bin.length;
    var u = new Uint8Array(n);
    for (var i = 0; i < n; i++) u[i] = bin.charCodeAt(i);
    return u;
  }
  function writeBytes(u8) {
    if (!u8.length) return;
    try { foldKeyboardState(u8); } catch (e) { /* never block output on the fold */ }
    try { term.write(u8, healViewport); } catch (e) { log('write failed: ' + e); }
  }

  /**
   * Self-heal: the viewport row (ydisp) has been seen as NaN after the computer resized the pane
   * mid-stream, which renders nothing at all (black pane). Snap it back to the bottom.
   */
  /**
   * Repaint the whole screen. While the page is hidden (window behind others or on another Space,
   * app launched in the background, screen locked) the renderer draws nothing; output written then
   * is in the buffer but may never reach the screen, which leaves an empty (black) pane until
   * something else forces a redraw. Called when the page becomes visible and on 'V' from the app.
   */
  function repaint() {
    if (!term) return;
    healViewport();
    try { term.clearTextureAtlas(); } catch (e) { /* renderer gone */ }
    try { term.refresh(0, term.rows - 1); } catch (e) { /* renderer gone */ }
  }

  function healViewport() {
    try {
      var b = term._core.buffer;
      if (typeof b.ydisp !== 'number' || !isFinite(b.ydisp)) {
        log('viewport row was ' + b.ydisp + '; resetting to ' + b.ybase);
        b.ydisp = b.ybase;
        term.refresh(0, term.rows - 1);
      }
    } catch (e) { /* internals unavailable */ }
  }

  // ── input helpers ────────────────────────────────────────────────────────
  /** Send bytes as if typed: through xterm so the gate, disableStdin and scroll-on-input apply. */
  function sendUser(s) {
    if (!inputEnabled || !s) return;
    term.input(s, true);
  }

  /** app.js withMods(), extended for the soft keyboard. */
  function applyMods(text, m) {
    if (!m || !text) return text;
    var cp = text.codePointAt(0);
    var first = String.fromCodePoint(cp);
    var rest = text.slice(first.length);
    var out = first;
    if (m & 1) {
      var code = first.toUpperCase().charCodeAt(0);
      if (first.length === 1 && code >= 64 && code <= 95) out = String.fromCharCode(code & 0x1f);
      else if (first === ' ' || first === '2' || first === '@') out = '\x00';
      else if (first === '?' || first === '8') out = '\x7f';
      else if (first === '/' || first === '7' || first === '-') out = '\x1f';
      else if (first === '3') out = '\x1b';
      else if (first === '4') out = '\x1c';
      else if (first === '5') out = '\x1d';
      else if (first === '6') out = '\x1e';
    }
    if (m & 2) out = '\x1b' + out;
    return out + rest;
  }

  /** Encode a named key with modifiers, honouring DECCKM read live from xterm. */
  function keySeq(name, m) {
    var ctrl = !!(m & 1), alt = !!(m & 2), shift = !!(m & 4);
    var mod = 1 + (shift ? 1 : 0) + (alt ? 2 : 0) + (ctrl ? 4 : 0);
    var app = false;
    try { app = !!term.modes.applicationCursorKeysMode; } catch (e) { app = false; }
    var cursor = { up: 'A', down: 'B', right: 'C', left: 'D', home: 'H', end: 'F' };
    if (cursor[name]) {
      if (mod > 1) return '\x1b[1;' + mod + cursor[name];
      return (app ? '\x1bO' : '\x1b[') + cursor[name];
    }
    var tilde = { ins: 2, del: 3, pgup: 5, pgdn: 6 };
    if (tilde[name]) return '\x1b[' + tilde[name] + (mod > 1 ? ';' + mod : '') + '~';
    var esc = alt ? '\x1b' : '';
    switch (name) {
      case 'esc': return esc + '\x1b';
      case 'tab': return shift ? '\x1b[Z' : esc + '\t';
      case 'stab': return '\x1b[Z';
      case 'enter': return esc + '\r';
      case 'bs': return esc + (ctrl ? '\x08' : '\x7f');
      case 'ctrlc': return '\x03';
      default: return '';
    }
  }

  // ── copy / paste / newline decisions (copyPasteKeys.js, non-Mac branch) ──
  var WIN32_SHIFT_ENTER = '\x1b[13;28;10;1;16;1_\x1b[13;28;0;0;16;1_';
  function isLetter(e, lower, code) { return e.key === lower || e.key === lower.toUpperCase() || e.code === code; }
  function decideKey(ev) {
    if (ev.type !== 'keydown') return null;
    var readOnly = !inputEnabled;
    if (ev.key === 'Enter' && ev.shiftKey && !ev.ctrlKey && !ev.altKey && !ev.metaKey && !ev.isComposing) {
      if (readOnly) return { action: 'swallow' };
      if (kb.win32Input) return { action: 'newline', data: WIN32_SHIFT_ENTER };
      if (!(remoteCsiU || kb.kitty)) return null;
      return { action: 'newline', data: '\x1b[13;2u' };
    }
    if (ev.key === 'Enter' && ev.ctrlKey && !ev.shiftKey && !ev.altKey && !ev.metaKey && !ev.isComposing) {
      return readOnly ? { action: 'swallow' } : { action: 'newline', data: '\n' };
    }
    if (ev.code === 'KeyJ' && ev.ctrlKey && !ev.shiftKey && !ev.altKey && !ev.metaKey && !ev.isComposing) {
      return readOnly ? { action: 'swallow' } : { action: 'newline', data: '\n' };
    }
    var bareCtrl = ev.ctrlKey && !ev.shiftKey && !ev.altKey && !ev.metaKey;
    var ctrlShift = ev.ctrlKey && ev.shiftKey && !ev.altKey && !ev.metaKey;
    var bareMeta = ev.metaKey && !ev.ctrlKey && !ev.altKey && !ev.shiftKey;
    // Ctrl+C copies only with a selection; otherwise it stays SIGINT.
    if ((bareCtrl || bareMeta) && isLetter(ev, 'c', 'KeyC')) return term.hasSelection() ? { action: 'copy' } : null;
    if (ctrlShift && isLetter(ev, 'c', 'KeyC')) return term.hasSelection() ? { action: 'copy' } : { action: 'swallow' };
    // Ctrl+V / Ctrl+Shift+V / Meta+V: Kotlin reads the clipboard and hands it to term.paste().
    if ((bareCtrl || ctrlShift || bareMeta) && isLetter(ev, 'v', 'KeyV')) return readOnly ? { action: 'swallow' } : { action: 'paste' };
    return null;
  }

  // ── geometry ─────────────────────────────────────────────────────────────
  function screenEl() { return term && term.element ? term.element.querySelector('.xterm-screen') : null; }

  /** CSS-pixel cell size at the terminal's current font. */
  function cellSize() {
    try {
      var d = term._core._renderService.dimensions.css.cell;
      if (d && d.width > 0 && d.height > 0) return { w: d.width, h: d.height };
    } catch (e) { /* fall back to measuring */ }
    var s = screenEl();
    if (!s || !term.cols || !term.rows) return null;
    var r = s.getBoundingClientRect();
    if (!(r.width > 0 && r.height > 0)) return null;
    return { w: r.width / term.cols, h: r.height / term.rows };
  }

  /** Same width FitAddon reserves for the viewport scrollbar, so both modes report alike. */
  function scrollBarWidth() {
    try { return term.options.scrollback === 0 ? 0 : (term._core.viewport.scrollBarWidth || 0); } catch (e) { return 0; }
  }

  function availSize() {
    var cs = getComputedStyle(wrapEl);
    var w = wrapEl.clientWidth - parseFloat(cs.paddingLeft) - parseFloat(cs.paddingRight) - scrollBarWidth();
    var h = wrapEl.clientHeight - parseFloat(cs.paddingTop) - parseFloat(cs.paddingBottom);
    return { w: Math.max(0, w), h: Math.max(0, h) };
  }

  function reportGrid(cols, rows) {
    if (!(cols > 0 && rows > 0)) return;
    var key = cols + ',' + rows;
    if (key === lastReported) return;
    lastReported = key;
    post('g' + key);
  }

  function setFontPx(px) {
    if (term.options.fontSize !== px) term.options.fontSize = px;
  }

  /** Fit-to-view: the view decides the grid. */
  function settleFit() {
    setFontPx(userFont);
    // Never fit (or report) a grid while the view has no real size yet: a 0-px viewport would
    // fit 1 row and the app would resize the remote PTY to it.
    var avail = availSize();
    if (avail.w < 50 || avail.h < 50) return;
    var dims = null;
    try { dims = fitAddon.proposeDimensions(); } catch (e) { dims = null; }
    if (!dims || !(dims.cols > 0) || !(dims.rows > 0) || !isFinite(dims.cols) || !isFinite(dims.rows)) return;
    var cols = Math.max(2, dims.cols), rows = Math.max(1, dims.rows);
    if (cols !== term.cols || rows !== term.rows) term.resize(cols, rows);
    reportGrid(cols, rows);
  }

  /**
   * Daemon-dictated grid (the computer owns the PTY size): exactly that many cells, always at the
   * user's font size. The font never changes behind the user's back (it used to shrink to fit,
   * so the size jumped whenever the computer took the pane and A+/A- seemed dead). A grid larger
   * than the view pans: horizontal swipe, and typing brings the cursor into view. Fitting the
   * width is an explicit, one-shot command ('W').
   */
  function settleFixed(pass) {
    setFontPx(userFont);
    if (term.cols !== fixed.cols || term.rows !== fixed.rows) term.resize(fixed.cols, fixed.rows);
    var avail = availSize();
    var cell = cellSize();
    if (!cell || !(avail.w >= 50) || !(avail.h >= 50)) {
      // Metrics settle a frame after a font change.
      if ((pass || 0) < 3) requestAnimationFrame(function () { if (fixed) settleFixed((pass || 0) + 1); });
      return;
    }
    // What the view would fit at the user's font, for the app's resize requests.
    reportGrid(Math.max(2, Math.floor(avail.w / cell.w)), Math.max(1, Math.floor(avail.h / cell.h)));
    var overflowX = fixed.cols * cell.w > avail.w + 1;
    var overflowY = fixed.rows * cell.h > avail.h + 1;
    wrapEl.classList.toggle('pan', overflowX || overflowY);
    if (!overflowX) wrapEl.scrollLeft = 0;
    if (!overflowY) wrapEl.scrollTop = 0;
    // A settle means the font or the grid changed: show where the action is (the cursor row,
    // usually the prompt at the bottom). Plain output never moves the user's pan.
    if (overflowX || overflowY) requestAnimationFrame(function () { revealCursor(true); });
  }

  /** Scroll the pan so the cursor cell is visible. [force] also re-centres a visible cursor horizontally to the left edge. */
  function revealCursor(force) {
    if (!fixed || !wrapEl.classList.contains('pan')) return;
    var cell = cellSize();
    if (!cell) return;
    var buf = term.buffer.active;
    var cx = buf.cursorX * cell.w, cy = buf.cursorY * cell.h;
    var vw = wrapEl.clientWidth, vh = wrapEl.clientHeight;
    if (cy < wrapEl.scrollTop || cy + cell.h > wrapEl.scrollTop + vh || force) {
      wrapEl.scrollTop = Math.max(0, cy + 2 * cell.h - vh);
    }
    if (cx < wrapEl.scrollLeft || cx + cell.w > wrapEl.scrollLeft + vw) {
      wrapEl.scrollLeft = Math.max(0, cx - vw + 4 * cell.w);
    } else if (force && cx + cell.w <= vw) {
      wrapEl.scrollLeft = 0;
    }
  }

  /** 'W': one-shot — set the user's font so the dictated grid's width fits the view. */
  function fitWidthOnce() {
    if (!fixed) return;
    var avail = availSize();
    var cell = cellSize();
    if (!cell || !(avail.w >= 50)) return;
    var k = term.options.fontSize / userFont;   // cell metrics scale ~linearly with the font
    var px = Math.floor(userFont * (avail.w / (fixed.cols * cell.w / k)) * 2) / 2;
    px = clamp(px, MIN_USER_FONT, MAX_USER_FONT);
    if (px === userFont) return;
    userFont = px;
    post('f' + userFont);
    scheduleSettle(0);
  }

  function settle() {
    settleTimer = null;
    if (!term) return;
    healViewport();
    if (fixed) {
      termEl.classList.add('fixed');
      settleFixed(0);
    } else {
      termEl.classList.remove('fixed');
      wrapEl.classList.remove('pan');
      wrapEl.scrollLeft = 0;
      settleFit();
    }
    updateComposition();
    requestAnimationFrame(healViewport);
  }
  function scheduleSettle(delay) {
    if (settleTimer) clearTimeout(settleTimer);
    settleTimer = setTimeout(settle, delay == null ? SETTLE_MS : delay);
  }

  // ── IME composition preview (text lives in Kotlin's InputConnection) ─────
  function updateComposition() {
    if (!composing || !term) { imeEl.style.display = 'none'; return; }
    var cell = cellSize();
    var s = screenEl();
    if (!cell || !s) { imeEl.style.display = 'none'; return; }
    var b = term.buffer.active;
    var row = b.cursorY + b.baseY - b.viewportY;
    if (row < 0 || row >= term.rows) row = term.rows - 1;
    var r = s.getBoundingClientRect();
    imeEl.textContent = composing;
    imeEl.style.fontFamily = FONT_FAMILY;
    imeEl.style.fontSize = term.options.fontSize + 'px';
    imeEl.style.lineHeight = cell.h + 'px';
    imeEl.style.height = cell.h + 'px';
    imeEl.style.display = 'block';
    var left = r.left + Math.min(b.cursorX, term.cols - 1) * cell.w;
    var maxLeft = document.documentElement.clientWidth - imeEl.offsetWidth - 2;
    imeEl.style.left = Math.max(0, Math.min(left, maxLeft)) + 'px';
    imeEl.style.top = (r.top + row * cell.h) + 'px';
  }

  // ── selection (long-press) ───────────────────────────────────────────────
  var selAnchor = null;        // {start:{col,row}, end:{col,row}} absolute buffer cells of the seed word
  var selNotifyTimer = null;

  function cellAt(clientX, clientY) {
    var s = screenEl();
    var cell = cellSize();
    if (!s || !cell) return null;
    var r = s.getBoundingClientRect();
    var col = clamp(Math.floor((clientX - r.left) / cell.w), 0, term.cols - 1);
    var row = clamp(Math.floor((clientY - r.top) / cell.h), 0, term.rows - 1);
    return { col: col, row: row, x: Math.round(clientX - r.left), y: Math.round(clientY - r.top) };
  }

  function wordAt(col, absRow) {
    var line = term.buffer.active.getLine(absRow);
    if (!line) return { start: col, end: col };
    var isWord = function (x) {
      var c = line.getCell(x);
      if (!c) return false;
      if (c.getWidth() === 0) return true;          // trailing half of a wide char
      var ch = c.getChars();
      return ch !== '' && ch !== ' ';
    };
    if (!isWord(col)) return { start: col, end: col };
    var s = col, e = col;
    while (s > 0 && isWord(s - 1)) s--;
    while (e < term.cols - 1 && isWord(e + 1)) e++;
    return { start: s, end: e };
  }

  function selectRange(a, b) {   // inclusive absolute cells, a <= b
    var len = (b.row - a.row) * term.cols + (b.col - a.col) + 1;
    term.select(a.col, a.row, Math.max(1, len));
  }

  function beginSelection(clientX, clientY) {
    var p = cellAt(clientX, clientY);
    if (!p) return false;
    var abs = term.buffer.active.viewportY + p.row;
    var w = wordAt(p.col, abs);
    selAnchor = { start: { col: w.start, row: abs }, end: { col: w.end, row: abs } };
    selectRange(selAnchor.start, selAnchor.end);
    post('h');
    return true;
  }

  function extendSelection(clientX, clientY) {
    if (!selAnchor) return;
    var p = cellAt(clientX, clientY);
    if (!p) return;
    var abs = { col: p.col, row: term.buffer.active.viewportY + p.row };
    var before = abs.row < selAnchor.start.row || (abs.row === selAnchor.start.row && abs.col < selAnchor.start.col);
    if (before) selectRange(abs, selAnchor.end);
    else selectRange(selAnchor.start, (abs.row > selAnchor.end.row || (abs.row === selAnchor.end.row && abs.col > selAnchor.end.col)) ? abs : selAnchor.end);
  }

  function finishSelection() {
    var text = term.getSelection();
    post(text ? 'S' + text : 's');
  }

  function clearSelection() {
    selAnchor = null;
    if (term.hasSelection()) term.clearSelection();
    post('s');
  }

  // ── touch: scroll / pinch / long-press select / tap ──────────────────────
  // touchScroll.js (ported) — the arithmetic is unchanged.
  function touchDeltaToLines(accum, dy, cellHeight) {
    var a = typeof accum === 'number' && isFinite(accum) ? accum : 0;
    var d = typeof dy === 'number' && isFinite(dy) ? dy : 0;
    if (!(cellHeight > 0) || !isFinite(cellHeight)) return { lines: 0, remainder: 0 };
    var total = a + d;
    var lines = Math.trunc(total / cellHeight) || 0;
    return { lines: lines, remainder: total - lines * cellHeight };
  }
  function decideGestureAxis(dx, dy, threshold, current) {
    if (current === 'vertical' || current === 'horizontal') return current;
    var limit = typeof threshold === 'number' && threshold > 0 ? threshold : AXIS_THRESHOLD;
    var ax = Math.abs(dx), ay = Math.abs(dy);
    if (!(ax >= limit || ay >= limit)) return '';
    return ay > ax ? 'vertical' : 'horizontal';
  }
  function isAltScreen() {
    try { return term.buffer.active.type === 'alternate'; } catch (e) { return false; }
  }
  function canScrollBuffer(dy) {
    var active;
    try { active = term.buffer.active; } catch (e) { return false; }
    if (!active) return false;
    var baseY = active.baseY || 0, viewportY = active.viewportY || 0;
    if (!(baseY > 0)) return false;
    if (dy > 0) return viewportY > 0;
    if (dy < 0) return viewportY < baseY;
    return false;
  }
  function cellHeightOf() {
    var c = cellSize();
    return c ? c.h : 0;
  }
  function mouseReporting() {
    try { return term.modes.mouseTrackingMode !== 'none'; } catch (e) { return false; }
  }
  /**
   * One wheel notch in the encoding the TUI negotiated. xterm's own mouse service does the
   * encoding (DEFAULT / SGR / SGR-pixels) and enforces the protocol (X10 has no wheel), so we
   * never guess a protocol. Returns whether a report was actually sent.
   */
  function sendWheel(up, clientX, clientY) {
    var cms = term._core && term._core.coreMouseService;
    if (!cms || typeof cms.triggerMouseEvent !== 'function') return false;
    var p = cellAt(clientX, clientY) || { col: 0, row: 0, x: 0, y: 0 };
    try {
      return !!cms.triggerMouseEvent({
        col: p.col, row: p.row, x: p.x, y: p.y,
        button: 4 /* WHEEL */, action: up ? 0 /* UP */ : 1 /* DOWN */,
        ctrl: false, alt: false, shift: false
      });
    } catch (e) { return false; }
  }

  /** A left click (press + release) for a TUI that reports the mouse; xterm encodes it. */
  function sendClick(clientX, clientY) {
    var cms = term._core && term._core.coreMouseService;
    if (!cms || typeof cms.triggerMouseEvent !== 'function') return false;
    var p = cellAt(clientX, clientY);
    if (!p) return false;
    // A fresh event per call: xterm's mouse service adjusts the object it is given in place.
    var make = function (action) {
      return { col: p.col, row: p.row, x: p.x, y: p.y, button: 0 /* LEFT */, action: action, ctrl: false, alt: false, shift: false };
    };
    try {
      var down = cms.triggerMouseEvent(make(1 /* DOWN */));
      cms.triggerMouseEvent(make(0 /* UP */));
      return !!down;
    } catch (e) { return false; }
  }

  var g = null;              // the gesture in progress
  var lpTimer = null;
  var lastTouchEnd = 0;
  var pinchRaf = 0;

  function cancelLongPress() { if (lpTimer) { clearTimeout(lpTimer); lpTimer = null; } }
  function touchDist(t) { var dx = t[0].clientX - t[1].clientX, dy = t[0].clientY - t[1].clientY; return Math.sqrt(dx * dx + dy * dy); }

  function onTouchStart(e) {
    e.stopPropagation();       // xterm 5's own touch scrolling must not run as well
    if (e.cancelable) e.preventDefault();   // no emulated mouse events, no native long-press UI
    var t = e.touches;
    cancelLongPress();
    if (t.length === 2) {
      g = { mode: 'pinch', d0: touchDist(t) || 1, f0: userFont };
      return;
    }
    if (t.length !== 1) { g = { mode: 'none' }; return; }
    var x = t[0].clientX, y = t[0].clientY;
    g = {
      mode: 'pending', x0: x, y0: y, lastX: x, lastY: y,
      accum: 0, lastCell: 0, lines: 0, wheelSent: false
    };
    lpTimer = setTimeout(function () {
      lpTimer = null;
      if (g && g.mode === 'pending' && term && beginSelection(g.lastX, g.lastY)) g.mode = 'select';
    }, LONG_PRESS_MS);
  }

  function verticalMove(dy, clientX, clientY) {
    // A dictated grid taller than the view pans first (finger down = see higher rows); only at
    // the pan's edge does the swipe fall through to scrollback / wheel / PgUp-PgDn.
    if (fixed && wrapEl.classList.contains('pan')) {
      var maxTop = wrapEl.scrollHeight - wrapEl.clientHeight;
      if ((dy > 0 && wrapEl.scrollTop > 0) || (dy < 0 && wrapEl.scrollTop < maxTop)) {
        wrapEl.scrollTop = clamp(wrapEl.scrollTop - dy, 0, maxTop);
        g.accum = 0;
        return;
      }
    }
    var alt = isAltScreen();
    if (alt && !inputEnabled) { g.accum = 0; return; }   // contract: send nothing
    if (!alt && !canScrollBuffer(dy)) return;
    var cell = cellHeightOf();
    if (g.lastCell > 0 && cell > 0 && Math.abs(cell - g.lastCell) > CELL_EPSILON) g.accum = 0;
    if (cell > 0) g.lastCell = cell;
    var step = touchDeltaToLines(g.accum, dy, cell);
    g.accum = step.remainder;
    if (step.lines === 0) return;
    if (!alt) {
      try { term.scrollLines(-step.lines); } catch (err) { /* torn down mid-gesture */ }
      return;
    }
    if (mouseReporting()) {
      var n = Math.min(Math.abs(step.lines), MAX_KEYS_PER_MOVE);
      var sent = false;
      for (var i = 0; i < n; i++) sent = sendWheel(step.lines > 0, clientX, clientY) || sent;
      if (sent) { g.wheelSent = true; return; }
    }
    g.lines += step.lines;     // completed-swipe PgUp/PgDn fallback, decided on touchend
  }

  function onTouchMove(e) {
    e.stopPropagation();
    if (e.cancelable) e.preventDefault();
    if (!g || !term) return;
    var t = e.touches;
    if (g.mode === 'pinch') {
      if (t.length !== 2) return;
      var f = clamp(Math.round(g.f0 * (touchDist(t) / g.d0) * 2) / 2, MIN_USER_FONT, MAX_USER_FONT);
      if (f !== userFont) {
        userFont = f;
        if (!pinchRaf) {
          pinchRaf = requestAnimationFrame(function () {
            pinchRaf = 0;
            setFontPx(userFont);
            scheduleSettle(SETTLE_MS);
          });
        }
      }
      return;
    }
    if (t.length !== 1) { cancelLongPress(); g.mode = 'none'; return; }
    var x = t[0].clientX, y = t[0].clientY;
    var dx = x - g.lastX, dy = y - g.lastY;
    g.lastX = x; g.lastY = y;

    if (g.mode === 'select') {
      // Drag past the top/bottom edge scrolls the (normal) buffer one line at a time.
      var s = screenEl();
      if (s && !isAltScreen()) {
        var r = s.getBoundingClientRect();
        var ch = cellHeightOf();
        if (y < r.top + ch * 0.5) term.scrollLines(-1);
        else if (y > r.bottom - ch * 0.5) term.scrollLines(1);
      }
      extendSelection(x, y);
      return;
    }
    if (g.mode === 'pending') {
      var axis = decideGestureAxis(x - g.x0, y - g.y0, AXIS_THRESHOLD, '');
      if (!axis) return;
      cancelLongPress();
      g.mode = axis;
      return;   // pre-lock travel is discarded (touchScroll.js)
    }
    if (g.mode === 'horizontal') {
      if (wrapEl.scrollWidth > wrapEl.clientWidth) wrapEl.scrollLeft -= dx;
      return;
    }
    if (g.mode === 'vertical') verticalMove(dy, x, y);
  }

  function onTouchEnd(e) {
    e.stopPropagation();
    cancelLongPress();
    lastTouchEnd = Date.now();
    if (!g || !term) { g = null; return; }
    if (g.mode === 'pinch') {
      if (e.touches.length === 0) {
        post('f' + userFont);
        setFontPx(userFont);
        scheduleSettle(0);
        g = null;
      }
      return;
    }
    if (e.touches.length > 0) return;
    var done = g;
    g = null;
    if (e.cancelable) e.preventDefault();
    if (done.mode === 'select') { finishSelection(); return; }
    if (done.mode === 'pending' && e.type === 'touchend') {
      // A tap raises the keyboard. When the app has turned mouse reporting on (Claude Code's
      // fullscreen UI: "Jump to bottom (click)", a panel's ×, …) it is also that app's click —
      // press + release at the tapped cell, in the negotiated encoding. Shells never see it.
      if (term.hasSelection()) { clearSelection(); return; }
      if (inputEnabled && mouseReporting()) sendClick(done.x0, done.y0);
      if (inputEnabled) {
        term.focus();
        post('t');
      }
      return;
    }
    if (done.mode === 'vertical' && e.type === 'touchend' && isAltScreen() && inputEnabled && !done.wheelSent && done.lines !== 0) {
      var pages = clamp(Math.round(Math.abs(done.lines) / Math.max(1, term.rows - 2)), 1, MAX_FALLBACK_PAGES);
      var key = done.lines > 0 ? '\x1b[5~' : '\x1b[6~';   // finger down = back in history = PgUp
      var out = '';
      for (var i = 0; i < pages; i++) out += key;
      sendUser(out);
    }
  }

  function installTouch() {
    var opts = { capture: true, passive: false };
    wrapEl.addEventListener('touchstart', onTouchStart, opts);
    wrapEl.addEventListener('touchmove', onTouchMove, opts);
    wrapEl.addEventListener('touchend', onTouchEnd, opts);
    wrapEl.addEventListener('touchcancel', onTouchEnd, opts);
    // Belt and braces: touch-derived (emulated) mouse events must never reach xterm, or a tap
    // would become a mouse report in a TUI that armed mouse tracking. Real mice still work.
    var blockEmulated = function (ev) {
      var caps = ev.sourceCapabilities;
      if ((caps && caps.firesTouchEvents) || Date.now() - lastTouchEnd < 800) {
        ev.stopPropagation();
        if (ev.cancelable) ev.preventDefault();
      }
    };
    ['mousedown', 'mouseup', 'mousemove', 'click', 'dblclick', 'auxclick', 'contextmenu'].forEach(function (type) {
      document.addEventListener(type, blockEmulated, true);
    });
    document.addEventListener('contextmenu', function (ev) { ev.preventDefault(); }, true);
  }

  // ── desktop: mouse / trackpad (platform=desktop only) ────────────────────
  /**
   * A dictated grid larger than the view pans first under the wheel / trackpad (like the touch
   * swipe); only at the pan's edge does the wheel fall through to xterm (scrollback, mouse
   * reports, or arrow keys on the alternate screen — xterm decides, as in any terminal).
   */
  function onDesktopWheel(ev) {
    if (!fixed || !wrapEl.classList.contains('pan') || ev.ctrlKey) return;
    var unit = ev.deltaMode === 1 ? (cellHeightOf() || 16) : (ev.deltaMode === 2 ? wrapEl.clientHeight : 1);
    var dx = ev.deltaX * unit, dy = ev.deltaY * unit;
    if (ev.shiftKey && !dx) { dx = dy; dy = 0; }
    var maxLeft = wrapEl.scrollWidth - wrapEl.clientWidth;
    var maxTop = wrapEl.scrollHeight - wrapEl.clientHeight;
    var used = false;
    if (dx && ((dx < 0 && wrapEl.scrollLeft > 0) || (dx > 0 && wrapEl.scrollLeft < maxLeft))) {
      wrapEl.scrollLeft = clamp(wrapEl.scrollLeft + dx, 0, maxLeft);
      used = true;
    }
    if (dy && ((dy < 0 && wrapEl.scrollTop > 0) || (dy > 0 && wrapEl.scrollTop < maxTop))) {
      wrapEl.scrollTop = clamp(wrapEl.scrollTop + dy, 0, maxTop);
      used = true;
    }
    // A mostly-horizontal swipe never scrolls the buffer, even at the pan's edge.
    if (used || Math.abs(dx) > Math.abs(dy)) {
      ev.stopPropagation();
      if (ev.cancelable) ev.preventDefault();
    }
  }

  /**
   * Click to the app, drag to select. When the remote app has turned on mouse reporting (Claude
   * Code, vim, htop…) xterm sends every press to the app and selects only with Option held, so text
   * could not be selected. Decide per gesture instead:
   *   - press and release without moving  → a click for the app (Claude Code's "Jump to bottom",
   *     a panel's ×, …), re-dispatched as press + release;
   *   - press and drag                    → a local selection (re-dispatched with Option set, which
   *     xterm's macOptionClickForcesSelection turns into a selection), so Cmd+C copies;
   *   - Option + press                    → straight to the app (drags included).
   * The wheel is untouched: it still scrolls the remote app.
   */
  var pendingPress = null;
  var DRAG_SLOP_PX = 4;

  function cloneMouse(type, ev, altKey, x, y) {
    return new MouseEvent(type, {
      bubbles: true, cancelable: true, composed: true, view: window, detail: ev.detail,
      screenX: ev.screenX, screenY: ev.screenY,
      clientX: x == null ? ev.clientX : x, clientY: y == null ? ev.clientY : y,
      ctrlKey: ev.ctrlKey, shiftKey: ev.shiftKey, metaKey: ev.metaKey, altKey: altKey,
      button: 0, buttons: type === 'mouseup' ? 0 : 1, relatedTarget: ev.relatedTarget
    });
  }

  function endPendingPress() {
    pendingPress = null;
    document.removeEventListener('mousemove', onPendingMove, true);
    document.removeEventListener('mouseup', onPendingUp, true);
  }

  function onPendingMove(e) {
    var p = pendingPress;
    if (!p) return;
    if (Math.abs(e.clientX - p.x) + Math.abs(e.clientY - p.y) < DRAG_SLOP_PX) {
      e.stopImmediatePropagation();
      return;
    }
    endPendingPress();
    // It is a drag: start a local selection where the press began; this and later moves reach
    // xterm's selection handler.
    p.target.dispatchEvent(cloneMouse('mousedown', p.ev, true, p.x, p.y));
  }

  function onPendingUp(e) {
    var p = pendingPress;
    if (!p) return;
    endPendingPress();
    e.stopImmediatePropagation();
    if (e.cancelable) e.preventDefault();
    // It is a click: hand the app its press, then its release (xterm reports both).
    p.target.dispatchEvent(cloneMouse('mousedown', p.ev, false, p.x, p.y));
    (e.target || p.target).dispatchEvent(cloneMouse('mouseup', e, false));
  }

  function onDesktopMouseDown(ev) {
    if (!ev.isTrusted || ev.button !== 0 || !mouseReporting()) return;
    ev.stopImmediatePropagation();
    if (ev.cancelable) ev.preventDefault();
    if (inputEnabled) setTimeout(function () { try { term.focus(); } catch (e) { /* gone */ } }, 0);
    if (ev.altKey) {
      // Option: the press belongs to the app (without the Option bit xterm would select).
      ev.target.dispatchEvent(cloneMouse('mousedown', ev, false));
      return;
    }
    endPendingPress();
    pendingPress = { ev: ev, target: ev.target, x: ev.clientX, y: ev.clientY };
    document.addEventListener('mousemove', onPendingMove, true);
    document.addEventListener('mouseup', onPendingUp, true);
  }

  function installDesktop() {
    wrapEl.addEventListener('wheel', onDesktopWheel, { capture: true, passive: false });
    wrapEl.addEventListener('mousedown', onDesktopMouseDown, true);
    // Clicking anywhere in the pane (also the pan margin outside the grid) focuses the terminal.
    wrapEl.addEventListener('mousedown', function () {
      if (inputEnabled) setTimeout(function () { try { term.focus(); } catch (e) { /* gone */ } }, 0);
    });
    // No WebKit page menu (Reload, ...); xterm's own right-click handling still runs.
    document.addEventListener('contextmenu', function (ev) { ev.preventDefault(); }, true);
    // Find bar of the macOS app: 'Q' / 'q' messages, results back as 'n'.
    if (typeof SearchAddon !== 'undefined') {
      try {
        search = new SearchAddon.SearchAddon();
        term.loadAddon(search);
        search.onDidChangeResults(function (r) { post('n' + r.resultIndex + ',' + r.resultCount); });
      } catch (e) { search = null; log('search unavailable: ' + e); }
    }
  }

  /** Highlight colours of the find bar, per palette. */
  function searchDecorations() {
    return themeName === 'light'
      ? { matchBackground: '#F6E3A8', matchBorder: '#E0C060', matchOverviewRuler: '#E0C060',
          activeMatchBackground: '#F2A93B', activeMatchBorder: '#C77A00', activeMatchColorOverviewRuler: '#C77A00' }
      : { matchBackground: '#5A4A22', matchBorder: '#8A6D2A', matchOverviewRuler: '#8A6D2A',
          activeMatchBackground: '#E8A33D', activeMatchBorder: '#F2BC64', activeMatchColorOverviewRuler: '#F2BC64' };
  }

  /** 'Q<json>' — find next / previous from the current match. */
  function runSearch(body) {
    var o;
    try { o = JSON.parse(body); } catch (e) { return; }
    if (!o || !o.q) { search.clearDecorations(); term.clearSelection(); post('n-1,0'); return; }
    var opts = { caseSensitive: !!o.caseSensitive, incremental: !!o.incremental, decorations: searchDecorations() };
    var found = o.prev ? search.findPrevious(o.q, opts) : search.findNext(o.q, opts);
    if (!found) post('n-1,0');
  }

  // ── message handling ─────────────────────────────────────────────────────
  function setInputEnabled(on) {
    inputEnabled = on;
    term.options.disableStdin = !on;
    if (!on) {
      composing = '';
      updateComposition();
      if (term.textarea) term.textarea.blur();
    }
  }

  function handle(data) {
    if (data instanceof ArrayBuffer) { writeBytes(new Uint8Array(data)); return; }
    if (typeof data !== 'string' || !data.length) return;
    var type = data.charAt(0);
    var body = data.slice(1);
    switch (type) {
      case 'd': writeBytes(b64ToBytes(body)); break;
      case 'r':
        term.reset();
        kb = { kitty: false, modifyOtherKeys: 0, win32Input: false };
        selAnchor = null;
        post('s');
        break;
      case 'z':
        if (body) {
          var p = body.split(',');
          var c = parseInt(p[0], 10), r = parseInt(p[1], 10);
          fixed = (c > 0 && r > 0) ? { cols: c, rows: r } : null;
        } else {
          fixed = null;
        }
        if (fixed) { termEl.classList.add('fixed'); term.resize(fixed.cols, fixed.rows); }
        scheduleSettle(0);
        break;
      case 'T': applyTheme(body); break;
      case 'F': {
        var px = clamp(Number(body) || userFont, MIN_USER_FONT, MAX_USER_FONT);
        if (px !== userFont) {
          userFont = px;
          setFontPx(px);
          scheduleSettle(0);
        }
        break;
      }
      case 'W': fitWidthOnce(); break;
      case 'e': setInputEnabled(body === '1'); break;
      case 'u': remoteCsiU = body === '1'; break;
      case 'i': sendUser(applyMods(body.slice(1), Number(body.charAt(0)) || 0)); break;
      case 'k': sendUser(keySeq(body.slice(1), Number(body.charAt(0)) || 0)); break;
      case 'p': if (inputEnabled && body) term.paste(body); break;
      case 'c': composing = body; updateComposition(); break;
      case 'x': clearSelection(); break;
      case 'a': term.selectAll(); finishSelection(); break;
      case 'V': repaint(); break;
      case 'o': if (inputEnabled) term.focus(); break;
      case 'O': if (term.textarea) term.textarea.blur(); break;
      case 'Q': if (search) runSearch(body); break;
      case 'q': if (search) { search.clearDecorations(); term.clearSelection(); } break;
      default: break;
    }
  }

  // ── boot ─────────────────────────────────────────────────────────────────
  function loadRenderer() {
    try {
      webgl = new WebglAddon.WebglAddon();
      webgl.onContextLoss(function () {
        log('webgl context lost; falling back to canvas');
        try { webgl.dispose(); } catch (e) { /* already gone */ }
        webgl = null;
        loadCanvas();
      });
      term.loadAddon(webgl);
      return;
    } catch (e) {
      log('webgl unavailable: ' + e);
      webgl = null;
    }
    loadCanvas();
  }
  function loadCanvas() {
    try { term.loadAddon(new CanvasAddon.CanvasAddon()); } catch (e) { log('canvas unavailable, using DOM renderer: ' + e); }
  }

  function installShellPromptReset() {
    // OSC 133;A = the shell is drawing its prompt. A TUI that died with mouse / focus reporting
    // armed would otherwise make every pointer event type reports into the prompt (#1792).
    // Applied synchronously at the marker's position in the stream (not via a queued write), so
    // a TUI started later in the same chunk keeps the modes it arms. Bracketed paste is untouched.
    try {
      term.parser.registerOscHandler(133, function (data) {
        if (data.charAt(0) !== 'A') return false;
        try {
          var core = term._core;
          if (core.coreMouseService && core.coreMouseService.activeProtocol !== 'NONE') {
            core.coreMouseService.activeProtocol = 'NONE';
            core.coreMouseService.activeEncoding = 'DEFAULT';
          }
          if (core.coreService && core.coreService.decPrivateModes) core.coreService.decPrivateModes.sendFocus = false;
        } catch (e) { /* internals moved: harmless */ }
        return false;
      });
    } catch (e) { /* parser API unavailable */ }
  }

  function start() {
    term = new Terminal({
      fontFamily: FONT_FAMILY,
      fontSize: userFont,
      lineHeight: 1.1,
      theme: THEMES[themeName],
      cursorBlink: false,
      scrollback: 10000,
      allowProposedApi: true,
      smoothScrollDuration: 0,
      scrollSensitivity: desktop ? 1 : 3,
      scrollOnUserInput: true,
      customGlyphs: true,
      rescaleOverlappingGlyphs: true,
      drawBoldTextInBrightColors: true,
      disableStdin: true,
      // Desktop: Option+drag selects even while a TUI has mouse reporting armed.
      macOptionClickForcesSelection: desktop
    });
    var u11 = new Unicode11Addon.Unicode11Addon();
    term.loadAddon(u11);
    term.unicode.activeVersion = '11';
    fitAddon = new FitAddon.FitAddon();
    term.loadAddon(fitAddon);
    term.open(termEl);
    loadRenderer();

    var ta = term.textarea;
    if (ta) {
      ta.setAttribute('autocomplete', 'off');
      ta.setAttribute('autocorrect', 'off');
      ta.setAttribute('autocapitalize', 'off');
      ta.setAttribute('spellcheck', 'false');
      ta.setAttribute('enterkeyhint', 'enter');
      // Android: the soft keyboard is ours (TerminalWebView's InputConnection), raised only by a tap
      // ('t'). Without this, Chromium itself shows the IME for any touch — a scroll included — while
      // this textarea keeps DOM focus. Hardware keyboards still reach it (keydown is unaffected).
      if (!desktop) ta.setAttribute('inputmode', 'none');
    }

    // userInputGate.ts: forward only what the user produced, never xterm's own answers to
    // device queries in the replayed output (DA1, DSR/CPR, DECRPM, ...).
    try {
      var cs = term._core && term._core.coreService;
      if (cs && typeof cs.onUserInput === 'function') {
        cs.onUserInput(function () { userInputPending = true; });
        gated = true;
      }
    } catch (e) { gated = false; }
    term.onData(function (d) {
      var fromUser = !gated || userInputPending;
      userInputPending = false;
      if (!fromUser && d !== '\x1b[I' && d !== '\x1b[O') return;
      if (!inputEnabled) return;
      post('d' + d);
      if (fixed) setTimeout(function () { revealCursor(false); }, 120);
    });
    // DEFAULT-encoded mouse reports (the only binary xterm produces).
    term.onBinary(function (d) { if (inputEnabled) post('b' + d); });

    term.attachCustomKeyEventHandler(function (ev) {
      try {
        var decision = decideKey(ev);
        if (!decision) return true;
        ev.preventDefault();
        if (decision.action === 'copy') { post('C' + term.getSelection()); return false; }
        if (decision.action === 'newline') { sendUser(decision.data); return false; }
        if (decision.action === 'paste') { post('P'); return false; }
        return false;   // swallow
      } catch (e) {
        return true;    // never break normal keys
      }
    });

    term.onSelectionChange(function () {
      if (selNotifyTimer) clearTimeout(selNotifyTimer);
      selNotifyTimer = setTimeout(function () {
        selNotifyTimer = null;
        if (!term.hasSelection() && !(g && g.mode === 'select')) { selAnchor = null; post('s'); }
      }, 100);
    });
    term.onCursorMove(function () { if (composing) updateComposition(); });

    installShellPromptReset();
    if (desktop) installDesktop();
    else installTouch();

    if (typeof ResizeObserver !== 'undefined') {
      new ResizeObserver(function () { scheduleSettle(); }).observe(wrapEl);
    } else {
      window.addEventListener('resize', function () { scheduleSettle(); });
    }

    try {
      document.fonts.addEventListener('loadingdone', function () {
        try { term.clearTextureAtlas(); term.refresh(0, term.rows - 1); } catch (e) { /* renderer gone */ }
      });
    } catch (e) { /* FontFaceSet events unsupported */ }

    document.addEventListener('visibilitychange', function () {
      if (document.visibilityState !== 'visible') return;
      repaint();
      requestAnimationFrame(repaint);   // again once the compositor is back
    });

    window.__wmuxTerm = term;   // debugging aid (chrome://inspect in debug builds)
    settle();
    started = true;
    post('R');
    var queued = inbox;
    inbox = [];
    for (var i = 0; i < queued.length; i++) receive(queued[i]);
  }

  function boot() {
    applyTheme(themeName);   // page background before the first paint (no dark flash on light)
    var go = function () { if (!term) start(); };
    try {
      // Load every bundled face before the first paint: the canvas/WebGL renderers cache each glyph
      // in a texture atlas, so a glyph drawn with a fallback before its font arrived would stay wrong.
      var loads = Promise.all(FONT_SAMPLES.map(function (f) {
        return document.fonts.load('400 ' + userFont + 'px "' + f[0] + '"', f[1]);
      }).concat([document.fonts.load('700 ' + userFont + 'px "JetBrains Mono"', 'M')]));
      Promise.race([loads, new Promise(function (r) { setTimeout(r, 1500); })]).then(go, go);
    } catch (e) {
      go();
    }
  }
  boot();
})();
