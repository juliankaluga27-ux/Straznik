<?php
// Strażnik – sprawdzenie serwera. Otwórz https://multiplicatingkid.pl/guarder/check.php w przeglądarce.
// Celowo napisane tak, żeby działało nawet na bardzo starym PHP (żeby pokazać, że PHP jest za stary).
// Po uruchomieniu panelu możesz ten plik usunąć.
header('Content-Type: text/html; charset=utf-8');
header('Cache-Control: no-store');
ini_set('display_errors', '0');

$rows = array();
function row(&$rows, $ok, $name, $info) { $rows[] = array($ok, $name, $info); }

$v = PHP_VERSION;
row($rows, version_compare($v, '7.0.0', '>='), 'Wersja PHP', $v . (version_compare($v, '7.0.0', '>=') ? '' : ' – za stara. W panelu hostingu ustaw PHP 7.4 lub 8.x dla tej domeny.'));
row($rows, extension_loaded('pdo_mysql'), 'Rozszerzenie PDO MySQL', extension_loaded('pdo_mysql') ? 'jest' : 'brak – włącz „pdo_mysql” w ustawieniach PHP na hostingu.');
row($rows, extension_loaded('json'), 'Rozszerzenie JSON', extension_loaded('json') ? 'jest' : 'brak');
row($rows, function_exists('random_bytes') || function_exists('openssl_random_pseudo_bytes'), 'Generator losowy', function_exists('random_bytes') ? 'jest' : 'brak random_bytes');
row($rows, function_exists('password_hash'), 'Hasła (password_hash)', function_exists('password_hash') ? 'jest' : 'brak – PHP za stary');

$files = array('index.html', 'api.php', 'lib.php', 'config.php');
foreach ($files as $f) {
    $ok = is_file(dirname(__FILE__) . '/' . $f);
    row($rows, $ok, 'Plik ' . $f, $ok ? 'jest' : ($f === 'config.php' ? 'brak – skopiuj config.example.php jako config.php i wpisz dane bazy.' : 'brak – wgraj go do tego samego folderu.'));
}

$dbOk = false; $dbInfo = 'pominięto (brak config.php lub PDO)';
if (is_file(dirname(__FILE__) . '/config.php') && extension_loaded('pdo_mysql')) {
    $c = null; $cfgErr = '';
    try { $c = include dirname(__FILE__) . '/config.php'; }
    catch (ParseError $e) { $cfgErr = 'linia ' . $e->getLine() . ': ' . $e->getMessage(); }
    if ($cfgErr !== '') {
        $dbInfo = 'błąd w config.php (' . htmlspecialchars($cfgErr) . '). Najczęściej brakuje linii „return [” albo apostrofy są krzywe (‘ ’ zamiast \'). Wklej ponownie wzór z config.example.php i wpisz swoje dane.';
    } elseif (!is_array($c)) {
        $dbInfo = 'config.php nie zwraca ustawień – sprawdź, czy zaczyna się od <?php i zawiera "return [ ... ];"';
    } else {
        try {
            $h = trim((string)$c['db_host']); $pt = isset($c['db_port']) ? (string)$c['db_port'] : '';
            if (preg_match('/^(.+):(\d+)$/', $h, $mm)) { $h = $mm[1]; if ($pt === '') $pt = $mm[2]; }
            $pdo = new PDO('mysql:host=' . $h . ($pt !== '' ? ';port=' . (int)$pt : '') . ';dbname=' . $c['db_name'] . ';charset=utf8mb4', $c['db_user'], $c['db_pass'],
                           array(PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION));
            $ver = $pdo->query('SELECT VERSION()')->fetchColumn();
            $dbOk = true;
            $dbInfo = 'połączono (MySQL ' . htmlspecialchars($ver) . ')';
            try {
                $n = $pdo->query('SELECT COUNT(*) FROM sz_users')->fetchColumn();
                $dbInfo .= ', kont w bazie: ' . (int)$n;
            } catch (Exception $e) {
                $dbInfo .= ', tabele utworzą się przy pierwszym logowaniu';
            }
        } catch (Exception $e) {
            $msg = $e->getMessage();
            if (stripos($msg, 'Access denied') !== false) $hint = 'zły użytkownik lub hasło bazy w config.php';
            elseif (stripos($msg, 'Unknown database') !== false) $hint = 'zła nazwa bazy w config.php';
            elseif (stripos($msg, 'getaddrinfo') !== false || stripos($msg, 'connect') !== false) $hint = 'nie można połączyć się z serwerem bazy – sprawdź host (często „localhost”) i port (zwykle 3306, wpisz go jako \'db_port\' => 3306 tylko gdy hosting podaje inny)';
            else $hint = 'sprawdź dane w config.php';
            $dbInfo = 'błąd: ' . $hint . ' (' . htmlspecialchars($msg) . ')';
        }
    }
}
row($rows, $dbOk, 'Baza danych MySQL', $dbInfo);

// Dodatki 1.18 – nieobowiązkowe, dlatego zawsze zielone.
$cc = isset($c) && is_array($c) ? $c : array();
$md = isset($cc['media_dir']) ? (string)$cc['media_dir'] : '';
row($rows, true, 'Usługa na żywo i powiadomienia (nieobowiązkowe)', empty($cc['live_url']) ? 'wyłączona – panel działa przez odpytywanie. Włączysz ją na VPS (INSTRUKCJA.txt).' : 'włączona w config.php');
row($rows, true, 'Zdjęcia i nagrania na czacie (nieobowiązkowe)', $md === '' ? 'wyłączone' : (is_dir($md) && is_writable($md) ? 'działają' : 'folder nie istnieje albo brak prawa zapisu'));

$https = (!empty($_SERVER['HTTPS']) && $_SERVER['HTTPS'] !== 'off') || (isset($_SERVER['HTTP_X_FORWARDED_PROTO']) && $_SERVER['HTTP_X_FORWARDED_PROTO'] === 'https');
row($rows, $https, 'HTTPS', $https ? 'tak' : 'nie – otwórz stronę przez https://');

$all = true; foreach ($rows as $r) { if (!$r[0]) $all = false; }
?><!DOCTYPE html>
<html lang="pl"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><meta name="robots" content="noindex">
<title>Strażnik – sprawdzenie serwera</title>
<style>body{font:16px/1.45 -apple-system,Segoe UI,Roboto,sans-serif;margin:0;background:#f3f5f4;color:#1d2421}
main{max-width:700px;margin:0 auto;padding:16px}h1{font-size:20px}.r{background:#fff;border:1px solid #dde3e0;border-radius:10px;padding:10px 14px;margin:8px 0}
.ok{color:#26785a;font-weight:600}.bad{color:#b4382c;font-weight:600}.s{font-size:14px;color:#66706b}</style></head>
<body><main><h1>Strażnik – sprawdzenie serwera</h1>
<p class="<?php echo $all ? 'ok' : 'bad'; ?>"><?php echo $all ? 'Wszystko w porządku. Panel powinien działać.' : 'Coś trzeba poprawić – zobacz czerwone pozycje.'; ?></p>
<?php foreach ($rows as $r) { ?>
<div class="r"><span class="<?php echo $r[0] ? 'ok' : 'bad'; ?>"><?php echo $r[0] ? '✓' : '✗'; ?></span> <b><?php echo htmlspecialchars($r[1]); ?></b><div class="s"><?php echo $r[2]; ?></div></div>
<?php } ?>
<p class="s">Ten plik niczego nie zmienia. Gdy panel zadziała, możesz go usunąć z serwera.</p>
</main></body></html>
