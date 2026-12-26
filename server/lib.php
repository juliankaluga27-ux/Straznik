<?php
// Strażnik – wspólne funkcje serwera: baza MySQL, sesje, limity prób. Zgodne z PHP 7.0+.

if (!defined('SZ_API')) { http_response_code(403); exit; }

const SZ_PIN_SALT = 'straznik-v1:';
const SZ_MAX_BODY = 262144;              // 256 KB
const SZ_SESSION_SHORT = 43200;          // 12 h
const SZ_SESSION_LONG = 2592000;         // 30 dni („Zapamiętaj mnie”)
const SZ_COOKIE = 'sz_session';

function sz_config(): array {
    static $cfg = null;
    if ($cfg === null) {
        $file = __DIR__ . '/config.php';
        if (!is_file($file)) sz_fail(500, 'Brak pliku config.php. Skopiuj config.example.php jako config.php i wpisz dane bazy.');
        try { $cfg = require $file; }
        catch (ParseError $e) {
            sz_fail(500, 'Błąd w config.php (linia ' . $e->getLine() . '): brakuje linii „return [” albo apostrofy są krzywe. Wklej ponownie wzór z config.example.php i wpisz swoje dane.');
        }
        if (!is_array($cfg)) sz_fail(500, 'config.php nie zwraca ustawień. Wklej ponownie wzór z config.example.php.');
    }
    return $cfg;
}

function sz_out(int $code, array $data) {
    while (ob_get_level()) ob_end_clean(); // wyrzuć ewentualne ostrzeżenia PHP sprzed odpowiedzi
    http_response_code($code);
    echo json_encode($data, JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES);
    exit;
}

function sz_fail(int $code, string $msg) { sz_out($code, ['ok' => false, 'error' => $msg]); }

// Host może mieć dopisany port ("host:3307") albo port w osobnym 'db_port'. Domyślnie 3306.
function sz_dsn(array $c): string {
    $host = trim((string)($c['db_host'] ?? 'localhost'));
    $port = (string)($c['db_port'] ?? '');
    if (preg_match('/^(.+):(\d+)$/', $host, $m)) { $host = $m[1]; if ($port === '') $port = $m[2]; }
    return 'mysql:host=' . $host . ($port !== '' ? ';port=' . (int)$port : '') . ';dbname=' . ($c['db_name'] ?? '') . ';charset=utf8mb4';
}

function sz_db(): PDO {
    static $pdo = null;
    if ($pdo) return $pdo;
    $c = sz_config();
    try {
        $pdo = new PDO(sz_dsn($c), $c['db_user'], $c['db_pass'], [
            PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION,
            PDO::ATTR_DEFAULT_FETCH_MODE => PDO::FETCH_ASSOC,
            PDO::ATTR_EMULATE_PREPARES => false,
        ]);
    } catch (PDOException $e) {
        sz_fail(500, 'Nie można połączyć się z bazą danych. Sprawdź dane w config.php.');
    }
    sz_schema($pdo);
    $GLOBALS['sz_pdo'] = $pdo; // raport tygodniowy po odpowiedzi korzysta z gotowego połączenia
    return $pdo;
}

const SZ_SCHEMA = '1.18.1';

// Tabele tworzą się same przy pierwszym zapytaniu. Numer w sz_settings oszczędza sprawdzania przy każdym następnym.
function sz_schema(PDO $db) {
    try { if ($db->query("SELECT v FROM sz_settings WHERE k = 'schema'")->fetchColumn() === SZ_SCHEMA) return; }
    catch (PDOException $e) { /* pierwsza instalacja albo aktualizacja z 1.17 */ }
    $db->exec("CREATE TABLE IF NOT EXISTS sz_users (
        id INT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
        email VARCHAR(190) NOT NULL UNIQUE,
        pass_hash VARCHAR(255) NOT NULL,
        created_at INT UNSIGNED NOT NULL
    ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4");
    $db->exec("CREATE TABLE IF NOT EXISTS sz_sessions (
        id INT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
        user_id INT UNSIGNED NOT NULL,
        token_hash CHAR(64) NOT NULL UNIQUE,
        expires_at INT UNSIGNED NOT NULL,
        created_at INT UNSIGNED NOT NULL,
        KEY (user_id),
        CONSTRAINT fk_sz_sess_user FOREIGN KEY (user_id) REFERENCES sz_users(id) ON DELETE CASCADE
    ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4");
    $db->exec("CREATE TABLE IF NOT EXISTS sz_devices (
        id INT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
        code CHAR(8) NOT NULL UNIQUE,
        token_hash CHAR(64) NOT NULL,
        user_id INT UNSIGNED NULL,
        name VARCHAR(60) NULL,
        rev INT NOT NULL DEFAULT 0,
        config MEDIUMTEXT NULL,
        usage_json MEDIUMTEXT NULL,
        apps MEDIUMTEXT NULL,
        version VARCHAR(20) NULL,
        seen_at INT UNSIGNED NULL,
        created_at INT UNSIGNED NOT NULL,
        KEY (user_id),
        CONSTRAINT fk_sz_dev_user FOREIGN KEY (user_id) REFERENCES sz_users(id) ON DELETE SET NULL
    ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4");
    $db->exec("CREATE TABLE IF NOT EXISTS sz_gsessions (
        id INT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
        device_id INT UNSIGNED NOT NULL,
        pid VARCHAR(16) NOT NULL,
        token_hash CHAR(64) NOT NULL UNIQUE,
        expires_at INT UNSIGNED NOT NULL,
        KEY (device_id),
        CONSTRAINT fk_sz_gs_dev FOREIGN KEY (device_id) REFERENCES sz_devices(id) ON DELETE CASCADE
    ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4");
    // Kolumny dodane w 1.4 (starsze bazy).
    $cols = $db->query("SHOW COLUMNS FROM sz_devices LIKE 'notified'")->fetch();
    if (!$cols) $db->exec("ALTER TABLE sz_devices ADD COLUMN notified TEXT NULL, ADD COLUMN history MEDIUMTEXT NULL");
    // Kolumna dodana w 1.6: tydzień ostatnio wysłanego raportu.
    $cols = $db->query("SHOW COLUMNS FROM sz_devices LIKE 'report_week'")->fetch();
    if (!$cols) $db->exec("ALTER TABLE sz_devices ADD COLUMN report_week VARCHAR(10) NULL");
    // 1.8: lista pakietów i stan zdalnej Cydii.
    $cols = $db->query("SHOW COLUMNS FROM sz_devices LIKE 'packages'")->fetch();
    if (!$cols) $db->exec("ALTER TABLE sz_devices ADD COLUMN packages MEDIUMTEXT NULL, ADD COLUMN cydia MEDIUMTEXT NULL");
    // 1.11: podgląd na żywo, lokalizacja, alarmy, zdjęcia.
    $cols = $db->query("SHOW COLUMNS FROM sz_devices LIKE 'live'")->fetch();
    if (!$cols) $db->exec("ALTER TABLE sz_devices ADD COLUMN live TEXT NULL, ADD COLUMN location TEXT NULL, ADD COLUMN alerts MEDIUMTEXT NULL, ADD COLUMN alerts_notified TEXT NULL");
    // 1.15: jeden iPad w kilku kontach (właściciel w sz_devices.user_id + do 4 dodatkowych).
    $db->exec("CREATE TABLE IF NOT EXISTS sz_device_users (
        device_id INT UNSIGNED NOT NULL,
        user_id INT UNSIGNED NOT NULL,
        added INT NOT NULL,
        PRIMARY KEY (device_id, user_id),
        KEY (user_id),
        CONSTRAINT fk_sz_du_dev FOREIGN KEY (device_id) REFERENCES sz_devices(id) ON DELETE CASCADE,
        CONSTRAINT fk_sz_du_user FOREIGN KEY (user_id) REFERENCES sz_users(id) ON DELETE CASCADE
    ) CHARACTER SET utf8mb4");
    // 1.17: czat dziecko ↔ admin/opiekun.
    $db->exec("CREATE TABLE IF NOT EXISTS sz_chat (
        id INT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
        device_id INT UNSIGNED NOT NULL,
        kid VARCHAR(16) NOT NULL,
        role VARCHAR(10) NOT NULL,
        from_pid VARCHAR(16) NULL,
        from_name VARCHAR(60) NOT NULL,
        text VARCHAR(500) NOT NULL,
        at INT NOT NULL,
        KEY (device_id, kid, id),
        CONSTRAINT fk_sz_chat_dev FOREIGN KEY (device_id) REFERENCES sz_devices(id) ON DELETE CASCADE
    ) CHARACTER SET utf8mb4");
    $db->exec("CREATE TABLE IF NOT EXISTS sz_photos (id INTEGER PRIMARY KEY AUTO_INCREMENT, device_id INTEGER NOT NULL, reason VARCHAR(80), image MEDIUMTEXT, at INTEGER, created INTEGER) CHARACTER SET utf8mb4");
    $db->exec("CREATE TABLE IF NOT EXISTS sz_attempts (
        id INT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
        kind VARCHAR(20) NOT NULL,
        key_hash CHAR(64) NOT NULL,
        at INT UNSIGNED NOT NULL,
        KEY (kind, key_hash, at)
    ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4");
    sz_schema_118($db);
    $db->prepare("INSERT INTO sz_settings (k, v) VALUES ('schema', ?) ON DUPLICATE KEY UPDATE v = VALUES(v)")->execute([SZ_SCHEMA]);
}

// 1.18: wątki, „przeczytane” i pliki na czacie, powiadomienia, alarm „iPad zniknął”.
// Dwa zapytania naraz mogą robić to samo – „kolumna już jest” (1060) to nie błąd.
function sz_schema_118(PDO $db) {
    $add = function (string $table, string $col, string $def) use ($db) {
        if ($db->query("SHOW COLUMNS FROM $table LIKE '$col'")->fetch()) return false;
        try { $db->exec("ALTER TABLE $table ADD COLUMN $col $def"); }
        catch (PDOException $e) { if ((int)($e->errorInfo[1] ?? 0) !== 1060) throw $e; return false; }
        return true;
    };
    $t = 'ENGINE=InnoDB DEFAULT CHARSET=utf8mb4';
    $db->exec("CREATE TABLE IF NOT EXISTS sz_settings (k VARCHAR(40) NOT NULL PRIMARY KEY, v TEXT NOT NULL) $t");
    $add('sz_chat', 'thread', "VARCHAR(8) NOT NULL DEFAULT 'kid'");
    $add('sz_chat', 'media_id', 'INT UNSIGNED NULL');
    if ($add('sz_chat', 'read_at', 'INT NULL')) $db->exec('UPDATE sz_chat SET read_at = at'); // stare wiadomości = przeczytane
    $add('sz_devices', 'gone_at', 'INT NULL');
    $db->exec("CREATE TABLE IF NOT EXISTS sz_media (id INT UNSIGNED AUTO_INCREMENT PRIMARY KEY, device_id INT UNSIGNED NOT NULL, thread VARCHAR(8) NOT NULL, kid VARCHAR(16) NOT NULL,
        kind VARCHAR(8) NOT NULL, mime VARCHAR(40) NOT NULL, file CHAR(32) NOT NULL, size INT UNSIGNED NOT NULL, secs INT NOT NULL DEFAULT 0, conv TINYINT NOT NULL DEFAULT 0, at INT NOT NULL, KEY (device_id, at), KEY (conv)) $t");
    $db->exec("CREATE TABLE IF NOT EXISTS sz_prefs (ident VARCHAR(40) NOT NULL PRIMARY KEY, prefs TEXT NOT NULL, ntfy VARCHAR(80) NULL, tg_chat VARCHAR(24) NULL, tg_name VARCHAR(60) NULL,
        tg_code CHAR(64) NULL, tg_code_exp INT NULL, KEY (tg_chat), KEY (tg_code)) $t");
    $db->exec("CREATE TABLE IF NOT EXISTS sz_push (id INT UNSIGNED AUTO_INCREMENT PRIMARY KEY, ident VARCHAR(40) NOT NULL, ep_hash CHAR(64) NOT NULL UNIQUE, endpoint TEXT NOT NULL,
        p256dh VARCHAR(120) NOT NULL, auth VARCHAR(60) NOT NULL, at INT NOT NULL, KEY (ident)) $t");
    $db->exec("CREATE TABLE IF NOT EXISTS sz_events (id INT UNSIGNED AUTO_INCREMENT PRIMARY KEY, device_id INT UNSIGNED NOT NULL, ev VARCHAR(12) NOT NULL, title VARCHAR(120) NOT NULL, body TEXT NOT NULL,
        data TEXT NOT NULL, at INT NOT NULL) $t");
    $db->exec("CREATE TABLE IF NOT EXISTS sz_deliveries (id INT UNSIGNED AUTO_INCREMENT PRIMARY KEY, channel VARCHAR(8) NOT NULL, target INT UNSIGNED NULL, ident VARCHAR(40) NOT NULL, payload TEXT NOT NULL,
        tries INT NOT NULL DEFAULT 0, next_at INT NOT NULL, at INT NOT NULL, KEY (next_at)) $t");
    // Powiadomienia czekające na aplikację Strażnik Panel (iPhone) – sama je odbiera akcją app_fetch.
    $db->exec("CREATE TABLE IF NOT EXISTS sz_inbox (id INT UNSIGNED AUTO_INCREMENT PRIMARY KEY, push_id INT UNSIGNED NOT NULL, payload TEXT NOT NULL, at INT NOT NULL, KEY (push_id), KEY (at)) $t");
    $db->exec("CREATE TABLE IF NOT EXISTS sz_tg_msgs (chat VARCHAR(24) NOT NULL, msg BIGINT NOT NULL, device_id INT UNSIGNED NOT NULL, thread VARCHAR(8) NOT NULL, kid VARCHAR(16) NOT NULL, at INT NOT NULL, PRIMARY KEY (chat, msg)) $t");
}

function sz_now(): int { return time(); }

function sz_ip(): string { return (string)($_SERVER['REMOTE_ADDR'] ?? 'x'); }

// Limit błędnych prób: $max porażek w oknie $window sekund.
function sz_limited(string $kind, string $key, int $max, int $window): bool {
    $st = sz_db()->prepare('SELECT COUNT(*) FROM sz_attempts WHERE kind = ? AND key_hash = ? AND at > ?');
    $st->execute([$kind, hash('sha256', $key), sz_now() - $window]);
    return (int)$st->fetchColumn() >= $max;
}

function sz_record_fail(string $kind, string $key) {
    $db = sz_db();
    $db->prepare('INSERT INTO sz_attempts (kind, key_hash, at) VALUES (?, ?, ?)')->execute([$kind, hash('sha256', $key), sz_now()]);
    // Log dla fail2ban: jedna linia na nieudane logowanie (bez e-maili i kodów).
    $log = (string)(sz_config()['auth_log'] ?? '');
    if ($log !== '' && substr($kind, -3) === '-ip' && filter_var($key, FILTER_VALIDATE_IP)) @error_log(date('Y-m-d H:i:s') . ' straznik: nieudane logowanie ' . $kind . ' ip=' . $key . "\n", 3, $log);
    if (mt_rand(1, 50) === 1) $db->prepare('DELETE FROM sz_attempts WHERE at < ?')->execute([sz_now() - 86400]);
}

function sz_clear_fails(string $kind, string $key) {
    sz_db()->prepare('DELETE FROM sz_attempts WHERE kind = ? AND key_hash = ?')->execute([$kind, hash('sha256', $key)]);
}

function sz_https(): bool {
    return (!empty($_SERVER['HTTPS']) && $_SERVER['HTTPS'] !== 'off')
        || (($_SERVER['HTTP_X_FORWARDED_PROTO'] ?? '') === 'https');
}

function sz_set_cookie(string $value, int $expires) {
    $path = rtrim(dirname($_SERVER['SCRIPT_NAME'] ?? '/'), '/') . '/';
    $secure = sz_https() ? '; Secure' : '';
    $exp = $expires ? '; Expires=' . gmdate('D, d M Y H:i:s', $expires) . ' GMT' : '';
    header('Set-Cookie: ' . SZ_COOKIE . '=' . $value . $exp . '; Path=' . $path . '; HttpOnly; SameSite=Strict' . $secure, false);
}

function sz_start_session(int $userId, bool $remember) {
    $token = bin2hex(random_bytes(32));
    $exp = sz_now() + ($remember ? SZ_SESSION_LONG : SZ_SESSION_SHORT);
    $db = sz_db();
    $db->prepare('INSERT INTO sz_sessions (user_id, token_hash, expires_at, created_at) VALUES (?, ?, ?, ?)')
       ->execute([$userId, hash('sha256', $token), $exp, sz_now()]);
    $db->prepare('DELETE FROM sz_sessions WHERE expires_at < ?')->execute([sz_now()]);
    sz_set_cookie($token, $remember ? $exp : 0);
}

function sz_current_user() {
    $token = (string)($_COOKIE[SZ_COOKIE] ?? '');
    if (!preg_match('/^[0-9a-f]{64}$/', $token)) return null;
    $st = sz_db()->prepare('SELECT u.id, u.email, s.id AS session_id FROM sz_sessions s JOIN sz_users u ON u.id = s.user_id WHERE s.token_hash = ? AND s.expires_at > ?');
    $st->execute([hash('sha256', $token), sz_now()]);
    $u = $st->fetch();
    return $u ?: null;
}

function sz_require_user(): array {
    $u = sz_current_user();
    if (!$u) sz_fail(401, 'Zaloguj się.');
    return $u;
}

function sz_pin_hash(string $pin): string { return hash('sha256', SZ_PIN_SALT . $pin); }
function sz_valid_pin(string $pin): bool { return (bool)preg_match('/^[0-9]{4,8}$/', $pin); }

function sz_device_code($v): string {
    $c = strtoupper(preg_replace('/[^A-Za-z0-9]/', '', (string)$v));
    if (!preg_match('/^[A-Z2-9]{8}$/', $c)) sz_fail(400, 'Niepoprawny kod urządzenia.');
    return $c;
}

function sz_json_decode($s) {
    if ($s === null || $s === '') return null;
    $v = json_decode((string)$s, true);
    return is_array($v) ? $v : null;
}

function sz_json_encode($v): string { return json_encode($v, JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES); }

// Stare kody poziomów 1 i 2 → osoby "c1" (dziecko) i "g1" (opiekun). Tak samo jak na iPadzie.
function sz_migrate_people(array $cfg): array {
    if (isset($cfg['people']) && is_array($cfg['people'])) return $cfg;
    $pins = (array)($cfg['pins'] ?? []);
    $lv = (array)($cfg['levels'] ?? []);
    $c1 = ['rank' => 1, 'name' => ($lv['1']['name'] ?? '') ?: 'Dziecko'];
    $g1 = ['rank' => 2, 'name' => ($lv['2']['name'] ?? '') ?: 'Opiekun'];
    if (!empty($pins['1'])) $c1['pin'] = $pins['1'];
    if (!empty($pins['2'])) $g1['pin'] = $pins['2'];
    $cfg['people'] = ['c1' => $c1, 'g1' => $g1];
    unset($pins['1'], $pins['2']);
    $cfg['pins'] = $pins;
    return $cfg;
}

// Ustawienia bez skrótów kodów – tego przeglądarka nie dostaje.
function sz_public_config($cfg): array {
    $cfg = sz_migrate_people(is_array($cfg) ? $cfg : []);
    $pins = (array)($cfg['pins'] ?? []);
    unset($cfg['pins']);
    $cfg['pinsSet'] = ['3' => !empty($pins['3']), 'mode' => !empty($pins['mode'])];
    foreach ($cfg['people'] as $pid => $p) {
        if (!is_array($p)) { unset($cfg['people'][$pid]); continue; }
        $cfg['people'][$pid]['pinSet'] = !empty($p['pin']);
        unset($cfg['people'][$pid]['pin']);
    }
    foreach ((array)($cfg['otp'] ?? []) as $oid => $o) {
        if (!is_array($o)) { unset($cfg['otp'][$oid]); continue; }
        unset($cfg['otp'][$oid]['pin']);
    }
    return $cfg;
}

// Scala kody przy zapisie z panelu admina: stare skróty zostają, newPins zmienia ("3", "mode", "p:<id osoby>"; "" = usuń).
function sz_merge_pins(array $old, array $cfg, array $newPins): array {
    $old = sz_migrate_people($old);
    $pins = (array)($old['pins'] ?? []);
    unset($pins['1'], $pins['2'], $cfg['pinsSet']);
    $people = [];
    foreach ((array)($cfg['people'] ?? []) as $pid => $p) {
        $pid = (string)$pid;
        if (!preg_match('/^[a-z0-9]{1,16}$/', $pid) || !is_array($p)) continue;
        unset($p['pinSet'], $p['pin']);
        $p['rank'] = (int)($p['rank'] ?? 1) === 2 ? 2 : 1;
        $p['name'] = sz_cut((string)($p['name'] ?? ''), 30) ?: ($p['rank'] === 2 ? 'Opiekun' : 'Dziecko');
        if (!empty($old['people'][$pid]['pin'])) $p['pin'] = $old['people'][$pid]['pin'];
        $people[$pid] = $p;
    }
    // Kody jednorazowe: hash zostaje ze starych ustawień, nowy kod przychodzi jako "o:<id>".
    $otps = [];
    foreach ((array)($cfg['otp'] ?? []) as $oid => $o) {
        $oid = (string)$oid;
        if (!preg_match('/^[a-z0-9]{1,16}$/', $oid) || !is_array($o)) continue;
        unset($o['pin']);
        $was = (array)($old['otp'][$oid] ?? []);
        if (!empty($was['pin'])) $o['pin'] = $was['pin'];
        if (!empty($was['used'])) $o['used'] = true;          // „użyty” ustawia tylko iPad
        if (isset($was['uses'])) $o['uses'] = $was['uses'];
        $o['level'] = (int)($o['level'] ?? 1) === 2 ? 2 : 1;
        $o['name'] = sz_cut((string)($o['name'] ?? ''), 30);
        $o['until'] = max(0, (int)($o['until'] ?? 0));
        $o['once'] = !empty($o['once']);
        $otps[$oid] = $o;
    }
    foreach ($newPins as $key => $pin) {
        $key = (string)$key; $pin = (string)$pin;
        if ($pin !== '' && !sz_valid_pin($pin)) throw new InvalidArgumentException('Kod musi mieć od 4 do 8 cyfr.');
        if ($key === '3' || $key === 'mode') {
            if ($pin === '') { if ($key === '3') throw new InvalidArgumentException('Kodu admina nie można usunąć.'); unset($pins[$key]); }
            else $pins[$key] = sz_pin_hash($pin);
        } elseif (strpos($key, 'p:') === 0 && isset($people[substr($key, 2)])) {
            $pid = substr($key, 2);
            if ($pin === '') unset($people[$pid]['pin']); else $people[$pid]['pin'] = sz_pin_hash($pin);
        } elseif (strpos($key, 'o:') === 0 && isset($otps[substr($key, 2)]) && $pin !== '') {
            $otps[substr($key, 2)]['pin'] = sz_pin_hash($pin);
        }
    }
    foreach ($otps as $oid => $o) {
        if (empty($o['pin']) || ($o['until'] > 0 && $o['until'] < time() - 86400)) unset($otps[$oid]);
    }
    $cfg['otp'] = $otps ?: new stdClass();
    $all = array_values(array_filter(array_merge(array_values($pins), array_map(function ($p) { return $p['pin'] ?? ''; }, array_values($people)))));
    if (count($all) !== count(array_unique($all))) throw new InvalidArgumentException('Każdy kod musi być inny.');
    $cfg['pins'] = $pins;
    $cfg['people'] = $people ?: new stdClass();
    return $cfg;
}

// ---------------------------------------------------------------- opiekun

function sz_today(): string { return date('Y-m-d'); }

function sz_level_rule(array $cfg, int $rank): array { return (array)($cfg['levels'][(string)$rank] ?? []); }

function sz_person_rule(array $cfg, string $pid, int $rank): array {
    $r = sz_level_rule($cfg, $rank);
    $p = (array)($cfg['people'][$pid] ?? []);
    foreach (['limit', 'limit1', 'limit2', 'limit3', 'limit4', 'limit5', 'limit6', 'limit7', 'limitWe', 'from', 'to', 'fromWe', 'toWe', 'maxExtend'] as $k) {
        if (isset($p[$k]) && $p[$k] !== '') $r[$k] = $p[$k];
    }
    return $r;
}

// Uprawnienia opiekuna ustawione przez admina (levels.2) i ile minut może jeszcze dziś dodać.
function sz_guardian_perms(array $cfg, $usage, string $gpid): array {
    $lv = sz_level_rule($cfg, 2);
    $max = max(0, (int)(sz_person_rule($cfg, $gpid, 2)['maxExtend'] ?? 0));
    $bonus = (array)($cfg['bonus'] ?? []);
    $usedCfg = (($bonus['day'] ?? '') === sz_today()) ? (int)($bonus['by'][$gpid] ?? 0) : 0;
    $usedPad = (is_array($usage) && ($usage['day'] ?? '') === sz_today()) ? (int)($usage['extended'][$gpid] ?? 0) : 0;
    return [
        'canExtend' => !empty($lv['canExtend']),
        'maxExtend' => $max,
        'quotaLeft' => max(0, $max - $usedCfg - $usedPad),
        'canHours' => !empty($lv['canHours']),
        'canSetHours' => !empty($lv['canSetHours']),
        'canRequest' => !isset($lv['canRequest']) || !empty($lv['canRequest']),
        'canReduce' => !isset($lv['canReduce']) || !empty($lv['canReduce']),
        'canMessage' => !isset($lv['canMessage']) || !empty($lv['canMessage']),
    ];
}

// Dane dla panelu opiekuna: tylko dzieci, aplikacje, dzisiejsze użycie i jego własne prośby.
function sz_guardian_view(array $cfg, $usage, $apps, $history, string $gpid): array {
    $cfg = sz_migrate_people($cfg);
    $children = [];
    foreach ((array)$cfg['people'] as $pid => $p) {
        if ((int)($p['rank'] ?? 1) !== 1) continue;
        $children[$pid] = array_intersect_key((array)$p, array_flip(['name', 'from', 'to', 'limit', 'limit1', 'limit2', 'limit3', 'limit4', 'limit5', 'limit6', 'limit7', 'limitWe', 'fromWe', 'toWe', 'birthday']));
    }
    $mine = [];
    foreach ((array)($cfg['requests'] ?? []) as $id => $r) {
        if (($r['by'] ?? '') === $gpid || (!empty($r['child']) && ($r['to'] ?? '') === 'guardians')) $mine[$id] = $r;
    }
    $me = (array)($cfg['people'][$gpid] ?? []);
    return [
        'ok' => true, 'role' => 'guardian',
        'me' => ['pid' => $gpid, 'name' => $me['name'] ?? 'Opiekun'],
        'perms' => sz_guardian_perms($cfg, $usage, $gpid),
        'config' => [
            'levels' => ['1' => ['name' => $cfg['levels']['1']['name'] ?? 'Dziecko'] + sz_level_rule($cfg, 1), '2' => ['name' => $cfg['levels']['2']['name'] ?? 'Opiekun']],
            'people' => $children ?: new stdClass(),
            'apps' => $cfg['apps'] ?? new stdClass(),
            'defaultLevel' => $cfg['defaultLevel'] ?? 0,
            'bonus' => $cfg['bonus'] ?? new stdClass(),
            'birthdayMinutes' => $cfg['birthdayMinutes'] ?? 30,
            'dayBlock' => $cfg['dayBlock'] ?? new stdClass(),
        ],
        'requests' => $mine ?: new stdClass(),
        'usage' => $usage ?: new stdClass(),
        'apps' => $apps ?: [],
        'history' => $history ?: new stdClass(),
    ];
}

function sz_valid_hhmm($v): bool { return $v === '' || (bool)preg_match('/^([01]?\d|2[0-3]):[0-5]\d$/', (string)$v); }

// Akcje opiekuna zmieniające ustawienia. Zwraca [nowe ustawienia, komunikat] albo rzuca wyjątek z opisem.
function sz_guardian_apply(array $cfg, $usage, string $gpid, string $action, array $req): array {
    $cfg = sz_migrate_people($cfg);
    $perms = sz_guardian_perms($cfg, $usage, $gpid);
    $gname = (string)($cfg['people'][$gpid]['name'] ?? 'Opiekun');
    if ($action === 'gaddtime') {
        if (!$perms['canExtend']) throw new InvalidArgumentException('Admin nie pozwolił Ci dodawać czasu.');
        $m = (int)($req['minutes'] ?? 0);
        if ($m <= 0) throw new InvalidArgumentException('Podaj liczbę minut.');
        if ($m > $perms['quotaLeft']) throw new InvalidArgumentException('Możesz dziś dodać jeszcze ' . $perms['quotaLeft'] . ' min.');
        $b = (array)($cfg['bonus'] ?? []);
        if (($b['day'] ?? '') !== sz_today()) $b = ['day' => sz_today()];
        if (($req['target'] ?? '') === 'app') {
            $bid = (string)($req['bid'] ?? '');
            if ($bid === '') throw new InvalidArgumentException('Brak aplikacji.');
            $b['apps'][$bid] = (int)($b['apps'][$bid] ?? 0) + $m;
            $msg = '+' . $m . ' min dla aplikacji';
        } else {
            $pid = (string)($req['pid'] ?? '');
            if ((int)($cfg['people'][$pid]['rank'] ?? 0) !== 1) throw new InvalidArgumentException('Nie ma takiego dziecka.');
            $b['people'][$pid] = (int)($b['people'][$pid] ?? 0) + $m;
            $msg = '+' . $m . ' min dla: ' . $cfg['people'][$pid]['name'];
        }
        $b['by'][$gpid] = (int)($b['by'][$gpid] ?? 0) + $m;
        $cfg['bonus'] = $b;
        return [$cfg, $msg];
    }
    if ($action === 'gmessage') {
        // Komunikat na iPadzie od opiekuna: „notice” (pasek u góry) albo „message” (cały ekran, OK po 5 s).
        if (!$perms['canMessage']) throw new InvalidArgumentException('Admin nie pozwolił Ci wysyłać wiadomości.');
        $kind = ($req['kind'] ?? '') === 'message' ? 'message' : 'notice';
        $text = trim((string)($req['text'] ?? ''));
        if ($text === '') throw new InvalidArgumentException('Wpisz treść wiadomości.');
        $cfg = sz_add_command($cfg, $kind, ['text' => sz_cut($text, 200), 'from' => (string)($cfg['people'][$gpid]['name'] ?? 'Opiekun')]);
        $soon = sz_live_on() ? 'pojawi się za chwilę.' : 'pojawi się po synchronizacji iPada.';
        return [$cfg, $kind === 'message' ? 'Wysłano na cały ekran – ' . $soon : 'Wysłano – ' . $soon];
    }
    if ($action === 'gadjust' || $action === 'gdayblock') {
        // Odejmowanie czasu (−5 min) i blokada dziecka na dziś. Nie zużywa limitu dodawania czasu.
        if (!$perms['canReduce']) throw new InvalidArgumentException('Admin nie pozwolił Ci odejmować czasu ani blokować.');
        $pid = (string)($req['pid'] ?? '');
        if ((int)($cfg['people'][$pid]['rank'] ?? 0) !== 1) throw new InvalidArgumentException('Nie ma takiego dziecka.');
        $name = $cfg['people'][$pid]['name'] ?? 'dziecko';
        if ($action === 'gadjust') {
            $m = (int)($req['minutes'] ?? 0);
            if ($m >= 0 || $m < -120) throw new InvalidArgumentException('Można odjąć od 1 do 120 minut.');
            $b = (array)($cfg['bonus'] ?? []);
            if (($b['day'] ?? '') !== sz_today()) $b = ['day' => sz_today()];
            $b['people'][$pid] = (int)($b['people'][$pid] ?? 0) + $m;
            $cfg['bonus'] = $b;
            return [$cfg, $m . ' min dla: ' . $name];
        }
        $blk = (array)($cfg['dayBlock'] ?? []);
        if (($blk['day'] ?? '') !== sz_today()) $blk = ['day' => sz_today()];
        if (!empty($req['on'])) $blk['people'][$pid] = ['by' => $cfg['people'][$gpid]['name'] ?? 'Opiekun', 'at' => time()];
        else unset($blk['people'][$pid]);
        if (empty($blk['people'])) unset($blk['people']);
        $cfg['dayBlock'] = $blk;
        return [$cfg, (!empty($req['on']) ? '⛔ Zablokowano na dziś: ' : 'Zdjęto blokadę: ') . $name];
    }
    if ($action === 'gsethours') {
        if (!$perms['canSetHours']) throw new InvalidArgumentException('Admin nie pozwolił Ci zmieniać godzin.');
        $pid = (string)($req['pid'] ?? '');
        if ((int)($cfg['people'][$pid]['rank'] ?? 0) !== 1) throw new InvalidArgumentException('Nie ma takiego dziecka.');
        $from = trim((string)($req['from'] ?? '')); $to = trim((string)($req['to'] ?? ''));
        if (!sz_valid_hhmm($from) || !sz_valid_hhmm($to)) throw new InvalidArgumentException('Godzina ma format GG:MM, np. 07:30.');
        foreach (['from' => $from, 'to' => $to] as $k => $v) { if ($v === '') unset($cfg['people'][$pid][$k]); else $cfg['people'][$pid][$k] = $v; }
        return [$cfg, 'Godziny zapisane: ' . $cfg['people'][$pid]['name']];
    }
    if ($action === 'grequest') {
        if (!$perms['canRequest']) throw new InvalidArgumentException('Admin wyłączył prośby.');
        $kind = in_array($req['kind'] ?? '', ['level', 'time', 'other'], true) ? $req['kind'] : 'other';
        $r = ['by' => $gpid, 'byName' => $gname, 'at' => time(), 'kind' => $kind, 'status' => 'new',
              'bid' => sz_cut((string)($req['bid'] ?? ''), 120), 'note' => sz_cut((string)($req['note'] ?? ''), 300)];
        if ($kind === 'level') $r['level'] = max(0, min(3, (int)($req['level'] ?? 0)));
        if ($kind === 'time') { $r['minutes'] = max(1, min(600, (int)($req['minutes'] ?? 15))); $r['pid'] = (string)($req['pid'] ?? ''); }
        $id = 'r' . bin2hex(random_bytes(4));
        $reqs = (array)($cfg['requests'] ?? []);
        // Stare, rozpatrzone prośby (ponad 30 dni) wylatują.
        foreach ($reqs as $k => $x) if (($x['status'] ?? '') !== 'new' && ($x['at'] ?? 0) < time() - 2592000) unset($reqs[$k]);
        $reqs[$id] = $r;
        $cfg['requests'] = $reqs;
        return [$cfg, 'Prośba wysłana do admina.'];
    }
    if ($action === 'gdecide') {
        // Prośba dziecka do opiekunów: spełnij (w swoim limicie dodawania czasu), odrzuć albo przekaż adminowi.
        $id = (string)($req['id'] ?? '');
        $r = $cfg['requests'][$id] ?? null;
        if (!is_array($r) || empty($r['child']) || ($r['to'] ?? '') !== 'guardians' || ($r['status'] ?? '') !== 'new') throw new InvalidArgumentException('Tej prośby nie można już zmienić.');
        $decision = (string)($req['decision'] ?? '');
        if ($decision === 'approve') {
            if (($r['kind'] ?? '') !== 'time') throw new InvalidArgumentException('O dostępie do aplikacji decyduje admin – przekaż mu prośbę.');
            if (!$perms['canExtend']) throw new InvalidArgumentException('Admin nie pozwolił Ci dodawać czasu.');
            $m = (int)($r['minutes'] ?? 0);
            if ($m > $perms['quotaLeft']) throw new InvalidArgumentException('Możesz dziś dodać jeszcze ' . $perms['quotaLeft'] . ' min.');
            $cfg = sz_apply_child_time($cfg, $r, $m);
            $b = (array)$cfg['bonus']; $b['by'][$gpid] = (int)($b['by'][$gpid] ?? 0) + $m; $cfg['bonus'] = $b;
            $cfg['requests'][$id]['status'] = 'approved';
            $msg = 'Dodano ' . $m . ' min dla: ' . ($r['byName'] ?? 'dziecka');
        } elseif ($decision === 'forward') {
            $cfg['requests'][$id]['to'] = 'admin';
            $cfg['requests'][$id]['forwardedBy'] = $gname;
            $msg = 'Przekazano adminowi.';
        } else {
            $cfg['requests'][$id]['status'] = 'rejected';
            $msg = 'Odrzucono.';
        }
        $cfg['requests'][$id]['decidedBy'] = $gname;
        $cfg['requests'][$id]['decided'] = time();
        return [$cfg, $msg];
    }
    throw new InvalidArgumentException('Nieznana akcja.');
}

// Czas dla dziecka z prośby: dziś do jego łącznego limitu i do tej aplikacji (dla tego dziecka).
function sz_apply_child_time(array $cfg, array $r, int $m): array {
    $b = (array)($cfg['bonus'] ?? []);
    if (($b['day'] ?? '') !== sz_today()) $b = ['day' => sz_today()];
    $pid = (string)($r['pid'] ?? $r['by'] ?? '');
    if ($pid !== '') $b['people'][$pid] = (int)($b['people'][$pid] ?? 0) + $m;
    if (!empty($r['bid']) && $pid !== '') { $k = $pid . '|' . $r['bid']; $b['papps'][$k] = (int)($b['papps'][$k] ?? 0) + $m; }
    $cfg['bonus'] = $b;
    return $cfg;
}

// ---------------------------------------------------------------- e-mail do admina o nowych prośbach

function sz_mail(string $to, string $subject, string $body): bool {
    if (!filter_var($to, FILTER_VALIDATE_EMAIL) || !function_exists('mail')) return false;
    $host = preg_replace('/[^a-z0-9.-]/i', '', explode(':', (string)($_SERVER['HTTP_HOST'] ?? 'localhost'))[0]) ?: 'localhost';
    $from = (string)(sz_config()['mail_from'] ?? ('noreply@' . preg_replace('/^www\./', '', $host)));
    $headers = "From: =?UTF-8?B?" . base64_encode('Strażnik') . "?= <" . $from . ">\r\n" .
               "MIME-Version: 1.0\r\nContent-Type: text/plain; charset=UTF-8\r\nContent-Transfer-Encoding: 8bit\r\n";
    return @mail($to, '=?UTF-8?B?' . base64_encode($subject) . '?=', $body, $headers);
}

// Wysyła mail o każdej nowej prośbie tylko raz (zapamiętuje wysłane w kolumnie notified).
function sz_notify_requests(PDO $db, array $dev, array $cfg) {
    $reqs = (array)($cfg['requests'] ?? []);
    if (!$reqs || empty($dev['user_id'])) return;
    $sent = sz_json_decode($dev['notified'] ?? '') ?: [];
    $new = [];
    foreach ($reqs as $id => $r) {
        if (($r['status'] ?? '') !== 'new') continue;
        $key = $id . '>' . ($r['to'] ?? 'admin'); // przekazanie adminowi to nowy mail
        if (!in_array($key, $sent, true)) $new[$key] = $r;
    }
    if (!$new) return;
    $adminEmails = sz_device_emails($db, $dev);
    $guardianEmails = [];
    foreach ((array)($cfg['people'] ?? []) as $p) {
        if ((int)($p['rank'] ?? 1) === 2 && !empty($p['email']) && filter_var($p['email'], FILTER_VALIDATE_EMAIL)) $guardianEmails[] = $p['email'];
    }
    $apps = [];
    foreach ((array)sz_json_decode($dev['apps'] ?? '') as $a) if (isset($a['bid'])) $apps[$a['bid']] = $a['name'] ?? $a['bid'];
    $levels = [0 => 'bez kodu', 1 => 'kod dziecka', 2 => 'kod opiekuna', 3 => 'kod admina'];
    $panel = (sz_https() ? 'https' : 'http') . '://' . explode(':', (string)($_SERVER['HTTP_HOST'] ?? ''))[0] . rtrim(dirname($_SERVER['SCRIPT_NAME'] ?? '/'), '/') . '/';
    foreach ($new as $key => $r) {
        $app = $apps[$r['bid'] ?? ''] ?? ($r['bid'] ?? '');
        $child = !empty($r['child']);
        if ($child) {
            $what = ($r['kind'] ?? '') === 'time' ? 'dodatkowe ' . (int)($r['minutes'] ?? 0) . ' min' . ($app ? ' na „' . $app . '”' : '') : 'dostęp do „' . $app . '”';
            $body = ($r['byName'] ?? 'Dziecko') . " prosi o " . $what . " (iPad: " . ($dev['name'] ?: $dev['code']) . ").";
        } else {
            $what = $r['kind'] === 'level' ? 'aplikacja „' . $app . '” ma wymagać: ' . ($levels[(int)($r['level'] ?? 0)] ?? '?')
                  : ($r['kind'] === 'time' ? 'dodatkowe ' . (int)($r['minutes'] ?? 0) . ' min' . ($app ? ' dla „' . $app . '”' : '') : 'inna sprawa');
            $body = "Opiekun " . ($r['byName'] ?? '') . " (iPad: " . ($dev['name'] ?: $dev['code']) . ") prosi:\n\n" . $what;
        }
        if (!empty($r['note'])) $body .= "\n\nWiadomość: " . $r['note'];
        if (!empty($r['forwardedBy'])) $body .= "\n\nPrzekazane przez: " . $r['forwardedBy'];
        if ($child) {
            $time = ($r['kind'] ?? '') === 'time';
            sz_event($db, $dev, 'request', '🙋 Prośba: ' . ($r['byName'] ?? 'Dziecko'), $body . (!empty($r['note']) ? "\n" . $r['note'] : ''), [
                'to' => ($r['to'] ?? 'admin') === 'guardians' ? 'all' : 'admins', 'req' => explode('>', $key)[0], 'minutes' => $time ? (int)($r['minutes'] ?? 0) : 0, 'url' => '?go=req&d=' . $dev['code']]);
        } else sz_event($db, $dev, 'request', '🙋 Prośba opiekuna: ' . ($r['byName'] ?? ''), $what . (!empty($r['note']) ? "\n" . $r['note'] : ''), ['to' => 'admins', 'url' => '?go=req&d=' . $dev['code']]);
        $toGuardians = ($r['to'] ?? 'admin') === 'guardians' && $guardianEmails;
        $body .= "\n\nOdpowiedz w panelu: " . $panel . ($toGuardians ? " (zaloguj się jako opiekun)." : " (zakładka Prośby).") . "\n\n— Strażnik";
        $subject = 'Strażnik: prośba od ' . ($r['byName'] ?? ($child ? 'dziecka' : 'opiekuna'));
        foreach ($toGuardians ? $guardianEmails : $adminEmails as $to) sz_mail($to, $subject, $body);
        $sent[] = $key;
    }
    $db->prepare('UPDATE sz_devices SET notified = ? WHERE id = ?')->execute([sz_json_encode(array_slice($sent, -300)), $dev['id']]);
}

function sz_cut(string $s, int $len): string {
    $s = trim($s);
    return function_exists('mb_substr') ? mb_substr($s, 0, $len, 'UTF-8') : substr($s, 0, $len);
}

// ---------- Raport tygodniowy ----------

function sz_fmt_min(int $min): string {
    if ($min < 60) return $min . ' min';
    return intdiv($min, 60) . ' h' . ($min % 60 ? ' ' . ($min % 60) . ' min' : '');
}

// Dni poprzedniego tygodnia (pn–nd) jako RRRR-MM-DD i jego oznaczenie, np. 2026-W50.
function sz_last_week(int $now = 0): array {
    $now = $now ?: time();
    $mon = strtotime('monday last week', $now);
    $days = [];
    for ($i = 0; $i < 7; $i++) $days[] = date('Y-m-d', strtotime("+$i day", $mon));
    return [date('o-\WW', $mon), $days];
}

// Treść raportu dla jednego iPada; null, gdy w tym tygodniu nie ma danych.
function sz_week_report(array $dev, array $cfg, array $history, array $days) {
    $cfg = sz_migrate_people($cfg);
    $apps = [];
    foreach ((array)sz_json_decode($dev['apps'] ?? '') as $a) if (isset($a['bid'])) $apps[$a['bid']] = $a['name'] ?? $a['bid'];
    $any = false;
    foreach ($days as $d) if (!empty($history[$d])) $any = true;
    if (!$any) return null;
    $names = ['Pn', 'Wt', 'Śr', 'Cz', 'Pt', 'So', 'Nd'];
    $out = "Raport Strażnika za tydzień " . date('j.m', strtotime($days[0])) . "–" . date('j.m.Y', strtotime($days[6])) . "\niPad: " . ($dev['name'] ?: $dev['code']) . "\n";
    foreach ((array)$cfg['people'] as $pid => $p) {
        if ((int)($p['rank'] ?? 1) !== 1) continue;
        $mins = []; $hit = 0; $extra = 0; $streak = null;
        foreach ($days as $d) {
            $e = (array)($history[$d][$pid] ?? []);
            $mins[] = (int)round(($e['used'] ?? 0) / 60);
            if (!empty($e['hit'])) $hit++;
            $extra += (int)($e['extra'] ?? 0);
            if (isset($e['streak'])) $streak = (int)$e['streak'];
        }
        $total = array_sum($mins);
        $usedDays = count(array_filter($mins));
        $out .= "\n" . ($p['name'] ?? 'Dziecko') . "\n";
        $out .= "  Razem: " . sz_fmt_min($total) . ($usedDays ? ", średnio " . sz_fmt_min((int)round($total / $usedDays)) . " w dni z iPadem" : "") . "\n";
        $max = max(1, max($mins));
        foreach ($mins as $i => $m) {
            $out .= "  " . $names[$i] . " " . str_pad(sz_fmt_min($m), 12) . str_repeat('█', (int)round($m / $max * 20)) . "\n";
        }
        $out .= "  Wyczerpany limit: " . $hit . ($hit == 1 ? " dzień" : " dni") . ", dodatkowy czas: " . sz_fmt_min($extra) . "\n";
        if ($streak !== null) $out .= "  Seria dobrych dni: " . $streak . "\n";
        $learn = ['lesson' => 0, 'exam' => 0, 'skok' => 0, 'min' => 0];
        foreach ($days as $d) foreach ($learn as $k => $v) $learn[$k] += (int)($history[$d][$pid]['learn'][$k] ?? 0);
        if (array_sum($learn)) $out .= "  Nauka w Skoku: lekcje " . $learn['lesson'] . ", egzaminy " . $learn['exam'] . ", skoki " . $learn['skok'] . " – nagrody " . sz_fmt_min($learn['min']) . "\n";
    }
    $appSum = [];
    foreach ($days as $d) foreach ((array)($history[$d]['_apps'] ?? []) as $bid => $sec) $appSum[$bid] = ($appSum[$bid] ?? 0) + (int)$sec;
    arsort($appSum);
    if ($appSum) {
        $out .= "\nNajczęściej używane aplikacje:\n";
        foreach (array_slice($appSum, 0, 5, true) as $bid => $sec) $out .= "  " . ($apps[$bid] ?? $bid) . ": " . sz_fmt_min((int)round($sec / 60)) . "\n";
    }
    $from = strtotime($days[0]); $to = strtotime($days[6] . ' 23:59:59');
    $req = ['new' => 0, 'approved' => 0, 'rejected' => 0];
    foreach ((array)($cfg['requests'] ?? []) as $r) {
        $at = (int)($r['at'] ?? 0);
        if ($at >= $from && $at <= $to && isset($req[$r['status'] ?? ''])) $req[$r['status']]++;
    }
    if (array_sum($req)) $out .= "\nProśby: " . array_sum($req) . " (zaakceptowane " . $req['approved'] . ", odrzucone " . $req['rejected'] . ", czekają " . $req['new'] . ")\n";
    return $out;
}

// Po zakończonym tygodniu wysyła raport mailem właścicielowi każdego iPada (raz na tydzień, kilka iPadów na zapytanie).
function sz_weekly_reports(PDO $db, int $now = 0) {
    list($week, $days) = sz_last_week($now);
    $st = $db->prepare('SELECT d.* FROM sz_devices d WHERE d.user_id IS NOT NULL AND (d.report_week IS NULL OR d.report_week <> ?) LIMIT 5');
    $st->execute([$week]);
    $panel = (sz_https() ? 'https' : 'http') . '://' . explode(':', (string)($_SERVER['HTTP_HOST'] ?? ''))[0] . rtrim(dirname($_SERVER['SCRIPT_NAME'] ?? '/'), '/') . '/';
    foreach ($st->fetchAll() as $dev) {
        // Najpierw oznacz – dwa równoległe zapytania nie wyślą dwóch maili.
        $mark = $db->prepare('UPDATE sz_devices SET report_week = ? WHERE id = ? AND (report_week IS NULL OR report_week <> ?)');
        $mark->execute([$week, $dev['id'], $week]);
        if (!$mark->rowCount()) continue;
        $cfg = sz_json_decode($dev['config'] ?? '');
        if (!is_array($cfg) || (isset($cfg['weeklyReport']) && !$cfg['weeklyReport'])) continue;
        $text = sz_week_report($dev, $cfg, (array)(sz_json_decode($dev['history'] ?? '') ?: []), $days);
        if ($text === null) continue;
        foreach (sz_device_emails($db, $dev) as $to) sz_mail($to, 'Strażnik: raport tygodnia (' . ($dev['name'] ?: $dev['code']) . ')', $text . "\nPanel: " . $panel . "\nRaporty wyłączysz w panelu: Ogólne → Raport tygodniowy.\n\n— Strażnik");
    }
}

// ---------- Zdalna Cydia ----------

// Polecenia z panelu (config.commands): tylko znane akcje, poprawne nazwy pakietów, najwyżej 30 ostatnich.
function sz_clean_commands(array $cfg): array {
    $ok = ['update', 'upgrade', 'upgrade_self', 'install', 'remove', 'search', 'respring', 'reboot', 'uicache', 'sound', 'message', 'notice'];
    $out = [];
    foreach ((array)($cfg['commands'] ?? []) as $cid => $c) {
        $cid = (string)$cid;
        if (!preg_match('/^[a-z0-9]{1,24}$/', $cid) || !is_array($c) || !in_array($c['action'] ?? '', $ok, true)) continue;
        $e = ['action' => $c['action'], 'at' => (int)($c['at'] ?? time()), 'by' => sz_cut((string)($c['by'] ?? 'admin'), 30)];
        if (in_array($c['action'], ['install', 'remove'], true)) {
            $pkg = strtolower(trim((string)($c['pkg'] ?? '')));
            if (!preg_match('/^[a-z0-9][a-z0-9.+-]{1,99}$/', $pkg)) continue;
            $e['pkg'] = $pkg;
        }
        if ($c['action'] === 'search') {
            $term = trim((string)($c['term'] ?? ''));
            if (!preg_match('/^[A-Za-z0-9.+ -]{2,40}$/', $term)) continue;
            $e['term'] = $term;
        }
        if ($c['action'] === 'message' || $c['action'] === 'notice') {
            $text = trim((string)($c['text'] ?? ''));
            if ($text === '') continue;
            $e['text'] = sz_cut($text, 200);
            $e['from'] = sz_cut((string)($c['from'] ?? 'Rodzic'), 30);
        }
        $out[$cid] = $e;
    }
    uasort($out, function ($a, $b) { return $a['at'] <=> $b['at']; });
    $out = array_slice($out, -30, null, true);
    $cfg['commands'] = $out ?: new stdClass();
    return $cfg;
}

// ---------- Kilka kont na jednym iPadzie (1.15) ----------

define('SZ_MAX_ACCOUNTS', 5);

// Konta z dostępem do iPada: [ [id, email, owner], ... ] – właściciel pierwszy.
function sz_device_accounts(PDO $db, array $dev): array {
    $out = [];
    if (!empty($dev['user_id'])) {
        $st = $db->prepare('SELECT id, email FROM sz_users WHERE id = ?');
        $st->execute([$dev['user_id']]);
        if ($u = $st->fetch()) $out[] = ['id' => (int)$u['id'], 'email' => $u['email'], 'owner' => true];
    }
    $st = $db->prepare('SELECT u.id, u.email FROM sz_device_users m JOIN sz_users u ON u.id = m.user_id WHERE m.device_id = ? ORDER BY m.added, m.user_id');
    $st->execute([$dev['id']]);
    foreach ($st->fetchAll() as $u) $out[] = ['id' => (int)$u['id'], 'email' => $u['email'], 'owner' => false];
    return $out;
}
function sz_device_emails(PDO $db, array $dev): array {
    return array_values(array_unique(array_filter(array_map(function ($a) { return (string)$a['email']; }, sz_device_accounts($db, $dev)))));
}

// ---------- Zdjęcia i alarmy (1.11) ----------

function sz_recent_photos(PDO $db, int $deviceId): array {
    $st = $db->prepare('SELECT id, reason, image, at FROM sz_photos WHERE device_id = ? ORDER BY id DESC LIMIT 20');
    $st->execute([$deviceId]);
    return $st->fetchAll();
}

// Mail do rodzica o nowych alarmach (zmiana zegara, serie błędnych kodów). Każdy alarm raz.
function sz_notify_alerts(PDO $db, array $dev) {
    $alerts = sz_json_decode($dev['alerts'] ?? '') ?: [];
    if (!$alerts || empty($dev['user_id'])) return;
    $sent = sz_json_decode($dev['alerts_notified'] ?? '') ?: [];
    $emails = sz_device_emails($db, $dev);
    if (!$emails) return;
    $labels = ['clock' => 'Zmiana zegara', 'codes' => 'Błędne kody'];
    $fresh = [];
    foreach ($alerts as $a) {
        $key = ($a['at'] ?? '') . '|' . ($a['kind'] ?? '');
        if (in_array($key, $sent, true)) continue;
        $sent[] = $key;
        $fresh[] = ($labels[$a['kind'] ?? ''] ?? 'Alarm') . ': ' . ($a['detail'] ?? '') . ' (' . date('j.m H:i', (int)($a['at'] ?? time())) . ')';
    }
    if (!$fresh) return;
    $body = "Strażnik wykrył próbę obejścia na iPadzie \"" . ($dev['name'] ?: $dev['code']) . "\":\n\n- " . implode("\n- ", $fresh) . "\n\n— Strażnik";
    sz_event($db, $dev, 'alarm', '🚨 Alarm: ' . ($dev['name'] ?: $dev['code']), implode("\n", $fresh), ['url' => '?go=watch&d=' . $dev['code']]);
    foreach ($emails as $email) sz_mail($email, 'Strażnik: alarm bezpieczeństwa', $body);
    $db->prepare('UPDATE sz_devices SET alerts_notified = ? WHERE id = ?')->execute([sz_json_encode(array_slice($sent, -200)), $dev['id']]);
}

// ---------- Zadania domowe (dziecko) ----------

// Lista zadań dziecka z dzisiejszym statusem (z próśb: nowa/zatwierdzona/odrzucona).
function sz_child_tasks(array $cfg, string $cpid): array {
    $tasks = [];
    $today0 = strtotime('today');
    foreach ((array)($cfg['tasks'] ?? []) as $tid => $t) {
        if (!is_array($t) || ($t['pid'] ?? '') !== $cpid || ($t['active'] ?? true) === false) continue;
        $status = '';
        foreach ((array)($cfg['requests'] ?? []) as $r) {
            if (($r['task'] ?? '') === $tid && (int)($r['at'] ?? 0) >= $today0) { $status = $r['status'] ?? 'new'; break; }
        }
        $tasks[] = ['id' => (string)$tid, 'title' => (string)($t['title'] ?? ''), 'minutes' => (int)($t['minutes'] ?? 0), 'status' => $status];
    }
    return ['ok' => true, 'name' => (string)($cfg['people'][$cpid]['name'] ?? ''), 'tasks' => $tasks];
}

// Dziecko zgłasza wykonane zadanie → prośba do admina (raz dziennie na zadanie).
function sz_child_task_done(array $cfg, string $cpid, string $tid): array {
    $t = $cfg['tasks'][$tid] ?? null;
    if (!is_array($t) || ($t['pid'] ?? '') !== $cpid || ($t['active'] ?? true) === false) throw new InvalidArgumentException('Nie ma takiego zadania.');
    $today0 = strtotime('today');
    foreach ((array)($cfg['requests'] ?? []) as $r) {
        if (($r['task'] ?? '') === $tid && (int)($r['at'] ?? 0) >= $today0) throw new InvalidArgumentException('To zadanie jest już zgłoszone na dziś.');
    }
    $id = 'k' . substr(bin2hex(random_bytes(4)), 0, 8);
    $cfg['requests'][$id] = [
        'by' => $cpid, 'byName' => (string)($cfg['people'][$cpid]['name'] ?? 'Dziecko'), 'child' => true,
        'at' => time(), 'kind' => 'time', 'minutes' => (int)($t['minutes'] ?? 0), 'pid' => $cpid,
        'note' => 'Zadanie: ' . (string)($t['title'] ?? ''), 'task' => (string)$tid, 'status' => 'new', 'to' => 'admin',
    ];
    return [$cfg, 'Zgłoszono: ' . (string)($t['title'] ?? '')];
}

// ---------- Wiadomości i czat (1.17) ----------

// Dopisuje polecenie dla iPada (np. komunikat) do config.commands.
function sz_add_command(array $cfg, string $action, array $extra): array {
    $cid = 'c' . base_convert((string)(int)(microtime(true) * 1000), 10, 36) . substr(bin2hex(random_bytes(2)), 0, 3);
    $cmds = (array)($cfg['commands'] ?? []);
    $cmds[$cid] = array_merge(['action' => $action, 'at' => time(), 'by' => (string)($extra['from'] ?? '')], $extra);
    $cfg['commands'] = $cmds;
    return sz_clean_commands($cfg);
}

function sz_chat_add(PDO $db, int $devId, string $kid, string $role, $fromPid, string $name, string $text, string $thread = 'kid', $mediaId = null): int {
    $text = trim(preg_replace('/\s+/u', ' ', $text));
    if ($text === '') throw new InvalidArgumentException('Wpisz wiadomość.');
    // Najwyżej 30 wiadomości na minutę na iPada (ochrona przed zalewaniem).
    $st = $db->prepare('SELECT COUNT(*) FROM sz_chat WHERE device_id = ? AND at > ?');
    $st->execute([$devId, time() - 60]);
    if ((int)$st->fetchColumn() >= 30) throw new InvalidArgumentException('Za dużo wiadomości. Poczekaj chwilę.');
    $db->prepare('INSERT INTO sz_chat (device_id, kid, role, from_pid, from_name, text, at, thread, media_id) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)')
       ->execute([$devId, $kid, $role, $fromPid, sz_cut($name, 60), sz_cut($text, 500), time(), $thread, $mediaId]);
    $id = (int)$db->lastInsertId();
    // Starsze niż 60 dni usuwamy.
    $db->prepare('DELETE FROM sz_chat WHERE device_id = ? AND at < ?')->execute([$devId, time() - 60 * 86400]);
    sz_media_clean($db, $devId);
    return $id;
}

require_once __DIR__ . '/lib_live.php';
