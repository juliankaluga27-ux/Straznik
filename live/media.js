'use strict';
// Nagrania głosowe → AAC w pliku M4A: jedyny format, który odtworzy i stary iPad (iOS 9), i nowe telefony, i komputery.
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const { execFile } = require('child_process');
const { cfg, q } = require('./common');

const DEMUX = { 'audio/webm': 'matroska', 'audio/ogg': 'ogg', 'audio/mp4': 'mov' };
let busy = false, again = false, noTool = false;

const exec = (cmd, args) => new Promise((ok, bad) => execFile(cmd, args, { timeout: 60000, maxBuffer: 1 << 20 }, (e, out) => (e ? bad(e) : ok(out))));

async function convert(m) {
  if (!/^[0-9a-f]{32}$/.test(m.file) || !DEMUX[m.mime]) return q('UPDATE sz_media SET conv = 2 WHERE id = ?', [m.id]);
  const src = path.join(cfg.mediaDir, m.file), name = crypto.randomBytes(16).toString('hex'), out = path.join(cfg.mediaDir, name);
  try {
    // Format wymuszony według sprawdzonej zawartości, tylko pliki lokalne, najwyżej 2 minuty.
    await exec('ffmpeg', ['-nostdin', '-v', 'error', '-protocol_whitelist', 'file', '-f', DEMUX[m.mime], '-i', src, '-t', '120', '-vn', '-map_metadata', '-1',
      '-ac', '1', '-ar', '44100', '-c:a', 'aac', '-b:a', '64k', '-movflags', '+faststart', '-f', 'ipod', '-y', out]);
    const secs = Math.round(parseFloat(await exec('ffprobe', ['-v', 'error', '-show_entries', 'format=duration', '-of', 'csv=p=0', out]))) || 0;
    fs.chmodSync(out, 0o640);
    const r = await q("UPDATE sz_media SET file = ?, mime = 'audio/mp4', size = ?, secs = ?, conv = 1 WHERE id = ? AND conv = 0", [name, fs.statSync(out).size, Math.max(1, secs), m.id]);
    fs.unlink(r.affectedRows ? src : out, () => {});
  } catch (e) {
    fs.unlink(out, () => {});
    if (e.code === 'ENOENT') { noTool = true; console.error('Brak ffmpeg – nagrania zostają w oryginalnym formacie.'); return; }
    console.error('nagranie', m.id, String(e.message).slice(0, 200));
    await q('UPDATE sz_media SET conv = 2 WHERE id = ?', [m.id]); // zostaje oryginał
  }
}
async function run() {
  if (!cfg.mediaDir || noTool) return;
  if (busy) { again = true; return; }
  busy = true;
  try {
    do {
      again = false;
      for (const m of await q("SELECT id, file, mime FROM sz_media WHERE conv = 0 AND kind = 'voice' ORDER BY id LIMIT 20")) { if (!noTool) await convert(m); }
    } while (again);
  } catch (e) { if (e.code !== 'ER_NO_SUCH_TABLE') console.error('media:', e.message); }
  busy = false;
}
module.exports = { run, start() { run(); setInterval(run, 60000).unref(); } };
