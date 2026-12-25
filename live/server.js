'use strict';
// Strażnik – usługa „na żywo”. Port publiczny (za nginx/Caddy): panel (WebSocket lub SSE) i iPad (długie zapytania).
// Port wewnętrzny: krótkie wiadomości od PHP po każdym zapisie. Bez tej usługi panel działa dalej przez odpytywanie.
const http = require('http');
const crypto = require('crypto');
const { WebSocketServer } = require('ws');
const C = require('./common');
const notify = require('./notify');
const media = require('./media');
const { cfg, q, now } = C;

const conns = new Set();       // otwarte panele: { id, who, send, close, watch, ck, as, code }
const polls = new Map();       // iPad (id) → oczekujące zapytanie
const watched = new Map();     // iPad (id) → do kiedy uważamy, że ktoś patrzy (ms)
const MAX_CONNS = 500, MAX_PER_DEVICE = 40, WATCH_GRACE = 15000;

// ---------- Panel ----------
function visible(w, m) { // czy ta osoba może zobaczyć zdarzenie
  if (w.dev !== m.dev) return false;
  if (m.t === 'chat' || m.t === 'read' || m.t === 'typing') {
    if (!w.chat) return false;
    return w.as !== 'child' || (m.thread === 'kid' && m.kid === w.pid);
  }
  if (m.t === 'live') return w.as === 'admin';
  return m.t === 'config' && w.as !== 'child';
}
function broadcast(m, except) {
  const out = Object.assign({}, m); delete out.dev;
  const text = JSON.stringify(out);
  conns.forEach((c) => { if (c !== except && visible(c.who, m) && (m.t !== 'live' || c.watch)) c.send(text); });
}
const isWatched = (dev) => (watched.get(dev) || 0) > Date.now();
function refreshWatch(dev) {
  const any = [...conns].some((c) => c.who.dev === dev && c.watch);
  if (any) watched.set(dev, Infinity);
  else if (watched.get(dev) === Infinity) {
    watched.set(dev, Date.now() + WATCH_GRACE); // odświeżenie strony nie przerywa podglądu
    setTimeout(() => { if (!isWatched(dev)) { watched.delete(dev); checkPoll(dev); } }, WATCH_GRACE + 200);
  }
  checkPoll(dev);
}
function addConn(who, ck, as, code, send, close) {
  if (conns.size >= MAX_CONNS || [...conns].filter((c) => c.who.dev === who.dev).length >= MAX_PER_DEVICE) return null;
  const c = { id: crypto.randomBytes(16).toString('hex'), who, ck, as, code, send, close, watch: false, typed: 0 };
  conns.add(c);
  send(JSON.stringify({ t: 'hello', cid: c.id }));
  return c;
}
function dropConn(c) { if (c && conns.delete(c)) refreshWatch(c.who.dev); }
function fromPanel(c, m) {
  if (!m || typeof m !== 'object') return;
  if (m.t === 'watch' && c.who.as === 'admin') { c.watch = !!m.on; refreshWatch(c.who.dev); }
  if (m.t === 'typing' && c.who.chat && Date.now() - c.typed > 1000) {
    c.typed = Date.now();
    const thread = m.thread === 'staff' ? 'staff' : 'kid';
    if (thread === 'staff' && c.who.as === 'child') return;
    const kid = thread === 'staff' ? '' : (c.who.as === 'child' ? c.who.pid : String(m.kid || '').slice(0, 16));
    broadcast({ t: 'typing', dev: c.who.dev, thread, kid, name: c.who.name, child: c.who.as === 'child' }, c);
  }
}
// Co minutę sprawdzamy, czy sesje dalej są ważne (wylogowanie, usunięty opiekun, zmienione uprawnienia).
setInterval(async () => {
  for (const c of [...conns]) {
    try {
      const w = await C.actor(c.ck, c.as, c.code);
      if (!w || w.dev !== c.who.dev) { c.close(); dropConn(c); } else c.who = w;
    } catch (e) { return; } // baza chwilowo nie działa – nie rozłączamy
  }
}, 60000).unref();

// ---------- iPad ----------
async function device(req, url) {
  const code = String(url.searchParams.get('device') || '').toUpperCase(), tok = String(req.headers['x-sz-token'] || '');
  if (!/^[A-Z2-9]{8}$/.test(code) || !/^[0-9a-f]{64}$/.test(tok)) return null;
  const d = (await q('SELECT id, token_hash FROM sz_devices WHERE code = ?', [code]))[0];
  return d && C.same(d.token_hash, C.sha(tok)) ? d : null;
}
function answerPoll(p, body) {
  if (p.done) return;
  p.done = true; clearTimeout(p.timer);
  if (polls.get(p.dev) === p) polls.delete(p.dev);
  json(p.res, 200, Object.assign({ ok: true, sync: false, watch: isWatched(p.dev) }, body));
}
// Czy iPad ma coś do odebrania: nowsze ustawienia/polecenia, nowa wiadomość, ktoś zaczął albo przestał patrzeć.
async function checkPoll(dev) {
  const p = polls.get(dev);
  if (!p) return;
  if (isWatched(dev) !== p.watch) return answerPoll(p, {});
  try {
    const r = (await q("SELECT d.rev, (SELECT MAX(c.id) FROM sz_chat c WHERE c.device_id = d.id AND c.thread = 'kid' AND c.role <> 'child') AS chat FROM sz_devices d WHERE d.id = ?", [dev]))[0];
    if (r && (r.rev > p.rev || (r.chat || 0) > p.chat)) answerPoll(p, { sync: true });
  } catch (e) { console.error('poll:', e.message); }
}
async function poll(req, res, url) {
  const d = await device(req, url);
  if (!d) return json(res, 403, { ok: false });
  const old = polls.get(d.id);
  if (old) answerPoll(old, {}); // jedno połączenie na iPada
  const n = (k) => parseInt(url.searchParams.get(k), 10) || 0;
  const p = { dev: d.id, res, rev: n('rev'), chat: n('chat'), watch: n('watch') === 1, done: false };
  p.timer = setTimeout(() => answerPoll(p, {}), cfg.pollMs);
  res.on('close', () => { if (!p.done) { p.done = true; clearTimeout(p.timer); if (polls.get(d.id) === p) polls.delete(d.id); } });
  polls.set(d.id, p);
  await q('UPDATE sz_devices SET seen_at = ? WHERE id = ?', [now(), d.id]);
  checkPoll(d.id);
}
function cleanLive(x) {
  const s = (v, n) => String(v == null ? '' : v).slice(0, n), out = { at: now() };
  if (x.app) out.app = s(x.app, 80); if (x.bid) out.bid = s(x.bid, 120); if (x.who) out.who = s(x.who, 40);
  ['battery', 'left'].forEach((k) => { if (Number.isFinite(x[k])) out[k] = Math.round(x[k]); });
  ['charging', 'wifi', 'locked', 'admin'].forEach((k) => { if (x[k] !== undefined) out[k] = !!x[k]; });
  return out;
}

// ---------- HTTP ----------
function json(res, code, body) {
  if (res.headersSent || res.destroyed) return;
  res.writeHead(code, { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff' });
  res.end(JSON.stringify(body));
}
function readBody(req, max) {
  return new Promise((ok, bad) => {
    let n = 0; const parts = [];
    req.on('data', (b) => { n += b.length; if (n > max) { bad(new Error('za duże')); req.destroy(); } else parts.push(b); });
    req.on('end', () => ok(C.parse(Buffer.concat(parts).toString('utf8'))));
    req.on('error', bad);
  });
}
// /guarder/live/poll → poll (działa z przedrostkiem i bez niego)
const route = (url) => url.pathname.split('/').filter(Boolean).pop() || '';

const server = http.createServer(async (req, res) => {
  try {
    const url = new URL(req.url, 'http://x'), r = route(url);
    if (r === 'health') { await q('SELECT 1'); return json(res, 200, { ok: true }); }
    if (r === 'poll' && req.method === 'GET') return await poll(req, res, url);
    if (r === 'state' && req.method === 'POST') {
      const d = await device(req, url);
      if (!d) return json(res, 403, { ok: false });
      const live = cleanLive(await readBody(req, 4096));
      await q('UPDATE sz_devices SET live = ?, seen_at = ? WHERE id = ?', [JSON.stringify(live), now(), d.id]);
      broadcast({ t: 'live', dev: d.id, live });
      return json(res, 200, { ok: true, watch: isWatched(d.id) });
    }
    if (r === 'sse' && req.method === 'GET') {
      const ck = C.cookies(req), as = url.searchParams.get('as'), code = url.searchParams.get('device');
      const who = await C.actor(ck, as, code);
      if (!who) return json(res, 403, { ok: false });
      res.writeHead(200, { 'Content-Type': 'text/event-stream; charset=utf-8', 'Cache-Control': 'no-store', 'X-Accel-Buffering': 'no' });
      const c = addConn(who, ck, as, code, (t) => res.write('data: ' + t + '\n\n'), () => res.end());
      if (!c) return res.end();
      const beat = setInterval(() => res.write(': \n\n'), 25000);
      res.on('close', () => { clearInterval(beat); dropConn(c); });
      return;
    }
    if (r === 'send' && req.method === 'POST') { // dla SSE: „pisze…” i „ktoś patrzy”
      if (req.headers['x-requested-with'] !== 'Straznik') return json(res, 403, { ok: false });
      const m = await readBody(req, 2048), c = [...conns].find((x) => x.id === m.cid);
      if (!c) return json(res, 404, { ok: false });
      fromPanel(c, m);
      return json(res, 200, { ok: true });
    }
    json(res, 404, { ok: false });
  } catch (e) { console.error(req.method, route(new URL(req.url, 'http://x')), e.message); json(res, 503, { ok: false }); }
});
server.requestTimeout = 0;
server.keepAliveTimeout = 65000;

const wss = new WebSocketServer({ noServer: true, maxPayload: 2048 });
server.on('upgrade', async (req, socket, head) => {
  const no = (t) => { socket.write('HTTP/1.1 ' + t + '\r\nConnection: close\r\n\r\n'); socket.destroy(); };
  socket.on('error', () => {});
  try {
    const url = new URL(req.url, 'http://x');
    let from = ''; try { from = new URL(req.headers.origin || '').host; } catch (e) { /* brak nagłówka */ }
    if (route(url) !== 'ws' || !from || (from !== req.headers.host && from !== new URL(cfg.base).host)) return no('403 Forbidden'); // tylko nasza strona
    const ck = C.cookies(req), as = url.searchParams.get('as'), code = url.searchParams.get('device');
    const who = await C.actor(ck, as, code);
    if (!who) return no('403 Forbidden');
    wss.handleUpgrade(req, socket, head, (ws) => {
      const c = addConn(who, ck, as, code, (t) => { if (ws.readyState === 1) ws.send(t); }, () => ws.close(4001));
      if (!c) return ws.close(1013);
      ws.alive = true;
      ws.on('pong', () => { ws.alive = true; });
      ws.on('message', (b) => fromPanel(c, C.parse(String(b))));
      ws.on('close', () => dropConn(c));
      ws.on('error', () => ws.terminate());
    });
  } catch (e) { no('503 Service Unavailable'); }
});
setInterval(() => wss.clients.forEach((ws) => { if (!ws.alive) return ws.terminate(); ws.alive = false; ws.ping(); }), 30000).unref();

// ---------- Wiadomości od PHP ----------
const KNOWN = { chat: 1, read: 1, config: 1 };
const inner = http.createServer(async (req, res) => {
  if (req.method !== 'POST' || req.url !== '/notify' || !C.same(req.headers['x-live-secret'] || '', cfg.secret)) return json(res, 403, { ok: false });
  try {
    const m = await readBody(req, 65536);
    json(res, 200, { ok: true });
    const dev = +m.dev || 0;
    if (KNOWN[m.t] && dev) broadcast({ t: m.t, dev, thread: m.thread, kid: m.kid, id: m.id, rev: m.rev });
    if (m.t === 'chat' || m.t === 'config') checkPoll(dev);
    if (m.t === 'chat' && m.conv) media.run();
    if (m.t === 'sync' && dev) {
      if (m.cfg) broadcast({ t: 'config', dev, rev: m.rev });
      if ([...conns].some((c) => c.who.dev === dev && c.watch)) {
        const d = (await q('SELECT live FROM sz_devices WHERE id = ?', [dev]))[0];
        if (d) broadcast({ t: 'live', dev, live: C.parse(d.live) });
      }
    }
    if (m.t === 'event') notify.kick();
  } catch (e) { console.error('notify:', e.message); json(res, 400, { ok: false }); }
});

server.listen(cfg.port, cfg.host, () => console.log('Strażnik na żywo: port ' + cfg.port));
inner.listen(cfg.notifyPort, cfg.notifyHost);
notify.start();
media.start();

function stop() {
  polls.forEach((p) => answerPoll(p, {}));
  conns.forEach((c) => c.close());
  server.close(); inner.close();
  setTimeout(() => process.exit(0), 500);
}
process.on('SIGTERM', stop);
process.on('SIGINT', stop);
process.on('unhandledRejection', (e) => console.error('błąd:', e && e.message));
