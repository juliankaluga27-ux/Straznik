<?php
// Strażnik – webhook bota na Telegramie. Przyjmuje tylko zapytania z tajnym nagłówkiem ustawionym przy podłączaniu bota.
declare(strict_types=1);
define('SZ_API', 1);
ini_set('display_errors', '0');
ob_start();
require __DIR__ . '/lib.php';
header('Content-Type: application/json; charset=utf-8');
header('Cache-Control: no-store');

if (($_SERVER['REQUEST_METHOD'] ?? '') !== 'POST') sz_fail(405, 'Tylko POST.');
$db = sz_db();
$want = (string)sz_setting($db, 'tg_hook');
if ($want === '' || !hash_equals($want, hash('sha256', (string)($_SERVER['HTTP_X_TELEGRAM_BOT_API_SECRET_TOKEN'] ?? '')))) sz_fail(403, 'Brak dostępu.');
$u = json_decode((string)file_get_contents('php://input', false, null, 0, 100000), true);
if (!is_array($u)) sz_out(200, ['ok' => true]);

// Odpowiedź na webhook może od razu zawierać jedno polecenie dla bota.
function tg_say(string $chat, string $text) { sz_out(200, ['method' => 'sendMessage', 'chat_id' => $chat, 'text' => $text]); }

function tg_idents(PDO $db, string $chat): array {
    $st = $db->prepare('SELECT ident FROM sz_prefs WHERE tg_chat = ?');
    $st->execute([$chat]);
    return $st->fetchAll(PDO::FETCH_COLUMN);
}
// Osoba z tego czatu Telegrama, która ma teraz dostęp do iPada.
function tg_actor(PDO $db, string $chat, int $dev) {
    foreach (tg_idents($db, $chat) as $i) if ($a = sz_ident_actor($db, $i, $dev)) return $a;
    return null;
}

if (isset($u['callback_query'])) {
    $q = $u['callback_query'];
    $chat = (string)($q['message']['chat']['id'] ?? '');
    $answer = function (string $t) use ($q) { sz_out(200, ['method' => 'answerCallbackQuery', 'callback_query_id' => (string)($q['id'] ?? ''), 'text' => sz_cut($t, 190), 'show_alert' => true]); };
    if (!preg_match('/^(ok|no):(\d{1,10}):([a-z0-9]{1,20})$/i', (string)($q['data'] ?? ''), $m)) $answer('Nieznany przycisk.');
    $a = tg_actor($db, $chat, (int)$m[2]);
    if (!$a) $answer('Nie masz już dostępu do tego iPada.');
    try { $msg = sz_decide_as($db, $a, $m[3], $m[1] === 'ok'); }
    catch (InvalidArgumentException $e) { $msg = $e->getMessage(); }
    // Przyciski znikają, a w wiadomości zostaje wynik.
    sz_tg_api(sz_tg_token($db), 'editMessageText', ['chat_id' => $chat, 'message_id' => (int)($q['message']['message_id'] ?? 0), 'text' => sz_cut((string)($q['message']['text'] ?? ''), 3000) . "\n\n→ " . $msg]);
    $answer($msg);
}

$m = $u['message'] ?? null;
if (!is_array($m) || ($m['chat']['type'] ?? '') !== 'private') sz_out(200, ['ok' => true]); // grupy pomijamy
$chat = (string)$m['chat']['id'];
$text = trim((string)($m['text'] ?? ''));

if (preg_match('#^/start(?:\s+([A-Za-z0-9]{6,20}))?$#', $text, $x)) {
    if (empty($x[1])) tg_say($chat, 'Cześć! Tu Strażnik. W panelu otwórz Powiadomienia → Telegram → Połącz i przyślij mi pokazany tam kod: /start KOD');
    if (sz_limited('tgcode', $chat, 5, 900)) tg_say($chat, 'Za dużo błędnych kodów. Spróbuj za 15 minut.');
    $st = $db->prepare('SELECT ident FROM sz_prefs WHERE tg_code = ? AND tg_code_exp > ?');
    $st->execute([hash('sha256', strtoupper($x[1])), sz_now()]);
    $ident = $st->fetchColumn();
    if ($ident === false) { sz_record_fail('tgcode', $chat); tg_say($chat, 'Ten kod jest błędny albo wygasł. Wygeneruj w panelu nowy.'); }
    $db->prepare('UPDATE sz_prefs SET tg_chat = ?, tg_name = ?, tg_code = NULL, tg_code_exp = NULL WHERE ident = ?')
       ->execute([$chat, sz_cut((string)($m['from']['username'] ?? $m['from']['first_name'] ?? ''), 60), $ident]);
    tg_say($chat, '✅ Połączono ze Strażnikiem. Będę przysyłać powiadomienia. Żeby odpisać dziecku, użyj „Odpowiedz” na jego wiadomości.');
}
if ($text === '/stop') {
    $db->prepare('UPDATE sz_prefs SET tg_chat = NULL, tg_name = NULL WHERE tg_chat = ?')->execute([$chat]);
    tg_say($chat, 'Odłączono. Nie będę już nic przysyłać.');
}
if (!tg_idents($db, $chat)) tg_say($chat, 'Nie znam jeszcze tego konta. Połącz je w panelu: Powiadomienia → Telegram.');
if ($text === '') tg_say($chat, 'Na razie przekazuję tylko tekst. Zdjęcie lub nagranie wyślij w panelu.');

$st = $db->prepare('SELECT device_id, thread, kid FROM sz_tg_msgs WHERE chat = ? AND msg = ?');
$st->execute([$chat, (int)($m['reply_to_message']['message_id'] ?? 0)]);
$t = $st->fetch();
if (!$t) tg_say($chat, 'Nie wiem, komu odpisać. Przytrzymaj wiadomość dziecka i wybierz „Odpowiedz”.');
$a = tg_actor($db, $chat, (int)$t['device_id']);
if (!$a || !sz_can_message($a)) tg_say($chat, 'Nie masz już dostępu do tego czatu.');
if ($t['thread'] === 'kid' && (int)($a['cfg']['people'][$t['kid']]['rank'] ?? 0) !== 1) tg_say($chat, 'Tego dziecka nie ma już w Strażniku.');
try { sz_chat_mark_read($db, $a, $t['thread'], $t['kid']); sz_chat_send($db, $a, $t['thread'], $t['kid'], $text); }
catch (InvalidArgumentException $e) { tg_say($chat, $e->getMessage()); }
tg_say($chat, '✓ Wysłano' . ($t['thread'] === 'kid' ? ' do: ' . $a['cfg']['people'][$t['kid']]['name'] : ' do rodziców'));
