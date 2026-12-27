# Instrukcje dla AI

To repozytorium zawiera instalator NextKDE. Twoje zadanie, gdy ktoś prosi o aktualizację:
sprawdzić, czy instalator nadal działa z najnowszym NextKDE, poprawić to, co się zepsuło,
i wydać nowy AppImage. Odpowiadaj po polsku, prostym językiem. Komunikaty programu też są po polsku.

## Co aktualizuje się samo, a co nie

- NextKDE: samo. Skrypt zawsze pobiera najnowszy `main`, więc nowy commit w NextKDE
  zwykle nie wymaga tu żadnej zmiany ani nowego wydania.
- Ten instalator: tylko przez zmianę w repozytorium i nowe wydanie.
- WhiteSur: przypięty do sprawdzonych commitów, bo skrypt ikon jest uruchamiany na
  komputerze użytkownika.

## Kolejność pracy

1. Przeczytaj `README.md` i `nextkde-install.sh` (cała logika jest w tym jednym pliku).
2. Zobacz, co zmieniło się w NextKDE od ostatniego wydania instalatora, zwłaszcza w
   `tools/kosctl`, `kwin/`, `platform/src/windowanimation/` i `apps/settings/src/main.cpp`:
   `git clone https://github.com/NextKde/NextKde`, potem `git log --since=<data wydania>`.
3. Sprawdź punkty z tabeli „Od czego zależymy”.
4. Zrób najmniejszą potrzebną zmianę. Usuń obejście, jeśli NextKDE naprawił przyczynę.
5. `appimage/build.sh`, a potem `tests/run.sh`. Oba muszą się udać.
6. Obejrzyj zrzuty okna w `.sandbox/state/*.png`, jeśli zmieniało się `appimage/app.py`.
7. Wydaj nową wersję (niżej) i napisz użytkownikowi, co się zmieniło i czego nie sprawdzono.

Jeśli wszystko przechodzi bez zmian, powiedz to i nie twórz pustego wydania.

## Od czego zależymy

| Miejsce w NextKDE | Kto tego używa | Co sprawdzić |
|---|---|---|
| `tools/kosctl build, install, start, uninstall, doctor, install/uninstall lockscreen` | cały skrypt | czy polecenia i kody wyjścia są te same |
| `KOS_SUDO_ASKPASS=1` w `kosctl` | hasło z okna | czy nadal włącza `sudo -A` |
| `~/.local/share/kos/release.json`, pole `revision` | `installed_revision` | czy plik i pole istnieją |
| `~/.local/share/kos/kwin-system-files.manifest` | `plugins_match_kwin` | czy nadal powstaje |
| `platform/src/windowanimation/NativeGenie.h` | `fix_minimize` | czy klucze w `kwinrc` są te same |
| `~/.local/bin/kos-settings` | `fix_settings` | czy to nadal samodzielny program ELF w tym katalogu |

## Jak działają poprawki

Użytkownik uruchamia stary AppImage z nowym `main`, więc poprawka nie może niczego zepsuć,
gdy NextKDE zmieni kod. Każda przechodzi przez `try_fix` i ma dwie funkcje:

- sprawdzenie (np. `jumpy_scroll`): prawda tylko wtedy, gdy w pliku jest dokładnie ten błędny
  kod i poprawka do niego pasuje. Kod poprawiony albo zmieniony przez NextKDE to nie usterka;
- poprawka (np. `fix_scroll`): pracuje na kopii i podmienia pliki przez `replace_qml`, które
  sprawdza składnię przez `qmllint`. Przy błędzie zostaje oryginał.

Pominięte i nieudane poprawki trafiają do okna przez `@note`. Nową poprawkę dopisz do
`known_issues`, `fix_known_issues`, `print_state` i do testów, razem z testem na zmieniony kod.
To nie wykryje sytuacji, w której błędny fragment wygląda tak samo, a zmieniło się jego
otoczenie, więc nadal sprawdzaj poprawki przy każdej aktualizacji.

## Obejścia błędów NextKDE

- `fix_minimize`: po świeżej instalacji działają naraz animacje minimalizacji z KDE
  (`squash`) i z NextKDE, więc okna drgają. Usuń to, gdy `kosctl install` sam
  wyłączy `squash` przy stylu `scale`. Stylów `none` i `genie` nie wolno ruszać.
- `fix_settings`: okno Ustawień NextKDE przy zmianie rozmiaru czekało 50 ms na klatkę
  (3 odświeżenia przy 60 Hz), a z `QSG_NO_VSYNC=1` czeka około 2 ms. Zmierzone na
  Qt 6.12.1 i KWin 6.8.4. Aktualizacja NextKDE nadpisuje ten plik, więc skrypt odtwarza
  go po każdej instalacji. Nie ustawiaj tej zmiennej dla całego NextKDE ani w usłudze
  `kos-platform`: przeszłaby na wszystkie uruchamiane z niej programy.

- `mixed_style`, `mixed_icons`: przełącznik jasny/ciemny w NextKDE zmienia tylko kolory na
  Breeze, więc styl i ikony WhiteSur zostają w złej wersji. Czy motyw jest ciemny, sprawdzaj
  po kolorze tła (`is_dark`), nigdy po nazwie: motyw „Hallownest” był ciemny, a skrypt
  ustawił na nim jasny WhiteSur.

- `translate_lock`: ekran blokady NextKDE ma teksty po chińsku na stałe w QML (data w
  `zh_CN`, `qsTr` bez plików tłumaczeń). Skrypt podmienia je we wgranej kopii według tabeli
  `LOCK_TEXTS`: po polsku na polskim systemie, po angielsku na innych. Gdy test zgłosi
  „chińskie resztki”, dopisz nowe teksty do tabeli. Usuń to, gdy NextKDE doda tłumaczenia.

- `fix_password`: od Plasmy 6.8 `respond()` wysłane przed pytaniem PAM przepada, więc blokada
  NextKDE wymagała hasła dwa razy (zgłoszenie 521). Skrypt nakłada na wgraną kopię poprawkę
  z PR 541 (commit d14754a5), a gdy w plikach jest już `pendingSecret`, pomija ją. Usuń ją po
  włączeniu PR do `main`. Jeśli przestanie się nakładać, przeczytaj nową wersję PR i ją
  podmień. Nie pobieraj jej automatycznie, bo ten kod obsługuje hasło. Testy nie sprawdzają
  samego odblokowania.

- `fix_gtk_module`: wtyczka `shared/gtk/module/module.c` dodaje haczyki
  (`g_signal_add_emission_hook`), ale pozwala się wyładować, więc Spotify padał przy pierwszym
  oknie (SIGSEGV w `gtk_widget_show`). Skrypt buduje ją ponownie z `-z nodelete` po każdej
  instalacji. Usuń to, gdy NextKDE zablokuje wyładowanie (np. `g_module_make_resident`).
  Nie usuwaj zamiast tego wtyczki z ustawień GTK, bo zniknęłyby przyciski okien NextKDE.

- `fix_scroll`: `KosKineticScroll.qml` oddaje Qt gest z touchpada, gdy lista jest na końcu.
  `Flickable` nie dostał wcześniej `ScrollBegin` (plik go pochłania), więc liczy pozycję od zera
  i lista skacze na początek. Poprawka zatrzymuje taki gest. Plik jest wgrany w trzech
  miejscach. Usuń ją, gdy `_onWheel` przestanie zwracać `false` na końcu listy. Do odtworzenia
  potrzebne są zdarzenia `QWheelEvent` z `Qt::MouseEventSynthesizedBySystem` i fazami.

- `fix_scrollbars`: to błąd Kvantum 1.1.9, nie NextKDE. Gdy lista ledwo mieści się w oknie, paski
  przewijania włączają się i wyłączają bez końca (`QListView::updateGeometries`) i program pada.
  Dolphin padał tak przy pytaniu o usunięcie kilku plików, na ekranie o skali 1 obok ekranu 1,5.
  Breeze tego nie ma. `scrollbar_in_view=true` w motywie WhiteSur usuwa pętlę. Do odtworzenia
  potrzebne są dwa ekrany (`kwin_wayland --virtual --output-count 2`) o różnej skali.
  Usuń to, gdy nowsze Kvantum przejdzie taką próbę z `scrollbar_in_view=false`.

Te usterki okno pokazuje jako stan `jitter` z przyciskiem „Napraw”.

## Hasło administratora

Po 3 nieudanych próbach `pam_faillock` blokuje konto na 10 minut i odrzuca także dobre hasło,
a `sudo` tego nie wyjaśnia. Zamknięcie okna hasła też liczy się jako próba. `password_tries`
czyta stan z `faillock`, a okno i `start_sudo` mówią, ile zostało. Nie zdejmuj tej blokady
z poziomu programu. `tests/stubs/sudo` zawsze się zgadza, więc zmiany w tym miejscu sprawdź
z prawdziwym `sudo` i kontem próbnym, np. w `unshare --map-auto --map-root-user` z kopią `sudo`.

## Motywy blokady z qylock

Lista `QYLOCK_THEMES` to wszystkie 44 ekrany z https://github.com/Darkkal44/qylock w commicie
`QYLOCK_REV`. Motywy są napisane dla SDDM. `qylock_screen` to nasz `LockScreen.qml`: podaje im
`sddm`, `config`, `userModel`, `sessionModel` i `keyboard`, a hasło oddaje funkcji `submit`
z `QylockAuthentication.qml`. To nasza kopia `WakeAuthentication.qml` z NextKDE (z PR 541), żeby
zmiana w `main` nie zablokowała komuś odblokowania komputera. Gdy motyw się nie wczyta, pokazuje `NextKdeLockScreen.qml`.

- Ten kod widzi hasło. Zmiana `QYLOCK_REV` wymaga przeczytania różnic we wszystkich `*.qml`:
  żadnej sieci, uruchamiania poleceń ani zapisu hasła.
- Po zmianie motywów, `qylock_screen` albo `qylock_authentication` sprawdź
  prawdziwe odblokowanie: `kscreenlocker_greet --testing` w `kwin_wayland --virtual`,
  z podstawionym `/usr/lib/pam.d/kde` i hasłem testowym. `tests/run.sh` tego nie robi.
- `qylock/hollowknight.mp4` to lżejsza wersja filmu, `qylock/previews` to podglądy do okna.
- Czcionek z gier, których autor nie dołącza (np. Minecraft, NieR), też nie dołączaj.

## Zasady

- Testuj tylko przez `tests/run.sh`. Bez wyraźnej zgody nie uruchamiaj instalacji ani
  odinstalowania na prawdziwym pulpicie użytkownika. `--check` niczego nie zmienia.
- Nigdy nie wpisuj, nie zapisuj i nie proś o podanie hasła na czacie. Hasło wpisuje
  użytkownik w Terminalu albo w oknie programu.
- Zmiana `WHITESUR_KDE_REV` lub `WHITESUR_ICONS_REV` wymaga przeczytania różnic
  między starym a nowym commitem, szczególnie `install.sh` i `lib*.sh`.
- Nieudany dodatek (styl, ikony, ekran blokady) nie może przerwać instalacji NextKDE.
- Aktualizacja nie może zmieniać wyglądu wybranego przez użytkownika.
- Nie dołączaj do AppImage bibliotek z systemu, na którym budujesz. CachyOS buduje je
  dla nowszych procesorów i na innych komputerach program by się nie uruchomił.
- Nie zapisuj w repozytorium haseł, tokenów, adresów e-mail ani ścieżek z czyjegoś komputera.
- Nie pisz, że coś działa na Fedorze, openSUSE, Debianie lub Ubuntu, dopóki ktoś tego
  tam nie sprawdzi. Testy obejmują tylko Arch i pochodne.

## Testy

`tests/run.sh` potrzebuje Archa lub pochodnej z Plasmą, `bubblewrap` i internetu.
Buduje prawdziwe NextKDE, ale w osobnym katalogu domowym, z atrapami `sudo` i `pacman`
z `tests/stubs`. Nie sprawdza prawdziwego hasła, wczytania efektów przez KWin
ani wyglądu po zalogowaniu; to musi potwierdzić człowiek.

Znane ograniczenie: ponowna instalacja po odinstalowaniu nie udaje się w piaskownicy
(„Instalacja nie dokończyła się”). `remember_blur_state` w `kosctl` pyta wtedy o rozmycie
`kreadconfig6 --type bool`, które przy wartości `false` zwraca kod 1 i przerywa skrypt.
Dzieje się to tylko bez działającego KWin, więc nie na zwykłym pulpicie. Dlatego
`tests/run.sh` zaczyna każdy test od pustego katalogu domowego.

## Nowe wydanie

Tylko gdy testy przeszły, a użytkownik chce wydania:

```bash
appimage/build.sh
```

```bash
gh release create "v$(date +%Y.%m.%d)" NextKDE-Installer-x86_64.AppImage --title "v$(date +%Y.%m.%d)" --notes "Co się zmieniło"
```

Drugie wydanie tego samego dnia dostaje końcówkę, np. `v2026.12.27.2`.
Samego pliku AppImage nie dodawaj do gita.
