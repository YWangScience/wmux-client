// Minimal fake wmux daemon for UI testing the Android client. Logs every request.
// Copy used by mac/Sources/WmuxSelfTest (adds the /_streams hook); run: PORT=17699 node fake-wmux.mjs
import http from 'node:http';

const PORT = Number(process.env.PORT || 7681);
const sessions = [
  { id: 's1', cwd: '/Users/me/software', cols: 120, rows: 40, state: 'attached', agent: 'claude', lastDetectedAgent: 'claude', agentAlive: true, lastActivity: Date.now(), workspace: 'SOFTWARE', workspaceId: 'ws1', cwdLeaf: 'software', paneName: 'w6-1', surfaceTitle: '✳ GW overlap review', paneId: 'p1' },
  { id: 's3', cwd: '/Users/me/software', cols: 100, rows: 30, state: 'attached', agent: 'claude', lastDetectedAgent: 'claude', agentAlive: true, lastActivity: Date.now(), workspace: 'SOFTWARE', workspaceId: 'ws1', cwdLeaf: 'software', paneName: 'w6-2', surfaceTitle: '✳ fix flaky tests', paneId: 'p2' },
  { id: 's2', cwd: '/Users/me/temp', cols: 100, rows: 30, state: 'detached', agent: null, shell: 'zsh', lastActivity: Date.now(), workspace: 'WORKSPACE 2', workspaceId: 'ws2', cwdLeaf: 'temp', paneName: 'w24-1' },
];
const log = (...a) => console.log(new Date().toISOString().slice(11, 23), ...a);

function snapshot(s) {
  let out = '\x1b[2J\x1b[H';
  out += `\x1b[1;32mFAKE wmux pane ${s.id}\x1b[0m  size ${s.cols}x${s.rows}\r\n`;
  out += '\x1b[35m⏵⏵ auto mode on\x1b[0m (shift+tab to cycle) · ⎿ ✳ ✻ ✶ ⏺ ● ⠋⠙⠹⠸ ↻ ⟳ ✔ ✘ ★ ⧉ ⚠ ↯ ⏸ │╭─╮ ▌█▒ \ue0b0 \uf015 \uf418 ※\r\n';
  for (let i = 1; i < s.rows - 1; i++) out += `\x1b[3${i % 7 + 1}mline ${String(i).padStart(3)}\x1b[0m ` + '中文测试 abcdefghijklmnopqrstuvwxyz '.repeat(2) + '\r\n';
  out += '$ ';
  return Buffer.from(out).toString('base64');
}

const streams = new Map();
const desk = new Map();
const server = http.createServer((req, res) => {
  const u = new URL(req.url, 'http://x');
  const send = (code, body) => { res.writeHead(code, { 'content-type': 'application/json' }); res.end(JSON.stringify(body)); };
  let body = [];
  req.on('data', (c) => body.push(c));
  req.on('end', () => {
    body = Buffer.concat(body);
    if (!u.pathname.startsWith('/api/stream') && !u.pathname.startsWith('/api/events')) log(req.method, u.pathname + u.search, body.length ? body.toString('utf8').slice(0, 120) : '');
    if (u.pathname === '/api/pair') return send(200, { deviceId: 'dev1', deviceSecret: 'sec', token: 'dev1.sec' });
    if (u.pathname === '/api/config') return send(200, { allowInput: true, allowUpload: false, allowTranscript: false, gatedTools: [], gateEnabled: true, protocolVersion: 1, minProtocolVersion: 1, serverVersion: 'fake', hostPlatform: 'darwin' });
    if (u.pathname === '/api/sessions' && req.method === 'GET') return send(200, { sessions });
    if (u.pathname === '/api/workspaces') return send(200, { activeWorkspaceId: 'ws1', workspaces: [
      { id: 'ws1', name: 'SOFTWARE', order: 1, color: 'blue', panes: [{ sessionId: 's1', paneId: 'p1', paneName: 'w6-1' }, { sessionId: 's3', paneId: 'p2', paneName: 'w6-2' }],
        layout: { root: { kind: 'split', direction: 'horizontal', sizes: [50, 50], children: [
          { kind: 'leaf', paneId: 'p2', surfaces: [{ surfaceId: 'a', kind: 'terminal', ptyId: 's3' }], activeIndex: 0 },
          { kind: 'leaf', paneId: 'p1', surfaces: [{ surfaceId: 'b', kind: 'terminal', ptyId: 's1' }], activeIndex: 0 }] }, unplaced: [] } },
      { id: 'ws2', name: 'WORKSPACE 2', order: 0, pinned: true, panes: [{ sessionId: 's2', paneName: 'w24-1' }] },
    ] });
    if (u.pathname === '/api/approvals') return send(200, { pending: [], recent: [] });
    // test hook (WmuxSelfTest): open /api/stream connections per session
    if (u.pathname === '/_streams') return send(200, Object.fromEntries([...streams].map(([k, v]) => [k, v.size])));
    if (u.pathname === '/_desk') {   // test hook: desk takes/releases the size: /_desk?s=s1&cols=151&rows=47 (cols=0 releases)
      const s = sessions.find((x) => x.id === u.searchParams.get('s'));
      const cols = Number(u.searchParams.get('cols')), rows = Number(u.searchParams.get('rows'));
      if (!cols) { desk.delete(s.id); return send(200, { released: true }); }
      desk.set(s.id, { cols, rows }); s.cols = cols; s.rows = rows;
      for (const w of streams.get(s.id) || []) { w.write(`event: meta\ndata: ${JSON.stringify({ cols, rows, truncated: false, omittedBytes: 0, resize: true })}\n\n`); w.write(`event: data\ndata: ${snapshot(s)}\n\n`); }
      return send(200, { cols, rows });
    }
    const m = u.pathname.match(/^\/api\/sessions\/([^/]+)\/resize$/);
    if (m) {
      const s = sessions.find((x) => x.id === m[1]);
      const { cols, rows } = JSON.parse(body.toString() || '{}');
      if (desk.has(s.id)) { log(`RESIZE ${m[1]} -> ${cols}x${rows} REFUSED desk-owns`); return send(409, { error: 'desk-owns-size', cols: s.cols, rows: s.rows, owner: 'desk' }); }
      log(`RESIZE ${m[1]} -> ${cols}x${rows}`);
      s.cols = cols; s.rows = rows;
      for (const w of streams.get(s.id) || []) { w.write(`event: meta\ndata: ${JSON.stringify({ cols, rows, truncated: false, omittedBytes: 0 })}\n\n`); w.write(`event: snapshot\ndata: ${snapshot(s)}\n\n`); }
      return send(200, { cols, rows, owner: 'caller' });
    }
    if (u.pathname === '/api/input') {
      const s = sessions.find((x) => x.id === u.searchParams.get('session'));
      log('INPUT', JSON.stringify(body.toString('utf8')));
      for (const w of streams.get(s.id) || []) w.write(`event: data\ndata: ${body.toString('base64')}\n\n`);
      res.writeHead(204); return res.end();
    }
    if (u.pathname === '/api/stream') {
      const s = sessions.find((x) => x.id === u.searchParams.get('session'));
      if (!s) return send(404, { error: 'session not found' });
      log('STREAM open', s.id);
      res.writeHead(200, { 'content-type': 'text/event-stream', 'cache-control': 'no-cache' });
      res.write(`event: meta\ndata: ${JSON.stringify({ cols: s.cols, rows: s.rows, truncated: false, omittedBytes: 0, commandRunning: false })}\n\n`);
      res.write(`event: snapshot\ndata: ${snapshot(s)}\n\n`);
      if (!streams.has(s.id)) streams.set(s.id, new Set());
      streams.get(s.id).add(res);
      const t = setInterval(() => res.write(': ping\n\n'), 25000);
      res.on('close', () => { clearInterval(t); streams.get(s.id).delete(res); log('STREAM close', s.id); });
      return;
    }
    if (u.pathname === '/api/events') {
      if ((req.headers.accept || '').includes('text/event-stream')) {
        res.writeHead(200, { 'content-type': 'text/event-stream' });
        res.write(': open\n\n');
        const t = setInterval(() => res.write(': ping\n\n'), 25000);
        res.on('close', () => clearInterval(t));
        return;
      }
      return send(200, { epoch: 'e1', headId: 0, reset: false, events: [] });
    }
    send(404, { error: 'not found' });
  });
});
server.listen(PORT, '127.0.0.1', () => log('fake wmux on', PORT));
