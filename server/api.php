<?php
// Strażnik – API zdalnego panelu (MySQL). iPad synchronizuje się akcją "sync", przeglądarka używa konta i sesji w ciasteczku.
declare(strict_types=1);
define('SZ_API', 1);

// Ostrzeżenia PHP nie mogą zepsuć odpowiedzi JSON; błąd krytyczny też wraca jako JSON z opisem.
ini_set('display_errors', '0');
ob_start();
register_shutdown_function(function () {
    $e = error_get_last();
    if ($e && in_array($e['type'], [E_ERROR, E_PARSE, E_CORE_ERROR, E_COMPILE_ERROR], true)) {
        while (ob_get_level()) ob_end_clean();
        http_response_code(500);
        header('Content-Type: application/json; charset=utf-8');
        echo json_encode(['ok' => false, 'error' => 'Błąd PHP na serwerze: ' . $e['message'] . ' (' . basename($e['file']) . ', linia ' . $e['line'] . '). Otwórz check.php.'], JSON_UNESCAPED_UNICODE);
    }
});

// Agent aktualizacji: po wysłaniu odpowiedzi, najwyżej co kilka godzin, sprawdza nową wersję panelu.
register_shutdown_function(function () {
    if (!defined('SZ_AGENT_AUTO') && is_file(__DIR__ . '/update.php')) {
        define('SZ_AGENT_AUTO', 1);
        try { include __DIR__ . '/update.php'; } catch (Throwable $e) { /* panel działa dalej */ }
    }
});

require __DIR__ . '/lib.php';

// Raport tygodniowy: po wysłaniu odpowiedzi, gdy zapytanie i tak łączyło się z bazą.
register_shutdown_function(function () {
    if (empty($GLOBALS['sz_pdo'])) return;
    try { sz_weekly_reports($GLOBALS['sz_pdo']); } catch (Throwable $e) { /* panel działa dalej */ }
});

header('Content-Type: application/json; charset=utf-8');
header('Cache-Control: no-store');
header('X-Content-Type-Options: nosniff');
header('X-Frame-Options: DENY');
header('Referrer-Policy: no-referrer');

if (($_SERVER['REQUEST_METHOD'] ?? '') !== 'POST') sz_fail(405, 'Tylko POST.');
$raw = file_get_contents('php://input', false, null, 0, SZ_MAX_BODY + 1);
if ($raw === false || strlen($raw) > SZ_MAX_BODY) sz_fail(413, 'Za duże zapytanie.');
$req = json_decode($raw, true);
if (!is_array($req)) sz_fail(400, 'Niepoprawny JSON.');

$action = (string)($req['action'] ?? '');
$db = sz_db();
$now = sz_now();

// Akcje przeglądarki muszą przyjść z naszej strony (ochrona przed CSRF obok SameSite=Strict).
if ($action !== 'sync' && $action !== 'photo') {
    $xr = $_SERVER['HTTP_X_REQUESTED_WITH'] ?? '';
    if ($xr !== 'Straznik') sz_fail(403, 'Niedozwolone zapytanie.');
}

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

switch ($action) {

// ================= iPad =================
case 'photo': {
    // iPad wysyła zdjęcie zrobione po błędnych kodach (base64 JPEG).
    $code = sz_device_code($req['device'] ?? '');
    $token = (string)($req['token'] ?? '');
    if (!preg_match('/^[0-9a-f]{64}$/', $token)) sz_fail(400, 'Token.');
    $st = $db->prepare('SELECT * FROM sz_devices WHERE code = ?');
    $st->execute([$code]);
    $d = $st->fetch();
    if (!$d || !hash_equals((string)$d['token_hash'], hash('sha256', $token))) sz_fail(403, 'Zły token.');
    $img = (string)($req['image'] ?? '');
    if (strlen($img) < 32 || strlen($img) > 800000 || !preg_match('#^[A-Za-z0-9+/=]+$#', $img)) sz_fail(400, 'Złe zdjęcie.');
    $db->prepare('INSERT INTO sz_photos (device_id, reason, image, at, created) VALUES (?, ?, ?, ?, ?)')
       ->execute([(int)$d['id'], sz_cut((string)($req['reason'] ?? ''), 80), $img, (int)($req['at'] ?? $now), $now]);
    // Trzymamy najwyżej 20 ostatnich zdjęć na iPad.
    $db->prepare('DELETE FROM sz_photos WHERE device_id = ? AND id NOT IN (SELECT id FROM (SELECT id FROM sz_photos WHERE device_id = ? ORDER BY id DESC LIMIT 20) t)')
       ->execute([(int)$d['id'], (int)$d['id']]);
    sz_out(200, ['ok' => true]);
    break;
}
case 'sync': {
    $code = sz_device_code($req['device'] ?? '');
    $token = (string)($req['token'] ?? '');
    if (!preg_match('/^[0-9a-f]{64}$/', $token)) sz_fail(400, 'Niepoprawny token.');
    $th = hash('sha256', $token);
    $db->beginTransaction();
    $st = $db->prepare('SELECT * FROM sz_devices WHERE code = ? FOR UPDATE');
    $st->execute([$code]);
    $d = $st->fetch();
    if (!$d) {
        $db->prepare('INSERT INTO sz_devices (code, token_hash, rev, created_at) VALUES (?, ?, 0, ?)')->execute([$code, $th, $now]);
        $d = ['code' => $code, 'token_hash' => $th, 'rev' => 0, 'config' => null];
    } elseif (!hash_equals((string)$d['token_hash'], $th)) {
        $db->rollBack();
        sz_fail(403, 'Ten kod urządzenia należy do innego iPada. Wygeneruj nowy kod w Ustawieniach.');
    }
    $serverRev = (int)$d['rev'];
    $serverCfg = sz_json_decode($d['config']);
    $clientRev = (int)($req['rev'] ?? 0);
    $resp = ['ok' => true];
    $newCfg = null;
    if (is_array($req['config'] ?? null) && ($serverCfg === null || $clientRev > $serverRev)) {
        $newCfg = $req['config'];
        $serverRev = $clientRev;
    } elseif ($serverCfg !== null && $serverRev > $clientRev) {
        $resp['config'] = $serverCfg;
    }
    $resp['rev'] = $serverRev;
    $sets = ['seen_at = ?', 'rev = ?'];
    $vals = [$now, $serverRev];
    if ($newCfg !== null) { $sets[] = 'config = ?'; $vals[] = sz_json_encode($newCfg); }
    if (is_array($req['usage'] ?? null)) { $sets[] = 'usage_json = ?'; $vals[] = sz_json_encode($req['usage']); }
    if (is_array($req['apps'] ?? null)) { $sets[] = 'apps = ?'; $vals[] = sz_json_encode(array_slice($req['apps'], 0, 1000)); }
    if (isset($req['version'])) { $sets[] = 'version = ?'; $vals[] = substr((string)$req['version'], 0, 20); }
    if (is_array($req['history'] ?? null)) { $sets[] = 'history = ?'; $vals[] = sz_json_encode(array_slice($req['history'], -60, null, true)); }
    if (is_array($req['packages'] ?? null)) { $sets[] = 'packages = ?'; $vals[] = sz_json_encode(array_slice($req['packages'], 0, 2000)); }
    if (is_array($req['cydia'] ?? null)) { $sets[] = 'cydia = ?'; $vals[] = sz_json_encode($req['cydia']); }
    if (is_array($req['live'] ?? null)) { $sets[] = 'live = ?'; $vals[] = sz_json_encode($req['live']); }
    if (is_array($req['location'] ?? null)) { $sets[] = 'location = ?'; $vals[] = sz_json_encode($req['location']); }
    $newAlerts = is_array($req['alerts'] ?? null) ? $req['alerts'] : null;
    if ($newAlerts !== null) { $sets[] = 'alerts = ?'; $vals[] = sz_json_encode(array_slice($newAlerts, -50)); }
    $vals[] = $code;
    $db->prepare('UPDATE sz_devices SET ' . implode(', ', $sets) . ' WHERE code = ?')->execute($vals);
    $db->commit();
    // Nowe prośby opiekuna wysłane z iPada → mail do admina.
    if ($newCfg !== null) {
        $st = $db->prepare('SELECT * FROM sz_devices WHERE code = ?');
        $st->execute([$code]);
        if ($row = $st->fetch()) sz_notify_requests($db, $row, $newCfg);
    }
    if ($newAlerts) { $st = $db->prepare('SELECT * FROM sz_devices WHERE code = ?'); $st->execute([$code]); if ($row = $st->fetch()) sz_notify_alerts($db, $row); }
    // Czat: nowe wiadomości od rodziców → iPad pokaże je dziecku; „chatHot” = szybsza synchronizacja przez 15 min.
    if (!empty($d['id'])) {
        $seen = (int)($req['chatSeen'] ?? 0);
        $st = $db->prepare("SELECT id, kid, from_name, text, at FROM sz_chat WHERE device_id = ? AND id > ? AND role <> 'child' ORDER BY id LIMIT 10");
        $st->execute([$d['id'], $seen]);
        $resp['chatNew'] = array_map(function ($r) { return ['id' => (int)$r['id'], 'kid' => $r['kid'], 'from' => $r['from_name'], 'text' => $r['text']]; }, $st->fetchAll());
        $st = $db->prepare('SELECT MAX(id), MAX(at) FROM sz_chat WHERE device_id = ?');
        $st->execute([$d['id']]);
        list($maxId, $maxAt) = $st->fetch(PDO::FETCH_NUM);
        $resp['chatLast'] = (int)$maxId;
        $resp['chatHot'] = $maxAt && (int)$maxAt > $now - 900;
    }
    sz_out(200, $resp);
}

// ================= konto =================
case 'register': {
    if (empty(sz_config()['allow_registration'])) sz_fail(403, 'Rejestracja jest wyłączona.');
    if (sz_limited('register', sz_ip(), 10, 3600)) sz_fail(429, 'Za dużo prób. Spróbuj za godzinę.');
    $email = strtolower(trim((string)($req['email'] ?? '')));
    $pass = (string)($req['password'] ?? '');
    if (!filter_var($email, FILTER_VALIDATE_EMAIL) || strlen($email) > 190) sz_fail(400, 'Podaj poprawny adres e-mail.');
    if (strlen($pass) < 8) sz_fail(400, 'Hasło musi mieć co najmniej 8 znaków.');
    sz_record_fail('register', sz_ip());
    $st = $db->prepare('SELECT id FROM sz_users WHERE email = ?');
    $st->execute([$email]);
    if ($st->fetch()) sz_fail(409, 'Konto z tym adresem już istnieje. Zaloguj się.');
    $db->prepare('INSERT INTO sz_users (email, pass_hash, created_at) VALUES (?, ?, ?)')
       ->execute([$email, password_hash($pass, PASSWORD_DEFAULT), $now]);
    sz_start_session((int)$db->lastInsertId(), !empty($req['remember']));
    sz_out(200, ['ok' => true]);
}

case 'login': {
    $email = strtolower(trim((string)($req['email'] ?? '')));
    $pass = (string)($req['password'] ?? '');
    if (sz_limited('login-ip', sz_ip(), 30, 3600)) sz_fail(429, 'Za dużo prób z tej sieci. Spróbuj za godzinę.');
    if (sz_limited('login', $email, 5, 900)) sz_fail(429, 'Za dużo błędnych haseł. Spróbuj za 15 minut.');
    $st = $db->prepare('SELECT id, pass_hash FROM sz_users WHERE email = ?');
    $st->execute([$email]);
    $u = $st->fetch();
    if (!$u || !password_verify($pass, $u['pass_hash'])) {
        sz_record_fail('login', $email);
        sz_record_fail('login-ip', sz_ip());
        sz_fail(403, 'Błędny e-mail lub hasło.');
    }
    if (password_needs_rehash($u['pass_hash'], PASSWORD_DEFAULT)) {
        $db->prepare('UPDATE sz_users SET pass_hash = ? WHERE id = ?')->execute([password_hash($pass, PASSWORD_DEFAULT), $u['id']]);
    }
    sz_clear_fails('login', $email);
    sz_start_session((int)$u['id'], !empty($req['remember']));
    sz_out(200, ['ok' => true]);
}

case 'logout': {
    $u = sz_current_user();
    if ($u) $db->prepare('DELETE FROM sz_sessions WHERE id = ?')->execute([$u['session_id']]);
    sz_set_cookie('', 1);
    sz_out(200, ['ok' => true]);
}

case 'logout_all': {
    $u = sz_require_user();
    $db->prepare('DELETE FROM sz_sessions WHERE user_id = ?')->execute([$u['id']]);
    sz_set_cookie('', 1);
    sz_out(200, ['ok' => true]);
}

case 'change_password': {
    $u = sz_require_user();
    $old = (string)($req['old'] ?? '');
    $new = (string)($req['new'] ?? '');
    if (strlen($new) < 8) sz_fail(400, 'Nowe hasło musi mieć co najmniej 8 znaków.');
    if (sz_limited('chpass', (string)$u['id'], 5, 900)) sz_fail(429, 'Za dużo prób. Spróbuj za 15 minut.');
    $st = $db->prepare('SELECT pass_hash FROM sz_users WHERE id = ?');
    $st->execute([$u['id']]);
    if (!password_verify($old, (string)$st->fetchColumn())) {
        sz_record_fail('chpass', (string)$u['id']);
        sz_fail(403, 'Obecne hasło jest błędne.');
    }
    $db->prepare('UPDATE sz_users SET pass_hash = ? WHERE id = ?')->execute([password_hash($new, PASSWORD_DEFAULT), $u['id']]);
    // Wyloguj inne urządzenia, zostaw bieżącą sesję.
    $db->prepare('DELETE FROM sz_sessions WHERE user_id = ? AND id <> ?')->execute([$u['id'], $u['session_id']]);
    sz_out(200, ['ok' => true]);
}

case 'me': {
    $u = sz_current_user();
    if (!$u) sz_out(200, ['ok' => true, 'user' => null, 'registration' => !empty(sz_config()['allow_registration'])]);
    $st = $db->prepare('SELECT d.id, d.code, d.name, d.seen_at, d.version, d.user_id,
            (SELECT COUNT(*) FROM sz_device_users m2 WHERE m2.device_id = d.id) AS members
        FROM sz_devices d WHERE d.user_id = ? OR EXISTS (SELECT 1 FROM sz_device_users m WHERE m.device_id = d.id AND m.user_id = ?) ORDER BY d.created_at');
    $st->execute([$u['id'], $u['id']]);
    $devices = [];
    foreach ($st->fetchAll() as $d) {
        $devices[] = ['code' => $d['code'], 'name' => $d['name'] ?: '', 'seen' => (int)$d['seen_at'], 'version' => $d['version'] ?: '',
                      'owner' => (int)$d['user_id'] === (int)$u['id'], 'accounts' => 1 + (int)$d['members']];
    }
    sz_out(200, ['ok' => true, 'user' => ['email' => $u['email']], 'devices' => $devices, 'now' => $now]);
}

// ================= iPady na koncie =================
case 'pair': {
    $u = sz_require_user();
    $code = sz_device_code($req['device'] ?? '');
    if (sz_limited('pair-ip', sz_ip(), 30, 3600) || sz_limited('pair', $code, 5, 900)) sz_fail(429, 'Za dużo prób. Spróbuj za 15 minut.');
    $st = $db->prepare('SELECT id, user_id, config FROM sz_devices WHERE code = ?');
    $st->execute([$code]);
    $d = $st->fetch();
    $cfg = $d ? sz_json_decode($d['config']) : null;
    if (!$d || empty($cfg['pins']['3'])) {
        sz_record_fail('pair-ip', sz_ip());
        sz_fail(404, 'Nie znaleziono iPada. Włącz „Zdalny panel” w Ustawieniach → Strażnik i poczekaj minutę.');
    }
    $pin = (string)($req['pin'] ?? '');
    if (!sz_valid_pin($pin) || !hash_equals((string)$cfg['pins']['3'], sz_pin_hash($pin))) {
        sz_record_fail('pair', $code);
        sz_record_fail('pair-ip', sz_ip());
        sz_fail(403, 'Błędny kod admina tego iPada.');
    }
    sz_clear_fails('pair', $code);
    $name = sz_cut((string)($req['name'] ?? ''), 60);
    if ($d['user_id'] === null) {
        // Pierwsze konto zostaje właścicielem.
        $db->prepare('UPDATE sz_devices SET user_id = ?, name = ? WHERE code = ?')->execute([$u['id'], $name !== '' ? $name : 'iPad', $code]);
        sz_out(200, ['ok' => true]);
    }
    $accounts = sz_device_accounts($db, $d);
    foreach ($accounts as $a) if ($a['id'] === (int)$u['id']) sz_out(200, ['ok' => true]); // już ma dostęp
    if (count($accounts) >= SZ_MAX_ACCOUNTS) sz_fail(409, 'Ten iPad jest już połączony z ' . SZ_MAX_ACCOUNTS . ' kontami (to maksimum). Właściciel może usunąć któreś konto w „Moje iPady” → Konta.');
    $db->prepare('INSERT INTO sz_device_users (device_id, user_id, added) VALUES (?, ?, ?)')->execute([$d['id'], $u['id'], $now]);
    sz_out(200, ['ok' => true, 'shared' => true]);
}

case 'unpair': {
    $u = sz_require_user();
    $code = sz_device_code($req['device'] ?? '');
    $db->beginTransaction();
    $d = device_for_user($db, (int)$u['id'], $code, true);
    if ((int)$d['user_id'] === (int)$u['id']) {
        // Właściciel odchodzi: najstarsze dodatkowe konto zostaje właścicielem.
        $st = $db->prepare('SELECT user_id FROM sz_device_users WHERE device_id = ? ORDER BY added, user_id LIMIT 1');
        $st->execute([$d['id']]);
        $next = $st->fetchColumn();
        if ($next !== false) {
            $db->prepare('DELETE FROM sz_device_users WHERE device_id = ? AND user_id = ?')->execute([$d['id'], $next]);
            $db->prepare('UPDATE sz_devices SET user_id = ? WHERE id = ?')->execute([$next, $d['id']]);
        } else {
            $db->prepare('UPDATE sz_devices SET user_id = NULL WHERE id = ?')->execute([$d['id']]);
        }
    } else {
        $db->prepare('DELETE FROM sz_device_users WHERE device_id = ? AND user_id = ?')->execute([$d['id'], $u['id']]);
    }
    $db->commit();
    sz_out(200, ['ok' => true]);
}

case 'device_accounts': {
    $u = sz_require_user();
    $d = device_for_user($db, (int)$u['id'], sz_device_code($req['device'] ?? ''));
    $list = array_map(function ($a) use ($u) { return ['id' => $a['id'], 'email' => $a['email'], 'owner' => $a['owner'], 'me' => $a['id'] === (int)$u['id']]; }, sz_device_accounts($db, $d));
    sz_out(200, ['ok' => true, 'accounts' => $list, 'max' => SZ_MAX_ACCOUNTS, 'isOwner' => (int)$d['user_id'] === (int)$u['id']]);
}

case 'remove_account': {
    // Tylko właściciel usuwa inne konto z iPada.
    $u = sz_require_user();
    $d = device_for_user($db, (int)$u['id'], sz_device_code($req['device'] ?? ''));
    if ((int)$d['user_id'] !== (int)$u['id']) sz_fail(403, 'Konta usuwa tylko właściciel iPada.');
    $db->prepare('DELETE FROM sz_device_users WHERE device_id = ? AND user_id = ?')->execute([$d['id'], (int)($req['user'] ?? 0)]);
    sz_out(200, ['ok' => true]);
}

case 'rename_device': {
    $u = sz_require_user();
    $code = sz_device_code($req['device'] ?? '');
    $name = sz_cut((string)($req['name'] ?? ''), 60);
    if ($name === '') sz_fail(400, 'Podaj nazwę.');
    $d = device_for_user($db, (int)$u['id'], $code);
    $db->prepare('UPDATE sz_devices SET name = ? WHERE id = ?')->execute([$name, $d['id']]);
    sz_out(200, ['ok' => true]);
}

case 'get': {
    $code = sz_device_code($req['device'] ?? '');
    $d = sz_current_user() ? device_for_user($db, (int)sz_current_user()['id'], $code) : sz_admin_device($db, $code);
    if (!$d) sz_fail(401, 'Zaloguj się.');
    sz_out(200, [
        'ok' => true,
        'rev' => (int)$d['rev'],
        'name' => $d['name'] ?: 'iPad',
        'config' => sz_public_config(sz_json_decode($d['config'])),
        'usage' => sz_json_decode($d['usage_json']) ?: new stdClass(),
        'apps' => sz_json_decode($d['apps']) ?: [],
        'seen' => (int)$d['seen_at'],
        'now' => $now,
        'version' => $d['version'] ?: '',
        'history' => sz_json_decode($d['history'] ?? '') ?: new stdClass(),
        'packages' => sz_json_decode($d['packages'] ?? '') ?: [],
        'cydia' => sz_json_decode($d['cydia'] ?? '') ?: new stdClass(),
        'live' => sz_json_decode($d['live'] ?? '') ?: new stdClass(),
        'location' => sz_json_decode($d['location'] ?? '') ?: new stdClass(),
        'alerts' => sz_json_decode($d['alerts'] ?? '') ?: [],
        'photos' => sz_recent_photos($db, (int)$d['id']),
    ]);
}

case 'save': {
    $code = sz_device_code($req['device'] ?? '');
    $cfg = $req['config'] ?? null;
    if (!is_array($cfg)) sz_fail(400, 'Brak ustawień.');
    $db->beginTransaction();
    $cu = sz_current_user();
    $d = $cu ? device_for_user($db, (int)$cu['id'], $code, true) : sz_admin_device($db, $code, true);
    if (!$d) { $db->rollBack(); sz_fail(401, 'Zaloguj się.'); }
    if ((int)($req['baseRev'] ?? -1) !== (int)$d['rev']) {
        $db->rollBack();
        sz_fail(409, 'Ustawienia zmieniły się w międzyczasie (np. na iPadzie). Panel odświeży dane.');
    }
    $old = sz_json_decode($d['config']) ?: [];
    $cfg = sz_clean_commands($cfg);
    try { $cfg = sz_merge_pins($old, $cfg, (array)($req['newPins'] ?? [])); }
    catch (InvalidArgumentException $e) { $db->rollBack(); sz_fail(400, $e->getMessage()); }
    $rev = (int)$d['rev'] + 1;
    $cfg['rev'] = $rev;
    $db->prepare('UPDATE sz_devices SET config = ?, rev = ? WHERE id = ?')->execute([sz_json_encode($cfg), $rev, $d['id']]);
    $db->commit();
    sz_out(200, ['ok' => true, 'rev' => $rev, 'config' => sz_public_config($cfg)]);
}

// ================= opiekun (kod iPada + własny kod opiekuna) =================
case 'glogin': {
    $code = sz_device_code($req['device'] ?? '');
    if (sz_limited('glogin-ip', sz_ip(), 30, 3600) || sz_limited('glogin', $code, 5, 900)) sz_fail(429, 'Za dużo prób. Spróbuj za 15 minut.');
    $st = $db->prepare('SELECT id, config FROM sz_devices WHERE code = ?');
    $st->execute([$code]);
    $d = $st->fetch();
    $cfg = $d ? sz_migrate_people(sz_json_decode($d['config']) ?: []) : [];
    $pin = (string)($req['pin'] ?? '');
    // Admin może zalogować się tu kodem admina (lub kodem trybu admina) do tego jednego iPada.
    $adminPins = (array)($cfg['pins'] ?? []);
    if ($d && sz_valid_pin($pin) && (
            (!empty($adminPins['3']) && hash_equals((string)$adminPins['3'], sz_pin_hash($pin))) ||
            (!empty($adminPins['mode']) && hash_equals((string)$adminPins['mode'], sz_pin_hash($pin))))) {
        sz_clear_fails('glogin', $code);
        $token = bin2hex(random_bytes(32));
        $db->prepare('DELETE FROM sz_gsessions WHERE expires_at < ?')->execute([$now]);
        $db->prepare('INSERT INTO sz_gsessions (device_id, pid, token_hash, expires_at) VALUES (?, ?, ?, ?)')->execute([$d['id'], '__admin__', hash('sha256', $token), $now + SZ_SESSION_SHORT]);
        $path = rtrim(dirname($_SERVER['SCRIPT_NAME'] ?? '/'), '/') . '/';
        header('Set-Cookie: sz_asession=' . $token . '; Path=' . $path . '; HttpOnly; SameSite=Strict' . (sz_https() ? '; Secure' : ''), false);
        $gl = [];
        foreach ((array)($cfg['people'] ?? []) as $pid => $p) if ((int)($p['rank'] ?? 1) === 2) $gl[] = ['id' => (string)$pid, 'name' => (string)($p['name'] ?? 'Opiekun')];
        sz_out(200, ['ok' => true, 'role' => 'admin', 'device' => $code, 'guardians' => $gl]);
    }
    $gpid = null;
    if ($d && sz_valid_pin($pin)) {
        foreach ((array)($cfg['people'] ?? []) as $pid => $p) {
            if ((int)($p['rank'] ?? 1) === 2 && !empty($p['pin']) && hash_equals((string)$p['pin'], sz_pin_hash($pin))) { $gpid = (string)$pid; break; }
        }
    }
    if (!$gpid && $d && sz_valid_pin($pin)) {
        // Kod dziecka w tym samym miejscu → lista zadań dziecka.
        foreach ((array)($cfg['people'] ?? []) as $pid => $p) {
            if ((int)($p['rank'] ?? 1) === 1 && !empty($p['pin']) && hash_equals((string)$p['pin'], sz_pin_hash($pin))) {
                sz_clear_fails('glogin', $code);
                $token = bin2hex(random_bytes(32));
                $db->prepare('DELETE FROM sz_gsessions WHERE expires_at < ?')->execute([$now]);
                $db->prepare('INSERT INTO sz_gsessions (device_id, pid, token_hash, expires_at) VALUES (?, ?, ?, ?)')->execute([$d['id'], (string)$pid, hash('sha256', $token), $now + SZ_SESSION_SHORT]);
                $path = rtrim(dirname($_SERVER['SCRIPT_NAME'] ?? '/'), '/') . '/';
                header('Set-Cookie: sz_csession=' . $token . '; Path=' . $path . '; HttpOnly; SameSite=Strict' . (sz_https() ? '; Secure' : ''), false);
                sz_out(200, ['ok' => true, 'role' => 'child', 'device' => $code]);
            }
        }
    }
    if (!$gpid) {
        sz_record_fail('glogin', $code); sz_record_fail('glogin-ip', sz_ip());
        sz_fail(403, 'Błędny kod urządzenia albo kod.');
    }
    sz_clear_fails('glogin', $code);
    $token = bin2hex(random_bytes(32));
    $db->prepare('DELETE FROM sz_gsessions WHERE expires_at < ?')->execute([$now]);
    $db->prepare('INSERT INTO sz_gsessions (device_id, pid, token_hash, expires_at) VALUES (?, ?, ?, ?)')->execute([$d['id'], $gpid, hash('sha256', $token), $now + SZ_SESSION_SHORT]);
    $path = rtrim(dirname($_SERVER['SCRIPT_NAME'] ?? '/'), '/') . '/';
    header('Set-Cookie: sz_gsession=' . $token . '; Path=' . $path . '; HttpOnly; SameSite=Strict' . (sz_https() ? '; Secure' : ''), false);
    sz_out(200, ['ok' => true, 'role' => 'guardian', 'device' => $code]);
}

case 'glogout': {
    $t = (string)($_COOKIE['sz_gsession'] ?? '');
    if ($t !== '') $db->prepare('DELETE FROM sz_gsessions WHERE token_hash = ?')->execute([hash('sha256', $t)]);
    $path = rtrim(dirname($_SERVER['SCRIPT_NAME'] ?? '/'), '/') . '/';
    header('Set-Cookie: sz_gsession=; Expires=Thu, 01 Jan 1970 00:00:01 GMT; Path=' . $path . '; HttpOnly; SameSite=Strict', false);
    sz_out(200, ['ok' => true]);
}

case 'gget':
case 'gaddtime':
case 'gsethours':
case 'grequest':
case 'gadjust':
case 'gdayblock':
case 'gmessage':
case 'gdecide': {
    $t = (string)($_COOKIE['sz_gsession'] ?? '');
    if (!preg_match('/^[0-9a-f]{64}$/', $t)) sz_fail(401, 'Zaloguj się jako opiekun.');
    $db->beginTransaction();
    $st = $db->prepare('SELECT d.*, g.pid AS gpid FROM sz_gsessions g JOIN sz_devices d ON d.id = g.device_id WHERE g.token_hash = ? AND g.expires_at > ? FOR UPDATE');
    $st->execute([hash('sha256', $t), $now]);
    $d = $st->fetch();
    if (!$d) { $db->rollBack(); sz_fail(401, 'Sesja opiekuna wygasła. Zaloguj się ponownie.'); }
    $cfg = sz_migrate_people(sz_json_decode($d['config']) ?: []);
    $gpid = (string)$d['gpid'];
    if ((int)($cfg['people'][$gpid]['rank'] ?? 0) !== 2) { $db->rollBack(); sz_fail(401, 'Tego opiekuna już nie ma. Zapytaj admina.'); }
    $usage = sz_json_decode($d['usage_json']);
    if ($action === 'gget') {
        $db->commit();
        $v = sz_guardian_view($cfg, $usage, sz_json_decode($d['apps']), sz_json_decode($d['history'] ?? ''), $gpid);
        $v['device'] = ['name' => $d['name'] ?: 'iPad', 'seen' => (int)$d['seen_at'], 'now' => $now];
        sz_out(200, $v);
    }
    try { list($cfg, $msg) = sz_guardian_apply($cfg, $usage, $gpid, $action, $req); }
    catch (InvalidArgumentException $e) { $db->rollBack(); sz_fail(400, $e->getMessage()); }
    $rev = (int)$d['rev'] + 1;
    $cfg['rev'] = $rev;
    $db->prepare('UPDATE sz_devices SET config = ?, rev = ? WHERE id = ?')->execute([sz_json_encode($cfg), $rev, $d['id']]);
    $db->commit();
    if ($action === 'grequest' || $action === 'gdecide') sz_notify_requests($db, $d, $cfg);
    sz_out(200, ['ok' => true, 'msg' => $msg]);
}

case 'clogin': {
    // Logowanie dziecka (kod urządzenia + kod dziecka) do listy zadań.
    $code = sz_device_code($req['device'] ?? '');
    if (sz_limited('clogin-ip', sz_ip(), 30, 3600) || sz_limited('clogin', $code, 5, 900)) sz_fail(429, 'Za dużo prób. Spróbuj za 15 minut.');
    $st = $db->prepare('SELECT id, config FROM sz_devices WHERE code = ?');
    $st->execute([$code]);
    $d = $st->fetch();
    $cfg = $d ? sz_migrate_people(sz_json_decode($d['config']) ?: []) : [];
    $pin = (string)($req['pin'] ?? '');
    $cpid = null;
    if ($d && sz_valid_pin($pin)) {
        foreach ((array)($cfg['people'] ?? []) as $pid => $p) {
            if ((int)($p['rank'] ?? 1) === 1 && !empty($p['pin']) && hash_equals((string)$p['pin'], sz_pin_hash($pin))) { $cpid = (string)$pid; break; }
        }
    }
    if (!$cpid) { sz_record_fail('clogin', $code); sz_record_fail('clogin-ip', sz_ip()); sz_fail(403, 'Błędny kod urządzenia albo kod dziecka.'); }
    sz_clear_fails('clogin', $code);
    $token = bin2hex(random_bytes(32));
    $db->prepare('DELETE FROM sz_gsessions WHERE expires_at < ?')->execute([$now]);
    $db->prepare('INSERT INTO sz_gsessions (device_id, pid, token_hash, expires_at) VALUES (?, ?, ?, ?)')->execute([$d['id'], $cpid, hash('sha256', $token), $now + SZ_SESSION_SHORT]);
    $path = rtrim(dirname($_SERVER['SCRIPT_NAME'] ?? '/'), '/') . '/';
    header('Set-Cookie: sz_csession=' . $token . '; Path=' . $path . '; HttpOnly; SameSite=Strict' . (sz_https() ? '; Secure' : ''), false);
    sz_out(200, ['ok' => true, 'role' => 'child']);
}
case 'clogout': {
    $t = (string)($_COOKIE['sz_csession'] ?? '');
    if ($t !== '') $db->prepare('DELETE FROM sz_gsessions WHERE token_hash = ?')->execute([hash('sha256', $t)]);
    $path = rtrim(dirname($_SERVER['SCRIPT_NAME'] ?? '/'), '/') . '/';
    header('Set-Cookie: sz_csession=; Expires=Thu, 01 Jan 1970 00:00:01 GMT; Path=' . $path . '; HttpOnly; SameSite=Strict', false);
    sz_out(200, ['ok' => true]);
}
case 'cget':
case 'ctaskdone': {
    $t = (string)($_COOKIE['sz_csession'] ?? '');
    if (!preg_match('/^[0-9a-f]{64}$/', $t)) sz_fail(401, 'Zaloguj się kodem dziecka.');
    $db->beginTransaction();
    $st = $db->prepare('SELECT d.*, g.pid AS cpid FROM sz_gsessions g JOIN sz_devices d ON d.id = g.device_id WHERE g.token_hash = ? AND g.expires_at > ? FOR UPDATE');
    $st->execute([hash('sha256', $t), $now]);
    $d = $st->fetch();
    if (!$d) { $db->rollBack(); sz_fail(401, 'Sesja wygasła. Zaloguj się ponownie.'); }
    $cfg = sz_migrate_people(sz_json_decode($d['config']) ?: []);
    $cpid = (string)$d['cpid'];
    if ((int)($cfg['people'][$cpid]['rank'] ?? 0) !== 1) { $db->rollBack(); sz_fail(401, 'Tego konta już nie ma.'); }
    if ($action === 'cget') { $db->commit(); sz_out(200, sz_child_tasks($cfg, $cpid)); }
    try { list($cfg, $msg) = sz_child_task_done($cfg, $cpid, (string)($req['task'] ?? '')); }
    catch (InvalidArgumentException $e) { $db->rollBack(); sz_fail(400, $e->getMessage()); }
    $rev = (int)$d['rev'] + 1; $cfg['rev'] = $rev;
    $db->prepare('UPDATE sz_devices SET config = ?, rev = ? WHERE id = ?')->execute([sz_json_encode($cfg), $rev, $d['id']]);
    $db->commit();
    sz_notify_requests($db, $d, $cfg);
    sz_out(200, ['ok' => true, 'msg' => $msg]);
}

case 'aasguardian': {
    // Admin (zalogowany kodem) wybiera, że z panelu będzie korzystać opiekun: sesja admina zamienia się w sesję tego opiekuna.
    $code = sz_device_code($req['device'] ?? '');
    $d = sz_admin_device($db, $code);
    if (!$d) sz_fail(401, 'Zaloguj się ponownie kodem admina.');
    $cfg = sz_migrate_people(sz_json_decode($d['config']) ?: []);
    $gpid = (string)($req['pid'] ?? '');
    if ((int)($cfg['people'][$gpid]['rank'] ?? 0) !== 2) sz_fail(400, 'Nie ma takiego opiekuna.');
    $path = rtrim(dirname($_SERVER['SCRIPT_NAME'] ?? '/'), '/') . '/';
    $db->prepare('DELETE FROM sz_gsessions WHERE token_hash = ?')->execute([hash('sha256', (string)$_COOKIE['sz_asession'])]);
    header('Set-Cookie: sz_asession=; Expires=Thu, 01 Jan 1970 00:00:01 GMT; Path=' . $path . '; HttpOnly; SameSite=Strict', false);
    $token = bin2hex(random_bytes(32));
    $db->prepare('INSERT INTO sz_gsessions (device_id, pid, token_hash, expires_at) VALUES (?, ?, ?, ?)')->execute([$d['id'], $gpid, hash('sha256', $token), $now + SZ_SESSION_SHORT]);
    header('Set-Cookie: sz_gsession=' . $token . '; Path=' . $path . '; HttpOnly; SameSite=Strict' . (sz_https() ? '; Secure' : ''), false);
    sz_out(200, ['ok' => true, 'role' => 'guardian']);
}

case 'chat': {
    // Czat dziecka z rodzicami. as = admin | guardian | child; op = list | send.
    $as = (string)($req['as'] ?? '');
    $op = ($req['op'] ?? 'list') === 'send' ? 'send' : 'list';
    $after = max(0, (int)($req['after'] ?? 0));
    $people = [];
    if ($as === 'child' || $as === 'guardian') {
        $t = (string)($_COOKIE[$as === 'child' ? 'sz_csession' : 'sz_gsession'] ?? '');
        if (!preg_match('/^[0-9a-f]{64}$/', $t)) sz_fail(401, 'Zaloguj się.');
        $st = $db->prepare('SELECT d.*, g.pid AS spid FROM sz_gsessions g JOIN sz_devices d ON d.id = g.device_id WHERE g.token_hash = ? AND g.expires_at > ?');
        $st->execute([hash('sha256', $t), $now]);
        $d = $st->fetch();
        if (!$d) sz_fail(401, 'Sesja wygasła. Zaloguj się ponownie.');
        $cfg = sz_migrate_people(sz_json_decode($d['config']) ?: []);
        $me = (string)$d['spid'];
        $rank = (int)($cfg['people'][$me]['rank'] ?? 0);
        if ($rank !== ($as === 'child' ? 1 : 2)) sz_fail(401, 'Tego konta już nie ma.');
        if ($as === 'guardian' && !sz_guardian_perms($cfg, sz_json_decode($d['usage_json'] ?? ''), $me)['canMessage']) sz_fail(403, 'Admin nie pozwolił Ci pisać z dzieckiem.');
        $kid = $as === 'child' ? $me : (string)($req['pid'] ?? '');
        $name = (string)($cfg['people'][$me]['name'] ?? ($as === 'child' ? 'Dziecko' : 'Opiekun'));
        $fromPid = $me;
    } else {
        $code = sz_device_code($req['device'] ?? '');
        $d = sz_current_user() ? device_for_user($db, (int)sz_current_user()['id'], $code) : sz_admin_device($db, $code);
        if (!$d) sz_fail(401, 'Zaloguj się.');
        $cfg = sz_migrate_people(sz_json_decode($d['config']) ?: []);
        $kid = (string)($req['pid'] ?? '');
        $name = 'Admin';
        $fromPid = null;
        $as = 'admin';
    }
    if ((int)($cfg['people'][$kid]['rank'] ?? 0) !== 1) sz_fail(400, 'Nie ma takiego dziecka.');
    if ($op === 'send') {
        try { sz_chat_add($db, (int)$d['id'], $kid, $as, $fromPid, $name, (string)($req['text'] ?? '')); }
        catch (InvalidArgumentException $e) { sz_fail(400, $e->getMessage()); }
    }
    sz_out(200, ['ok' => true, 'kid' => $kid, 'kidName' => (string)($cfg['people'][$kid]['name'] ?? ''), 'me' => $as, 'messages' => sz_chat_list($db, (int)$d['id'], $kid, $after)]);
}

case 'alogout': {
    $t = (string)($_COOKIE['sz_asession'] ?? '');
    if ($t !== '') $db->prepare('DELETE FROM sz_gsessions WHERE token_hash = ?')->execute([hash('sha256', $t)]);
    $path = rtrim(dirname($_SERVER['SCRIPT_NAME'] ?? '/'), '/') . '/';
    header('Set-Cookie: sz_asession=; Expires=Thu, 01 Jan 1970 00:00:01 GMT; Path=' . $path . '; HttpOnly; SameSite=Strict', false);
    sz_out(200, ['ok' => true]);
}

default:
    sz_fail(400, 'Nieznana akcja.');
}
