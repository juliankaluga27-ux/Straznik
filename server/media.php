<?php
// Strażnik – zdjęcia i nagrania z czatu. POST = wysłanie pliku, GET ?id= = pobranie. Zawsze sprawdza, kto jest zalogowany.
declare(strict_types=1);
define('SZ_API', 1);
ini_set('display_errors', '0');
ob_start();
require __DIR__ . '/lib.php';
header('X-Content-Type-Options: nosniff');
header('Referrer-Policy: no-referrer');

$db = sz_db();
$post = ($_SERVER['REQUEST_METHOD'] ?? '') === 'POST';
if ($post) {
    header('Content-Type: application/json; charset=utf-8');
    header('Cache-Control: no-store');
    if (($_SERVER['HTTP_X_REQUESTED_WITH'] ?? '') !== 'Straznik') sz_fail(403, 'Niedozwolone zapytanie.');
    $a = sz_actor($db, $_GET);
    list($thread, $kid) = sz_chat_target($a, $_GET);
    $kind = ($_GET['kind'] ?? '') === 'voice' ? 'voice' : 'photo';
    $max = $kind === 'voice' ? SZ_VOICE_MAX : SZ_PHOTO_MAX;
    if ((int)($_SERVER['CONTENT_LENGTH'] ?? 0) > $max) sz_fail(413, $kind === 'photo' ? 'Zdjęcie jest za duże (najwyżej 5 MB).' : 'Nagranie jest za długie (najwyżej 2 minuty).');
    $data = (string)file_get_contents('php://input', false, null, 0, $max + 1);
    try {
        $m = sz_media_store($db, $a, $thread, $kid, $kind, $data, (int)($_GET['secs'] ?? 0));
        try { $id = sz_chat_send($db, $a, $thread, $kid, '', $m); }
        catch (InvalidArgumentException $e) {
            @unlink(sz_media_dir() . '/' . $m['file']);
            $db->prepare('DELETE FROM sz_media WHERE id = ?')->execute([$m['id']]);
            throw $e;
        }
    } catch (InvalidArgumentException $e) { sz_fail(400, $e->getMessage()); }
    sz_out(200, ['ok' => true, 'id' => $id]);
}

$a = sz_actor($db, $_GET);
if (!sz_can_message($a)) sz_fail(403, 'Brak dostępu.');
$st = $db->prepare('SELECT * FROM sz_media WHERE id = ? AND device_id = ?');
$st->execute([(int)($_GET['id'] ?? 0), $a['d']['id']]);
$m = $st->fetch();
if (!$m || ($a['as'] === 'child' && ($m['thread'] !== 'kid' || $m['kid'] !== $a['pid']))) sz_fail(404, 'Nie ma takiego pliku.');
$path = sz_media_dir() . '/' . $m['file'];
if (sz_media_dir() === '' || !preg_match('/^[0-9a-f]{32}$/', $m['file']) || !is_file($path)) sz_fail(404, 'Plik został usunięty.');

while (ob_get_level()) ob_end_clean();
$size = (int)filesize($path); $from = 0; $to = $size - 1;
header('Content-Type: ' . $m['mime']);
header("Content-Security-Policy: default-src 'none'; sandbox");
header('Content-Disposition: inline; filename="straznik-' . (int)$m['id'] . '"');
header('Cache-Control: ' . ((int)$m['conv'] === 1 ? 'private, max-age=86400' : 'no-store'));
header('Accept-Ranges: bytes'); // iPad i iPhone odtwarzają dźwięk tylko z obsługą fragmentów
if (preg_match('/^bytes=(\d*)-(\d*)$/', (string)($_SERVER['HTTP_RANGE'] ?? ''), $r) && ($r[1] !== '' || $r[2] !== '')) {
    if ($r[1] === '') $from = max(0, $size - (int)$r[2]);
    else { $from = (int)$r[1]; if ($r[2] !== '') $to = min($to, (int)$r[2]); }
    if ($from > $to || $from >= $size) { http_response_code(416); header('Content-Range: bytes */' . $size); exit; }
    http_response_code(206);
    header('Content-Range: bytes ' . $from . '-' . $to . '/' . $size);
}
header('Content-Length: ' . ($to - $from + 1));
$f = fopen($path, 'rb');
fseek($f, $from);
$left = $to - $from + 1;
while ($left > 0 && !feof($f)) { $b = fread($f, min(65536, $left)); if ($b === false || $b === '') break; echo $b; $left -= strlen($b); }
fclose($f);
