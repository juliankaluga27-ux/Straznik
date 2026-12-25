'use strict';
// Wspólne: ustawienia, baza, uprawnienia. Zasady muszą być takie same jak w server/lib.php.
const crypto = require('crypto');
const mysql = require('mysql2/promise');

// Plik KLUCZ=WARTOŚĆ czytany dosłownie – hasło ze znakami $ # ' nie zostanie przekręcone.
const env = Object.assign({}, process.env);
if (env.LIVE_ENV_FILE) {
  require('fs').readFileSync(env.LIVE_ENV_FILE, 'utf8').split('\n').forEach((l) => { const m = /^([A-Z_]+)=(.*)$/.exec(l); if (m && env[m[1]] === undefined) env[m[1]] = m[2]; });
}
const cfg = {
  port: +(env.PORT || 8090), host: env.HOST || '127.0.0.1',
  notifyPort: +(env.NOTIFY_PORT || 8091), notifyHost: env.NOTIFY_HOST || '127.0.0.1',
  secret: env.LIVE_SECRET || '', base: (env.BASE_URL || 'http://localhost/').replace(/\/*$/, '/'),
  vapidPublic: env.VAPID_PUBLIC || '', vapidPrivate: env.VAPID_PRIVATE || '',
  tgToken: env.TELEGRAM_TOKEN || '', tgApi: (env.TELEGRAM_API || 'https://api.telegram.org').replace(/\/+$/, ''),
  ntfy: (env.NTFY_SERVER || 'https://ntfy.sh').replace(/\/+$/, ''),
  mediaDir: env.MEDIA_DIR || '', alarmFile: env.ALARM_FILE || '',
  pollMs: +(env.POLL_MS || 50000), goneStartMs: +(env.GONE_START_MS || 600000), goneEveryMs: +(env.GONE_EVERY_MS || 300000)
};
if (cfg.secret.length < 16) { console.error('Brak LIVE_SECRET (co najmniej 16 znaków).'); process.exit(1); }

const db = mysql.createPool({
  host: env.DB_HOST || '127.0.0.1', port: +(env.DB_PORT || 3306), user: env.DB_USER, password: env.DB_PASS, database: env.DB_NAME,
  charset: 'utf8mb4', connectionLimit: 5, connectTimeout: 8000, enableKeepAlive: true
});
async function q(sql, params) { return (await db.query(sql, params || []))[0]; }

const now = () => Math.floor(Date.now() / 1000);
const sha = (s) => crypto.createHash('sha256').update(String(s)).digest('hex');
function same(a, b) { const x = Buffer.from(sha(a)), y = Buffer.from(sha(b)); return crypto.timingSafeEqual(x, y); }
function parse(s) { try { const v = JSON.parse(s || 'null'); return v && typeof v === 'object' ? v : {}; } catch (e) { return {}; } }

function people(c) {
  if (c.people && typeof c.people === 'object') return c.people;
  const lv = c.levels || {};
  return { c1: { rank: 1, name: (lv[1] || {}).name || 'Dziecko' }, g1: { rank: 2, name: (lv[2] || {}).name || 'Opiekun' } };
}
const rankOf = (c, pid) => { const p = people(c); return Object.prototype.hasOwnProperty.call(p, pid) ? (parseInt((p[pid] || {}).rank, 10) || 1) : 0; };
function guardianCanMessage(c) { const v = ((c.levels || {})[2] || {}).canMessage; return v === undefined || v === null || !!v; }

function cookies(req) {
  const out = {};
  String(req.headers.cookie || '').split(';').forEach((p) => { const i = p.indexOf('='); if (i > 0) out[p.slice(0, i).trim()] = p.slice(i + 1).trim(); });
  return out;
}

// Kto łączy się z panelu. Te same sesje co w PHP (skróty tokenów w sz_sessions / sz_gsessions). Zwraca null, gdy brak dostępu.
async function actor(ck, as, code) {
  const tok = (n) => (/^[0-9a-f]{64}$/.test(ck[n] || '') ? sha(ck[n]) : '');
  if (as === 'child' || as === 'guardian') {
    const t = tok(as === 'child' ? 'sz_csession' : 'sz_gsession');
    if (!t) return null;
    const r = (await q('SELECT d.id, d.config, g.pid FROM sz_gsessions g JOIN sz_devices d ON d.id = g.device_id WHERE g.token_hash = ? AND g.expires_at > ?', [t, now()]))[0];
    if (!r) return null;
    const c = parse(r.config);
    if (rankOf(c, r.pid) !== (as === 'child' ? 1 : 2)) return null;
    return { as, dev: r.id, pid: r.pid, name: people(c)[r.pid].name || '', chat: as === 'child' || guardianCanMessage(c) };
  }
  if (as !== 'admin' || !/^[A-Z2-9]{8}$/.test(code || '')) return null;
  const s = tok('sz_session');
  if (s) {
    const u = (await q('SELECT user_id FROM sz_sessions WHERE token_hash = ? AND expires_at > ?', [s, now()]))[0];
    if (u) {
      const d = (await q('SELECT d.id FROM sz_devices d WHERE d.code = ? AND (d.user_id = ? OR EXISTS (SELECT 1 FROM sz_device_users m WHERE m.device_id = d.id AND m.user_id = ?))', [code, u.user_id, u.user_id]))[0];
      return d ? { as, dev: d.id, pid: 'u' + u.user_id, name: 'Admin', chat: true } : null;
    }
  }
  const a = tok('sz_asession');
  if (!a) return null;
  const d = (await q("SELECT d.id FROM sz_gsessions g JOIN sz_devices d ON d.id = g.device_id WHERE g.token_hash = ? AND g.pid = '__admin__' AND g.expires_at > ? AND d.code = ?", [a, now(), code]))[0];
  return d ? { as, dev: d.id, pid: '__admin__', name: 'Admin', chat: true } : null;
}

module.exports = { cfg, db, q, now, sha, same, parse, people, rankOf, guardianCanMessage, cookies, actor };
