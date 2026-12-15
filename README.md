# Strażnik – kontrola rodzicielska (iOS 9, ARMv7, rootful)

Instalacja: w Cydii dodaj źródło `https://juliankaluga27-ux.github.io/cydia-repo/rootful/` i wyszukaj „Strażnik”. Pliki DEB są w zakładce Releases tego repozytorium.

Tweak blokuje wybrane aplikacje kodem. Są trzy poziomy uprawnień. Tweak pilnuje też limitów czasu i dozwolonych godzin.

## Poziomy

| Poziom | Domyślna nazwa | Co może |
| --- | --- | --- |
| 1 | Dziecko | To, na co pozwoli admin |
| 2 | Opiekun | To, na co pozwoli admin (domyślnie może dodać do 30 min dziennie) |
| 3 | Admin | Wszystko: jedyny dostęp do ustawień Strażnika, brak limitów, dowolne dodawanie czasu |

Kod wyższego poziomu otwiera też aplikacje niższych poziomów.

## Pierwsze uruchomienie

1. Zainstaluj pakiet w Cydii i zrób respring.
2. Otwórz Ustawienia → Strażnik i ustaw kod admina (4–8 cyfr).
   Od tej chwili aplikacje Ustawienia i Cydia wymagają kodu admina.
3. W „Kody dostępu” ustaw kody poziomów 1 i 2.
4. W „Poziomy uprawnień” ustal dla każdego poziomu:
   - nazwę,
   - łączny limit dzienny, także osobny na każdy dzień tygodnia,
   - dozwolone godziny,
   - czy może dodawać czas i ile minut dziennie najwyżej,
   - czy może odblokować aplikację poza godzinami.
5. W „Reguły aplikacji” wybierz dla każdej aplikacji:
   - wymagany kod,
   - limit dzienny i limity na dni tygodnia,
   - godziny,
   - blokadę usuwania,
   - kto może dodać czas,
   - czy czas aplikacji wlicza się do limitu poziomu.
6. „Dzisiaj” pokazuje dzisiejsze użycie. Admin może tam dodać czas poziomowi albo aplikacji.

## Jak to działa na iPadzie

- Po stuknięciu chronionej aplikacji pojawia się klawiatura z kodem.
- Gdy skończy się czas albo dozwolone godziny, aplikację zakrywa ekran „Zablokowane”. Masz wtedy dwa przyciski:
  - „Wyjdź”,
  - „Dodaj czas”. Ktoś z uprawnieniem wpisuje swój kod i wybiera minuty, najwyżej tyle, ile pozwolił admin. Admin może też wybrać „Bez limitu”.
- Odblokowanie zostaje ważne przez ustawioną liczbę minut po wyjściu z aplikacji. Zablokowanie ekranu zawsze je kasuje.
- Po 5 błędnych kodach klawiatura blokuje się na minutę.

## Tryb dziecka i tryb admina (od 1.2.0)

Domyślnie iPad jest w trybie dziecka. Aplikacje „Bez kodu” otwierają się same, a ich czas liczy się do łącznego limitu poziomu 1. Aplikacja z wyłączonym „Liczy się do limitu poziomu” działa także po wyczerpaniu tego limitu.

Tryb admina włączysz osobnym kodem trybu admina. Gdy go nie ustawisz, działa kod poziomu 3. Kod można wpisać w trzech miejscach:

- po przytrzymaniu ikony dowolnej aplikacji,
- po wpisaniu „kod” albo „code” w wyszukiwarce Spotlight,
- w każdym zwykłym polu kodu.

W trybie admina:

- wszystko jest odblokowane,
- można przestawiać i usuwać aplikacje,
- czas się nie liczy.

U góry ekranu widać wtedy czerwony przycisk ADMIN. Stuknięcie go kończy tryb admina. Zablokowanie ekranu też go kończy, ale tę opcję można wyłączyć.

W trybie dziecka przytrzymanie ikony pokazuje pole kodu zamiast trybu edycji. Kod poziomu otwiera wtedy tę aplikację.

## Zdalny panel

Pliki serwera są w katalogu `server/`: PHP, MySQL i konta użytkowników. Instrukcja jest w `server/INSTRUKCJA.txt`.

Jak zacząć:

1. Na iPadzie otwórz Ustawienia → Strażnik i włącz „Zdalny panel”.
2. W panelu w przeglądarce dodaj iPada kodem urządzenia i kodem admina.

W zakładce „Szybko” możesz:

- przyciskami wybrać, jaki kod jest potrzebny do każdej aplikacji,
- ustawić dzienny limit,
- dodać czas na dziś,
- wyłączyć liczenie czasu aplikacji do limitu,
- zmienić nazwy poziomów.

iPad synchronizuje się z serwerem co minutę, gdy ekran jest odblokowany, i co 10 minut, gdy jest zablokowany. Każda synchronizacja to jedno krótkie zapytanie, więc wpływ na baterię jest niewielki.

## Gdy zapomnisz kodu admina

1. Uruchom tryb bezpieczny Substrate.
2. Odinstaluj pakiet albo usuń plik `/var/mobile/Library/Preferences/pl.juliankaluga.straznik.plist`.

## Ograniczenia

- Tweak nie zablokuje pojedynczych funkcji wewnątrz innych aplikacji, np. zakupów w grze. Blokuje całe aplikacje.
- Siri nie otwiera pola kodu. Na iOS 9 nie da się tego pewnie podpiąć, dlatego jest Spotlight.
- Ktoś, kto zna tryb bezpieczny Substrate albo ma dostęp przez SSH, może obejść blokadę.

## Budowanie

Projekt używa Theos i SDK iPhoneOS10.3 z celem armv7 i wdrożeniem 8.0.
Plik `libobjc.A.tbd` w SDK 10.3 trzeba uzupełnić o symbole `*_stret` dla armv7.

```
make package FINALPACKAGE=1 THEOS_PLATFORM_DEB_COMPRESSION_TYPE=gzip
```
