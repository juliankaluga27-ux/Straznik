<?php
// Dopisuje do config.php ustawienia usługi „na żywo” (tylko brakujące, niczego nie zmienia) i wypisuje plik live.env.
// Uruchamia go install.sh:  php -- /ścieżka/config.php klucz=wartość … < konfiguruj.php
if (PHP_SAPI !== 'cli') exit(1);
function stop(string $m) { fwrite(STDERR, $m . "\n"); exit(1); }
$file = $argv[1] ?? '';
$want = [];
foreach (array_slice($argv, 2) as $a) { list($k, $v) = explode('=', $a, 2); $want[$k] = $v; }
$dry = isset($want['--sprawdz']); unset($want['--sprawdz']);
$c = @include $file;
if (!is_array($c)) stop('config.php jest uszkodzony albo go nie ma – nic nie zmieniam.');

$add = [];
foreach ($want as $k => $v) if (!array_key_exists($k, $c)) $add[$k] = $v;
if (empty($c['live_secret'])) $add['live_secret'] = bin2hex(random_bytes(32));
if (empty($c['vapid_public']) || empty($c['vapid_private'])) {
    $key = openssl_pkey_new(['private_key_type' => OPENSSL_KEYTYPE_EC, 'curve_name' => 'prime256v1']);
    if (!$key) stop('Nie udało się utworzyć kluczy powiadomień (OpenSSL).');
    $ec = openssl_pkey_get_details($key)['ec'];
    $b64 = function (string $b) { return rtrim(strtr(base64_encode($b), '+/', '-_'), '='); };
    $pad = function (string $b) { return str_pad($b, 32, "\0", STR_PAD_LEFT); };
    $add['vapid_public'] = $b64("\x04" . $pad($ec['x']) . $pad($ec['y']));
    $add['vapid_private'] = $b64($pad($ec['d']));
}
foreach (array_keys($add) as $k) if (array_key_exists($k, $c)) stop("W config.php jest puste pole '$k'. Usuń tę linię i uruchom instalator ponownie.");
if ($dry) { echo $add ? 'Dopiszę: ' . implode(', ', array_keys($add)) . "\n" : "Nic do dopisania.\n"; exit(0); }

if ($add) {
    $src = (string)file_get_contents($file);
    $at = strrpos($src, ']');
    if ($at === false || !preg_match('/^\]\s*;\s*(\?>\s*)?$/', substr($src, $at))) stop('Nie rozpoznaję końca config.php – dopisz ustawienia ręcznie (wzór: config.example.php).');
    $before = rtrim(substr($src, 0, $at));
    $lines = "\n\n    // Usługa „na żywo” i powiadomienia – dopisane przez deploy/install.sh\n";
    foreach ($add as $k => $v) $lines .= '    ' . var_export($k, true) . ' => ' . var_export($v, true) . ",\n";
    // Przecinek po ostatnim wpisie właściciela, ale nie w środku komentarza.
    $code = ''; foreach (token_get_all($before) as $t) if (!is_array($t) || !in_array($t[0], [T_COMMENT, T_DOC_COMMENT, T_WHITESPACE], true)) $code = is_array($t) ? $t[1] : $t;
    $new = $before . ($code === ',' || $code === '[' ? '' : "\n    ,") . $lines . substr($src, $at);
    $tmp = $file . '.nowy.php';
    if (file_put_contents($tmp, $new) !== strlen($new)) stop('Brak prawa zapisu config.php.');
    $check = null; try { $check = include $tmp; } catch (Throwable $e) { /* niżej */ }
    if (!is_array($check) || array_intersect_key($check, $c) != $c || array_diff_key($add, $check)) { unlink($tmp); stop('Nowy config.php nie przeszedł sprawdzenia – zostaje stary.'); }
    chmod($tmp, fileperms($file) & 0777); @chown($tmp, fileowner($file)); @chgrp($tmp, filegroup($file));
    rename($tmp, $file);
    $c = $check;
}
$h = trim((string)($c['db_host'] ?? 'localhost')); $p = (string)($c['db_port'] ?? '');
if (preg_match('/^(.+):(\d+)$/', $h, $m)) { $h = $m[1]; if ($p === '') $p = $m[2]; }
$out = ['DB_HOST' => $h === 'localhost' ? '127.0.0.1' : $h, 'DB_PORT' => $p ?: '3306', 'DB_NAME' => $c['db_name'], 'DB_USER' => $c['db_user'], 'DB_PASS' => $c['db_pass'],
        'LIVE_SECRET' => $c['live_secret'], 'BASE_URL' => $c['base_url'] ?? '', 'VAPID_PUBLIC' => $c['vapid_public'], 'VAPID_PRIVATE' => $c['vapid_private'],
        'TELEGRAM_TOKEN' => $c['telegram_token'] ?? '', 'NTFY_SERVER' => $c['ntfy_server'] ?? 'https://ntfy.sh', 'MEDIA_DIR' => $c['media_dir'] ?? '',
        'ALARM_FILE' => dirname($c['media_dir'] ?? '/var/lib/guarder/media') . '/alarm.txt', 'TZ' => date_default_timezone_get() === 'UTC' ? 'Europe/Warsaw' : date_default_timezone_get()];
foreach ($out as $k => $v) { if (preg_match('/[\r\n]/', (string)$v)) stop("Niedozwolony znak w $k."); echo $k . '=' . $v . "\n"; }
