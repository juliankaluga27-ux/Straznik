Dodaj do Skoku integrację ze Strażnikiem, tweakiem kontroli rodzicielskiej na iPadzie z jailbreakiem (repo juliankaluga27-ux/Straznik, wersja 1.7.0). Strażnik daje dziecku dodatkowe minuty na iPadzie za naukę w Skoku. Po stronie Strażnika wszystko jest gotowe. Skok ma tylko zgłaszać zdarzenia i pokazywać nagrody. Zrób to jako Skok 3.6 dla wariantów Legacy ARMv7 (iOS 9) i Modern. JavaScript ma zostać w ES5, tak jak reszta ui.html.

## 1. Zdarzenia: plik `straznik-zdarzenia.json`

Zapisuj go w tym samym folderze Dokumenty co `skok-postep.json`, czyli w folderze z `saveURL()` w main.c. Przy instalacji z Cydii to `/var/mobile/Documents`, a przy instalacji z IPA kontener aplikacji. Strażnik szuka go w obu miejscach dla aplikacji z identyfikatorem `pl.skok.*`.

Format (UTF-8, zapis atomowy):

```json
{
  "format": "straznik-events-1",
  "app": "Skok",
  "version": "3.6",
  "events": [
    {
      "id": "skok-1766077200123-k3x9",
      "type": "lesson",
      "at": 1766077200123,
      "course": "en",
      "key": "1-3-2",
      "title": "Zakupy i jedzenie · Lekcja 3",
      "correct": 8,
      "total": 8,
      "perfect": true,
      "passed": true,
      "xp": 15
    }
  ]
}
```

Pola:
- `id`: unikalny, najwyżej 80 znaków, np. `"skok-" + Date.now() + "-" + losowe znaki`. Strażnik liczy każde id tylko raz.
- `type`: jedna z trzech wartości:
  - `"lesson"`: ukończona zwykła lekcja w dowolnym kursie, czyli angielski, muzyka (W rytmie od 50%), matematyka albo kurs z CSV.
  - `"exam"`: sprawdzian kończący rozdział (lekcja z `j === 4`, klasa `check`). Ustaw `passed` na `true` tylko wtedy, gdy wynik to co najmniej 80% poprawnych odpowiedzi za pierwszym razem. Strażnik nie nagradza egzaminu z `"passed": false`.
  - `"skok"`: zdany test „Przeskocz rozdział” (`finishJump()`, 8 z 10). Za niezdany test nie zapisuj zdarzenia.
- `at`: czas w milisekundach (`Date.now()`). Strażnik pomija zdarzenia starsze niż 36 godzin.
- `course` i `key`: kurs i lekcja, np. `"en"` i `id(i,j)`. Strażnik używa ich, żeby nie dawać nagrody drugi raz za tę samą lekcję tego samego dnia, chyba że admin na to pozwoli.
- `correct`, `total`, `perfect` (bez błędów za pierwszym razem), `title` i `xp` są pomocnicze. Za `perfect` admin może dać dodatkowe minuty.

Trzymaj w pliku tylko ostatnie 100 zdarzeń i dopisuj nowe na końcu. Pozostałych pól nie zmieniaj.

## 2. Zapis przez kod natywny (main.c)

- Dodaj drugi `addScriptMessageHandler:name:` o nazwie `straznik`. Gdy przyjdzie tekst, zapisz go atomowo jako `straznik-zdarzenia.json` w folderze Dokumenty (tak jak `received` zapisuje postęp).
- Listę zdarzeń trzymaj w JS, np. w `S.straznik`, albo osobno w localStorage, żeby przetrwała ponowne uruchomienie. Po każdym nowym zdarzeniu wysyłaj cały JSON pliku.
- Opcjonalnie, po zapisie wyślij powiadomienie Darwin `pl.juliankaluga.straznik/skok`, wtedy Strażnik zareaguje od razu: `notify_post` przez `dlsym(RTLD_DEFAULT, "notify_post")`. Bez tego Strażnik i tak sprawdza plik co 3 sekundy.
- W wersji w przeglądarce (bez `webkit.messageHandlers.straznik`) nic nie rób i nie pokazuj błędów.

## 3. Odpowiedź Strażnika: plik `straznik-nagrody.json`

Strażnik zapisuje go w tym samym folderze po każdej zmianie zdarzeń:

```json
{
  "format": "straznik-rewards-1",
  "updated": 1766077201000,
  "enabled": true,
  "child": "Zosia",
  "rules": { "lesson": 5, "exam": 15, "skok": 20, "perfect": 0, "repeat": false },
  "today": { "day": "2026-12-18", "earned": 25, "max": 60 },
  "results": {
    "skok-1766077200123-k3x9": { "minutes": 5, "status": "ok", "at": 1766077201000 }
  }
}
```

Wartości `status`:

| Wartość | Znaczenie | Co pokazać |
|---|---|---|
| `ok` | czas dodany | „🛡 Strażnik: +5 min” |
| `limit` | dzienny limit nagród osiągnięty | „Dzisiejsze nagrody już zebrane” |
| `repeat` | powtórka tej samej lekcji tego dnia | „Za powtórkę dziś bez nagrody” |
| `off` | admin wyłączył nagrody | nic |
| `nochild` | Strażnik nie wie, któremu dziecku dać czas | nic |
| `old` | zdarzenie za stare | nic |
| `failed` | egzamin niezdany | nic |
| `unknown` | nieznany typ zdarzenia | nic |

Jak to odczytać:
- Przy starcie natywny kod wstrzykuje zawartość pliku jako `window.STRAZNIK_NAGRODY=…;`, tak jak `SKOK_SAVED`. Gdy pliku nie ma, zmienna jest `null`, a całej integracji nie widać w interfejsie.
- Po wysłaniu zdarzenia natywny kod sprawdza plik co około 1 sekundę, najwyżej przez 8 sekund. Gdy pojawi się wynik dla tego `id`, wywołuje `window.straznikUpdate(json)` przez `evaluateJavaScript:completionHandler:`.

## 4. Interfejs Skoku

- Ekrany wyniku (`finish()`, wynik sprawdzianu, `finishJump()`): gdy `STRAZNIK_NAGRODY.enabled` jest prawdą, pokaż pod XP miejsce na wynik, najpierw „🛡 Strażnik sprawdza…”. Po `straznikUpdate` zmień je według tabeli. Gdy po 8 sekundach nie ma odpowiedzi, usuń ten napis.
- Profil, w sekcji Twój tydzień: karta „🛡 Nagrody Strażnika”: „Dziś: 25 z 60 min”, pasek postępu i zasady „Lekcja +5 min · Egzamin +15 min · Skok +20 min”. Pokazuj ją tylko wtedy, gdy plik istnieje i `enabled` jest prawdą.
- Nigdy nie wpisuj w Skoku liczby minut na stałe. Bierz ją zawsze z `rules` albo `results`, bo ustala ją admin.

## 5. Wymagania i testy

- Nie zmieniaj formatu `skok-postep.json` ani działania kopii postępu.
- Zdarzenie zapisuj dopiero po zapisaniu postępu, żeby `id` nie zginęło przy zamknięciu aplikacji.
- Zabezpiecz się przed podwójnym zgłoszeniem: jedno ukończenie to jedno zdarzenie, także po stuknięciu „Powtórz lekcję”, bo powtórka to nowe ukończenie z nowym `id`.
- Przetestuj w przeglądarce (bez integracji, bez błędów w konsoli) i z ręcznie podłożonym plikiem `straznik-nagrody.json` (statusy `ok`, `limit` i `repeat`).
- Dopisz do README sekcję „Strażnik” i dodaj wpis 3.6 w CHANGELOG.md.
