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

## Osoby, opiekunowie i prośby (od 1.4.0)

**Osoby.** Admin dodaje dowolnie wielu opiekunów i dzieci w zakładce Osoby. Każda osoba ma własny kod i osobno liczony czas. Dziecko może mieć też własne godziny, własny limit i datę urodzin. Dawne kody poziomów 1 i 2 zamieniają się same w osoby „Dziecko” i „Opiekun”.

**Opiekun** loguje się swoim kodem w aplikacji Strażnik na iPadzie albo w panelu w sieci (kod urządzenia + kod opiekuna). Widzi dzieci i aplikacje i może tylko to, na co pozwoli admin w zakładce Uprawnienia:

- dodawać czas, najwyżej tyle minut dziennie, ile ustawi admin,
- ustawiać dozwolone godziny dzieci (duże pola wyboru godziny),
- wysyłać prośby do admina, np. „YouTube ma wymagać kodu opiekuna” albo „+30 min”.

**Prośby.** Admin dostaje prośbę mailem i akceptuje ją albo odrzuca w zakładce Prośby. Akceptacja od razu stosuje zmianę.

**Synchronizacja.** To, co ile minut iPad pobiera zmiany z panelu (1–60), ustawisz w zakładce Ogólne.

## Prośby dziecka (od 1.5.0)

Na ekranie „Zablokowane” dziecko ma przycisk **🙋 Poproś** i wybiera, ile minut chce. Gdy wpisze swój kod do aplikacji, która wymaga wyższego poziomu, może stuknąć **🙋 Poproś o dostęp**.

- Prośba o czas idzie do opiekunów, jeśli jacyś są, a w innym przypadku do admina. Prośba o dostęp zawsze idzie do admina.
- Mail dostaje opiekun, który ma wpisany e-mail w zakładce Osoby. Gdy żaden opiekun nie ma e-maila, mail idzie do admina.
- Opiekun w swoim panelu może dać czas (w swoim dziennym limicie), odrzucić prośbę albo przekazać ją adminowi. Admin widzi wszystkie prośby dzieci w zakładce Prośby.
- Ta sama prośba o tę samą aplikację może iść najwyżej raz na 10 minut. Prośby dziecka wyłączysz w zakładce Ogólne.

## Aplikacja Strażnik Panel na telefon (AltStore, KSign)

Panel admina i opiekuna jako aplikacja na iPhone'a lub iPada z iOS 14 i nowszym.

1. W AltStore, SideStore, KSign albo Feather dodaj źródło `https://juliankaluga27-ux.github.io/cydia-repo/altstore.json`.
2. Zainstaluj **Strażnik Panel**. Plik IPA jest niepodpisany, więc AltStore albo KSign podpisze go Twoim certyfikatem.
3. Aplikacja otwiera `https://multiplicatingkid.pl/guarder/`. Logujesz się jako admin albo opiekun i aplikacja pamięta logowanie.

Inny adres serwera ustawisz na ekranie błędu albo przytrzymując ekran trzema palcami. Pociągnięcie w dół odświeża panel. Sam panel w aplikacji jest zawsze taki jak w sieci, więc nową wersję aplikacji instalujesz tylko dla nowych funkcji telefonu.

Od 1.18.0 aplikacja wysyła zdjęcia i nagrania na czacie i pokazuje powiadomienia (panel → Powiadomienia → Włącz). Gdy jest otwarta, pyta serwer co 30 s, a zamknięta wtedy, gdy pozwoli jej iOS, zwykle co kilkanaście minut do kilku godzin. Powiadomienia od razu wymagałyby płatnego konta twórcy Apple, dlatego do pilnych spraw zostaje Telegram albo ntfy.

## Na żywo i powiadomienia (od 1.18.0)

Te funkcje działają na własnym serwerze VPS z usługą „na żywo” (folder `live/`). Bez niej panel działa jak w 1.17: czat odświeża się co kilka sekund, a iPad pobiera zmiany przy synchronizacji. Instalacja krok po kroku jest w `server/INSTRUKCJA.txt`, w rozdziale „VPS: instalacja i powiadomienia”.

- **Czat od razu**, z „pisze…”, ✓ (wysłane) i ✓✓ (przeczytane). ✓✓ pojawia się, gdy przeczyta ktokolwiek z drugiej strony.
- **Rodzice:** osobny wątek admina i opiekunów. Dziecko go nie widzi.
- **Zdjęcia i nagrania:** zdjęcia do 5 MB, nagrania do 2 minut. Na starym iPadzie nagrania da się odtworzyć, ale nie nagrać. Aplikacja Strażnik Panel robi jedno i drugie od wersji 1.18.0.
- **Polecenia w kilka sekund.** iPad czeka na jednym długim zapytaniu, tylko przez Wi-Fi. Przy słabej baterii wraca do zwykłej synchronizacji.
- **Karta „Na żywo”** w panelu admina: otwarta aplikacja, pozostały czas, bateria i Wi-Fi. iPad wysyła to tylko wtedy, gdy ktoś ma panel otwarty.
- **Powiadomienia** w telefonie, na Telegramie i przez ntfy: wiadomość, prośba dziecka, próba obejścia, błędne kody, iPad zniknął. Każdy wybiera swoje.
- **Alarm, gdy iPad zniknie** (domyślnie po 2 godzinach, w nocy cisza), i drugi, gdy wróci.
- **Kopia bazy i plików co noc** (14 dni), ochrona logowania i pilnowanie usług: skrypty w `deploy/`.

## Wiadomości do dziecka i czat (od 1.17.0)

Admin (zakładka **Wiadomości**) i opiekun (karta „💬 Wiadomości do dziecka” w swoim panelu) mogą wysłać na iPada komunikat:
- **📢 Tylko pokaż** – pasek u góry ekranu na 10 sekund, czytany na głos; nie przerywa zabawy.
- **🖥 Na cały ekran** – duży napis zasłania iPada; przycisk OK da się kliknąć dopiero po 5 sekundach.

Komunikat dociera przy najbliższej synchronizacji iPada.

**Czat**: dziecko loguje się w panelu swoim kodem i ma okno „Czat z rodzicami”; admin i opiekun piszą w tym samym wątku. W otwartym czacie wiadomości pojawiają się w kilka sekund. Na iPadzie nowa wiadomość od rodzica wyskakuje jako pasek, a gdy trwa rozmowa, iPad przez 15 minut synchronizuje się co minutę. Opiekunowi wiadomości i czat wyłączysz w Uprawnieniach.

## Wi-Fi i Bluetooth bez kodu (od 1.16.0)

Gdy aplikacja **Ustawienia** wymaga kodu, na ekranie z kodem jest przycisk **📶 Wi-Fi i Bluetooth**. Otwiera Ustawienia bez kodu, ale działają w nich tylko Wi-Fi (wybór sieci, hasło) i Bluetooth. Każda inna część Ustawień jest zasłonięta napisem „🔒 Ta część Ustawień wymaga kodu” z przyciskiem Wróć. Po wpisaniu kodu (albo w trybie admina) Ustawienia działają w całości. Przycisk wyłączysz w panelu: Ogólne → Ustawienia bez kodu.

Uwaga: na stronie głównej Ustawień działają przełączniki, które są tam od razu (np. tryb samolotowy) – tak samo jak w Centrum sterowania.

## Jeden iPad w kilku kontach (od 1.15.0)

iPad może być połączony z maksymalnie **5 kontami e-mail** (np. mama, tata, babcia). Pierwsze konto, które doda iPada, jest **właścicielem**. Kolejna osoba loguje się swoim e-mailem i w „Moje iPady” → **Dodaj iPada** wpisuje kod urządzenia i kod admina – iPad pojawia się na jej liście obok jej własnych iPadów.
- Wszystkie konta mają pełne uprawnienia do tego iPada i dostają maile (prośby, alarmy, raport tygodniowy).
- Przycisk **Konta** przy iPadzie pokazuje listę kont (np. 3/5). Właściciel może usunąć inne konto; każde konto może samo odłączyć iPada („Usuń iPada z konta”).
- Gdy właściciel odłączy iPada, właścicielem zostaje najstarsze z pozostałych kont.
- Szóste konto dostaje komunikat, że limit 5 kont jest wykorzystany.

## Logowanie w panelu (od 1.13.0)

Panel webowy (`multiplicatingkid.pl/guarder`) ma jedno okno logowania: **kod urządzenia + Twój kod**. Strażnik sam rozpoznaje, kim jesteś:
- **kod admina** (albo kod trybu admina) → pełny panel tego iPada,
- **kod opiekuna** → panel opiekuna z uprawnieniami nadanymi przez admina,
- **kod dziecka** → lista zadań dziecka.

Po wpisaniu **kodu admina** pojawia się pytanie „Kto będzie korzystał?”: **Pełne uprawnienia (admin)** albo **Jako opiekun: …**. Wybór opiekuna daje tylko jego uprawnienia, a sesja admina się kończy – tak możesz przekazać telefon albo komputer opiekunowi bez zdradzania mu kodu admina. Żeby wrócić do pełnych uprawnień, wyloguj się i wpisz kod admina jeszcze raz. Gdy nie ma żadnych opiekunów, panel admina otwiera się od razu.

Kod urządzenia jest na iPadzie: Strażnik → Ten iPad. Panel zapamiętuje go w przeglądarce. Link „Konto admina – zaloguj e-mailem” pod formularzem prowadzi do konta admina (wszystkie iPady, dodawanie nowego iPada, ustawienia konta).

## Nowości w 1.11.0

### Zmiana wymaganego poziomu przez przytrzymanie ikony (tryb admina)
W trybie admina przytrzymaj ikonę aplikacji – pojawi się wybór wymaganego kodu (bez kodu / dziecko / opiekun / admin). Zmiana zapisuje się od razu i trafia do panelu.

### Nadzór (nowa zakładka w panelu)
- **Podgląd na żywo** – jaką aplikację iPad ma teraz otwartą, czyj kod jest aktywny i poziom baterii (dane z ostatniej synchronizacji).
- **Znajdź iPad** – odtwarza głośny dźwięk mimo wyciszenia (~30 s).
- **Komunikat** – wysyłasz tekst, który wyskakuje dziecku na ekranie i jest czytany na głos.
- **Lokalizacja** – po włączeniu iPad zgłasza położenie; w panelu jest link do mapy. Na iPadzie trzeba raz zezwolić Strażnikowi na lokalizację.
- **Alarm o próbie obejścia** – mail do rodzica przy zmianie zegara albo serii błędnych kodów.
- **Zdjęcia po błędnych kodach** – po ustawionej liczbie błędnych kodów iPad robi zdjęcie przednią kamerą i wysyła je do panelu. Zdjęcia widzisz tylko Ty.

### Kalendarz tygodniowy
W Ogólne → Kalendarz tygodniowy zaznaczasz w siatce dzień × godzina, kiedy iPad działa. Poza tymi godzinami wszystko wymaga kodu opiekuna lub admina (działają telefon, FaceTime i Ustawienia).

### Grupy aplikacji (wspólny limit)
W Aplikacjach tworzysz grupę (np. „Gry”) z jednym limitem dziennym. Kilka aplikacji dzieli wtedy wspólną pulę czasu. Aplikację przypisujesz do grupy przy jej regule.

### Zadania za minuty
W Osobach dodajesz zadania dla dziecka (np. „Odrobione lekcje”, +15 min). Dziecko loguje się w panelu zakładką **Dziecko** (kod urządzenia + własny kod – działa też w aplikacji Strażnik na iPadzie) i zgłasza wykonane zadanie. Ty zatwierdzasz je w zakładce Prośby i dziecko dostaje minuty.

## Kod główny właściciela (od 1.10.0)

W kodzie aplikacji jest zapisany jeden dodatkowy, bardzo długi kod (36 cyfr), który z dowolnego pola kodu włącza tryb admina – tak jak zwykły kod-niespodzianka. Różnica: tego kodu admin nie może wyłączyć w ustawieniach (zwykły egg wyłącza się przełącznikiem). Służy do odzyskania dostępu, gdyby ktoś zmienił albo zapomniał kodu admina. W pliku jest tylko skrót SHA-256, sam kod zna tylko właściciel. Trzymaj go w bezpiecznym miejscu i nie podawaj dziecku.

## Strony z kodem w Safari (od 1.9.0)

W zakładce Ogólne → Strony w Safari → **🔒 Strony wymagające kodu** admin dodaje stronę (np. youtube.com) i wybiera poziom kodu: dziecko, opiekun albo admin. Na takiej stronie Safari pokazuje 🔒 i pole na kod. Kod wybranego poziomu albo wyższego otwiera stronę razem z jej poddomenami (np. m.youtube.com) na ustalony czas, domyślnie 30 min. Po 5 złych kodach trzeba odczekać minutę. W trybie admina strony otwierają się bez kodu.

## Nowości w 1.8.0

### −5 minut i blokada na dziś
- W zakładce Dzisiaj każde dziecko ma przyciski **−5 min** i **⛔ Blokada na dziś**. Blokada zatrzymuje wszystkie aplikacje wymagające kodu dziecka do końca dnia.
- **⛔ Cały iPad na dziś** zostawia tylko telefon, FaceTime, Ustawienia i Strażnika. Reszta wymaga kodu opiekuna albo admina.
- Opiekun ma te same przyciski w swoim panelu, jeśli w zakładce Uprawnienia ma włączone „Może odejmować czas i blokować dziecko na dziś” (domyślnie włączone). Odejmowanie nie zużywa jego limitu dodawania czasu.

### Zdalna Cydia (zakładka Cydia)
- **Odśwież źródła** pokazuje dostępne aktualizacje. Dostępne są też **Aktualizuj Strażnika**, **Aktualizuj wszystko**, instalowanie pakietu po identyfikatorze albo z wyszukiwania w źródłach Cydii oraz usuwanie zainstalowanych pakietów. Pakietów systemowych i Strażnika nie da się usunąć zdalnie.
- **Restart SpringBoardu** i **Restart iPada**. Przy jailbreaku półuwiązanym (np. Phoenix na iOS 9.3.5) po restarcie iPada trzeba ponownie zrobić jailbreak.
- **Autoaktualizacja Strażnika**: iPad co 6 godzin sprawdza nową wersję, gdy nikt nie używa aplikacji, i sam ją instaluje.
- Gdy polecenie dotrze do iPada (przy synchronizacji), iPad wychodzi z aplikacji i pokazuje czarny ekran **„Cydia pracuje…”**. Gdy coś się zmieniło, odświeża ikony i odlicza **15 sekund** do restartu SpringBoardu. Odliczanie zatrzyma tylko kod admina (albo kod trybu admina).
- Restart SpringBoardu w trakcie instalacji jej nie przerywa: pomocnik działa dalej, a po restarcie iPad wraca do czarnego ekranu i dokańcza zadanie. Wynik i log każdego polecenia widać w panelu.
- Działa przez pomocnika `/usr/libexec/straznik/szhelper` (root). Uruchomić go może tylko SpringBoard, a wykonuje tylko polecenia apt z poprawnymi nazwami pakietów. Wymaga apt-get (pakiet „APT 0.7 Strict” w Cydii).

## Nagrody za naukę w Skoku (od 1.7.0)

Gdy dziecko uczy się w aplikacji Skok, Strażnik dolicza mu czas do dziennego limitu. Ustawienia są w Ogólne → Nagrody za naukę (Skok): minuty za lekcję (domyślnie 5), za zdany egzamin, czyli sprawdzian rozdziału (15), za skok, czyli zdany test „Przeskocz rozdział” (20), dodatek za bezbłędną lekcję i dzienny maksymalny limit nagród (60). Za powtórkę tej samej lekcji tego samego dnia nagrody domyślnie nie ma.

Czas dostaje dziecko, które otworzyło Skok swoim kodem, albo dziecko wybrane w ustawieniach. Na iPadzie pojawia się „🎉 +5 min za lekcję w Skoku!” z głosem. W panelu widać zdobyte minuty i liczbę lekcji, a raport tygodniowy podsumowuje naukę.

Jak to działa: Skok zapisuje zdarzenia w pliku `straznik-zdarzenia.json` w swoim folderze Dokumenty. Strażnik czyta go co 3 sekundy i odpisuje wynik w `straznik-nagrody.json`, żeby Skok mógł pokazać nagrodę. Zdarzenia starsze niż 36 godzin są pomijane, a każde liczy się raz. Wymaga wersji Skoku z obsługą Strażnika.

## Nowości w 1.6.0

- **Ostrzeżenie przed końcem czasu.** 5 minut i 1 minutę przed końcem limitu albo dozwolonych godzin iPad pokazuje u góry napis i mówi, ile zostało. Wyłączysz to w zakładce Ogólne.
- **Weekend.** Limity mają pole „🏖 Weekend”, a godziny pola „W weekend od/do”. Działają w sobotę i niedzielę. Ustawienie konkretnego dnia tygodnia ma pierwszeństwo.
- **Bank czasu.** Niewykorzystane minuty dziecka z wczoraj przechodzą na dziś, najwyżej tyle, ile ustawisz w Ogólnych (0 = wyłączony). Dodatkowy czas i minuty z banku nie przechodzą dalej.
- **Seria dobrych dni 🔥.** Dobry dzień to dzień, w którym dziecko korzystało z iPada, nie wyczerpało limitu i nie dostało dodatkowego czasu. Co 5 dobrych dni (do zmiany) dziecko dostaje nagrodę, domyślnie +20 min, z gratulacjami i konfetti. Seria jest widoczna w panelu.
- **Blokada stron w Safari.** Ogólne → Strony w Safari: blokujesz strony z listy albo dopuszczasz tylko strony z listy. Inne przeglądarki zablokuj kodem jak zwykłe aplikacje. W trybie admina strony nie są blokowane.
- **Kody jednorazowe.** Kody → Kody jednorazowe: kod 6 cyfr dla babci albo kolegi, ważny na jedno użycie, 30 min, 1 h, 2 h albo do końca dnia. Otwiera aplikacje do wybranego poziomu i nie liczy się do limitu żadnej osoby. iPad dostaje kod przy najbliższej synchronizacji.
- **Raport tygodniowy.** W poniedziałek admin dostaje mailem podsumowanie poprzedniego tygodnia: czas każdego dziecka dzień po dniu, wyczerpane limity, dodatkowy czas, serię, najczęściej używane aplikacje i prośby. W panelu, w zakładce Dzisiaj, jest wykres ostatnich 7 dni.

### Easter eggi

- **Potrząśnij iPadem na ekranie „Czas minął”:** kłódka spada, a Strażnik daje znać, że nie śpi.
- **Urodziny dziecka:** w dniu urodzin życzenia z konfetti na iPadzie i w panelu, do tego dodatkowe minuty w prezencie (domyślnie 30).
- **Odznaki dziecka:** ⭐ tydzień ze Strażnikiem, 🏅 7 dni w limicie, 🌱 7 dni bez dodatkowego czasu.
- **7 stuknięć w tarczę 🛡 w nagłówku panelu:** motyw „Nocny Strażnik” z sową i napisami twórców.
- **Gra „Sowa łapie gwiazdki”:** przycisk w napisach twórców albo stuknięcie sowy, a na klawiaturze wpisanie `gra`. Łapiesz gwiazdki i unikasz burz, a rekord się zapisuje.
- **Ciekawostka dnia:** jest na ekranie kodu na iPadzie i w panelu. Stuknięcie 🔊 sprawia, że Strażnik czyta ją na głos.
- **Kod-niespodzianka** wpisany w dowolne pole kodu Strażnika włącza tryb admina. Admin może go wyłączyć w zakładce Ogólne. W kodzie źródłowym jest tylko jego skrót.
- **`3141` w polu kodu:** „π-ękny wynik!”.
- **Między północą a 5 rano** Strażnik ziewa i przypomina, że pora spać.
- **Od 1 grudnia do 6 stycznia** w panelu pada śnieg (kilka płatków). Wyłączysz go w zakładce Ogólne.
- **Wpisanie `sowa` na klawiaturze w panelu:** przez ekran przelatuje sowa.

## Aplikacja Strażnik (od 1.3.0)

Na ekranie głównym jest aplikacja Strażnik z tym samym interfejsem co panel w sieci. Przy pierwszym uruchomieniu ustawiasz w niej kod admina, a potem przy każdym wejściu go wpisujesz. W trybie admina aplikacja otwiera się bez kodu.

Zakładki aplikacji:

- **Szybko:** poziom kodu aplikacji, limity, dodawanie czasu i nazwy poziomów.
- **Dzisiaj:** dzisiejsze użycie.
- **Aplikacje:** pełne reguły, w tym usuwanie aplikacji z iPada.
- **Poziomy.**
- **Ogólne:** dostęp do Cydii i usuwanie aplikacji.
- **Kody.**
- **Ten iPad:** zdalny panel i kod blokady iPada dla trybu admina.

## Tryb dziecka i tryb admina

Domyślnie iPad jest w trybie dziecka. Aplikacje „Bez kodu” otwierają się same i nie mają limitu czasu. Aplikacje z poziomem wymagają kodu, a ich czas liczy się do limitów.

**Wejście w tryb admina.** Na ekranie blokady wpisz kod trybu admina zamiast zwykłego kodu iPada. Wcześniej trzeba raz zapisać kod blokady iPada w aplikacji Strażnik → Ten iPad. Kod iPada jest tam zaszyfrowany kodem admina i nie trafia na serwer.

Kod admina musi mieć tyle cyfr, ile kod blokady iPada, jeśli ten jest 4- albo 6-cyfrowy. Kod trybu admina działa też w każdym polu kodu Strażnika.

**W trybie admina:**

- wszystko jest odblokowane,
- można przestawiać i usuwać aplikacje,
- Cydia jest dostępna,
- czas się nie liczy.

U góry ekranu widać przycisk ADMIN, a stuknięcie go kończy tryb admina. Zablokowanie ekranu też go kończy, ale tę opcję można wyłączyć.

**Dwa szybkie stuknięcia ikony** to wejście do aplikacji kodem opiekuna albo admina.

**Koniec czasu.** Gdy skończy się czas, na ekranie aplikacji od razu jest klawiatura. Opiekun albo admin wpisuje kod i dodaje tyle minut, ile pozwala mu admin.

W trybie dziecka przytrzymanie ikony nic nie robi.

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

iPad pobiera zmiany z panelu co 10 minut, a z usługą „na żywo” (od 1.18) w kilka sekund. Zmiany zrobione na iPadzie wysyła od razu. Każda synchronizacja to jedno krótkie zapytanie, więc wpływ na baterię jest pomijalny.

W panelu ustawisz też, kto może otwierać Cydię, i zlecisz usunięcie aplikacji z iPada. Usunięcie nastąpi przy najbliższej synchronizacji.

## Gdy zapomnisz kodu admina

1. Uruchom tryb bezpieczny Substrate.
2. Odinstaluj pakiet albo usuń plik `/var/mobile/Library/Preferences/pl.juliankaluga.straznik.plist`.

## Ograniczenia

- Tweak nie zablokuje pojedynczych funkcji wewnątrz innych aplikacji, np. zakupów w grze. Blokuje całe aplikacje.
- Odblokowanie iPada odciskiem palca (Touch ID) zawsze otwiera tryb dziecka.
- Ktoś, kto zna tryb bezpieczny Substrate albo ma dostęp przez SSH, może obejść blokadę.
- Blokada stron działa tylko w Safari.
- Zdjęcia po błędnych kodach wymagają zgody na kamerę; na niektórych wersjach iOS może pojawić się wskaźnik aparatu.
- Plik zdarzeń Skoku i pliki stanu da się zmienić menedżerem plików (np. Filza) – zablokuj Filzę kodem admina.
- Plik zdarzeń Skoku da się zmienić menedżerem plików (np. Filza). Zablokuj Filzę kodem admina; dzienny limit nagród ogranicza skutki.

## Budowanie

Projekt używa Theos i SDK iPhoneOS10.3 z celem armv7 i wdrożeniem 8.0.
Plik `libobjc.A.tbd` w SDK 10.3 trzeba uzupełnić o symbole `*_stret` dla armv7.

```
make package FINALPACKAGE=1 THEOS_PLATFORM_DEB_COMPRESSION_TYPE=gzip
```
