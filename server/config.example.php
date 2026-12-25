<?php
// Skopiuj ten plik jako config.php i wpisz dane bazy MySQL z panelu hostingu.
return [
    'db_host' => 'localhost',          // sam host, bez portu
    // 'db_port' => 3306,               // tylko gdy hosting podaje inny port niż 3306
    'db_name' => 'nazwa_bazy',
    'db_user' => 'uzytkownik_bazy',
    'db_pass' => 'haslo_bazy',

    // Po założeniu swojego konta zmień na false, żeby nikt obcy nie mógł się zarejestrować.
    'allow_registration' => true,

    // Agent aktualizacji (update.php): sam instaluje nowe wersje panelu z GitHuba.
    // false = aktualizacje tylko ręcznie (Konto → Aktualizacje panelu).
    'auto_update' => true,
    'update_check_hours' => 6,

    // Adres nadawcy maili z prośbami opiekunów (domyślnie noreply@twoja-domena).
    // 'mail_from' => 'noreply@multiplicatingkid.pl',

    // ---- 1.18, tylko na własnym serwerze VPS. Wszystko poniżej dopisuje deploy/install.sh – nie musisz tego wpisywać. ----
    // 'base_url' => 'https://twoja-domena.pl/guarder/',
    // 'live_url' => 'http://127.0.0.1:8091',            // usługa „na żywo”
    // 'live_secret' => 'losowy ciąg',
    // 'vapid_public' => '', 'vapid_private' => '',      // klucze powiadomień w telefonie
    // 'media_dir' => '/var/lib/guarder/media',          // zdjęcia i nagrania z czatu (poza folderem strony)
    // 'auth_log' => '/var/lib/guarder/log/logowania.log',
    // 'ntfy_server' => 'https://ntfy.sh',
    // 'telegram_token' => '',                           // zamiast tego token możesz wpisać w panelu: Powiadomienia
];
