# Instalator NextKDE

Instaluje i aktualizuje [NextKDE](https://github.com/NextKde/NextKde) z najnowszego `main`,
a przy okazji pozwala wybrać wygląd: styl aplikacji (WhiteSur, Breeze), ikony
(WhiteSur, Papirus, Breeze) i ekran blokady: zwykły, z NextKDE albo jeden z 44
pełnoekranowych motywów [qylock](https://github.com/Darkkal44/qylock).

## Użycie

Uruchom `NextKDE-Installer-x86_64.AppImage` z zakładki Releases. To samo okno instaluje,
aktualizuje, zmienia wygląd i odinstalowuje. Bez okna działa sam skrypt:

```bash
bash nextkde-install.sh --help
```

Obsługiwane rodziny: Arch, Fedora, openSUSE, Debian/Ubuntu. W praktyce sprawdzony jest
tylko CachyOS (Arch); wymagania sprawdza `--check`.

## Pliki

- `nextkde-install.sh`: cała logika, działa samodzielnie
- `qylock/`: podglądy motywów blokady i lżejszy film Hollow Knight (GPL-3.0, Darkkal44);
  same motywy są pobierane po wybraniu
- `appimage/app.py`: okno (PySide6), które uruchamia ten skrypt
- `appimage/build.sh`: budowanie AppImage, `appimage/deps.py`: pobieranie narzędzi
- `tests/run.sh`: testy w piaskownicy, które nie dotykają pulpitu
- `AGENTS.md`: instrukcje dla AI, jak sprawdzać i aktualizować ten program

Otwórz repozytorium w Claude Code albo innym narzędziu AI i napisz np. „sprawdź, czy instalator
działa z najnowszym NextKDE, i w razie potrzeby go zaktualizuj”.

## Aktualizowanie

NextKDE nie wymaga zmian w tym repozytorium, bo instalator zawsze pobiera jego
najnowszy `main`. Zmiany są potrzebne, gdy:

- zmieni się `tools/kosctl` w NextKDE (skrypt używa `build`, `install`, `start`,
  `uninstall`, `doctor` i `install lockscreen`);
- chcesz nowszy WhiteSur: zmień `WHITESUR_KDE_REV` i `WHITESUR_ICONS_REV` po przejrzeniu
  nowej wersji, bo `install.sh` ikon jest uruchamiany;
- NextKDE sam zacznie wyłączać efekt `squash` po instalacji: wtedy `fix_minimize` jest zbędne;
- okno Ustawień NextKDE przestanie lagować przy zmianie rozmiaru bez `QSG_NO_VSYNC`:
  wtedy `fix_settings` jest zbędne;
- wtyczka GTK w NextKDE przestanie wyładowywać się z pamięci (psuła m.in. Spotify):
  wtedy `fix_gtk_module` jest zbędne;
- listy w NextKDE przestaną wracać na początek przy przewijaniu touchpadem: wtedy
  `fix_scroll` jest zbędne;
- Kvantum przestanie zapętlać paski przewijania (Dolphin zamykał się przy usuwaniu kilku
  plików): wtedy `fix_scrollbars` jest zbędne;
- ekran blokady NextKDE dostanie tłumaczenia albo poprawkę podwójnego hasła
  ([PR 541](https://github.com/NextKde/NextKde/pull/541)): wtedy zbędne są
  `translate_lock` i `fix_password`.

Starszy AppImage też radzi sobie z takimi zmianami: przed każdą poprawką sprawdza, czy błąd
nadal jest w pobranym kodzie. Jeśli nie, pomija ją, zostawia oryginalne pliki i pisze o tym
w oknie.

Po zmianie zbuduj nowy plik i uruchom testy:

```bash
appimage/build.sh
```

```bash
tests/run.sh
```

## Źródła

Logo pochodzi z NextKDE (GPL-3.0). Poprawka hasła w `password_patch`
i obsługa hasła w `qylock_authentication` pochodzą
z PR 541 w NextKDE (GPL-2.0-or-later). WhiteSur (GPL-3.0, vinceliuice) jest pobierany dopiero
podczas instalacji i nie jest częścią tego repozytorium.
