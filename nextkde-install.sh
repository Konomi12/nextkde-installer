#!/usr/bin/env bash
#
# nextkde-install.sh - instaluje albo aktualizuje NextKDE do najnowszego "main".
#
#   bash nextkde-install.sh            instalacja / aktualizacja
#   bash nextkde-install.sh --appearance-only --style whitesur --icons whitesur
#                                      zmienia sam wygląd istniejącej instalacji
#   bash nextkde-install.sh --check    tylko sprawdza komputer, nic nie zmienia
#   bash nextkde-install.sh --help     wszystkie opcje
#
# Uruchamiaj jako zwykły użytkownik pulpitu, bez sudo. Skrypt sam poprosi o hasło.

set -euo pipefail

REPO_URL="https://github.com/NextKde/NextKde.git"
SRC_DIR="${NEXTKDE_DIR:-$HOME/NextKde}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd || true)"
MIN_KWIN="6.6"
MIN_QUICKSHELL="0.3"

# WhiteSur (GPL-3, vinceliuice). Stałe commity: dokładnie te wersje były sprawdzone,
# a skrypt ikon jest stąd uruchamiany, więc nie może się zmienić bez wiedzy.
WHITESUR_KDE_REV="cf4df59ce91004f7ea39358b1b8ff917d5c329f7"
WHITESUR_ICONS_REV="73d8040da51a9ed74e47c7366e7e9ff437601a5c"

PREFIX_DIR="${KOS_PREFIX:-$HOME/.local}"
CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}"
DATA_DIR="${XDG_DATA_HOME:-$HOME/.local/share}"
STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/nextkde-install"
RELEASE_FILE="$PREFIX_DIR/share/kos/release.json"

ASSUME_YES=0
CHECK_ONLY=0
FORCE=0
DO_START=1
DO_UNINSTALL=0
APPEARANCE_ONLY=0
WANT_STYLE=""     # whitesur | breeze | keep
WANT_ICONS=""     # whitesur | papirus | breeze | keep
WANT_LOCK=""      # on | off | keep | nazwa z QYLOCK_THEMES
FAILED=()
SKIPPED=()         # poprawki pominięte, bo NextKDE ma już inny kod
BROKEN=()          # poprawki, które powinny wejść, ale się nie udały
FAMILY=""
SUDO_KEEPALIVE_PID=""

# Tryb okienkowy (AppImage): NEXTKDE_ASK_CMD to program, który pokazuje pytanie
# i kończy się kodem 0 dla "tak". Hasło podaje wtedy SUDO_ASKPASS.
GUI_ASK="${NEXTKDE_ASK_CMD:-}"
if [[ -n "$GUI_ASK" ]]; then export KOS_SUDO_ASKPASS=1; fi

# Domyślny serwer modułów Go w kosctl to goproxy.cn; poza Chinami ten jest pewniejszy.
export GOPROXY="${GOPROXY:-https://proxy.golang.org,direct}"
# Fedora ustawia GOTOOLCHAIN=local, a projekt może wymagać nowszego Go niż w repo.
export GOTOOLCHAIN="${GOTOOLCHAIN:-auto}"

if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
    BOLD=$'\033[1m'; RED=$'\033[31m'; GREEN=$'\033[32m'; YELLOW=$'\033[33m'; RESET=$'\033[0m'
else
    BOLD=''; RED=''; GREEN=''; YELLOW=''; RESET=''
fi
step() { printf '\n%s==> %s%s\n' "$BOLD" "$*" "$RESET"; }
ok()   { printf '  %sok%s     %s\n' "$GREEN" "$RESET" "$*"; }
warn() { printf '  %suwaga%s  %s\n' "$YELLOW" "$RESET" "$*" >&2; }
die()  { printf '\n%sBŁĄD:%s %s\n' "$RED" "$RESET" "$*" >&2; exit 1; }

usage() {
    cat <<EOF
Użycie: bash nextkde-install.sh [opcje]

Bez opcji: instaluje NextKDE z najnowszego main albo aktualizuje istniejącą instalację.

  --check       tylko sprawdź komputer, nic nie zmieniaj
  -y, --yes     nie pytaj o potwierdzenia (także o pełną aktualizację systemu na
                Archu, gdy pakiety się nie zainstalują, i o dodanie repozytorium
                z Quickshell na Fedorze i openSUSE); hasło sudo nadal jest potrzebne
  --force       zbuduj i zainstaluj ponownie, nawet gdy wersja jest aktualna
  --style S     styl aplikacji KDE (Dolphin itd.): whitesur, breeze, keep
  --icons S     ikony: whitesur (jak w macOS), papirus, breeze, keep
  --lockscreen S  ekran blokady: off (zwykły z Plasmy), on (NextKDE), keep
                albo pełnoekranowy motyw z qylock:
$(qylock_names | fold -s -w 62 | sed 's/^/                /')
                Przy pierwszej instalacji domyślnie whitesur + whitesur + hollowknight;
                przy aktualizacji wygląd zostaje bez zmian.
  --appearance-only  zmień tylko wygląd, bez pobierania i kompilacji NextKDE
  --no-start    nie uruchamiaj NextKDE od razu, zadziała po zalogowaniu
  --uninstall   odinstaluj NextKDE i przywróć zwykły pulpit Plasmy
  -h, --help    ta pomoc

Źródła trafiają do $SRC_DIR (zmienisz to zmienną NEXTKDE_DIR).
EOF
}

ask() {
    (( ASSUME_YES )) && return 0
    if [[ -n "$GUI_ASK" ]]; then "$GUI_ASK" --ask "$1"; return; fi
    [[ -t 0 ]] || return 1
    local reply
    read -r -p "  $1 [t/N] " reply
    [[ "$reply" =~ ^([tT]|[tT][aA][kK]|[yY])$ ]]
}

# version_ge A B: czy wersja A >= B
version_ge() { [[ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | head -n 1)" == "$2" ]]; }

kwin_version() {
    kwin_wayland --version 2>/dev/null | sed -nE 's/^kwin[[:space:]]+([0-9]+(\.[0-9]+)+).*/\1/p' | head -n 1 || true
}

quickshell_version() {
    local bin
    bin=$(command -v qs || command -v quickshell || true)
    [[ -n "$bin" ]] || return 0
    "$bin" --version 2>&1 | sed -nE 's/.*[Qq]uickshell[[:space:]]+v?([0-9]+(\.[0-9]+)+).*/\1/p' | head -n 1 || true
}

quickshell_ok() {
    local version
    version=$(quickshell_version)
    [[ -n "$version" ]] && version_ge "$version" "$MIN_QUICKSHELL"
}

# ── Sprawdzenie komputera (niczego nie zmienia) ──────────────────────────────
check_system() {
    step "Sprawdzam komputer"
    [[ "$(uname -s)" == Linux ]] || die "NextKDE działa tylko na Linuksie."
    (( EUID != 0 )) || die "Uruchom skrypt jako zwykły użytkownik, bez sudo."

    if [[ -f /etc/NIXOS ]]; then
        die "NixOS instaluje NextKDE przez flake: https://github.com/NextKde/NextKde/blob/main/docs/nixos-quickstart.md"
    fi
    if [[ -e /run/ostree-booted ]] || { command -v steamos-readonly >/dev/null 2>&1 \
            && [[ "$(steamos-readonly status 2>/dev/null || true)" == enabled ]]; }; then
        die "To system z niezmiennym /usr (np. SteamOS, Bazzite, Kinoite). NextKDE musi wgrać wtyczki KWin do /usr, więc tu nie zadziała."
    fi

    if   command -v pacman  >/dev/null 2>&1; then FAMILY=arch
    elif command -v apt-get >/dev/null 2>&1; then FAMILY=debian
    elif command -v zypper  >/dev/null 2>&1; then FAMILY=opensuse
    elif command -v dnf     >/dev/null 2>&1; then FAMILY=fedora
    else die "Nieobsługiwana dystrybucja. Obsługiwane rodziny: Arch, Fedora, openSUSE Tumbleweed, Ubuntu/Debian."
    fi
    local name
    name=$(. /etc/os-release 2>/dev/null && printf '%s' "${PRETTY_NAME:-}") || true
    ok "system: ${name:-nieznany} (rodzina: $FAMILY)"

    command -v sudo >/dev/null 2>&1 || die "Brakuje programu sudo."
    command -v systemctl >/dev/null 2>&1 || die "NextKDE wymaga systemd."
    if ! command -v plasmashell >/dev/null 2>&1 || ! command -v kwin_wayland >/dev/null 2>&1; then
        die "Nie znaleziono KDE Plasma 6 (Wayland). NextKDE jest nakładką na Plasmę, więc najpierw ją zainstaluj."
    fi

    local kwin
    kwin=$(kwin_version)
    [[ -n "$kwin" ]] || die "Nie udało się odczytać wersji KWin."
    version_ge "$kwin" "$MIN_KWIN" \
        || die "KWin $kwin jest za stary, potrzebny jest co najmniej $MIN_KWIN. Zaktualizuj system do nowszej Plasmy."
    ok "KWin $kwin"

    if [[ "${XDG_SESSION_TYPE:-}" == x11 ]]; then
        warn "Bieżąca sesja to X11. NextKDE działa tylko w sesji Plasma (Wayland); wybierz ją przy logowaniu."
    fi

    local free_mb
    free_mb=$(df -Pm "$HOME" | awk 'NR==2 {print $4}')
    (( free_mb >= 4096 )) || die "Za mało miejsca w $HOME: ${free_mb} MB. Potrzeba około 4 GB."
    ok "wolne miejsce: $(( free_mb / 1024 )) GB"

    if [[ -e "$SRC_DIR" ]]; then
        local origin
        origin=$(git -C "$SRC_DIR" remote get-url origin 2>/dev/null || true)
        if ! [[ "$origin" =~ github\.com[:/](NextKde|SuceV587)/NextKde(\.git)?/?$ ]]; then
            die "$SRC_DIR istnieje, ale nie jest repozytorium NextKDE. Przenieś go albo ustaw NEXTKDE_DIR na inny katalog."
        fi
        if [[ -n "$(git -C "$SRC_DIR" status --porcelain)" ]]; then
            die "W $SRC_DIR są lokalne zmiany, więc nie zostaną nadpisane. Zapisz je lub cofnij i uruchom skrypt ponownie."
        fi
        ok "źródła: $SRC_DIR"
    fi
}

# ── sudo: jedno hasło na początku, odświeżane w tle ──────────────────────────
# Bez tego prośba o hasło pojawia się po długiej kompilacji i wygasa bez reakcji.
stop_sudo_keepalive() {
    if [[ -n "$SUDO_KEEPALIVE_PID" ]]; then
        kill "$SUDO_KEEPALIVE_PID" 2>/dev/null || true
        SUDO_KEEPALIVE_PID=""
    fi
}

as_root() {
    if [[ -n "$GUI_ASK" ]]; then sudo -A "$@"; else sudo "$@"; fi
}

# Po kilku nieudanych próbach pam_faillock blokuje konto i odrzuca także dobre hasło,
# a sudo o tym nie mówi. Zamknięcie okna hasła też liczy się jako nieudana próba.
# Te dwie funkcje tylko czytają stan; blokady nie zdejmujemy.
faillock_value() {
    local value
    value=$(sed -nE "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*([0-9]+).*/\1/p" /etc/security/faillock.conf 2>/dev/null | tail -n 1)
    echo "${value:-$2}"
}
# Wypisuje "PRÓBY LIMIT SEKUNDY_DO_KOŃCA_BLOKADY" (0, gdy konto nie jest zablokowane).
password_tries() {
    local deny unlock interval now day time rest last=0 count=0 left=0 stamps=() stamp
    deny=$(faillock_value deny 3); unlock=$(faillock_value unlock_time 600); interval=$(faillock_value fail_interval 900)
    now=$(date +%s)
    while read -r day time rest; do
        if [[ "$day" == [0-9]*-*-* && "$rest" == *V ]]; then stamps+=("$(date -d "$day $time" +%s 2>/dev/null || echo 0)"); fi
    done < <(faillock --user "$(id -un)" 2>/dev/null || true)
    for stamp in "${stamps[@]}"; do if (( stamp > last )); then last=$stamp; fi; done
    for stamp in "${stamps[@]}"; do if (( last - stamp < interval )); then count=$((count + 1)); fi; done
    if (( now - last >= interval )); then count=0; fi
    if (( deny > 0 && count >= deny )); then
        # unlock_time = 0 oznacza blokadę do odwołania
        if (( unlock == 0 )); then left=-1; elif (( last + unlock > now )); then left=$((last + unlock - now)); else count=0; fi
    fi
    echo "$count $deny $left"
}
explain_password() {
    # $1: treść, gdy konto nie jest zablokowane
    local count deny left
    read -r count deny left < <(password_tries)
    if (( left > 0 )); then
        die "System zablokował Twoje konto po $count nieudanych próbach i odrzuca teraz nawet dobre hasło. Odczekaj $(( (left + 59) / 60 )) min i spróbuj ponownie."
    elif (( left < 0 )); then die "System zablokował Twoje konto po $count nieudanych próbach. Odblokować je może administrator."
    elif [[ -n "$1" ]]; then die "$1"; fi
}

start_sudo() {
    [[ -z "$SUDO_KEEPALIVE_PID" ]] || return 0
    step "Uprawnienia administratora"
    printf '  Hasło jest potrzebne do pakietów i wtyczek KWin w /usr.\n'
    if ! sudo -n -v 2>/dev/null; then
        explain_password ""
        if [[ " $(id -nG) " != *" wheel "* && " $(id -nG) " != *" sudo "* ]]; then
            warn "to konto nie jest w grupie wheel ani sudo, więc może nie mieć uprawnień administratora"
        fi
        as_root -v || explain_password "Nie podano hasła albo system go nie przyjął. Sprawdź w Terminalu poleceniem sudo -v, czy to samo hasło tam działa."
    fi
    ( while kill -0 "$$" 2>/dev/null; do sudo -n -v 2>/dev/null || exit 0; sleep 50; done ) \
        </dev/null >/dev/null 2>&1 &
    SUDO_KEEPALIVE_PID=$!
}

# ── Pakiety ──────────────────────────────────────────────────────────────────
pkg_install() {
    local -a yes=()
    local auto=0
    if (( ASSUME_YES )) || [[ -n "$GUI_ASK" ]]; then auto=1; fi
    case "$FAMILY" in
        arch)
            (( auto )) && yes=(--noconfirm --noprogressbar)
            if ! as_root pacman -S --needed "${yes[@]}" -- "$@"; then
                # Częsta przyczyna: stara baza pakietów. Samo "pacman -Sy pakiet"
                # psuje system (częściowa aktualizacja), więc tylko pełne -Syu.
                warn "Instalacja pakietów nie powiodła się. Baza pakietów może być nieaktualna."
                ask "Zrobić pełną aktualizację systemu (pacman -Syu) i spróbować ponownie?" || return 1
                as_root pacman -Syu --needed "${yes[@]}" -- "$@"
            fi ;;
        debian)
            (( auto )) && yes=(-y)
            as_root apt-get install "${yes[@]}" -- "$@" ;;
        fedora)
            (( auto )) && yes=(-y)
            as_root dnf install "${yes[@]}" -- "$@" ;;
        opensuse)
            (( auto )) && yes=(--non-interactive)
            as_root zypper "${yes[@]}" install -- "$@" ;;
    esac
}

install_bootstrap() {
    local -a missing=()
    command -v git     >/dev/null 2>&1 || missing+=(git)
    command -v curl    >/dev/null 2>&1 || missing+=(curl)
    if ! command -v python3 >/dev/null 2>&1; then
        case "$FAMILY" in arch) missing+=(python) ;; *) missing+=(python3) ;; esac
    fi
    (( ${#missing[@]} )) || return 0
    start_sudo
    [[ "$FAMILY" != debian ]] || as_root apt-get update
    pkg_install "${missing[@]}" || die "Nie udało się zainstalować: ${missing[*]}"
}

# Fedora, openSUSE i Ubuntu nie zawsze mają Quickshell 0.3; Arch go ma.
# Źródła poniżej są tymi, które podaje dokumentacja NextKDE.
install_quickshell() {
    quickshell_ok && return 0
    case "$FAMILY" in
        arch) return 0 ;;
        fedora)
            pkg_install quickshell || true
            hash -r
            quickshell_ok && return 0
            warn "Fedora nie ma wystarczająco nowego Quickshell. Dokumentacja NextKDE zaleca COPR errornointernet/quickshell."
            ask "Dodać zewnętrzne repozytorium COPR errornointernet/quickshell i zaufać jego kluczowi?" || die "Bez Quickshell $MIN_QUICKSHELL NextKDE nie działa."
            as_root dnf copr enable -y errornointernet/quickshell
            pkg_install quickshell || die "Nie udało się zainstalować Quickshell z COPR."
            as_root dnf upgrade -y quickshell || true ;;
        opensuse)
            warn "Tumbleweed nie ma Quickshell $MIN_QUICKSHELL. Dokumentacja NextKDE zaleca repozytorium OBS home:AvengeMedia:danklinux."
            ask "Dodać zewnętrzne repozytorium OBS home:AvengeMedia:danklinux i zaufać jego kluczowi?" || die "Bez Quickshell $MIN_QUICKSHELL NextKDE nie działa."
            if ! zypper repos danklinux-obs >/dev/null 2>&1; then
                as_root zypper addrepo --refresh --priority 120 \
                    https://download.opensuse.org/repositories/home:/AvengeMedia:/danklinux/openSUSE_Tumbleweed/ danklinux-obs
            fi
            as_root zypper --gpg-auto-import-keys refresh danklinux-obs
            pkg_install quickshell || die "Nie udało się zainstalować Quickshell." ;;
        debian)
            local candidate
            candidate=$(LC_ALL=C apt-cache policy quickshell 2>/dev/null | sed -nE 's/^ *Candidate: ([0-9][^ ]*).*/\1/p')
            if [[ -z "$candidate" ]] || ! version_ge "$candidate" "$MIN_QUICKSHELL"; then
                die "Ta wersja Ubuntu/Debiana nie ma Quickshell $MIN_QUICKSHELL w repozytoriach. Zainstaluj go według https://quickshell.org/docs/ i uruchom skrypt ponownie."
            fi
            pkg_install quickshell || die "Nie udało się zainstalować Quickshell." ;;
    esac
    hash -r
    quickshell_ok || die "Zainstalowany Quickshell jest za stary: $(quickshell_version). Potrzebny jest co najmniej $MIN_QUICKSHELL."
}

# Lista pakietów pochodzi z "kosctl doctor", więc nadąża za zmianami w main.
doctor_packages() {
    { ./tools/kosctl doctor 2>/dev/null || true; } | awk -v kind="$1" '
        $1 == kind && $2 ~ /^pkg:/ && !/not in the configured|not offered/ { sub(/^pkg:/, "", $2); print $2 }'
}

install_packages() {
    local -a required=() optional=()
    if [[ "$FAMILY" == debian ]]; then start_sudo; as_root apt-get update; fi
    if [[ "$FAMILY" != arch ]] && ! quickshell_ok; then start_sudo; install_quickshell; fi

    mapfile -t required < <(doctor_packages miss)
    mapfile -t optional < <(doctor_packages warn)
    if (( ${#required[@]} )); then
        printf '  Brakujące pakiety: %s\n' "${required[*]}"
        start_sudo
        pkg_install "${required[@]}" || die "Nie udało się zainstalować wymaganych pakietów. Pulpit nie został zmieniony."
    fi
    if (( ${#optional[@]} )); then
        start_sudo
        pkg_install "${optional[@]}" \
            || warn "Pominięto część dodatków (schowek, jasność itp.): ${optional[*]}"
    fi
    hash -r

    mapfile -t required < <(doctor_packages miss)
    (( ${#required[@]} == 0 )) || die "Nadal brakuje pakietów: ${required[*]}. Pulpit nie został zmieniony."
    quickshell_ok || die "Brakuje Quickshell $MIN_QUICKSHELL lub nowszego."
    # Tumbleweed trzyma nagłówki xkbcommon w podkatalogu (zalecenie z dokumentacji).
    if [[ "$FAMILY" == opensuse ]]; then
        export CPATH="/usr/include/libxkbcommon${CPATH:+:$CPATH}"
    fi
    ok "wszystkie pakiety są zainstalowane"
}

# ── Źródła, kopia ustawień, kompilacja, instalacja ───────────────────────────
fetch_source() {
    step "Pobieram najnowszy main"
    if [[ ! -e "$SRC_DIR" ]]; then
        git clone --quiet --depth 1 --branch main "$REPO_URL" "$SRC_DIR" \
            || die "Nie udało się pobrać repozytorium. Sprawdź połączenie z internetem."
    else
        python3 "$SRC_DIR/tools/release/source-release.py" --root "$SRC_DIR" select main >/dev/null 2>&1 \
            || die "Nie udało się pobrać najnowszego main. Sprawdź połączenie i stan $SRC_DIR."
    fi
    cd "$SRC_DIR"
    ok "main: $(git log -1 --format='%h, %cs, %s')"
}

installed_revision() {
    sed -nE 's/.*"revision": *"([0-9a-f]+)".*/\1/p' "$RELEASE_FILE" 2>/dev/null || true
}

# Wtyczki KWin działają tylko z dokładnie tą wersją KWin, pod którą je zbudowano.
plugins_match_kwin() {
    local kwin manifest file built found=0
    kwin=$(kwin_version)
    manifest="$PREFIX_DIR/share/kos/kwin-system-files.manifest"
    [[ -s "$manifest" ]] || return 1
    while IFS= read -r file; do
        [[ "$file" == */effects/plugins/*.so ]] || continue
        [[ -r "$file" ]] || return 1
        built=$(LC_ALL=C grep -aoE 'EffectPluginFactory[0-9]+(\.[0-9]+)+' "$file" | head -n 1 || true)
        [[ "${built#EffectPluginFactory}" == "$kwin" ]] || return 1
        found=1
    done < "$manifest"
    (( found ))
}

# Stan instalacji dla --check: none | current | outdated | rebuild | unknown
print_state() {
    local installed latest state
    installed=$(installed_revision)
    latest=$(git ls-remote "$REPO_URL" refs/heads/main 2>/dev/null | cut -f1 || true)
    if [[ -z "$installed" ]]; then state=none; ok "NextKDE nie jest jeszcze zainstalowane"
    elif ! plugins_match_kwin; then state=rebuild; warn "wtyczki NextKDE nie pasują do KWin $(kwin_version), trzeba je przebudować"
    elif [[ -z "$latest" ]]; then state=unknown; warn "nie udało się sprawdzić najnowszej wersji (brak internetu albo gita)"
    elif [[ "$installed" == "$latest" ]]; then state=current; ok "NextKDE jest aktualne (${installed:0:7})"
        if known_issues; then state=jitter; fi
    else state=outdated; ok "jest nowsza wersja: ${installed:0:7} -> ${latest:0:7}"
    fi
    if [[ "$state" != none ]] && double_minimize; then warn "okna mogą drgać przy minimalizacji (działają dwie animacje naraz)"; fi
    if mixed_style || mixed_icons; then warn "jasna i ciemna wersja WhiteSur są pomieszane"; fi
    if chinese_lock; then warn "ekran blokady NextKDE jest po chińsku"; fi
    if double_password; then warn "ekran blokady NextKDE może wymagać hasła dwa razy"; fi
    if unsafe_gtk_module; then warn "niektóre programy GTK, np. Spotify, mogą się nie uruchamiać"; fi
    if crashing_lists; then warn "Dolphin może się zamykać przy usuwaniu kilku plików"; fi
    if jumpy_scroll; then warn "lista aplikacji może wracać na początek przy przewijaniu touchpadem"; fi
    if slow_settings; then warn "okno Ustawień NextKDE może lagować przy zmianie rozmiaru"; fi
    ok "wygląd: styl $(current_style), ikony $(current_icons), ekran blokady $(current_lock)"
    if [[ -n "$GUI_ASK" ]]; then
        printf '@state %s\n@style %s\n@icons %s\n@lock %s\n' "$state" "$(current_style)" "$(current_icons)" "$(current_lock)"
        local id label size _
        while IFS=';' read -r id label size _; do printf '@option %s %s, %s MB\n' "$id" "$label" "$size"; done <<<"$QYLOCK_THEMES"
    fi
}

backup_settings() {
    local target file
    target="$STATE_DIR/backup-$(date +%Y%m%d-%H%M%S)"
    mkdir -p "$target"
    for file in kwinrc plasmashellrc kdeglobals kglobalshortcutsrc kos gtk-3.0 gtk-4.0 Kvantum \
            plasma-org.kde.plasma.desktop-appletsrc plasma-org.kos.desktop-appletsrc; do
        if [[ -e "$CONFIG_DIR/$file" ]]; then cp -a "$CONFIG_DIR/$file" "$target/"; fi
    done
    ok "kopia ustawień: $target"
}

build_and_install() {
    local log
    mkdir -p "$STATE_DIR"
    log="$STATE_DIR/build.log"

    step "Kompiluję (zwykle kilka minut)"
    printf '  Dziennik: %s\n' "$log"
    if ! ./tools/kosctl build >"$log" 2>&1; then
        tail -n 25 "$log" >&2
        die "Kompilacja main się nie udała, więc niczego nie wgrano i pulpit działa jak dotąd. Main bywa chwilowo zepsuty; spróbuj ponownie później."
    fi
    ok "kompilacja zakończona"

    start_sudo
    step "Instaluję"
    backup_settings
    log="$STATE_DIR/install.log"
    if ! ./tools/kosctl install 2>&1 | tee "$log" | grep -E '^(Installing KWin|Installed and enabled|Plasma desktop)' ; then
        : # grep bez trafień nie oznacza błędu; wynik sprawdzamy niżej
    fi
    if [[ "$(installed_revision)" != "$(git rev-parse HEAD)" ]] || ! plugins_match_kwin; then
        tail -n 25 "$log" >&2
        die "Instalacja nie dokończyła się. Dziennik: $log. Uruchom skrypt ponownie; aby cofnąć zmiany, użyj --uninstall."
    fi
    ok "NextKDE wgrane, wtyczki pasują do KWin $(kwin_version)"
}

# ── Wygląd: styl aplikacji, ikony, ekran blokady ─────────────────────────────
read_kde() { kreadconfig6 --file "$1" --group "$2" --key "$3" 2>/dev/null || true; }

current_style() {
    local style theme
    style=$(read_kde kdeglobals KDE widgetStyle)
    theme=$(read_kde "$CONFIG_DIR/Kvantum/kvantum.kvconfig" General theme)
    case "${style,,}" in
        kvantum*) if [[ "$theme" == WhiteSur* ]]; then echo whitesur; else echo other; fi ;;
        breeze|'') echo breeze ;;
        *) echo other ;;
    esac
}

current_icons() {
    local theme
    theme=$(read_kde kdeglobals Icons Theme)
    case "${theme,,}" in
        whitesur*) echo whitesur ;;
        papirus*) echo papirus ;;
        breeze*|'') echo breeze ;;
        *) echo other ;;
    esac
}

current_lock() {
    # off | on | nazwa motywu qylock
    local dir="$DATA_DIR/plasma/shells/org.kos.desktop/contents/lockscreen"
    if [[ ! -d "$dir" ]]; then echo off
    elif [[ -s "$dir/.qylock" ]]; then cat "$dir/.qylock"
    else echo on; fi
}

# Ciemny motyw poznajemy po kolorze tła okien. Nazwa nie wystarcza: "Hallownest"
# jest ciemny, a nie ma w nazwie "dark".
is_dark() {
    local scheme rgb='' file r g b
    scheme=$(read_kde kdeglobals General ColorScheme)
    rgb=$(read_kde kdeglobals Colors:Window BackgroundNormal)
    if [[ -z "$rgb" && -n "$scheme" ]]; then
        for file in "$DATA_DIR/color-schemes/$scheme.colors" "/usr/share/color-schemes/$scheme.colors"; do
            if [[ -f "$file" ]]; then rgb=$(read_kde "$file" Colors:Window BackgroundNormal); break; fi
        done
    fi
    if [[ "$rgb" =~ ^#([0-9A-Fa-f]{2})([0-9A-Fa-f]{2})([0-9A-Fa-f]{2})$ ]]; then
        rgb="$((16#${BASH_REMATCH[1]})),$((16#${BASH_REMATCH[2]})),$((16#${BASH_REMATCH[3]}))"
    fi
    if [[ "$rgb" =~ ^[0-9]+,[0-9]+,[0-9]+ ]]; then
        IFS=, read -r r g b _ <<<"$rgb"
        (( r * 299 + g * 587 + b * 114 < 128000 ))
    else
        [[ "${scheme,,}" == *dark* ]]
    fi
}

# Styl albo ikony WhiteSur w jasnej wersji przy ciemnych kolorach, lub odwrotnie.
# Zdarza się też po przełączeniu trybu jasny/ciemny w NextKDE.
mixed_style() {
    [[ "$(current_style)" == whitesur ]] || return 1
    local suffix='' theme
    if is_dark; then suffix=Dark; fi
    theme=$(read_kde "$CONFIG_DIR/Kvantum/kvantum.kvconfig" General theme)
    [[ "$theme" == WhiteSur-opaque* && "$theme" != "WhiteSur-opaque$suffix" ]]
}

mixed_icons() {
    local suffix=light theme
    if is_dark; then suffix=dark; fi
    theme=$(read_kde kdeglobals Icons Theme)
    [[ "$theme" == WhiteSur-light || "$theme" == WhiteSur-dark ]] && [[ "$theme" != "WhiteSur-$suffix" ]]
}

# Kvantum potrafi bez końca pokazywać i chować paski przewijania, gdy lista ledwo mieści
# się w oknie. Program wtedy pada, np. Dolphin przy pytaniu o usunięcie kilku plików.
# Paski rysowane wewnątrz listy wyglądają prawie tak samo i nie mają tego błędu.
scrollbar_themes() {
    local file
    [[ "$(current_style)" == whitesur ]] || return 0
    for file in "$CONFIG_DIR"/Kvantum/WhiteSur-opaque/*.kvconfig; do
        [[ -f "$file" ]] && grep -qx 'scrollbar_in_view=false' "$file" \
            && ! grep -qx 'transient_scrollbar=true' "$file" && printf '%s\n' "$file"
    done
    return 0
}
crashing_lists() { [[ -n "$(scrollbar_themes)" ]]; }
fix_scrollbars() {
    local file
    while read -r file; do
        sed -i 's/^scrollbar_in_view=false$/scrollbar_in_view=true/' "$file" || true
    done < <(scrollbar_themes)
    if crashing_lists; then warn "nie udało się poprawić pasków przewijania, Dolphin może się zamykać przy usuwaniu plików"
    else ok "Dolphin nie zamknie się przy usuwaniu kilku plików (po ponownym uruchomieniu Dolphina)"; fi
}

kvantum_installed() {
    [[ -n "$(find /usr/lib /usr/lib64 -path '*qt6/plugins/styles/libkvantum.so' 2>/dev/null | head -n 1)" ]]
}

# fetch_pinned REPO COMMIT: pobiera dokładnie ten commit i wypisuje katalog
fetch_pinned() {
    local dir="$STATE_DIR/src/$1-${2:0:12}"
    if [[ ! -e "$dir/.complete" ]]; then
        rm -rf "$dir"
        mkdir -p "$dir"
        git -C "$dir" init -q
        git -C "$dir" fetch -q --depth 1 "https://github.com/vinceliuice/$1.git" "$2" || return 1
        git -C "$dir" -c advice.detachedHead=false checkout -q FETCH_HEAD || return 1
        rm -rf "$dir/.git"
        touch "$dir/.complete"
    fi
    printf '%s' "$dir"
}

apply_colors() {
    plasma-apply-colorscheme "$1" >/dev/null 2>&1 || true
    # KDE nie zapisuje wartości domyślnej, więc pusty wpis oznacza BreezeLight.
    local now
    now=$(read_kde kdeglobals General ColorScheme)
    [[ "${now:-BreezeLight}" == "$1" ]]
}

set_widget_style() {
    kwriteconfig6 --file kdeglobals --group KDE --key widgetStyle "$1" || return 1
    # 2 = StyleChanged: otwarte aplikacje KDE przełączą się bez ponownego uruchamiania
    dbus-send --session --type=signal /KGlobalSettings org.kde.KGlobalSettings.notifyChange int32:2 int32:0 2>/dev/null || true
}

apply_style() {
    local suffix='' src
    if is_dark; then suffix=Dark; fi
    case "$1" in
        breeze)
            apply_colors "Breeze${suffix:-Light}" || return 1
            set_widget_style Breeze ;;
        whitesur)
            if ! kvantum_installed; then
                start_sudo
                case "$FAMILY" in
                    debian) pkg_install qt6-style-kvantum || return 1 ;;
                    opensuse) pkg_install kvantum-qt6 || return 1 ;;
                    *) pkg_install kvantum || return 1 ;;
                esac
                kvantum_installed || return 1
            fi
            src=$(fetch_pinned WhiteSur-kde "$WHITESUR_KDE_REV") || return 1
            mkdir -p "$CONFIG_DIR/Kvantum" "$DATA_DIR/color-schemes" || return 1
            rm -rf "$CONFIG_DIR/Kvantum/WhiteSur-opaque"
            cp -r "$src/Kvantum/WhiteSur-opaque" "$CONFIG_DIR/Kvantum/" || return 1
            cp "$src/color-schemes/WhiteSur.colors" "$src/color-schemes/WhiteSurDark.colors" "$DATA_DIR/color-schemes/" || return 1
            # Wariant "opaque": przezroczysty wymaga rozmycia KWin, które NextKDE wyłącza.
            kwriteconfig6 --file "$CONFIG_DIR/Kvantum/kvantum.kvconfig" --group General --key theme "WhiteSur-opaque$suffix" || return 1
            apply_colors "WhiteSur$suffix" || return 1
            set_widget_style kvantum || return 1
            if crashing_lists; then fix_scrollbars; fi ;;
    esac
}

apply_icons() {
    local theme changer src shim
    case "$1" in
        breeze) if is_dark; then theme=breeze-dark; else theme=breeze; fi ;;
        papirus)
            if is_dark; then theme=Papirus-Dark; else theme=Papirus-Light; fi
            if [[ ! -d "/usr/share/icons/$theme" ]]; then
                start_sudo
                pkg_install papirus-icon-theme || return 1
            fi ;;
        whitesur)
            if is_dark; then theme=WhiteSur-dark; else theme=WhiteSur-light; fi
            src=$(fetch_pinned WhiteSur-icon-theme "$WHITESUR_ICONS_REV") || return 1
            # Skrypt ikon przerywa pracę bez tego narzędzia GTK, a KDE go nie potrzebuje.
            shim="$STATE_DIR/shim"
            mkdir -p "$shim" "$DATA_DIR/icons"
            if ! command -v gtk-update-icon-cache >/dev/null 2>&1; then
                printf '#!/bin/sh\nexit 0\n' > "$shim/gtk-update-icon-cache"
                chmod +x "$shim/gtk-update-icon-cache"
            fi
            PATH="$PATH:$shim" bash "$src/install.sh" -d "$DATA_DIR/icons" >"$STATE_DIR/icons.log" 2>&1 || return 1 ;;
    esac
    changer=$(find /usr/lib /usr/lib64 /usr/libexec -name plasma-changeicons -type f 2>/dev/null | head -n 1 || true)
    [[ -n "$changer" ]] || return 1
    "$changer" "$theme" >/dev/null 2>&1 || true
    local now
    now=$(read_kde kdeglobals Icons Theme)
    [[ "${now:-breeze}" == "$theme" ]]
}

apply_lock() {
    case "$1" in
        on)  "$SRC_DIR/tools/kosctl" install lockscreen >"$STATE_DIR/lockscreen.log" 2>&1 && fix_lock fresh ;;
        off) "$SRC_DIR/tools/kosctl" uninstall lockscreen >"$STATE_DIR/lockscreen.log" 2>&1 ;;
        *)   apply_qylock "$1" ;;
    esac || return 1
    if [[ "$1" == on || "$1" == off ]]; then forget_qylock; fi
    [[ "$(current_lock)" == "$1" ]]
}

# Ekran blokady NextKDE ma chińskie napisy wpisane na stałe: datę w "zh_CN" i teksty
# bez plików tłumaczeń. Tłumaczymy wgraną kopię, nie źródła: na polskim systemie po
# polsku, na innych po angielsku. Chiński system zostaje bez zmian.
lock_language() {
    case "${LC_ALL:-${LC_MESSAGES:-${LANG:-}}}" in
        pl*) echo pl ;;
        zh*) echo zh ;;
        *) echo en ;;
    esac
}

# chińskie ; angielskie ; polskie (dokładny fragment kodu)
LOCK_TEXTS='Qt.locale("zh_CN");Qt.locale("en_US");Qt.locale("pl_PL")
"dddd M月d日";"dddd, MMMM d";"dddd, d MMMM"
qsTr("正在加载…");qsTr("Loading…");qsTr("Wczytywanie…")
qsTr("播放失败");qsTr("Playback failed");qsTr("Błąd odtwarzania")
qsTr("正在播放");qsTr("Now playing");qsTr("Odtwarzanie")
qsTr("已停止");qsTr("Stopped");qsTr("Zatrzymano")
qsTr("已暂停");qsTr("Paused");qsTr("Wstrzymano")
qsTr("密码错误");qsTr("Wrong password");qsTr("Złe hasło")
qsTr("输入密码");qsTr("Enter password");qsTr("Wpisz hasło")
qsTr("已开启大写锁定");qsTr("Caps Lock is on");qsTr("Caps Lock jest włączony")
qsTr("隐藏密码");qsTr("Hide password");qsTr("Ukryj hasło")
qsTr("显示密码");qsTr("Show password");qsTr("Pokaż hasło")
["一", "二", "三", "四", "五", "六", "日"];["Mo", "Tu", "We", "Th", "Fr", "Sa", "Su"];["pn", "wt", "śr", "cz", "pt", "so", "nd"]
"体感 ";"Feels like ";"Odczuwalna "
"湿度 ";"Humidity ";"Wilgotność "
qsTr("切换用户");qsTr("Switch user");qsTr("Zmień użytkownika")
qsTr("睡眠");qsTr("Sleep");qsTr("Uśpij")
qsTr("休眠");qsTr("Hibernate");qsTr("Hibernuj")
qsTr("注销");qsTr("Log out");qsTr("Wyloguj")
qsTr("重启");qsTr("Restart");qsTr("Uruchom ponownie")
qsTr("关机");qsTr("Shut down");qsTr("Wyłącz")'

chinese_lock() {
    [[ "$(lock_language)" != zh && "$(current_lock)" != off ]] || return 1
    grep -qsF 'Qt.locale("zh_CN")' "$DATA_DIR"/plasma/{shells,look-and-feel}/org.kos.desktop/contents/lockscreen/LockClock.qml
}

translate_lock() {
    chinese_lock || return 0
    local language zh en pl to root dir work rules=()
    language=$(lock_language)
    while IFS=';' read -r zh en pl; do
        to=$en
        if [[ "$language" == pl ]]; then to=$pl; fi
        zh=$(sed 's/[][\\.*^$|]/\\&/g' <<<"$zh")
        rules+=(-e "s|$zh|$to|g")
    done <<<"$LOCK_TEXTS"
    for root in shells look-and-feel; do
        dir="$DATA_DIR/plasma/$root/org.kos.desktop/contents/lockscreen"
        [[ -d "$dir" ]] && work=$(mktemp -d) || continue
        cp "$dir"/*.qml "$work/" && sed -i "${rules[@]}" "$work"/*.qml && replace_qml "$work" "$dir" || true
        rm -rf "$work"
    done
    if chinese_lock; then warn "nie udało się przetłumaczyć ekranu blokady"
    elif [[ "$language" == pl ]]; then ok "przetłumaczono ekran blokady NextKDE na polski"
    else ok "przetłumaczono ekran blokady NextKDE na angielski"; fi
}

# Od Plasmy 6.8 hasło wysłane, zanim system o nie poprosi, przepada, więc blokada NextKDE
# wymagała wpisania go dwa razy. Poprawka pochodzi z NextKDE: PR 541, commit d14754a5
# (GPL-2.0-or-later), jeszcze niewłączony do "main". Gdy będzie, ten krok sam się pominie.
lock_dirs() {
    local root
    for root in shells look-and-feel; do
        root="$DATA_DIR/plasma/$root/org.kos.desktop/contents/lockscreen"
        if [[ -f "$root/WakeAuthentication.qml" && -f "$root/LockScreen.qml" ]]; then echo "$root"; fi
    done
}

patched_lock() {
    # patched_lock KATALOG KOPIA: tworzy poprawione pliki w KOPIA, oryginałów nie rusza
    cp "$1"/{LockScreen,WakeAuthentication}.qml "$2/" 2>/dev/null \
        && password_patch | GIT_CEILING_DIRECTORIES="$(dirname "$2")" git -C "$2" apply 2>/dev/null
}
double_password() {
    [[ "$(current_lock)" != off ]] || return 1
    local dir work found=1
    while read -r dir; do
        if grep -qF 'authenticator.respond(root.entry)' "$dir/LockScreen.qml" \
            && ! grep -qF 'pendingSecret' "$dir/WakeAuthentication.qml"; then
            work=$(mktemp -d) || continue
            if patched_lock "$dir" "$work"; then found=0; fi
            rm -rf "$work"
        fi
    done < <(lock_dirs)
    return "$found"
}

fix_password() {
    double_password || return 0
    local dir work
    while read -r dir; do
        # Na kopii: albo wchodzi cała poprawka, albo blokada zostaje bez zmian.
        work=$(mktemp -d) || continue
        if patched_lock "$dir" "$work"; then replace_qml "$work" "$dir" || true; fi
        rm -rf "$work"
    done < <(lock_dirs)
    if double_password; then warn "nie udało się poprawić podwójnego hasła w ekranie blokady"
    else ok "ekran blokady przyjmuje hasło za pierwszym razem"; fi
}

password_patch() {
    cat <<'KONIEC_POPRAWKI'
--- a/LockScreen.qml
+++ b/LockScreen.qml
@@ -106,10 +106,7 @@ Item {
     Timer {
         id: idleTimer
         interval: 30000
-        onTriggered: {
-            root.entry = ""
-            root.clearPassword()
-        }
+        onTriggered: root.discard()
     }
 
     // PAM messages ("密码错误", hints) are status, not a permanent record.
@@ -149,25 +146,23 @@ Item {
         if (root.entry.length === 0)
             return
         wake()
-        // Identifying the authenticators is what makes the answer below land
-        // in a live PAM conversation. `startAuthenticating()` is idempotent
-        // while one is already running (it returns early on the authenticating
-        // state), and without it `respond()` posts the password into a
-        // conversation that does not exist -- the call is forwarded
-        // unconditionally, so a dead session swallows the secret and the
-        // screen simply never opens. The call in Component.onCompleted is not
-        // enough on its own: the greeter holds a grace period after the lock
-        // engages and refuses to start authenticating during it, which lands
-        // exactly on a theme that only ever asks once at load.
-        authenticator.startAuthenticating()
-        authenticator.respond(root.entry)
+        // Never straight to `authenticator.respond()`: it is forwarded
+        // unconditionally, so a password sent before PAM asks for one is lost
+        // and the screen simply does not open. The request made at load does
+        // not guarantee a prompt either -- the greeter refuses it during the
+        // grace period after the lock engages, and Plasma 6.8 ignores it until
+        // its PAM worker is up. The controller starts the conversation if
+        // there is none and answers once the prompt is there.
+        wakeAuthentication.submit(root.entry)
         root.entry = ""
     }
 
-    // Escape: drop what was typed and ask the greeter to forget a pending
-    // secret. It does not unlock anything and does not blank the screen.
+    // Escape: drop what was typed or is still waiting for the prompt, and ask
+    // the greeter to forget a pending secret. It does not unlock anything and
+    // does not blank the screen.
     function discard() {
         root.entry = ""
+        wakeAuthentication.forget()
         root.clearPassword()
     }
 
@@ -319,7 +314,7 @@ Item {
         // After adopting it, not before: the package builds its own image once
         // it knows how big it is.
         root.syncWallpaperSource()
-        authenticator.startAuthenticating()
+        wakeAuthentication.begin()
         inputField.forceActiveFocus()
     }
 
--- a/WakeAuthentication.qml
+++ b/WakeAuthentication.qml
@@ -8,6 +8,10 @@ import QtQuick
 // User activity may arrive after the load-time start was refused, or after a
 // noninteractive PAM conversation timed out while the password prompt stayed
 // alive. Retry only in response to activity; never keep a camera polling.
+//
+// This also decides when a password may be sent. respond() is forwarded
+// whether or not PAM is waiting for an answer, and Plasma 6.8 drops one that
+// beats the prompt, so a submitted password is held here until the prompt.
 Item {
     id: root
 
@@ -16,6 +20,74 @@ Item {
     property bool unlocked: false
     property var channels: []
 
+    // "none", "prompt" (PAM is waiting for an answer) or "answered" (PAM is
+    // checking one). `backend.state` cannot stand in for this: Plasma 6.8 sets
+    // it to Authenticating even when its worker process was not ready and
+    // nothing was started.
+    property string conversation: "none"
+    property string pendingSecret: ""
+
+    // Every monitor has its own view of the one authenticator, so the prompt
+    // may have been raised before this view existed.
+    function begin() {
+        if (backend.state === 1 && !backend.busy && (backend.promptForSecret || backend.prompt))
+            conversation = "prompt"
+        start()
+    }
+
+    // Returns how long PAM's failure delay still has to run, 0 if none. A
+    // running conversation is left alone: asked again at the prompt, Plasma
+    // 6.8.0 to 6.8.3 queue a second authentication behind the first.
+    function start() {
+        if (unlocked || blocked || conversation !== "none")
+            return 0
+        const now = Date.now()
+        let wait = 0
+        for (const state of channels)
+            wait = Math.max(wait, state.retryAfter - now)
+        if (wait > 0)
+            return wait
+        if (backend.state !== 1) {
+            for (const state of channels)
+                state.failed = false
+        }
+        backend.startAuthenticating()
+        return 0
+    }
+
+    function submit(secret) {
+        if (unlocked)
+            return
+        pendingSecret = secret
+        if (conversation === "prompt")
+            deliver()
+        else
+            start()
+    }
+
+    function deliver() {
+        if (conversation !== "prompt" || pendingSecret.length === 0)
+            return
+        const secret = pendingSecret
+        pendingSecret = ""
+        conversation = "answered"
+        backend.respond(secret)
+    }
+
+    function forget() {
+        pendingSecret = ""
+    }
+
+    function promptRaised(text) {
+        // Switching authenticators notifies too, with an empty text while idle.
+        if (backend.state !== 1 && text.length === 0)
+            return
+        conversation = "prompt"
+        // Not from inside the signal: Plasma 6.8 registers the call it wants
+        // answered only after its handlers have returned.
+        Qt.callLater(root.deliver)
+    }
+
     function channelState(channel) {
         for (const state of channels) {
             if (state.channel === channel)
@@ -38,19 +110,11 @@ Item {
         if (unlocked || blocked)
             return
         const now = Date.now()
-        let wait = 0
         // PamAuthenticators::Authenticating is 1. Starting the whole group in
         // that state is a no-op in Plasma 6.7, even if one channel has failed.
-        if (backend.state !== 1) {
-            for (const state of channels)
-                wait = Math.max(wait, state.retryAfter - now)
-            if (wait <= 0) {
-                for (const state of channels)
-                    state.failed = false
-                backend.startAuthenticating()
-                return
-            }
-        } else {
+        const groupRunning = backend.state === 1
+        let wait = start()
+        if (groupRunning) {
             for (const state of channels) {
                 const channel = state.channel
                 if (!state.failed || !channel || channel.busy)
@@ -78,12 +142,41 @@ Item {
         onTriggered: root.authenticate()
     }
 
+    // Neither the end of the grace period nor a ready worker is announced to
+    // the theme, so ask again -- but only while a password is waiting, which
+    // the lock screen's idle timer bounds.
+    Timer {
+        interval: 100
+        repeat: true
+        running: root.pendingSecret.length > 0 && root.conversation === "none"
+            && !root.blocked && !root.unlocked
+        onTriggered: root.start()
+    }
+
     Connections {
         target: root.backend
 
+        function onPromptChanged() {
+            root.promptRaised(root.backend.prompt)
+        }
+
+        function onPromptForSecretChanged() {
+            root.promptRaised(root.backend.promptForSecret)
+        }
+
+        function onStateChanged() {
+            if (root.backend.state !== 1)
+                root.conversation = "none"
+        }
+
         function onFailed(kind, channel) {
-            if (kind !== 0 && channel)
+            if (kind === 0) {
+                // One rejection must not spend a second attempt by itself.
+                root.conversation = "none"
+                root.forget()
+            } else if (channel) {
                 root.channelState(channel).failed = true
+            }
         }
 
         function onLoginFailedDelayStarted(kind, channel, usecDelay) {
@@ -92,6 +185,7 @@ Item {
 
         function onSucceeded() {
             root.unlocked = true
+            root.forget()
             activityTimer.stop()
             root.channels = []
         }
KONIEC_POPRAWKI
}

# change NAZWA FUNKCJA WARTOŚĆ: nieudany dodatek nie przerywa instalacji NextKDE
change() {
    if "$2" "$3"; then ok "$1: $3"; else FAILED+=("$1"); warn "nie udało się zmienić: $1"; fi
}

apply_appearance() {
    [[ "$WANT_STYLE$WANT_ICONS$WANT_LOCK" != keepkeepkeep ]] || return 0
    step "Zmieniam wygląd"
    mkdir -p "$STATE_DIR"
    if [[ "$WANT_STYLE" != keep ]]; then change "styl aplikacji" apply_style "$WANT_STYLE"; fi
    if [[ "$WANT_ICONS" != keep ]]; then change "ikony" apply_icons "$WANT_ICONS"; fi
    if [[ "$WANT_LOCK"  != keep ]]; then change "ekran blokady" apply_lock "$WANT_LOCK"; fi
}

finish_appearance() {
    local names note=""
    list() { local IFS=,; names="$*"; names=${names//,/, }; }
    if (( ${#FAILED[@]} )); then
        list "${FAILED[@]}"
        if (( APPEARANCE_ONLY )); then die "Nie udało się zmienić: $names. Reszta wyglądu jest ustawiona."; fi
        note="NextKDE jest wgrane, ale nie udało się zmienić: $names. "
    fi
    if (( ${#BROKEN[@]} )); then list "${BROKEN[@]}"; note+="Nie udało się nałożyć poprawek: $names. NextKDE działa bez nich. "; fi
    if (( ${#SKIPPED[@]} )); then list "${SKIPPED[@]}"; note+="Pominięto poprawki, bo NextKDE ma tu już inny kod: $names. "; fi
    if [[ -n "$GUI_ASK" && -n "$note" ]]; then printf '@note %s\n' "${note% }"; fi
}

# ── Bezpieczne nakładanie poprawek ───────────────────────────────────────────
# NextKDE zmienia się codziennie, a poprawki powstały do konkretnych fragmentów kodu.
# Każda ma więc funkcję, która sprawdza, czy błąd nadal tam jest i czy poprawka pasuje.
# Jeśli nie, zostają oryginalne pliki. Zmiany powstają na kopii i trafiają na miejsce
# dopiero po sprawdzeniu składni. Żadna poprawka nie może przerwać instalacji.

# try_fix SPRAWDZENIE POPRAWKA OPIS [fresh]; "fresh" oznacza pliki prosto z NextKDE,
# więc brak błędu znaczy wtedy, że NextKDE samo zmieniło ten kod.
try_fix() {
    if ! "$1"; then
        if [[ "${4:-}" == fresh ]]; then
            SKIPPED+=("$3"); ok "poprawka pominięta: $3 (NextKDE ma tu już inny kod)"
        fi
        return 0
    fi
    "$2" || true
    if "$1"; then BROKEN+=("$3"); fi
    return 0
}

qml_ok() {
    local tool
    for tool in /usr/lib/qt6/bin/qmllint /usr/lib64/qt6/bin/qmllint "$(command -v qmllint6 || true)"; do
        if [[ -x "$tool" ]]; then "$tool" "$1" >/dev/null 2>&1; return; fi
    done
    return 0   # bez narzędzia zostaje samo dopasowanie do znanego kodu
}

# replace_qml KOPIA KATALOG: podmienia pliki tylko wtedy, gdy wszystkie są poprawne.
replace_qml() {
    local work="$1" dir="$2" file name
    for file in "$work"/*.qml; do
        # Gdy narzędzie nie rozumie nawet oryginału, jego wynik nic nie mówi.
        qml_ok "$file" || ! qml_ok "$dir/${file##*/}" || return 1
    done
    for file in "$work"/*.qml; do
        name=${file##*/}
        cp "$file" "$dir/.$name.new" && mv -f "$dir/.$name.new" "$dir/$name" || { rm -f "$dir/.$name.new"; return 1; }
    done
}

# ── Lista aplikacji wracająca na początek ────────────────────────────────────
# Na touchpadzie przewijanie obsługuje KosKineticScroll, ale na końcu listy oddaje gest
# do Qt. Qt nie widziało początku gestu, więc liczy pozycję od zera i lista skacze na
# początek. Po poprawce gest z touchpada na końcu listy po prostu nic nie robi.
# Z tego samego pliku korzystają menu, panele i Ustawienia NextKDE.
scroll_files() {
    local file
    for file in "$CONFIG_DIR/quickshell/kos/Kos/Ui" "$CONFIG_DIR/quickshell/kos/shared/qml" "$DATA_DIR/shared/qml" "$PREFIX_DIR/share/shared/qml"; do
        file="$file/foundation/KosKineticScroll.qml"
        [[ -f "$file" && ! -L "$file" ]] || continue
        # Tylko dokładnie ten fragment, do którego napisano poprawkę.
        [[ "$(grep -cF 'const mode = realPixels || fineAngle ? "pixel" : "wheel";' "$file")" == 1 \
            && "$(grep -cE 'const canScroll(Vertically|Sideways) = ' "$file")" == 2 \
            && "$(grep -A1 -F 'if (!movesVertical && !movesHorizontal)' "$file" | tr -d ' \n')" \
                == 'if(!movesVertical&&!movesHorizontal)returnfalse;' ]] || continue
        printf '%s\n' "$file"
    done | sort -u
}
jumpy_scroll() { [[ -n "$(scroll_files)" ]]; }
fix_scroll() {
    local file work
    while read -r file; do
        work=$(mktemp -d) || continue
        sed '/if (!movesVertical && !movesHorizontal)/{n;s/return false;/return mode === "pixel" \&\& (canScrollVertically || canScrollSideways);/}' \
            "$file" > "$work/${file##*/}" && replace_qml "$work" "${file%/*}" || true
        rm -rf "$work"
    done < <(scroll_files)
    if jumpy_scroll; then warn "nie udało się poprawić przewijania listy aplikacji"
    else ok "lista aplikacji nie wraca na początek przy przewijaniu touchpadem (po ponownym zalogowaniu)"; fi
}

# ── Drganie okien przy minimalizacji ─────────────────────────────────────────
# NextKDE wyłącza animację minimalizacji KDE dopiero po wybraniu stylu w swoich
# Ustawieniach. Po świeżej instalacji działają więc obie naraz i okna drgają.
# Style "none" i "genie" celowo korzystają z animacji KDE, więc ich nie ruszamy.
DOCK_ANIMATION=Effect-kos_dock_window_animation

double_minimize() {
    local style key
    [[ "$(read_kde kwinrc Plugins kos_dock_window_animationEnabled)" == true ]] || return 1
    for key in HideAnimationSelection HideAnimation AnimationStyle; do
        style=$(read_kde kwinrc "$DOCK_ANIMATION" "$key")
        if [[ -n "$style" ]]; then break; fi
    done
    [[ "${style:-scale}" == scale ]] || return 1
    # Squash jest w KDE domyślnie włączony, więc brak wpisu też oznacza "włączony".
    [[ "$(read_kde kwinrc Plugins squashEnabled)" != false || "$(read_kde kwinrc Plugins magiclampEnabled)" == true ]]
}

fix_minimize() {
    double_minimize || return 0
    local effect old
    kwin_bool() { kwriteconfig6 --file kwinrc --group "$1" --key "$2" --type bool "$3"; }
    # Te same wpisy, które robi NextKDE, żeby jego Ustawienia i odinstalowanie
    # umiały przywrócić poprzednie wartości.
    if [[ "$(read_kde kwinrc "$DOCK_ANIMATION" NativeEffectsManaged)" != true ]]; then
        for effect in magiclamp squash; do
            old=$(read_kde kwinrc Plugins "${effect}Enabled")
            kwin_bool "$DOCK_ANIMATION" "Previous-${effect}EnabledPresent" "$([[ -n "$old" ]] && echo true || echo false)"
            kwin_bool "$DOCK_ANIMATION" "Previous-${effect}Enabled" "${old:-false}"
        done
        kwin_bool "$DOCK_ANIMATION" NativeEffectsManaged true
    fi
    kwriteconfig6 --file kwinrc --group "$DOCK_ANIMATION" --key HideAnimationSelection scale
    kwriteconfig6 --file kwinrc --group "$DOCK_ANIMATION" --key HideAnimation scale
    for effect in magiclamp squash; do
        kwin_bool Plugins "${effect}Enabled" false
        # Od razu w tej sesji; bez działającego KWin zadziała po zalogowaniu.
        dbus-send --session --print-reply --reply-timeout=3000 --dest=org.kde.KWin /Effects \
            org.kde.kwin.Effects.unloadEffect "string:$effect" >/dev/null 2>&1 || true
    done
    if double_minimize; then warn "nie udało się wyłączyć podwójnej animacji minimalizacji"
    else ok "wyłączono podwójną animację minimalizacji (okna drgały)"; fi
}

# ── Lagujące okno Ustawień NextKDE ───────────────────────────────────────────
# Przy każdej zmianie rozmiaru Qt Quick czeka na 3 odświeżenia ekranu (przy 60 Hz
# to 20 klatek/s). QSG_NO_VSYNC=1 usuwa to czekanie; obrazu i tak pilnuje KWin.
# Ustawiamy to tylko dla tego programu, małym skryptem w miejscu kos-settings.
# Oryginał zostaje w tym samym katalogu, bo szuka obok siebie innych plików.
SETTINGS_BIN="$PREFIX_DIR/bin/kos-settings"

slow_settings() {
    # Skrypt ma "#!", oryginalny program to ELF. Dowiązania (Nix) zostawiamy.
    [[ -f "$SETTINGS_BIN" && ! -L "$SETTINGS_BIN" && "$(head -c 4 "$SETTINGS_BIN" | tail -c 3)" == ELF ]] || return 1
    # Program, który sam zna tę zmienną, ma już własne rozwiązanie.
    ! LC_ALL=C grep -qaF QSG_NO_VSYNC "$SETTINGS_BIN"
}

fix_settings() {
    slow_settings || return 0
    local wrapper="$SETTINGS_BIN.new"
    cat > "$wrapper" <<'WRAPPER' || { rm -f "$wrapper"; return 1; }
#!/bin/sh
# Dodane przez nextkde-install.sh: płynna zmiana rozmiaru okna Ustawień NextKDE.
export QSG_NO_VSYNC="${QSG_NO_VSYNC-1}"
exec "$(dirname "$(readlink -f "$0")")/kos-settings.bin" "$@"
WRAPPER
    if chmod 755 "$wrapper" && mv -f "$SETTINGS_BIN" "$SETTINGS_BIN.bin" && mv -f "$wrapper" "$SETTINGS_BIN"; then
        ok "przyspieszono zmianę rozmiaru okna Ustawień NextKDE (po ponownym zalogowaniu)"
    else
        [[ -e "$SETTINGS_BIN" ]] || mv -f "$SETTINGS_BIN.bin" "$SETTINGS_BIN"
        rm -f "$wrapper"
        warn "nie udało się przyspieszyć okna Ustawień NextKDE"
    fi
}

# Pełnoekranowe motywy blokady z qylock (Darkkal44, GPL-3.0), z przypiętego commita.
# Są napisane dla SDDM, więc qylock_screen podaje im to, czego oczekują, i przekazuje hasło
# do PAM. Ten kod widzi hasło: przed zmianą QYLOCK_REV trzeba przeczytać różnice w *.qml.
# Motyw jest pobierany dopiero po wybraniu. nazwa ; opis ; MB ; katalog w themes/
QYLOCK_REV="4bf1400a0383695fb6d3e12b28c35f996a3db9a4"
QYLOCK_DIR="$DATA_DIR/nextkde-install/qylock"
QYLOCK_THEMES='hollowknight;Hollow Knight;41;pixel-hollowknight
coffee;Kawiarnia;2;pixel-coffee
cyberpunk;Cyberpunk;9;pixel-cyberpunk
duskcity;Miasto o zmierzchu;3;pixel-dusk-city
emerald;Pokémon Emerald;15;pixel-emerald
munchlax;Munchlax;4;pixel-munchlax
nightcity;Nocne miasto;12;pixel-night-city
rainyroom;Deszczowy pokój;15;pixel-rainyroom
sakura;Sakura;12;pixel-sakura
skyscrapers;Wieżowce;22;pixel-skyscrapers
waterfall;Wodospad;3;pixel-waterfall
forest;Las;53;forest
winter;Zima;18;winter
sword;Miecz;44;sword
dogsamurai;Pies samuraj;16;dog-samurai
field;Pole;2;field
girlcoffee;Dziewczyna z kawą;1;girl-coffee
girlpillow;Dziewczyna z poduszką;1;girl-pillow
manbicycle;Rowerzysta;5;man-bicycle
umbrella;Kobieta z parasolem;3;women-umbrella
genshin;Genshin Impact;52;Genshin
starrail;Honkai: Star Rail;13;star-rail
wuwa;Wuthering Waves;28;wuwa
endfield;Endfield;21;enfield
reverse1;Reverse: 1999 (1);21;R1999_1
reverse2;Reverse: 1999 (2);6;R1999_2
lastofus;The Last of Us;78;last-of-us
nier;NieR: Automata;1;nier-automata
ninesols;Nine Sols;2;ninesols
ninjagaiden;Ninja Gaiden;1;ninja_gaiden
bioshock;BioShock Infinite;2;bioshock-infinite
skyrim;Skyrim;4;skyrim
terraria;Terraria;1;terraria
minecraft;Minecraft;1;minecraft
papermario;Paper Mario;13;paper-mario
osu;osu!;39;osu
osumania;osu!mania;38;osumania
clockneo;Zegar neo-orbital;2;clockwork/neo-orbital
clockorbital;Zegar orbital;1;clockwork/orbital
clocktape;Zegar taśmowy;1;clockwork/tape
material;Material You, jasny;5;material-you
materialdark;Material You, ciemny;5;material-you-dark
nothing;Nothing;1;nothing
windows7;Windows 7;1;windows_7'

qylock_names() { cut -d';' -f1 <<<"$QYLOCK_THEMES" | paste -sd' '; }

# Usuwa pobrane motywy oprócz podanego.
forget_qylock() {
    local dir
    for dir in "$QYLOCK_DIR"/*; do
        if [[ -d "$dir" && "${dir##*/}" != "${1:-}" ]]; then rm -rf "$dir"; fi
    done
}

qylock_modules() {
    local module dir found
    for module in QtMultimedia Qt5Compat/GraphicalEffects Qt/labs/folderlistmodel; do
        found=0
        for dir in /usr/lib/qt6/qml /usr/lib64/qt6/qml /usr/lib/*/qt6/qml; do
            if [[ -d "$dir/$module" ]]; then found=1; fi
        done
        (( found )) || return 1
    done
}

fetch_qylock() {
    local name="$1" path="$2" work theme
    if [[ -f "$QYLOCK_DIR/$name/Main.qml" && "$(cat "$QYLOCK_DIR/$name/.rev" 2>/dev/null)" == "$QYLOCK_REV" ]]; then return 0; fi
    mkdir -p "$QYLOCK_DIR"
    work=$(mktemp -d "$QYLOCK_DIR/.pobieranie.XXXXXX") || return 1
    # Git pobiera tylko pliki tego motywu i sam sprawdza ich sumy względem commita.
    if git -C "$work" init -q \
        && git -C "$work" remote add origin https://github.com/Darkkal44/qylock.git \
        && git -C "$work" fetch -q --depth 1 --filter=blob:none origin "$QYLOCK_REV" \
        && git -C "$work" sparse-checkout set --no-cone "/themes/$path/" /LICENSE \
        && git -C "$work" -c advice.detachedHead=false checkout -q FETCH_HEAD \
        && [[ -f "$work/themes/$path/Main.qml" ]]; then
        theme="$work/themes/$path"
        cp "$work/LICENSE" "$theme/"
        rm -f "$theme"/preview.*
        # Lżejsza wersja filmu (Full HD, 30 klatek zamiast 4K, 60) leży obok skryptu.
        if [[ "$name" == hollowknight && -f "$SCRIPT_DIR/qylock/hollowknight.mp4" ]]; then
            cp "$SCRIPT_DIR/qylock/hollowknight.mp4" "$theme/bg.mp4"
        fi
        # osu! i osu!mania domyślnie odblokowują ekran dopiero po wygranej w grę rytmiczną.
        if [[ -f "$theme/theme.conf" ]]; then sed -i 's/^gameMode=game/gameMode=menu/' "$theme/theme.conf"; fi
        # Moduł SddmComponents jest tylko tam, gdzie zainstalowano SDDM.
        mkdir -p "$theme/SddmComponents"
        printf 'TextConstants 2.0 TextConstants.qml\n' > "$theme/SddmComponents/qmldir"
        printf 'import QtQuick\nQtObject {}\n' > "$theme/SddmComponents/TextConstants.qml"
        find "$theme" -name '*.qml' -exec sed -i 's/^import SddmComponents 2\.0/import "SddmComponents"/' {} +
        printf '%s\n' "$QYLOCK_REV" > "$theme/.rev"
        rm -rf "${QYLOCK_DIR:?}/$name"
        mv "$theme" "$QYLOCK_DIR/$name"
    fi
    rm -rf "$work"
    [[ -f "$QYLOCK_DIR/$name/Main.qml" ]]
}

# theme.conf motywu jako lista pól JavaScript
qylock_config() {
    if [[ ! -f "$1/theme.conf" ]]; then return 0; fi
    sed -n -e 's/\r$//' -e '/^[[:space:]]*[A-Za-z_][A-Za-z0-9_]*[[:space:]]*=/{' \
        -e 's/\\/\\\\/g; s/"/\\"/g' \
        -e 's/^[[:space:]]*\([A-Za-z0-9_]*\)[[:space:]]*=[[:space:]]*\(.*[^[:space:]]\)\{0,1\}[[:space:]]*$/"\1": "\2",/p' -e '}' "$1/theme.conf"
}

apply_qylock() {
    local name="$1" id path="" dir config delay=100 _
    while IFS=';' read -r id _ _ path; do [[ "$id" != "$name" ]] || break; done <<<"$QYLOCK_THEMES"
    [[ "$id" == "$name" ]] || return 1
    # Zwykła blokada NextKDE jest podstawą i zostaje, gdy z motywem coś pójdzie nie tak.
    "$SRC_DIR/tools/kosctl" install lockscreen >"$STATE_DIR/lockscreen.log" 2>&1 || return 1
    fix_lock fresh
    if ! qylock_modules; then
        case "$FAMILY" in
            arch)   pkg_install qt6-multimedia qt6-multimedia-ffmpeg qt6-5compat ;;
            fedora) pkg_install qt6-qtmultimedia qt6-qt5compat ;;
            opensuse) pkg_install qt6-multimedia-imports qt6-qt5compat-imports ;;
            debian) pkg_install qml6-module-qtmultimedia qml6-module-qt5compat-graphicaleffects \
                        qml6-module-qt-labs-folderlistmodel qml6-module-qt-labs-settings ;;
        esac || return 1
        qylock_modules || return 1
    fi
    step "Pobieram motyw ekranu blokady"
    fetch_qylock "$name" "$path" || return 1
    config=$(qylock_config "$QYLOCK_DIR/$name")
    # Tyle trwa animacja odblokowania w tych motywach.
    case "$name" in bioshock) delay=900 ;; clock*|papermario) delay=500 ;; esac
    while read -r dir; do
        qylock_authentication > "$dir/QylockAuthentication.qml" || return 1
        mv "$dir/LockScreen.qml" "$dir/NextKdeLockScreen.qml"
        ln -sfn "$QYLOCK_DIR/$name" "$dir/qylock"
        qylock_screen | CONFIG="$config" DELAY="$delay" awk '
            { while ((i = index($0, "/*CONFIG*/"))) $0 = substr($0, 1, i - 1) ENVIRON["CONFIG"] substr($0, i + 10)
              if ((i = index($0, "100/*DELAY*/"))) $0 = substr($0, 1, i - 1) ENVIRON["DELAY"] substr($0, i + 12)
              print }' > "$dir/LockScreen.qml"
        printf '%s\n' "$name" > "$dir/.qylock"
    done < <(lock_dirs)
    forget_qylock "$name"
}

# Obsługa hasła dla motywów qylock: WakeAuthentication.qml z NextKDE (commit 1c233da)
# z poprawką z PR 541. Własna kopia, żeby zmiany w NextKDE nie zablokowały odblokowania.
qylock_authentication() {
    cat <<'KONIEC_HASLA'
/*
    SPDX-FileCopyrightText: 2026 KOS
    SPDX-License-Identifier: GPL-2.0-or-later
*/

import QtQuick

// User activity may arrive after the load-time start was refused, or after a
// noninteractive PAM conversation timed out while the password prompt stayed
// alive. Retry only in response to activity; never keep a camera polling.
//
// This also decides when a password may be sent. respond() is forwarded
// whether or not PAM is waiting for an answer, and Plasma 6.8 drops one that
// beats the prompt, so a submitted password is held here until the prompt.
Item {
    id: root

    required property var backend
    property bool blocked: false
    property bool unlocked: false
    property var channels: []

    // "none", "prompt" (PAM is waiting for an answer) or "answered" (PAM is
    // checking one). `backend.state` cannot stand in for this: Plasma 6.8 sets
    // it to Authenticating even when its worker process was not ready and
    // nothing was started.
    property string conversation: "none"
    property string pendingSecret: ""

    // Every monitor has its own view of the one authenticator, so the prompt
    // may have been raised before this view existed.
    function begin() {
        if (backend.state === 1 && !backend.busy && (backend.promptForSecret || backend.prompt))
            conversation = "prompt"
        start()
    }

    // Returns how long PAM's failure delay still has to run, 0 if none. A
    // running conversation is left alone: asked again at the prompt, Plasma
    // 6.8.0 to 6.8.3 queue a second authentication behind the first.
    function start() {
        if (unlocked || blocked || conversation !== "none")
            return 0
        const now = Date.now()
        let wait = 0
        for (const state of channels)
            wait = Math.max(wait, state.retryAfter - now)
        if (wait > 0)
            return wait
        if (backend.state !== 1) {
            for (const state of channels)
                state.failed = false
        }
        backend.startAuthenticating()
        return 0
    }

    function submit(secret) {
        if (unlocked)
            return
        pendingSecret = secret
        if (conversation === "prompt")
            deliver()
        else
            start()
    }

    function deliver() {
        if (conversation !== "prompt" || pendingSecret.length === 0)
            return
        const secret = pendingSecret
        pendingSecret = ""
        conversation = "answered"
        backend.respond(secret)
    }

    function forget() {
        pendingSecret = ""
    }

    function promptRaised(text) {
        // Switching authenticators notifies too, with an empty text while idle.
        if (backend.state !== 1 && text.length === 0)
            return
        conversation = "prompt"
        // Not from inside the signal: Plasma 6.8 registers the call it wants
        // answered only after its handlers have returned.
        Qt.callLater(root.deliver)
    }

    function channelState(channel) {
        for (const state of channels) {
            if (state.channel === channel)
                return state
        }
        const state = {channel: channel, failed: false, retryAfter: 0}
        channels.push(state)
        return state
    }

    function request() {
        if (unlocked || blocked || activityTimer.running)
            return
        // Coalesce key/pointer events from one wake without consuming them.
        activityTimer.interval = 50
        activityTimer.start()
    }

    function authenticate() {
        if (unlocked || blocked)
            return
        const now = Date.now()
        // PamAuthenticators::Authenticating is 1. Starting the whole group in
        // that state is a no-op in Plasma 6.7, even if one channel has failed.
        const groupRunning = backend.state === 1
        let wait = start()
        if (groupRunning) {
            for (const state of channels) {
                const channel = state.channel
                if (!state.failed || !channel || channel.busy)
                    continue
                const remaining = state.retryAfter - now
                if (remaining > 0) {
                    wait = wait > 0 ? Math.min(wait, remaining) : remaining
                    continue
                }
                // Leave the password conversation and its pending secret alone.
                state.failed = false
                channel.tryUnlock()
            }
        }
        if (wait > 0) {
            // Complete this user-requested wake after PAM's own delay. A later
            // failure only records state; it cannot schedule another attempt.
            activityTimer.interval = Math.ceil(wait) + 1
            activityTimer.start()
        }
    }

    Timer {
        id: activityTimer
        onTriggered: root.authenticate()
    }

    // Neither the end of the grace period nor a ready worker is announced to
    // the theme, so ask again -- but only while a password is waiting, which
    // the lock screen's idle timer bounds.
    Timer {
        interval: 100
        repeat: true
        running: root.pendingSecret.length > 0 && root.conversation === "none"
            && !root.blocked && !root.unlocked
        onTriggered: root.start()
    }

    Connections {
        target: root.backend

        function onPromptChanged() {
            root.promptRaised(root.backend.prompt)
        }

        function onPromptForSecretChanged() {
            root.promptRaised(root.backend.promptForSecret)
        }

        function onStateChanged() {
            if (root.backend.state !== 1)
                root.conversation = "none"
        }

        function onFailed(kind, channel) {
            if (kind === 0) {
                // One rejection must not spend a second attempt by itself.
                root.conversation = "none"
                root.forget()
            } else if (channel) {
                root.channelState(channel).failed = true
            }
        }

        function onLoginFailedDelayStarted(kind, channel, usecDelay) {
            root.channelState(channel).retryAfter = Date.now() + Math.ceil(usecDelay / 1000)
        }

        function onSucceeded() {
            root.unlocked = true
            root.forget()
            activityTimer.stop()
            root.channels = []
        }
    }
}
KONIEC_HASLA
}

qylock_screen() {
    cat <<'KONIEC_EKRANU'
/*
    Ekran blokady Plasmy, który pokazuje cały motyw z qylock (Darkkal44, GPL-3.0).

    Motywy qylock są napisane dla SDDM. Ten plik podaje im te same obiekty (sddm, config,
    userModel, sessionModel, keyboard), a hasło przekazuje do PAM przez QylockAuthentication. Gdy motyw się nie wczyta, pokazuje zwykły ekran blokady NextKDE.

    SPDX-License-Identifier: GPL-3.0-or-later
*/

import QtQuick
import org.kde.plasma.private.keyboardindicator as KeyboardIndicator
import org.kde.plasma.private.sessions

Item {
    id: root

    // Wymagane przez kscreenlocker_greet
    property bool viewVisible: false
    property string notification
    signal clearPassword()
    signal notificationRepeated()

    readonly property string loginName: typeof kscreenlocker_userName === "string" ? kscreenlocker_userName : ""

    // theme.conf motywu; wpisuje je nextkde-install.sh
    property var config: ({/*CONFIG*/})
    property int exitDelay: 100/*DELAY*/

    property var keyboard: QtObject {
        property bool capsLock: capsLockState.locked
        property bool numLock: numLockState.locked
    }

    property var userModel: ListModel {
        property string lastUser: root.loginName
        property int lastIndex: 0
        function rowCount() { return count }
        function index(row, column) { return row }
        function data(row, role) {
            const user = get(row)
            return !user ? "" : role === Qt.UserRole + 2 ? user.realName : user.name
        }
        Component.onCompleted: append({name: root.loginName, realName: root.loginName, icon: "", homeDir: ""})
    }

    property var sessionModel: ListModel {
        property int lastIndex: 0
        function rowCount() { return count }
        function index(row, column) { return row }
        function data(row, role) { return get(row) ? get(row).name : "" }
        Component.onCompleted: append({name: "Plasma", file: "plasma.desktop"})
    }

    // Bez hostName: po tym motywy poznają, że nie działają w SDDM.
    property var sddm: QtObject {
        signal loginFailed()
        signal loginSucceeded()
        function login(user, password, session) {
            if (password.length === 0)
                return
            idleTimer.restart()
            authentication.submit(password)
        }
        function reboot() { sessions.requestReboot() }
        function powerOff() { sessions.requestShutdown() }
        function suspend() { sessions.suspend() }
    }

    KeyboardIndicator.KeyState { id: capsLockState; key: Qt.Key_CapsLock }
    KeyboardIndicator.KeyState { id: numLockState; key: Qt.Key_NumLock }
    SessionManagement { id: sessions }

    QylockAuthentication {
        id: authentication
        backend: authenticator
        blocked: retryTimer.running
    }

    // Po złym haśle system każe chwilę poczekać, zanim zapyta ponownie.
    Timer {
        id: retryTimer
        interval: 3000
        onTriggered: authentication.begin()
    }

    // Hasło, na które system nie zdążył zapytać, nie zostaje w pamięci.
    Timer {
        id: idleTimer
        interval: 30000
        onTriggered: authentication.forget()
    }

    Timer {
        id: exitTimer
        interval: root.exitDelay
        onTriggered: Qt.quit()
    }

    Connections {
        target: authenticator
        enabled: !fallback.active

        function onFailed(kind) {
            // Inne rodzaje to czytnik linii papilarnych i karta.
            if (kind !== 0)
                return
            retryTimer.restart()
            root.sddm.loginFailed()
        }

        function onSucceeded() {
            root.sddm.loginSucceeded()
            exitTimer.start()
        }
    }

    Rectangle {
        anchors.fill: parent
        color: "black"
    }

    Loader {
        id: theme
        anchors.fill: parent
        focus: true
        source: "qylock/Main.qml"
        onLoaded: {
            item.forceActiveFocus()
            // Motyw zasłania całą tapetę, więc nie ma po co jej rysować.
            if (typeof wallpaper !== "undefined" && wallpaper)
                wallpaper.visible = false
        }
        onStatusChanged: if (status === Loader.Error) fallback.active = true
    }

    Loader {
        id: fallback
        anchors.fill: parent
        active: false
        focus: active
        source: "NextKdeLockScreen.qml"
        onLoaded: item.viewVisible = Qt.binding(() => root.viewVisible)
        Connections {
            target: fallback.item
            ignoreUnknownSignals: true
            function onClearPassword() { root.clearPassword() }
        }
    }

    Component.onCompleted: if (!fallback.active) authentication.begin()
}
KONIEC_EKRANU
}

# Wtyczka okien NextKDE jest wczytywana do każdego programu GTK 3 i podpina się pod
# pokazywanie okien, ale pozwala się wyładować z pamięci. GTK robi to przy starcie
# niektórych programów (np. Spotify) i pierwsze okno wywraca program. Budujemy tę samą
# wtyczkę ze źródeł NextKDE z zakazem wyładowania (nodelete).
GTK_MODULE="$PREFIX_DIR/lib/gtk-3.0/modules/libkos-gtk-window-controls.so"

unsafe_gtk_module() {
    [[ -f "$GTK_MODULE" && ! -L "$GTK_MODULE" ]] && command -v readelf >/dev/null || return 1
    local source="$SRC_DIR/shared/gtk/module/module.c"
    # Bez haczyka albo z jego sprzątaniem lub blokadą wyładowania błędu już nie ma.
    if [[ -f "$source" ]] && { ! grep -q 'g_signal_add_emission_hook' "$source" \
        || grep -qE 'g_module_make_resident|g_signal_remove_emission_hook' "$source"; }; then return 1; fi
    [[ "$(readelf -dW "$GTK_MODULE" 2>/dev/null)" != *NODELETE* ]]
}

fix_gtk_module() {
    unsafe_gtk_module || return 0
    local work built
    work=$(mktemp -d) || return 0
    built="$work/build/libkos-gtk-window-controls.so"
    if cmake -S "$SRC_DIR/shared/gtk/module" -B "$work/build" -DCMAKE_BUILD_TYPE=Release \
            -DCMAKE_MODULE_LINKER_FLAGS=-Wl,-z,nodelete >"$STATE_DIR/gtk-module.log" 2>&1 \
        && cmake --build "$work/build" >>"$STATE_DIR/gtk-module.log" 2>&1 \
        && [[ "$(readelf -Ws "$built")" == *gtk_module_init* ]] \
        && install -m 0755 "$built" "$GTK_MODULE.new"; then
        # Podmiana przez mv nie rusza programów, które mają starą wtyczkę w pamięci.
        mv -f "$GTK_MODULE.new" "$GTK_MODULE" || true
    fi
    rm -rf "$work"
    if unsafe_gtk_module; then warn "nie udało się poprawić wtyczki GTK, Spotify i podobne programy mogą się nie uruchamiać"
    else ok "poprawiono wtyczkę GTK, przez którą nie uruchamiało się np. Spotify"; fi
}

known_issues() { unsafe_gtk_module || crashing_lists || jumpy_scroll || double_minimize || slow_settings || mixed_style || mixed_icons || chinese_lock || double_password; }
# fix_lock [fresh]: poprawki plików zwykłej blokady NextKDE
fix_lock() {
    [[ "$(current_lock)" != off ]] || return 0
    try_fix double_password fix_password "hasło w ekranie blokady" "${1:-}"
    if [[ "$(lock_language)" != zh ]]; then try_fix chinese_lock translate_lock "tłumaczenie ekranu blokady" "${1:-}"; fi
}
# fix_known_issues [fresh]: "fresh" zaraz po wgraniu nowego NextKDE
fix_known_issues() {
    try_fix double_minimize fix_minimize "animacja minimalizacji"   # to ustawienie, nie plik
    try_fix slow_settings fix_settings "szybkość okna Ustawień" "${1:-}"
    try_fix unsafe_gtk_module fix_gtk_module "wtyczka GTK (Spotify)" "${1:-}"
    try_fix jumpy_scroll fix_scroll "przewijanie touchpadem" "${1:-}"
    try_fix crashing_lists fix_scrollbars "paski przewijania (Dolphin)"   # to ustawienie motywu
    fix_lock
    # Ponowne ustawienie tego samego wyglądu dobiera wersję jasną albo ciemną.
    if [[ "$WANT_STYLE" == keep ]] && mixed_style; then WANT_STYLE=whitesur; fi
    if [[ "$WANT_ICONS" == keep ]] && mixed_icons; then WANT_ICONS=whitesur; fi
}

start_desktop() {
    if (( ! DO_START )) || [[ -z "${WAYLAND_DISPLAY:-}" ]]; then return 0; fi
    step "Uruchamiam NextKDE"
    if ./tools/kosctl start >"$STATE_DIR/start.log" 2>&1; then
        sleep 5
    else
        warn "Nie udało się uruchomić od razu. Dziennik: $STATE_DIR/start.log"
    fi
    local unit
    for unit in kos-platform kos-data kos-shell; do
        if systemctl --user is-active --quiet "$unit"; then ok "$unit działa"
        else warn "$unit nie działa. Szczegóły: journalctl --user -u $unit"; fi
    done
}

uninstall() {
    [[ -x "$SRC_DIR/tools/kosctl" ]] || die "Nie znaleziono $SRC_DIR/tools/kosctl, więc nie ma czym odinstalować."
    ask "Odinstalować NextKDE i przywrócić zwykłą Plasmę?" || die "Przerwano."
    start_sudo
    "$SRC_DIR/tools/kosctl" uninstall
    rm -f "$SETTINGS_BIN.bin"
    forget_qylock
    printf '\n%sGotowe. Wyloguj się i zaloguj ponownie.%s\n' "$BOLD" "$RESET"
}

main() {
    while (( $# )); do
        case "$1" in
            --check) CHECK_ONLY=1 ;;
            --password-tries) password_tries; exit 0 ;;   # dla okna hasła
            -y|--yes) ASSUME_YES=1 ;;
            --force) FORCE=1 ;;
            --appearance-only) APPEARANCE_ONLY=1 ;;
            --style|--icons|--lockscreen)
                local allowed="whitesur breeze keep"
                if [[ "$1" == --icons ]]; then allowed="whitesur papirus breeze keep"; fi
                if [[ "$1" == --lockscreen ]]; then allowed="on off keep $(qylock_names)"; fi
                [[ $# -ge 2 && " $allowed " == *" ${2:-} "* ]] || die "$1: dozwolone wartości to $allowed"
                case "$1" in --style) WANT_STYLE=$2 ;; --icons) WANT_ICONS=$2 ;; *) WANT_LOCK=$2 ;; esac
                shift ;;
            --no-start) DO_START=0 ;;
            --uninstall) DO_UNINSTALL=1 ;;
            -h|--help) usage; exit 0 ;;
            *) usage >&2; die "Nieznana opcja: $1" ;;
        esac
        shift
    done
    (( EUID != 0 )) || die "Uruchom skrypt jako zwykły użytkownik, bez sudo."
    trap stop_sudo_keepalive EXIT

    if (( DO_UNINSTALL )); then uninstall; exit 0; fi

    check_system
    if (( CHECK_ONLY )); then
        print_state
        printf '\n%sTen komputer spełnia wymagania.%s Niczego nie zmieniono.\n' "$BOLD" "$RESET"
        exit 0
    fi

    local default=keep
    if [[ -z "$(installed_revision)" ]]; then
        (( ! APPEARANCE_ONLY )) || die "NextKDE nie jest zainstalowane. Uruchom skrypt bez --appearance-only."
        default=whitesur
    fi
    WANT_STYLE=${WANT_STYLE:-$default}
    WANT_ICONS=${WANT_ICONS:-$default}
    if [[ "$default" == whitesur ]]; then WANT_LOCK=${WANT_LOCK:-hollowknight}; fi
    WANT_LOCK=${WANT_LOCK:-keep}

    install_bootstrap
    if (( APPEARANCE_ONLY )); then
        backup_settings
        fix_known_issues
        apply_appearance
        finish_appearance
        printf '\n%sZmiany zastosowane.%s Otwarte aplikacje mogą wymagać ponownego uruchomienia.\n' "$BOLD" "$RESET"
        exit 0
    fi

    fetch_source
    if (( ! FORCE )) && [[ "$(installed_revision)" == "$(git rev-parse HEAD)" ]] && plugins_match_kwin; then
        fix_known_issues
        apply_appearance
        finish_appearance
        printf '\n%sNextKDE jest już aktualne.%s\n' "$BOLD" "$RESET"
        exit 0
    fi

    step "Pakiety"
    install_packages
    build_and_install
    fix_known_issues fresh
    # Aktualizacja NextKDE nie odświeża wcześniej włączonego ekranu blokady.
    if [[ "$WANT_LOCK" == keep && "$(current_lock)" != off ]]; then WANT_LOCK=$(current_lock); fi
    apply_appearance
    start_desktop
    finish_appearance

    printf '\n%sGotowe. Zapisz otwarte rzeczy, wyloguj się i zaloguj ponownie.%s\n' "$BOLD" "$RESET"
    printf 'Dopiero wtedy KWin wczyta efekty, a NextKDE zastąpi panele Plasmy.\n'
    printf 'Aby zaktualizować NextKDE (także po aktualizacji KWin), uruchom ten skrypt ponownie.\n'
}

main "$@"
