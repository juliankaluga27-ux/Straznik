<?php
// Strażnik 1.18 – usługa „na żywo”, pliki czatu, powiadomienia i Telegram. Zgodne z PHP 7.0+.
// Wszystko tutaj jest opcjonalne: bez wpisów w config.php panel działa jak w 1.17 (odpytywanie i zwykła synchronizacja).

if (!defined('SZ_API')) { http_response_code(403); exit; }

const SZ_PHOTO_MAX = 5242880;            // 5 MB
const SZ_VOICE_MAX = 6291456;            // 6 MB (2 minuty w każdym formacie przeglądarki)
const SZ_VOICE_SECS = 120;
const SZ_MEDIA_PER_MIN = 6;
const SZ_MEDIA_QUOTA = 524288000;        // 500 MB na iPada
const SZ_EVENTS = ['chat', 'request', 'alarm', 'photo', 'gone'];
const SZ_CHANNELS = ['push', 'tg', 'ntfy'];

// ---------- Ustawienia serwera w bazie ----------

function sz_setting(PDO $db, string $k) {
    $st = $db->prepare('SELECT v FROM sz_settings WHERE k = ?');
    $st->execute([$k]);
    $v = $st->fetchColumn();
    return $v === false ? null : (string)$v;
}
function sz_setting_set(PDO $db, string $k, $v) {
    if ($v === null) { $db->prepare('DELETE FROM sz_settings WHERE k = ?')->execute([$k]); return; }
    $db->prepare('INSERT INTO sz_settings (k, v) VALUES (?, ?) ON DUPLICATE KEY UPDATE v = VALUES(v)')->execute([$k, (string)$v]);
}

// ---------- Usługa „na żywo” ----------

function sz_live_on(): bool { $c = sz_config(); return !empty($c['live_url']) && !empty($c['live_secret']); }

// Krótka wiadomość do usługi (lokalny HTTP). Nigdy nie zgłasza błędu i nie czeka na odpowiedź;
// gdy usługa nie działa, przez 20 s nie próbujemy ponownie, żeby panel nie zwalniał.
function sz_poke(array $msg) {
    if (!sz_live_on()) return;
    $c = sz_config();
    $flag = sys_get_temp_dir() . '/sz-live-down-' . substr(hash('sha256', (string)$c['live_url']), 0, 12);
    if (@filemtime($flag) > time() - 20) return;
    $u = parse_url((string)$c['live_url']);
    $host = (string)($u['host'] ?? '127.0.0.1');
    $port = (int)($u['port'] ?? 80);
    $body = sz_json_encode($msg);
    $s = @fsockopen($host, $port, $en, $es, 0.3);
    if (!$s) { @touch($flag); return; }
    stream_set_timeout($s, 0, 300000);
    @fwrite($s, "POST /notify HTTP/1.1\r\nHost: " . $host . "\r\nX-Live-Secret: " . $c['live_secret'] . "\r\nContent-Type: application/json\r\nContent-Length: " . strlen($body) . "\r\nConnection: close\r\n\r\n" . $body);
    @fclose($s);
}

function sz_panel_url(): string {
    $c = sz_config();
    if (!empty($c['base_url'])) return rtrim((string)$c['base_url'], '/') . '/';
    return (sz_https() ? 'https' : 'http') . '://' . ($_SERVER['HTTP_HOST'] ?? 'localhost') . rtrim(dirname($_SERVER['SCRIPT_NAME'] ?? '/'), '/') . '/';
}

// ---------- Kto jest zalogowany ----------

// Sesja admina zalogowanego kodem iPada (sz_asession) – pełna kontrola, ale tylko nad tym jednym iPadem.
function sz_admin_device(PDO $db, string $code, bool $lock = false) {
    $t = (string)($_COOKIE['sz_asession'] ?? '');
    if (!preg_match('/^[0-9a-f]{64}$/', $t)) return null;
    $sql = 'SELECT d.* FROM sz_gsessions g JOIN sz_devices d ON d.id = g.device_id WHERE g.token_hash = ? AND g.pid = ? AND g.expires_at > ? AND d.code = ?';
    if ($lock) $sql .= ' FOR UPDATE';
    $st = $db->prepare($sql);
    $st->execute([hash('sha256', $t), '__admin__', sz_now(), $code]);
    return $st->fetch() ?: null;
}

function device_for_user(PDO $db, int $userId, string $code, bool $lock = false): array {
    $st = $db->prepare('SELECT d.* FROM sz_devices d WHERE d.code = ? AND (d.user_id = ? OR EXISTS (SELECT 1 FROM sz_device_users m WHERE m.device_id = d.id AND m.user_id = ?))' . ($lock ? ' FOR UPDATE' : ''));
    $st->execute([$code, $userId, $userId]);
    $d = $st->fetch();
    if (!$d) sz_fail(404, 'Nie masz takiego iPada na koncie.');
    return $d;
}

// Osoba rozmawiająca na czacie albo ustawiająca powiadomienia.
// Zwraca: d (iPad), cfg, as (admin|guardian|child), pid (znacznik autora), name, ident (klucz ustawień powiadomień).
function sz_actor(PDO $db, array $req): array {
    $as = (string)($req['as'] ?? '');
    if ($as === 'child' || $as === 'guardian') {
        $t = (string)($_COOKIE[$as === 'child' ? 'sz_csession' : 'sz_gsession'] ?? '');
        if (!preg_match('/^[0-9a-f]{64}$/', $t)) sz_fail(401, 'Zaloguj się.');
        $st = $db->prepare('SELECT d.*, g.pid AS spid FROM sz_gsessions g JOIN sz_devices d ON d.id = g.device_id WHERE g.token_hash = ? AND g.expires_at > ?');
        $st->execute([hash('sha256', $t), sz_now()]);
        $d = $st->fetch();
        if (!$d) sz_fail(401, 'Sesja wygasła. Zaloguj się ponownie.');
        $cfg = sz_migrate_people(sz_json_decode($d['config']) ?: []);
        $me = (string)$d['spid'];
        if ((int)($cfg['people'][$me]['rank'] ?? 0) !== ($as === 'child' ? 1 : 2)) sz_fail(401, 'Tego konta już nie ma.');
        return ['d' => $d, 'cfg' => $cfg, 'as' => $as, 'pid' => $me, 'ident' => 'd:' . $d['id'] . ':' . $me, 'user' => null,
                'name' => (string)($cfg['people'][$me]['name'] ?? ($as === 'child' ? 'Dziecko' : 'Opiekun'))];
    }
    $code = sz_device_code($req['device'] ?? '');
    $u = sz_current_user();
    $d = $u ? device_for_user($db, (int)$u['id'], $code) : sz_admin_device($db, $code);
    if (!$d) sz_fail(401, 'Zaloguj się.');
    return ['d' => $d, 'cfg' => sz_migrate_people(sz_json_decode($d['config']) ?: []), 'as' => 'admin', 'user' => $u, 'name' => 'Admin',
            'pid' => $u ? 'u' . $u['id'] : '__admin__', 'ident' => $u ? 'u:' . $u['id'] : 'd:' . $d['id'] . ':__admin__'];
}

function sz_can_message(array $a): bool {
    return $a['as'] !== 'guardian' || sz_guardian_perms($a['cfg'], sz_json_decode($a['d']['usage_json'] ?? ''), $a['pid'])['canMessage'];
}

// Wątek czatu: 'kid' (dziecko ↔ rodzice) albo 'staff' (admin ↔ opiekunowie, dziecko go nie widzi). Zwraca [wątek, dziecko].
function sz_chat_target(array $a, array $req): array {
    if (!sz_can_message($a)) sz_fail(403, 'Admin nie pozwolił Ci pisać na czacie.');
    if (($req['thread'] ?? '') === 'staff') {
        if ($a['as'] === 'child') sz_fail(403, 'To jest rozmowa rodziców.');
        return ['staff', ''];
    }
    $kid = $a['as'] === 'child' ? $a['pid'] : (string)($req['pid'] ?? '');
    if ((int)($a['cfg']['people'][$kid]['rank'] ?? 0) !== 1) sz_fail(400, 'Nie ma takiego dziecka.');
    return ['kid', $kid];
}

// Pod jakim imieniem widać autora: rodzice między sobą widzą, z którego konta jest admin; dziecko widzi tylko „Admin”.
function sz_chat_name(array $a, string $thread): string {
    if ($thread === 'staff' && $a['as'] === 'admin' && $a['user']) return 'Admin (' . explode('@', $a['user']['email'])[0] . ')';
    return $a['name'];
}

// ---------- Czat ----------

function sz_chat_mine(array $m, array $a): bool {
    if ($m['thread'] === 'staff') return $m['role'] === $a['as'] && (string)$m['from_pid'] === $a['pid'];
    return $a['as'] === 'child' ? $m['role'] === 'child' : $m['role'] !== 'child';
}

function sz_chat_list(PDO $db, array $a, string $thread, string $kid, int $after = 0): array {
    $st = $db->prepare('SELECT c.id, c.thread, c.role, c.from_pid, c.from_name, c.text, c.at, c.read_at, c.media_id, m.kind, m.secs FROM sz_chat c
        LEFT JOIN sz_media m ON m.id = c.media_id WHERE c.device_id = ? AND c.thread = ? AND c.kid = ? AND c.id > ? ORDER BY c.id DESC LIMIT 100');
    $st->execute([$a['d']['id'], $thread, $kid, $after]);
    $out = [];
    foreach (array_reverse($st->fetchAll()) as $r) {
        $m = ['id' => (int)$r['id'], 'role' => $r['role'], 'from_name' => $r['from_name'], 'text' => $r['text'], 'at' => (int)$r['at'],
              'mine' => sz_chat_mine($r, $a), 'read' => $r['read_at'] !== null];
        if ($r['kind'] !== null) $m['media'] = ['id' => (int)$r['media_id'], 'kind' => $r['kind'], 'secs' => (int)$r['secs']];
        $out[] = $m;
    }
    return $out;
}

// Warunek „wiadomość napisał ktoś inny” (do ✓✓ i licznika nieprzeczytanych).
function sz_chat_others(array $a, string $thread): array {
    if ($thread === 'staff') return ['NOT (role = ? AND from_pid <=> ?)', [$a['as'], $a['pid']]];
    return [$a['as'] === 'child' ? "role <> 'child'" : "role = 'child'", []];
}

function sz_chat_mark_read(PDO $db, array $a, string $thread, string $kid) {
    list($w, $p) = sz_chat_others($a, $thread);
    $st = $db->prepare('UPDATE sz_chat SET read_at = ? WHERE device_id = ? AND thread = ? AND kid = ? AND read_at IS NULL AND ' . $w);
    $st->execute(array_merge([sz_now(), $a['d']['id'], $thread, $kid], $p));
    if ($st->rowCount()) sz_poke(['t' => 'read', 'dev' => (int)$a['d']['id'], 'thread' => $thread, 'kid' => $kid]);
}

// Do której mojej wiadomości ktoś już przeczytał.
function sz_chat_read_to(PDO $db, array $a, string $thread, string $kid): int {
    list($w, $p) = sz_chat_others($a, $thread);
    $st = $db->prepare('SELECT MAX(id) FROM sz_chat WHERE device_id = ? AND thread = ? AND kid = ? AND read_at IS NOT NULL AND NOT (' . $w . ')');
    $st->execute(array_merge([$a['d']['id'], $thread, $kid], $p));
    return (int)$st->fetchColumn();
}

function sz_chat_unread(PDO $db, array $a): array {
    $out = ['kids' => [], 'staff' => 0, 'all' => 0];
    foreach ($a['as'] === 'child' ? ['kid'] : ['kid', 'staff'] as $thread) {
        list($w, $p) = sz_chat_others($a, $thread);
        $st = $db->prepare('SELECT kid, COUNT(*) FROM sz_chat WHERE device_id = ? AND thread = ? AND read_at IS NULL AND ' . $w . ' GROUP BY kid');
        $st->execute(array_merge([$a['d']['id'], $thread], $p));
        foreach ($st->fetchAll(PDO::FETCH_NUM) as $r) {
            if ($a['as'] === 'child' && $r[0] !== $a['pid']) continue;
            if ($thread === 'staff') $out['staff'] += (int)$r[1]; else $out['kids'][$r[0]] = (int)$r[1];
            $out['all'] += (int)$r[1];
        }
    }
    if (!$out['kids']) $out['kids'] = new stdClass();
    return $out;
}

// Zapis wiadomości + obudzenie usługi + powiadomienia. $media: null albo ['id' => …, 'kind' => 'photo'|'voice'].
function sz_chat_send(PDO $db, array $a, string $thread, string $kid, string $text, $media = null): int {
    if ($media && trim($text) === '') $text = $media['kind'] === 'photo' ? '📷 Zdjęcie' : '🎤 Wiadomość głosowa';
    $id = sz_chat_add($db, (int)$a['d']['id'], $kid, $a['as'], $a['pid'], sz_chat_name($a, $thread), $text, $thread, $media ? (int)$media['id'] : null);
    sz_poke(['t' => 'chat', 'dev' => (int)$a['d']['id'], 'thread' => $thread, 'kid' => $kid, 'id' => $id, 'role' => $a['as'], 'conv' => $media && $media['kind'] === 'voice']);
    // Powiadomienia: gdy pisze dziecko albo gdy ktoś pisze w wątku rodziców.
    if ($a['as'] === 'child' || $thread === 'staff') {
        sz_event($db, $a['d'], 'chat', ($thread === 'staff' ? '👥 ' : '💬 ') . sz_chat_name($a, $thread), sz_cut($text, 300), [
            'thread' => $thread, 'kid' => $kid, 'skip' => $a['ident'], 'private' => 1,
            'url' => '?go=chat&d=' . $a['d']['code'] . '&th=' . $thread . '&kid=' . rawurlencode($kid)]);
    }
    return $id;
}

// ---------- Zdjęcia i nagrania ----------

function sz_media_dir(): string {
    $d = rtrim((string)(sz_config()['media_dir'] ?? ''), '/');
    return $d !== '' && is_dir($d) && is_writable($d) ? $d : '';
}

// Rozpoznaje plik po zawartości (nigdy po nazwie). Zwraca typ MIME albo ''.
function sz_media_type(string $data, string $kind): string {
    if ($kind === 'photo') {
        $i = @getimagesizefromstring($data);
        if (!$i || $i[0] < 1 || $i[1] < 1 || $i[0] > 8000 || $i[1] > 8000) return '';
        if ($i[2] === IMAGETYPE_JPEG && strncmp($data, "\xFF\xD8\xFF", 3) === 0) return 'image/jpeg';
        if ($i[2] === IMAGETYPE_PNG && strncmp($data, "\x89PNG", 4) === 0) return 'image/png';
        return '';
    }
    if (strncmp($data, "\x1A\x45\xDF\xA3", 4) === 0 && preg_match('/webm|matroska/', substr($data, 0, 128))) return 'audio/webm';
    if (strncmp($data, 'OggS', 4) === 0) return 'audio/ogg';
    if (substr($data, 4, 4) === 'ftyp') return 'audio/mp4';
    return '';
}

function sz_media_store(PDO $db, array $a, string $thread, string $kid, string $kind, string $data, int $secs): array {
    $dir = sz_media_dir();
    if ($dir === '') throw new InvalidArgumentException('Na tym serwerze nie włączono zdjęć i nagrań.');
    $dev = (int)$a['d']['id'];
    if (strlen($data) > ($kind === 'photo' ? SZ_PHOTO_MAX : SZ_VOICE_MAX)) throw new InvalidArgumentException($kind === 'photo' ? 'Zdjęcie jest za duże (najwyżej 5 MB).' : 'Nagranie jest za długie (najwyżej 2 minuty).');
    if ($kind === 'voice' && $secs > SZ_VOICE_SECS + 5) throw new InvalidArgumentException('Nagranie może mieć najwyżej 2 minuty.');
    $mime = sz_media_type($data, $kind);
    if ($mime === '') throw new InvalidArgumentException($kind === 'photo' ? 'To nie jest zdjęcie JPG ani PNG.' : 'Nieznany format nagrania.');
    $st = $db->prepare('SELECT COALESCE(SUM(at > ?), 0), COALESCE(SUM(size), 0) FROM sz_media WHERE device_id = ?');
    $st->execute([sz_now() - 60, $dev]);
    list($recent, $total) = $st->fetch(PDO::FETCH_NUM);
    if ((int)$recent >= SZ_MEDIA_PER_MIN) throw new InvalidArgumentException('Za dużo plików naraz. Poczekaj minutę.');
    if ((int)$total + strlen($data) > SZ_MEDIA_QUOTA) throw new InvalidArgumentException('Brak miejsca na zdjęcia i nagrania tego iPada. Stare pliki usuwają się po 60 dniach.');
    $file = bin2hex(random_bytes(16));
    if (@file_put_contents($dir . '/' . $file, $data) !== strlen($data)) { @unlink($dir . '/' . $file); throw new InvalidArgumentException('Nie udało się zapisać pliku na serwerze.'); }
    @chmod($dir . '/' . $file, 0640);
    $db->prepare('INSERT INTO sz_media (device_id, thread, kid, kind, mime, file, size, secs, conv, at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)')
       ->execute([$dev, $thread, $kid, $kind, $mime, $file, strlen($data), max(0, min(SZ_VOICE_SECS, $secs)), $kind === 'voice' ? 0 : 1, sz_now()]);
    return ['id' => (int)$db->lastInsertId(), 'kind' => $kind, 'file' => $file];
}

// Pliki starsze niż czat (60 dni) znikają razem z wiadomościami.
function sz_media_clean(PDO $db, int $devId) {
    $dir = sz_media_dir();
    if ($dir === '') return;
    $st = $db->prepare('SELECT id, file FROM sz_media WHERE device_id = ? AND at < ? LIMIT 50');
    $st->execute([$devId, sz_now() - 60 * 86400]);
    foreach ($st->fetchAll() as $m) {
        if (preg_match('/^[0-9a-f]{32}$/', $m['file'])) @unlink($dir . '/' . $m['file']);
        $db->prepare('DELETE FROM sz_media WHERE id = ?')->execute([$m['id']]);
    }
}

// ---------- Zdarzenia do powiadomień (wysyła je usługa „na żywo”, w tle) ----------

// $o: url, thread, kid, skip (ident autora), to ('admins' = tylko admini, 'one:<ident>'), req (id prośby), minutes, private (treść rozmowy), ch (tylko ten kanał).
function sz_event(PDO $db, array $dev, string $ev, string $title, string $body, array $o = []) {
    if (!sz_live_on()) return; // nie ma kto wysłać – zostają maile
    $o['code'] = (string)$dev['code'];
    $db->prepare('INSERT INTO sz_events (device_id, ev, title, body, data, at) VALUES (?, ?, ?, ?, ?, ?)')
       ->execute([(int)$dev['id'], $ev, sz_cut($title, 120), sz_cut($body, 600), sz_json_encode($o), sz_now()]);
    sz_poke(['t' => 'event']);
}

function sz_prefs(PDO $db, string $ident): array {
    $st = $db->prepare('SELECT * FROM sz_prefs WHERE ident = ?');
    $st->execute([$ident]);
    $r = $st->fetch();
    if (!$r) {
        $db->prepare('INSERT IGNORE INTO sz_prefs (ident, prefs) VALUES (?, ?)')->execute([$ident, '{}']);
        $r = ['ident' => $ident, 'prefs' => '{}', 'ntfy' => null, 'tg_chat' => null, 'tg_name' => null];
    }
    $p = sz_json_decode($r['prefs']) ?: [];
    $on = [];
    foreach (SZ_EVENTS as $e) foreach (SZ_CHANNELS as $c) $on[$e][$c] = !isset($p['on'][$e][$c]) || !empty($p['on'][$e][$c]);
    $r['on'] = $on;
    $r['full'] = !empty($p['full']);
    return $r;
}

// Akcja „notify”: ustawienia powiadomień zalogowanego admina albo opiekuna.
function sz_notify_action(PDO $db, array $a, array $req): array {
    if ($a['as'] === 'child') sz_fail(403, 'Powiadomienia ustawiają rodzice.');
    $id = $a['ident'];
    $op = (string)($req['op'] ?? 'get');
    $c = sz_config();
    $owner = $a['user'] && (int)$a['user']['id'] === (int)$db->query('SELECT MIN(id) FROM sz_users')->fetchColumn();
    $r = sz_prefs($db, $id);
    $msg = '';
    if ($op === 'set') {
        $on = [];
        foreach (SZ_EVENTS as $e) foreach (SZ_CHANNELS as $ch) $on[$e][$ch] = !empty($req['on'][$e][$ch]);
        $db->prepare('UPDATE sz_prefs SET prefs = ? WHERE ident = ?')->execute([sz_json_encode(['on' => $on, 'full' => !empty($req['full'])]), $id]);
        $msg = 'Zapisano.';
    } elseif ($op === 'push_add') {
        $s = (array)($req['sub'] ?? []);
        $ep = (string)($s['endpoint'] ?? ''); $k1 = (string)($s['keys']['p256dh'] ?? ''); $k2 = (string)($s['keys']['auth'] ?? '');
        $app = (bool)preg_match('/^app:[0-9a-f]{64}$/', $ep); // aplikacja Strażnik Panel: losowy klucz telefonu zamiast adresu push
        if ($app) { $k1 = $k2 = ''; sz_inbox_clear($db, $ep); }
        elseif (!sz_push_endpoint_ok($ep) || !preg_match('/^[A-Za-z0-9_-]{80,100}=*$/', $k1) || !preg_match('/^[A-Za-z0-9_-]{16,40}=*$/', $k2)) sz_fail(400, 'Przeglądarka przysłała niepoprawne dane powiadomień.');
        $db->prepare('INSERT INTO sz_push (ident, ep_hash, endpoint, p256dh, auth, at) VALUES (?, ?, ?, ?, ?, ?) ON DUPLICATE KEY UPDATE ident = VALUES(ident), p256dh = VALUES(p256dh), auth = VALUES(auth), at = VALUES(at)')
           ->execute([$id, hash('sha256', $ep), $app ? 'app:' : $ep, $k1, $k2, sz_now()]);
        $db->prepare('DELETE FROM sz_push WHERE ident = ? AND id NOT IN (SELECT id FROM (SELECT id FROM sz_push WHERE ident = ? ORDER BY at DESC, id DESC LIMIT 10) t)')->execute([$id, $id]);
        $msg = 'Powiadomienia w tym urządzeniu są włączone.';
    } elseif ($op === 'push_del') {
        $st = $db->prepare('SELECT 1 FROM sz_push WHERE ident = ? AND ep_hash = ?');
        $st->execute([$id, hash('sha256', (string)($req['endpoint'] ?? ''))]);
        if ($st->fetch()) sz_inbox_clear($db, (string)$req['endpoint']);
        $db->prepare('DELETE FROM sz_push WHERE ident = ? AND ep_hash = ?')->execute([$id, hash('sha256', (string)($req['endpoint'] ?? ''))]);
        $msg = 'Powiadomienia w tym urządzeniu są wyłączone.';
    } elseif ($op === 'ntfy_on') {
        $db->prepare('UPDATE sz_prefs SET ntfy = ? WHERE ident = ?')->execute(['straznik-' . bin2hex(random_bytes(16)), $id]);
        $msg = 'Kanał ntfy gotowy.';
    } elseif ($op === 'ntfy_off') {
        $db->prepare('UPDATE sz_prefs SET ntfy = NULL WHERE ident = ?')->execute([$id]);
        $msg = 'Kanał ntfy wyłączony.';
    } elseif ($op === 'tg_code') {
        if (!sz_tg_token($db)) sz_fail(400, 'Bot Telegrama nie jest jeszcze ustawiony na serwerze.');
        $code = '';
        for ($i = 0; $i < 10; $i++) $code .= 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'[random_int(0, 31)];
        $db->prepare('UPDATE sz_prefs SET tg_code = ?, tg_code_exp = ? WHERE ident = ?')->execute([hash('sha256', $code), sz_now() + 900, $id]);
        return ['ok' => true, 'code' => $code, 'bot' => (string)sz_setting($db, 'tg_bot')];
    } elseif ($op === 'tg_off') {
        $db->prepare('UPDATE sz_prefs SET tg_chat = NULL, tg_name = NULL, tg_code = NULL WHERE ident = ?')->execute([$id]);
        $msg = 'Telegram odłączony.';
    } elseif ($op === 'tg_token') {
        if (!$owner) sz_fail(403, 'Bota ustawia właściciel serwera (pierwsze konto w panelu).');
        $msg = sz_tg_setup($db, trim((string)($req['token'] ?? '')));
    } elseif ($op === 'test') {
        $ch = (string)($req['ch'] ?? '');
        if (!in_array($ch, SZ_CHANNELS, true)) sz_fail(400, 'Nieznany kanał.');
        if (!sz_live_on()) sz_fail(400, 'Usługa powiadomień nie jest włączona na serwerze.');
        if (sz_limited('notify-test', $id, 10, 600)) sz_fail(429, 'Za dużo testów. Spróbuj za 10 minut.');
        sz_record_fail('notify-test', $id);
        sz_event($db, $a['d'], 'test', '🛡 Strażnik – test', 'Powiadomienia działają!', ['to' => 'one:' . $id, 'ch' => $ch, 'url' => '?go=home&d=' . $a['d']['code']]);
        return ['ok' => true, 'msg' => 'Wysłano. Powiadomienie powinno przyjść w kilka sekund.'];
    }
    $r = sz_prefs($db, $id);
    $st = $db->prepare('SELECT COUNT(*) FROM sz_push WHERE ident = ?');
    $st->execute([$id]);
    return ['ok' => true, 'msg' => $msg, 'on' => $r['on'], 'full' => $r['full'], 'push' => (int)$st->fetchColumn(), 'ntfy' => (string)$r['ntfy'],
            'ntfyServer' => rtrim((string)($c['ntfy_server'] ?? 'https://ntfy.sh'), '/'), 'tg' => $r['tg_chat'] ? ((string)$r['tg_name'] ?: 'połączony') : '',
            'tgReady' => (bool)sz_tg_token($db), 'tgBot' => (string)sz_setting($db, 'tg_bot'), 'tgInConfig' => !empty($c['telegram_token']), 'owner' => $owner, 'events' => $a['as'] === 'admin' ? SZ_EVENTS : ['chat', 'request', 'alarm', 'gone']];
}

function sz_inbox_clear(PDO $db, string $ep) {
    $db->prepare('DELETE FROM sz_inbox WHERE push_id IN (SELECT id FROM sz_push WHERE ep_hash = ?)')->execute([hash('sha256', $ep)]);
}

// Aplikacja Strażnik Panel odbiera swoje powiadomienia (także w tle, bez sesji – kluczem telefonu). ack = ostatnie już pokazane.
function sz_app_fetch(PDO $db, array $req): array {
    $token = (string)($req['token'] ?? '');
    if (!preg_match('/^[0-9a-f]{64}$/', $token)) sz_fail(400, 'Klucz telefonu.');
    $st = $db->prepare('SELECT id FROM sz_push WHERE ep_hash = ?');
    $st->execute([hash('sha256', 'app:' . $token)]);
    $pid = (int)$st->fetchColumn();
    if (!$pid) return ['ok' => true, 'off' => true, 'items' => []];
    $ack = max(0, (int)($req['ack'] ?? 0));
    if ($ack) $db->prepare('DELETE FROM sz_inbox WHERE push_id = ? AND id <= ?')->execute([$pid, $ack]);
    $st = $db->prepare('SELECT id, payload, at FROM sz_inbox WHERE push_id = ? ORDER BY id DESC LIMIT 20');
    $st->execute([$pid]);
    $out = [];
    foreach (array_reverse($st->fetchAll()) as $r) {
        $m = sz_json_decode($r['payload']) ?: [];
        $out[] = ['id' => (int)$r['id'], 'title' => (string)($m['title'] ?? ''), 'body' => (string)($m['body'] ?? ''), 'url' => (string)($m['url'] ?? ''), 'ev' => (string)($m['ev'] ?? ''), 'at' => (int)$r['at']];
    }
    return ['ok' => true, 'items' => $out];
}

// Adres usługi push musi być publicznym https (ochrona przed zapytaniami do sieci wewnętrznej serwera).
function sz_push_endpoint_ok(string $ep): bool {
    if (strlen($ep) > 1000 || !preg_match('#^https://([a-z0-9.-]+)(:443)?/#i', $ep, $m)) return false;
    return (bool)preg_match('/(^|\.)(googleapis\.com|push\.services\.mozilla\.com|push\.apple\.com|notify\.windows\.com)$/i', $m[1]) || !empty(sz_config()['push_any_host']);
}

// ---------- Telegram ----------

function sz_tg_token(PDO $db): string {
    $c = sz_config();
    return !empty($c['telegram_token']) ? (string)$c['telegram_token'] : (string)sz_setting($db, 'tg_token');
}

function sz_tg_api(string $token, string $method, array $params) {
    $url = rtrim((string)(sz_config()['telegram_api'] ?? 'https://api.telegram.org'), '/') . '/bot' . $token . '/' . $method;
    $ctx = stream_context_create(['http' => ['method' => 'POST', 'timeout' => 8, 'ignore_errors' => true, 'header' => "Content-Type: application/json\r\n", 'content' => sz_json_encode($params)]]);
    return sz_json_decode((string)@file_get_contents($url, false, $ctx));
}

// Zapisuje token i ustawia webhook. Pusty token = użyj tokenu z config.php albo wyłącz bota.
function sz_tg_setup(PDO $db, string $token): string {
    $fromCfg = (string)(sz_config()['telegram_token'] ?? '');
    if ($token === '' && $fromCfg === '') {
        $old = sz_tg_token($db);
        if ($old !== '') sz_tg_api($old, 'deleteWebhook', []);
        foreach (['tg_token', 'tg_bot', 'tg_hook'] as $k) sz_setting_set($db, $k, null);
        return 'Bot Telegrama wyłączony.';
    }
    $use = $fromCfg !== '' ? $fromCfg : $token;
    if (!preg_match('/^\d{5,15}:[A-Za-z0-9_-]{30,60}$/', $use)) sz_fail(400, 'To nie wygląda na token bota. Skopiuj cały token od @BotFather.');
    $me = sz_tg_api($use, 'getMe', []);
    if (empty($me['ok'])) sz_fail(400, 'Telegram nie przyjął tokenu. Sprawdź, czy skopiowałeś cały.');
    $hook = bin2hex(random_bytes(24));
    $w = sz_tg_api($use, 'setWebhook', ['url' => sz_panel_url() . 'tg.php', 'secret_token' => $hook, 'allowed_updates' => ['message', 'callback_query'], 'drop_pending_updates' => true]);
    if (empty($w['ok'])) sz_fail(400, 'Telegram nie może połączyć się z panelem: ' . sz_cut((string)($w['description'] ?? 'brak odpowiedzi'), 150));
    if ($fromCfg === '') sz_setting_set($db, 'tg_token', $use);
    sz_setting_set($db, 'tg_bot', (string)($me['result']['username'] ?? ''));
    sz_setting_set($db, 'tg_hook', hash('sha256', $hook));
    sz_poke(['t' => 'settings']);
    return 'Bot działa: @' . ($me['result']['username'] ?? '?');
}

// Kim jest właściciel danego klucza powiadomień wobec iPada. Zwraca to samo co sz_actor albo null, gdy stracił dostęp.
function sz_ident_actor(PDO $db, string $ident, int $devId) {
    $st = $db->prepare('SELECT * FROM sz_devices WHERE id = ?');
    $st->execute([$devId]);
    $d = $st->fetch();
    if (!$d) return null;
    $cfg = sz_migrate_people(sz_json_decode($d['config']) ?: []);
    if (preg_match('/^u:(\d+)$/', $ident, $m)) {
        foreach (sz_device_accounts($db, $d) as $acc) if ($acc['id'] === (int)$m[1])
            return ['d' => $d, 'cfg' => $cfg, 'as' => 'admin', 'pid' => 'u' . $acc['id'], 'ident' => $ident, 'user' => $acc, 'name' => 'Admin'];
        return null;
    }
    if (!preg_match('/^d:(\d+):([a-z0-9_]{1,16})$/', $ident, $m) || (int)$m[1] !== $devId) return null;
    if ($m[2] === '__admin__') return ['d' => $d, 'cfg' => $cfg, 'as' => 'admin', 'pid' => '__admin__', 'ident' => $ident, 'user' => null, 'name' => 'Admin'];
    if ((int)($cfg['people'][$m[2]]['rank'] ?? 0) !== 2) return null;
    return ['d' => $d, 'cfg' => $cfg, 'as' => 'guardian', 'pid' => $m[2], 'ident' => $ident, 'user' => null, 'name' => (string)($cfg['people'][$m[2]]['name'] ?? 'Opiekun')];
}

// Odpowiedź na prośbę dziecka spoza panelu (przyciski w Telegramie). Zwraca opis dla rodzica albo rzuca wyjątek.
function sz_decide_as(PDO $db, array $a, string $rid, bool $yes): string {
    $db->beginTransaction();
    try {
        $st = $db->prepare('SELECT * FROM sz_devices WHERE id = ? FOR UPDATE');
        $st->execute([$a['d']['id']]);
        $d = $st->fetch();
        $cfg = sz_migrate_people(sz_json_decode($d['config']) ?: []);
        if ($a['as'] === 'guardian') {
            list($cfg, $msg) = sz_guardian_apply($cfg, sz_json_decode($d['usage_json']), $a['pid'], 'gdecide', ['id' => $rid, 'decision' => $yes ? 'approve' : 'reject']);
        } else {
            $r = $cfg['requests'][$rid] ?? null;
            if (!is_array($r) || ($r['status'] ?? '') !== 'new') throw new InvalidArgumentException('Ta prośba jest już załatwiona.');
            if ($yes && (($r['kind'] ?? '') !== 'time' || empty($r['child']))) throw new InvalidArgumentException('Tę prośbę zaakceptuj w panelu.');
            if ($yes) $cfg = sz_apply_child_time($cfg, $r, (int)($r['minutes'] ?? 0));
            $cfg['requests'][$rid] = array_merge($r, ['status' => $yes ? 'approved' : 'rejected', 'decided' => time(), 'decidedBy' => 'Admin']);
            $msg = $yes ? 'Dodano ' . (int)($r['minutes'] ?? 0) . ' min dla: ' . ($r['byName'] ?? 'dziecka') : 'Odrzucono.';
        }
        $rev = (int)$d['rev'] + 1;
        $cfg['rev'] = $rev;
        $db->prepare('UPDATE sz_devices SET config = ?, rev = ? WHERE id = ?')->execute([sz_json_encode($cfg), $rev, $d['id']]);
        $db->commit();
    } catch (Exception $e) { $db->rollBack(); throw $e; }
    sz_poke(['t' => 'config', 'dev' => (int)$d['id'], 'rev' => $rev]);
    return $msg;
}
