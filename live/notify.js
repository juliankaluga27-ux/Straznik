'use strict';
// Powiadomienia w tle: zdarzenie (sz_events) → kto i jakim kanałem (sz_deliveries) → wysyłka z ponawianiem.
// Tu jest też alarm „iPad zniknął / wrócił”.
const fs = require('fs');
const webpush = require('web-push');
const C = require('./common');
const { cfg, q, db, now, parse } = C;

const RETRY = [15, 60, 300, 900];
let busy = false, again = false, lastErr = '';

function fail(where, e) { if (e.code === 'ER_NO_SUCH_TABLE' || e.code === 'ER_BAD_FIELD_ERROR') return; const t = where + ': ' + e.message; if (t !== lastErr) console.error(lastErr = t); }

async function tgToken() {
  if (cfg.tgToken) return cfg.tgToken;
  const r = (await q("SELECT v FROM sz_settings WHERE k = 'tg_token'"))[0];
  return r ? r.v : '';
}

// Kto ma teraz dostęp do iPada i powinien dostać to zdarzenie.
async function recipients(d, ev, o) {
  if (String(o.to || '').startsWith('one:')) return [o.to.slice(4)];
  const list = ['d:' + d.id + ':__admin__'];
  if (d.user_id) list.push('u:' + d.user_id);
  (await q('SELECT user_id FROM sz_device_users WHERE device_id = ?', [d.id])).forEach((r) => list.push('u:' + r.user_id));
  const c = parse(d.config);
  if (o.to !== 'admins' && ev !== 'photo' && (ev !== 'chat' || C.guardianCanMessage(c))) {
    Object.keys(C.people(c)).forEach((pid) => { if (C.rankOf(c, pid) === 2) list.push('d:' + d.id + ':' + pid); });
  }
  return [...new Set(list)].filter((i) => i !== o.skip);
}

async function expand(e) {
  const rows = [], o = parse(e.data), t = now();
  const d = (await q('SELECT id, user_id, config FROM sz_devices WHERE id = ?', [e.device_id]))[0];
  if (d && e.at > t - 3600) { // starszych (np. po dłuższej przerwie usługi) nie wysyłamy
    for (const ident of await recipients(d, e.ev, o)) {
      const p = (await q('SELECT * FROM sz_prefs WHERE ident = ?', [ident]))[0];
      if (!p) continue;
      const set = parse(p.prefs), want = (ch) => (o.ch ? o.ch === ch : (((set.on || {})[e.ev] || {})[ch] !== false));
      const msg = { title: e.title, body: e.body, url: o.url || '', ev: e.ev, dev: d.id };
      if (want('push')) for (const s of await q('SELECT id FROM sz_push WHERE ident = ?', [ident])) rows.push(['push', s.id, ident, JSON.stringify(msg), t, t]);
      if (want('tg') && p.tg_chat) rows.push(['tg', null, ident, JSON.stringify(Object.assign({ chat: p.tg_chat, thread: o.thread, kid: o.kid, req: o.req, minutes: o.minutes }, msg)), t, t]);
      if (want('ntfy') && p.ntfy) {
        const hide = o.private && !set.full; // treść rozmów nie trafia na obcy serwer, chyba że rodzic to włączy
        rows.push(['ntfy', null, ident, JSON.stringify(Object.assign({}, msg, hide ? { title: 'Strażnik – czat', body: 'Nowa wiadomość. Otwórz panel, żeby ją przeczytać.' } : {}, { topic: p.ntfy })), t, t]);
      }
    }
  }
  const con = await db.getConnection();
  try {
    await con.beginTransaction();
    const [r] = await con.query('DELETE FROM sz_events WHERE id = ?', [e.id]);
    if (r.affectedRows && rows.length) await con.query('INSERT INTO sz_deliveries (channel, target, ident, payload, next_at, at) VALUES ?', [rows]);
    await con.commit();
  } catch (x) { await con.rollback(); throw x; } finally { con.release(); }
}

async function post(url, body) {
  const r = await fetch(url, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body), signal: AbortSignal.timeout(10000) });
  return { status: r.status, body: parse(await r.text()) };
}
const link = (m) => cfg.base + (m.url || '');

// Zwraca true, gdy wysłane albo nie ma sensu ponawiać; false = spróbuj później.
const send = {
  async push(row, m) {
    const s = (await q('SELECT * FROM sz_push WHERE id = ? AND ident = ?', [row.target, row.ident]))[0];
    if (!s) return true;
    if (s.endpoint === 'app:') { // aplikacja na iPhonie sama odbiera (api.php: app_fetch)
      await q('INSERT INTO sz_inbox (push_id, payload, at) VALUES (?, ?, ?)', [s.id, JSON.stringify({ title: m.title, body: m.body, url: m.url, ev: m.ev }), now()]);
      return true;
    }
    if (!cfg.vapidPublic) return true;
    try {
      await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } },
        JSON.stringify({ title: m.title, body: m.body, url: m.url, tag: m.ev + m.dev }),
        { vapidDetails: { subject: cfg.base, publicKey: cfg.vapidPublic, privateKey: cfg.vapidPrivate }, TTL: 86400, urgency: 'high', timeout: 10000 });
      return true;
    } catch (e) {
      if (e.statusCode === 404 || e.statusCode === 410) { await q('DELETE FROM sz_push WHERE id = ?', [s.id]); return true; } // telefon wycofał zgodę
      console.error('push:', e.statusCode || e.message);
      return e.statusCode === 400 || e.statusCode === 403 || e.statusCode === 413;
    }
  },
  async tg(row, m) {
    const token = await tgToken();
    if (!token) return true;
    const kb = [];
    if (m.req) {
      const r = [];
      if (m.minutes > 0) r.push({ text: '✅ Daj ' + m.minutes + ' min', callback_data: 'ok:' + m.dev + ':' + m.req });
      r.push({ text: '❌ Odmów', callback_data: 'no:' + m.dev + ':' + m.req });
      kb.push(r);
    }
    if (cfg.base.startsWith('https://')) kb.push([{ text: 'Otwórz panel', url: link(m) }]);
    const r = await post(cfg.tgApi + '/bot' + token + '/sendMessage', { chat_id: m.chat, text: m.title + '\n' + m.body, reply_markup: { inline_keyboard: kb } });
    if (r.status === 200 && r.body.ok) {
      if (m.ev === 'chat') await q('INSERT IGNORE INTO sz_tg_msgs (chat, msg, device_id, thread, kid, at) VALUES (?, ?, ?, ?, ?, ?)', [m.chat, r.body.result.message_id, m.dev, m.thread, m.kid || '', now()]);
      return true;
    }
    if (r.status === 403) { await q('UPDATE sz_prefs SET tg_chat = NULL, tg_name = NULL WHERE tg_chat = ?', [m.chat]); return true; } // bot zablokowany
    console.error('telegram:', r.status, r.body.description || '');
    return r.status === 400;
  },
  async ntfy(row, m) {
    const r = await post(cfg.ntfy, { topic: m.topic, title: m.title, message: m.body, click: link(m), priority: m.ev === 'alarm' || m.ev === 'gone' ? 4 : 3, tags: ['shield'] });
    if (r.status !== 200) console.error('ntfy:', r.status);
    return r.status === 200 || (r.status >= 400 && r.status < 500 && r.status !== 429);
  }
};

async function deliver(row) {
  let ok = false;
  try { ok = await (send[row.channel] || (async () => true))(row, parse(row.payload)); } catch (e) { console.error(row.channel + ':', e.name === 'TimeoutError' ? 'brak odpowiedzi' : 'nie udało się połączyć'); }
  if (ok || row.tries >= RETRY.length) return q('DELETE FROM sz_deliveries WHERE id = ?', [row.id]);
  return q('UPDATE sz_deliveries SET tries = tries + 1, next_at = ? WHERE id = ?', [now() + RETRY[row.tries], row.id]);
}

async function kick() {
  if (busy) { again = true; return; }
  busy = true;
  try {
    let n;
    do {
      again = false;
      const ev = await q('SELECT * FROM sz_events ORDER BY id LIMIT 50');
      for (const e of ev) await expand(e);
      const rows = await q('SELECT * FROM sz_deliveries WHERE next_at <= ? ORDER BY id LIMIT 20', [now()]);
      await Promise.all(rows.map(deliver));
      n = ev.length + rows.length;
    } while (again || n);
  } catch (e) { fail('powiadomienia', e); }
  busy = false;
}

// ---------- iPad zniknął / wrócił ----------
const mins = (v, d) => { const m = /^(\d{1,2}):(\d{2})$/.exec(String(v == null || v === '' ? d : v)); return m ? +m[1] * 60 + +m[2] : 0; };
// Cisza: ustawione godziny nocne i szare pola kalendarza tygodniowego.
function quiet(c, ms) {
  const t = new Date(ms), m = t.getHours() * 60 + t.getMinutes(), a = mins(c.goneFrom, '21:00'), b = mins(c.goneTo, '07:00');
  if (a !== b && (a < b ? m >= a && m < b : m >= a || m < b)) return true;
  const row = String((c.schedule || {})[t.getDay() || 7] || '');
  return !!c.scheduleOn && row.length === 24 && row[t.getHours()] === '0';
}
// Alarm dopiero, gdy cały okres nieobecności był poza ciszą – inaczej każdy ranek zaczynałby się od alarmu.
function goneNow(c, seen, ms) {
  const span = Math.max(1, Math.min(72, parseInt(c.goneHours, 10) || 2)) * 3600;
  if (ms / 1000 - seen < span) return false;
  for (let s = 0; s <= Math.min(span, 86400); s += 300) if (quiet(c, ms - s * 1000)) return false;
  return true;
}
async function goneCheck() {
  try {
    const t = now();
    for (const d of await q('SELECT id, code, name, config, seen_at, gone_at FROM sz_devices WHERE user_id IS NOT NULL AND seen_at IS NOT NULL AND (gone_at IS NOT NULL OR seen_at > ?)', [t - 14 * 86400])) {
      const c = parse(d.config), name = d.name || d.code;
      let msg = null;
      if (d.gone_at) {
        if (d.seen_at > d.gone_at && !quiet(c, Date.now())) msg = [null, '✅ iPad wrócił: ' + name, 'iPad znowu łączy się ze Strażnikiem.'];
      } else if (c.goneOn !== false && goneNow(c, d.seen_at, Date.now())) {
        msg = [t, '📵 iPad zniknął: ' + name, 'Nie łączy się ze Strażnikiem od ' + new Date(d.seen_at * 1000).toLocaleString('pl-PL', { day: 'numeric', month: 'numeric', hour: '2-digit', minute: '2-digit' }) + '. Może być wyłączony, rozładowany albo bez Wi-Fi.'];
      }
      if (!msg) continue;
      const r = await q('UPDATE sz_devices SET gone_at = ? WHERE id = ? AND gone_at <=> ?', [msg[0], d.id, d.gone_at]);
      if (r.affectedRows) await q("INSERT INTO sz_events (device_id, ev, title, body, data, at) VALUES (?, 'gone', ?, ?, ?, ?)", [d.id, msg[1].slice(0, 120), msg[2], JSON.stringify({ url: '?go=watch&d=' + d.code }), t]);
    }
    kick();
  } catch (e) { fail('gone', e); }
}

// Strażnik serwera (deploy/watchdog.sh) musi umieć zaalarmować właściciela, gdy ta usługa i baza nie działają – zapisujemy mu adresy.
async function alarmFile() {
  if (!cfg.alarmFile) return;
  try {
    const p = (await q("SELECT p.ntfy, p.tg_chat FROM sz_prefs p WHERE p.ident = CONCAT('u:', (SELECT MIN(id) FROM sz_users))"))[0] || {}, token = p.tg_chat ? await tgToken() : '';
    let t = '';
    if (p.ntfy) t += 'ntfy=' + cfg.ntfy + '/' + p.ntfy + '\n';
    if (token) t += 'tg_url=' + cfg.tgApi + '/bot' + token + '/sendMessage\ntg_chat=' + p.tg_chat + '\n';
    fs.writeFileSync(cfg.alarmFile, t, { mode: 0o640 });
  } catch (e) { fail('plik alarmu', e); }
}
async function clean() {
  try {
    await q('DELETE FROM sz_tg_msgs WHERE at < ?', [now() - 60 * 86400]);
    await q('DELETE FROM sz_inbox WHERE at < ?', [now() - 3 * 86400]);
  } catch (e) { fail('porządki', e); }
}

module.exports = {
  kick, quiet, goneNow,
  start() {
    kick(); alarmFile();
    setInterval(kick, 5000).unref();
    setInterval(alarmFile, 600000).unref();
    setInterval(clean, 86400000).unref();
    // Po starcie dajemy iPadom czas na połączenie – inaczej przerwa serwera wyglądałaby jak zniknięcie iPada.
    setTimeout(() => { goneCheck(); setInterval(goneCheck, cfg.goneEveryMs).unref(); }, cfg.goneStartMs).unref();
  }
};
