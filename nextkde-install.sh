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
WANT_LOCK=""      # on | off | keep
FAILED=()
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
  --lockscreen S  ekran blokady NextKDE: on, off, keep
                Przy pierwszej instalacji domyślnie whitesur + whitesur, bez ekranu
                blokady; przy aktualizacji wygląd zostaje bez zmian.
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

start_sudo() {
    [[ -z "$SUDO_KEEPALIVE_PID" ]] || return 0
    step "Uprawnienia administratora"
    printf '  Hasło jest potrzebne do pakietów i wtyczek KWin w /usr.\n'
    as_root -v || die "Nie udało się uzyskać uprawnień sudo."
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
    if slow_settings; then warn "okno Ustawień NextKDE może lagować przy zmianie rozmiaru"; fi
    ok "wygląd: styl $(current_style), ikony $(current_icons), ekran blokady NextKDE $(current_lock)"
    if [[ -n "$GUI_ASK" ]]; then
        printf '@state %s\n@style %s\n@icons %s\n@lock %s\n' "$state" "$(current_style)" "$(current_icons)" "$(current_lock)"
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
    if [[ -d "$DATA_DIR/plasma/shells/org.kos.desktop/contents/lockscreen" ]]; then echo on; else echo off; fi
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
            set_widget_style kvantum ;;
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
        on)  "$SRC_DIR/tools/kosctl" install lockscreen >"$STATE_DIR/lockscreen.log" 2>&1 ;;
        off) "$SRC_DIR/tools/kosctl" uninstall lockscreen >"$STATE_DIR/lockscreen.log" 2>&1 ;;
    esac || return 1
    [[ "$(current_lock)" == "$1" ]]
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
    (( ${#FAILED[@]} )) || return 0
    local names
    names=$(printf '%s, ' "${FAILED[@]}"); names=${names%, }
    if (( APPEARANCE_ONLY )); then die "Nie udało się zmienić: $names. Reszta wyglądu jest ustawiona."; fi
    if [[ -n "$GUI_ASK" ]]; then printf '@note NextKDE jest wgrane, ale nie udało się zmienić: %s.\n' "$names"; fi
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
    [[ -f "$SETTINGS_BIN" && ! -L "$SETTINGS_BIN" && "$(head -c 4 "$SETTINGS_BIN" | tail -c 3)" == ELF ]]
}

fix_settings() {
    slow_settings || return 0
    local wrapper="$SETTINGS_BIN.new"
    cat > "$wrapper" <<'WRAPPER'
#!/bin/sh
# Dodane przez nextkde-install.sh: płynna zmiana rozmiaru okna Ustawień NextKDE.
export QSG_NO_VSYNC="${QSG_NO_VSYNC-1}"
exec "$(dirname "$(readlink -f "$0")")/kos-settings.bin" "$@"
WRAPPER
    chmod 755 "$wrapper"
    if mv -f "$SETTINGS_BIN" "$SETTINGS_BIN.bin" && mv -f "$wrapper" "$SETTINGS_BIN"; then
        ok "przyspieszono zmianę rozmiaru okna Ustawień NextKDE (po ponownym zalogowaniu)"
    else
        [[ -e "$SETTINGS_BIN" ]] || mv -f "$SETTINGS_BIN.bin" "$SETTINGS_BIN"
        rm -f "$wrapper"
        warn "nie udało się przyspieszyć okna Ustawień NextKDE"
    fi
}

known_issues() { double_minimize || slow_settings || mixed_style || mixed_icons; }
fix_known_issues() {
    fix_minimize
    fix_settings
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
    printf '\n%sGotowe. Wyloguj się i zaloguj ponownie.%s\n' "$BOLD" "$RESET"
}

main() {
    while (( $# )); do
        case "$1" in
            --check) CHECK_ONLY=1 ;;
            -y|--yes) ASSUME_YES=1 ;;
            --force) FORCE=1 ;;
            --appearance-only) APPEARANCE_ONLY=1 ;;
            --style|--icons|--lockscreen)
                local allowed="whitesur breeze keep"
                if [[ "$1" == --icons ]]; then allowed="whitesur papirus breeze keep"; fi
                if [[ "$1" == --lockscreen ]]; then allowed="on off keep"; fi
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
    fix_known_issues
    # Aktualizacja NextKDE nie odświeża wcześniej włączonego ekranu blokady.
    if [[ "$WANT_LOCK" == keep && "$(current_lock)" == on ]]; then WANT_LOCK=on; fi
    apply_appearance
    start_desktop
    finish_appearance

    printf '\n%sGotowe. Zapisz otwarte rzeczy, wyloguj się i zaloguj ponownie.%s\n' "$BOLD" "$RESET"
    printf 'Dopiero wtedy KWin wczyta efekty, a NextKDE zastąpi panele Plasmy.\n'
    printf 'Aby zaktualizować NextKDE (także po aktualizacji KWin), uruchom ten skrypt ponownie.\n'
}

main "$@"
