<?php
// Strażnik – agent aktualizacji panelu Guarder.
//
// Pobiera nowe wersje panelu z repozytorium GitHub (katalog server/ w juliankaluga27-ux/Straznik):
//   1. czyta manifest.json (wersja, lista plików i ich sumy SHA-256),
//   2. pobiera pliki do katalogu tymczasowego i sprawdza każdą sumę,
//   3. sprawdza składnię plików PHP,
//   4. robi kopię zapasową obecnych plików,
//   5. podmienia pliki (atomowo, plik po pliku),
//   6. testuje działający panel; gdy test się nie uda, przywraca kopię i oznacza wersję jako złą.
//
// Nigdy nie zmienia config.php ani samego update.php (ten plik podmienia się ręcznie przy dużych zmianach).
// Działa samo (po synchronizacji iPada, najwyżej co kilka godzin) albo z panelu: Konto → Aktualizacje panelu.
// Ustawienia (opcjonalne) w config.php:
//   'auto_update'          => true,   // false = tylko ręcznie z panelu
//   'update_check_hours'   => 6,
//   'update_source'        => 'https://raw.githubusercontent.com/juliankaluga27-ux/Straznik/main/server/',

const SZA_AGENT_VERSION = '1.0.0';
const SZA_DEFAULT_SOURCE = 'https://raw.githubusercontent.com/juliankaluga27-ux/Straznik/main/server/';
const SZA_PROTECTED = ['config.php', 'update.php'];
const SZA_KEEP_BACKUPS = 3;

// ---------------------------------------------------------------- pomocnicze

function sza_dir(): string { return __DIR__; }

function sza_config(): array {
    $f = sza_dir() . '/config.php';
    if (!is_file($f)) return [];
    try { $c = include $f; } catch (Throwable $e) { return []; }
    return is_array($c) ? $c : [];
}

function sza_store(): string {
    $d = sza_dir() . '/backups';
    if (!is_dir($d)) @mkdir($d, 0700, true);
    if (!is_file($d . '/.htaccess')) {
        @file_put_contents($d . '/.htaccess', "<IfModule mod_authz_core.c>\n  Require all denied\n</IfModule>\n<IfModule !mod_authz_core.c>\n  Deny from all\n</IfModule>\n");
        @file_put_contents($d . '/index.html', '');
    }
    return $d;
}

function sza_state(): array {
    $f = sza_store() . '/state.json';
    $s = is_file($f) ? json_decode((string)@file_get_contents($f), true) : null;
    return is_array($s) ? $s : ['lastCheck' => 0, 'latest' => null, 'bad' => [], 'history' => []];
}

function sza_save_state(array $s) {
    $s['history'] = array_slice($s['history'] ?? [], -20);
    @file_put_contents(sza_store() . '/state.json', json_encode($s, JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES | JSON_PRETTY_PRINT), LOCK_EX);
}

function sza_log(array &$state, string $result, string $msg, string $from = '', string $to = '') {
    $state['history'][] = ['at' => time(), 'from' => $from, 'to' => $to, 'result' => $result, 'msg' => $msg];
}

function sza_installed(): array {
    $m = json_decode((string)@file_get_contents(sza_dir() . '/manifest.json'), true);
    return is_array($m) ? $m : ['version' => '0', 'files' => []];
}

function sza_source(): string {
    $src = (string)(sza_config()['update_source'] ?? SZA_DEFAULT_SOURCE);
    return rtrim($src, '/') . '/';
}

// GET przez cURL albo strumienie PHP. Zwraca [kod HTTP, treść].
function sza_http(string $url, string $method = 'GET', string $body = '', array $headers = [], int $timeout = 20): array {
    if (function_exists('curl_init')) {
        $ch = curl_init($url);
        curl_setopt_array($ch, [
            CURLOPT_RETURNTRANSFER => true, CURLOPT_FOLLOWLOCATION => true, CURLOPT_MAXREDIRS => 3,
            CURLOPT_TIMEOUT => $timeout, CURLOPT_CONNECTTIMEOUT => 10, CURLOPT_USERAGENT => 'Straznik-Agent/' . SZA_AGENT_VERSION,
            CURLOPT_HTTPHEADER => $headers, CURLOPT_SSL_VERIFYPEER => true,
        ]);
        if ($method === 'POST') { curl_setopt($ch, CURLOPT_POST, true); curl_setopt($ch, CURLOPT_POSTFIELDS, $body); }
        $out = curl_exec($ch);
        $code = (int)curl_getinfo($ch, CURLINFO_HTTP_CODE);
        curl_close($ch);
        return [$out === false ? 0 : $code, $out === false ? '' : (string)$out];
    }
    $ctx = stream_context_create(['http' => [
        'method' => $method, 'timeout' => $timeout, 'ignore_errors' => true, 'follow_location' => 1,
        'header' => implode("\r\n", array_merge(['User-Agent: Straznik-Agent/' . SZA_AGENT_VERSION], $headers)),
        'content' => $body,
    ]]);
    $out = @file_get_contents($url, false, $ctx);
    $code = 0;
    foreach ($http_response_header ?? [] as $h) if (preg_match('#^HTTP/\S+\s+(\d+)#', $h, $m)) $code = (int)$m[1];
    return [$out === false ? 0 : $code, $out === false ? '' : (string)$out];
}

function sza_version_newer(string $a, string $b): bool { return version_compare($a, $b, '>'); }

function sza_valid_name(string $n): bool {
    if (in_array($n, SZA_PROTECTED, true)) return false;
    if ($n === '.htaccess') return true;
    return (bool)preg_match('/^[A-Za-z0-9][A-Za-z0-9._-]{0,80}$/', $n);
}

// Pobiera i sprawdza manifest najnowszej wersji.
function sza_fetch_manifest(): array {
    list($code, $raw) = sza_http(sza_source() . 'manifest.json?t=' . time());
    if ($code !== 200) throw new RuntimeException('Nie udało się pobrać listy aktualizacji (HTTP ' . $code . ').');
    $m = json_decode($raw, true);
    if (!is_array($m) || !isset($m['version'], $m['files']) || !is_array($m['files'])) throw new RuntimeException('Lista aktualizacji ma zły format.');
    if (!preg_match('/^\d+\.\d+(\.\d+)?$/', (string)$m['version'])) throw new RuntimeException('Zły numer wersji w liście aktualizacji.');
    if (!isset($m['files']['manifest.json']) && count($m['files']) === 0) throw new RuntimeException('Lista aktualizacji jest pusta.');
    foreach ($m['files'] as $name => $sha) {
        if (!sza_valid_name((string)$name)) throw new RuntimeException('Niedozwolony plik w liście aktualizacji: ' . $name);
        if (!preg_match('/^[0-9a-f]{64}$/', (string)$sha)) throw new RuntimeException('Zła suma kontrolna pliku ' . $name);
    }
    $m['_raw'] = $raw;
    return $m;
}

function sza_rrmdir(string $d) {
    if (!is_dir($d)) return;
    foreach (scandir($d) as $f) {
        if ($f === '.' || $f === '..') continue;
        $p = $d . '/' . $f;
        is_dir($p) ? sza_rrmdir($p) : @unlink($p);
    }
    @rmdir($d);
}

// Składnia PHP sprawdzana bez uruchamiania kodu (PHP 7+: TOKEN_PARSE zgłasza błąd składni).
function sza_lint(string $code, string $name) {
    if (!defined('TOKEN_PARSE')) return;
    try { token_get_all($code, TOKEN_PARSE); }
    catch (ParseError $e) { throw new RuntimeException('Błąd składni w ' . $name . ' (linia ' . $e->getLine() . '): ' . $e->getMessage()); }
}

function sza_base_url(): string {
    $https = (!empty($_SERVER['HTTPS']) && $_SERVER['HTTPS'] !== 'off') || (($_SERVER['HTTP_X_FORWARDED_PROTO'] ?? '') === 'https');
    $host = $_SERVER['HTTP_HOST'] ?? '';
    $dir = rtrim(str_replace('\\', '/', dirname($_SERVER['SCRIPT_NAME'] ?? '/')), '/');
    return ($https ? 'https' : 'http') . '://' . $host . $dir . '/';
}

// Test działającego panelu po aktualizacji: API musi odpowiedzieć poprawnym JSON-em, strona musi się otworzyć.
function sza_selftest(): array {
    if (empty($_SERVER['HTTP_HOST'])) return [true, 'pominięto (brak adresu)'];
    $base = sza_base_url();
    list($c1, $b1) = sza_http($base . 'api.php', 'POST', '{"action":"me"}', ['Content-Type: application/json', 'X-Requested-With: Straznik'], 15);
    if ($c1 === 0) return [true, 'serwer nie pozwala sprawdzić samego siebie – sprawdzono tylko składnię'];
    $j = json_decode($b1, true);
    if (!is_array($j) || empty($j['ok'])) return [false, 'API po aktualizacji nie działa (HTTP ' . $c1 . '): ' . substr(trim(strip_tags($b1)), 0, 160)];
    list($c2, $b2) = sza_http($base . 'index.html?t=' . time(), 'GET', '', [], 15);
    if ($c2 !== 200 || stripos($b2, 'Strażnik') === false) return [false, 'Strona panelu po aktualizacji się nie otwiera (HTTP ' . $c2 . ').'];
    return [true, 'panel działa'];
}

// ---------------------------------------------------------------- aktualizacja i przywracanie

function sza_restore(string $backupDir, array $newFiles) {
    $dir = sza_dir();
    foreach ($newFiles as $name) {
        $b = $backupDir . '/' . $name;
        if (is_file($b)) { @copy($b, $dir . '/' . $name . '.sz-restore'); @rename($dir . '/' . $name . '.sz-restore', $dir . '/' . $name); }
        else @unlink($dir . '/' . $name); // plik, którego wcześniej nie było
    }
    if (function_exists('opcache_reset')) @opcache_reset();
}

function sza_update(bool $force, bool $auto): array {
    $lock = fopen(sza_store() . '/agent.lock', 'c');
    if (!$lock || !flock($lock, LOCK_EX | LOCK_NB)) return ['ok' => false, 'error' => 'Aktualizacja już trwa.'];
    @set_time_limit(180);
    $state = sza_state();
    $state['lastCheck'] = time();
    $cur = (string)(sza_installed()['version'] ?? '0');
    try {
        $m = sza_fetch_manifest();
    } catch (Throwable $e) {
        sza_save_state($state);
        return ['ok' => false, 'error' => $e->getMessage()];
    }
    $new = (string)$m['version'];
    $state['latest'] = ['version' => $new, 'changes' => array_slice((array)($m['changes'] ?? []), 0, 30), 'date' => (string)($m['date'] ?? '')];
    if (!$force && !sza_version_newer($new, $cur)) { sza_save_state($state); return ['ok' => true, 'updated' => false, 'version' => $cur, 'msg' => 'Panel jest aktualny.']; }
    if ($auto && in_array($new, $state['bad'] ?? [], true)) { sza_save_state($state); return ['ok' => true, 'updated' => false, 'msg' => 'Wersja ' . $new . ' wcześniej nie zadziałała – czeka na poprawkę.']; }
    if (!empty($m['minPhp']) && version_compare(PHP_VERSION, (string)$m['minPhp'], '<')) {
        sza_log($state, 'skipped', 'Wymaga PHP ' . $m['minPhp'], $cur, $new); sza_save_state($state);
        return ['ok' => false, 'error' => 'Nowa wersja wymaga PHP ' . $m['minPhp'] . ' (jest ' . PHP_VERSION . ').'];
    }

    $store = sza_store();
    $stage = $store . '/staging-' . $new . '-' . time();
    @mkdir($stage, 0700, true);
    $dir = sza_dir();
    try {
        // 1–3. pobranie, sumy kontrolne, składnia
        foreach ($m['files'] as $name => $sha) {
            if ($name === 'manifest.json') continue;
            list($code, $data) = sza_http(sza_source() . rawurlencode($name) . '?v=' . rawurlencode($new), 'GET', '', [], 30);
            if ($code !== 200) throw new RuntimeException('Nie udało się pobrać ' . $name . ' (HTTP ' . $code . ').');
            if (!hash_equals($sha, hash('sha256', $data))) throw new RuntimeException('Suma kontrolna ' . $name . ' się nie zgadza – plik mógł zostać zmieniony po drodze. Przerwano.');
            if (substr($name, -4) === '.php') sza_lint($data, $name);
            if (file_put_contents($stage . '/' . $name, $data) === false) throw new RuntimeException('Brak miejsca lub uprawnień do zapisu na serwerze.');
        }
        file_put_contents($stage . '/manifest.json', $m['_raw']);
        $names = array_keys($m['files']);
        if (!in_array('manifest.json', $names, true)) $names[] = 'manifest.json';

        // 4. kopia zapasowa
        $backup = $store . '/backup-' . sprintf('%.4f', microtime(true)) . '-' . $cur;
        @mkdir($backup, 0700, true);
        foreach ($names as $name) if (is_file($dir . '/' . $name)) {
            if (!@copy($dir . '/' . $name, $backup . '/' . $name)) throw new RuntimeException('Nie udało się zrobić kopii ' . $name . '.');
        }
        file_put_contents($backup . '/.files.json', json_encode(['files' => $names, 'version' => $cur, 'at' => microtime(true)]));

        // 5. podmiana
        foreach ($names as $name) {
            $tmp = $dir . '/' . $name . '.sz-new';
            if (!@copy($stage . '/' . $name, $tmp) || !@rename($tmp, $dir . '/' . $name)) {
                sza_restore($backup, $names);
                sza_rrmdir($backup);
                throw new RuntimeException('Nie udało się podmienić ' . $name . ' – przywrócono poprzednią wersję. Sprawdź uprawnienia zapisu folderu.');
            }
        }
        if (function_exists('opcache_reset')) @opcache_reset();

        // 6. test i ewentualne wycofanie
        list($ok, $msg) = sza_selftest();
        if (!$ok) {
            sza_restore($backup, $names);
            sza_rrmdir($backup); // obecna wersja = kopia, więc kopia niepotrzebna
            $state['bad'][] = $new;
            $state['bad'] = array_values(array_unique($state['bad']));
            sza_log($state, 'rolled_back', $msg, $cur, $new);
            sza_save_state($state);
            sza_rrmdir($stage);
            return ['ok' => false, 'error' => 'Wersja ' . $new . ' nie przeszła testu i została wycofana: ' . $msg];
        }
        $state['bad'] = array_values(array_diff($state['bad'] ?? [], [$new]));
        sza_log($state, 'updated', $msg . ($auto ? ' (automatycznie)' : ''), $cur, $new);
        sza_save_state($state);
        sza_rrmdir($stage);
        // stare kopie
        $all = sza_backups(); // od najnowszej
        foreach (array_slice($all, SZA_KEEP_BACKUPS) as $old) sza_rrmdir($old);
        return ['ok' => true, 'updated' => true, 'version' => $new, 'from' => $cur, 'msg' => 'Zaktualizowano panel do wersji ' . $new . '.'];
    } catch (Throwable $e) {
        sza_rrmdir($stage);
        sza_log($state, 'failed', $e->getMessage(), $cur, $new);
        sza_save_state($state);
        return ['ok' => false, 'error' => $e->getMessage()];
    }
}

// Kopie zapasowe od najnowszej (nazwa zaczyna się od znacznika czasu z ułamkiem sekundy).
function sza_backups(): array {
    $all = glob(sza_store() . '/backup-*', GLOB_ONLYDIR) ?: [];
    usort($all, function ($a, $b) {
        $ta = (float)explode('-', basename($a))[1]; $tb = (float)explode('-', basename($b))[1];
        return $tb <=> $ta;
    });
    return $all;
}

function sza_rollback(): array {
    $all = sza_backups();
    if (!$all) return ['ok' => false, 'error' => 'Nie ma kopii zapasowej do przywrócenia.'];
    $latest = $all[0];
    $info = json_decode((string)@file_get_contents($latest . '/.files.json'), true);
    $names = $info['files'] ?? null;
    if (!is_array($names)) return ['ok' => false, 'error' => 'Kopia zapasowa jest niepełna.'];
    $state = sza_state();
    $cur = (string)(sza_installed()['version'] ?? '0');
    sza_restore($latest, $names);
    $restored = (string)(sza_installed()['version'] ?? '0');
    $state['bad'][] = $cur; // nie instaluj jej znowu automatycznie
    $state['bad'] = array_values(array_unique($state['bad']));
    sza_log($state, 'rollback', '', $cur, $restored);
    sza_save_state($state);
    sza_rrmdir($latest);
    return ['ok' => true, 'version' => $restored, 'msg' => 'Przywrócono wersję ' . $restored . '.'];
}

// ---------------------------------------------------------------- tryb automatyczny (wywoływany przez api.php po odpowiedzi)

if (defined('SZ_AGENT_AUTO')) {
    $cfg = sza_config();
    if (($cfg['auto_update'] ?? true) !== false) {
        $hours = max(1, (int)($cfg['update_check_hours'] ?? 6));
        $st = sza_state();
        if (time() - (int)($st['lastCheck'] ?? 0) >= $hours * 3600) {
            if (function_exists('fastcgi_finish_request')) @fastcgi_finish_request();
            ignore_user_abort(true);
            try { sza_update(false, true); } catch (Throwable $e) { /* nic – spróbuje następnym razem */ }
        }
    }
    return;
}

// ---------------------------------------------------------------- tryb z panelu (JSON, tylko zalogowany admin)

header('Content-Type: application/json; charset=utf-8');
header('Cache-Control: no-store');
header('X-Content-Type-Options: nosniff');
ini_set('display_errors', '0');

function sza_out(int $code, array $d) { http_response_code($code); echo json_encode($d, JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES); exit; }

if (($_SERVER['REQUEST_METHOD'] ?? '') !== 'POST' || ($_SERVER['HTTP_X_REQUESTED_WITH'] ?? '') !== 'Straznik') sza_out(403, ['ok' => false, 'error' => 'Niedozwolone zapytanie.']);
$req = json_decode((string)file_get_contents('php://input', false, null, 0, 10000), true);
if (!is_array($req)) sza_out(400, ['ok' => false, 'error' => 'Niepoprawny JSON.']);

// Własne sprawdzenie sesji (niezależne od lib.php, żeby agent działał nawet przy zepsutej wersji panelu).
$cfg = sza_config();
try {
    $h = trim((string)($cfg['db_host'] ?? 'localhost')); $pt = (string)($cfg['db_port'] ?? '');
    if (preg_match('/^(.+):(\d+)$/', $h, $mm)) { $h = $mm[1]; if ($pt === '') $pt = $mm[2]; }
    $pdo = new PDO('mysql:host=' . $h . ($pt !== '' ? ';port=' . (int)$pt : '') . ';dbname=' . ($cfg['db_name'] ?? '') . ';charset=utf8mb4', $cfg['db_user'] ?? '', $cfg['db_pass'] ?? '',
                   [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION]);
    $tok = (string)($_COOKIE['sz_session'] ?? '');
    $st = $pdo->prepare('SELECT user_id FROM sz_sessions WHERE token_hash = ? AND expires_at > ?');
    $st->execute([hash('sha256', $tok), time()]);
    if (!preg_match('/^[0-9a-f]{64}$/', $tok) || !$st->fetchColumn()) sza_out(401, ['ok' => false, 'error' => 'Zaloguj się.']);
} catch (Throwable $e) {
    sza_out(500, ['ok' => false, 'error' => 'Agent nie może połączyć się z bazą. Sprawdź config.php.']);
}

$action = (string)($req['action'] ?? 'status');
if ($action === 'check') {
    try {
        $m = sza_fetch_manifest();
        $s = sza_state();
        $s['lastCheck'] = time();
        $s['latest'] = ['version' => (string)$m['version'], 'changes' => array_slice((array)($m['changes'] ?? []), 0, 30), 'date' => (string)($m['date'] ?? '')];
        sza_save_state($s);
    } catch (Throwable $e) {
        sza_out(200, ['ok' => false, 'error' => $e->getMessage()]);
    }
} elseif ($action === 'update') {
    $r = sza_update(!empty($req['force']), false);
    sza_out(200, $r);
} elseif ($action === 'rollback') {
    sza_out(200, sza_rollback());
}

// status
$s = sza_state();
$inst = sza_installed();
$latest = $s['latest'] ?? null;
sza_out(200, [
    'ok' => true,
    'agent' => SZA_AGENT_VERSION,
    'installed' => (string)($inst['version'] ?? '0'),
    'latest' => $latest,
    'available' => $latest && sza_version_newer((string)$latest['version'], (string)($inst['version'] ?? '0')),
    'auto' => ($cfg['auto_update'] ?? true) !== false,
    'hours' => max(1, (int)($cfg['update_check_hours'] ?? 6)),
    'lastCheck' => (int)($s['lastCheck'] ?? 0),
    'bad' => $s['bad'] ?? [],
    'history' => array_reverse(array_slice($s['history'] ?? [], -10)),
    'backups' => count(sza_backups()),
    'php' => PHP_VERSION,
]);
