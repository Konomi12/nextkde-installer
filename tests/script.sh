#!/usr/bin/env bash
# Uruchamiane w piaskownicy przez tests/run.sh. Buduje prawdziwe NextKDE z main.
set -uo pipefail
bad=0
is() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; else echo "ŹLE  $1: jest [$2], ma być [$3]"; bad=1; fi; }
get() { kreadconfig6 --file "$1" --group "$2" --key "$3"; }
run() { bash /tmp/i.sh "$@" >/tmp/state/out.log 2>&1; }
state() { NEXTKDE_ASK_CMD=/usr/bin/false bash /tmp/i.sh --check 2>/dev/null | sed -n 's/^@state //p'; }
bin="$HOME/.local/bin/kos-settings"; anim=Effect-kos_dock_window_animation

is "stan przed instalacją" "$(state)" none
tries() { echo "$*" > /tmp/state/faillock; bash /tmp/i.sh --password-tries | sed -E 's/ (59.|600)$/ blokada/'; }
is "licznik haseł: brak prób" "$(tries)" "0 3 0"
is "licznik haseł: jedna próba" "$(tries 5)" "1 3 0"
is "licznik haseł: konto zablokowane" "$(tries 9 6 3)" "3 3 blokada"
is "licznik haseł: blokada minęła" "$(tries 700 650 620)" "0 3 0"
rm /tmp/state/faillock
run --yes; is "świeża instalacja: kod wyjścia" $? 0
is "stan po instalacji" "$(state)" current
is "styl" "$(get kdeglobals KDE widgetStyle)" kvantum
[[ "$(get kdeglobals Icons Theme)" == WhiteSur* ]]; is "ikony WhiteSur" $? 0
is "squash wyłączony" "$(get kwinrc Plugins squashEnabled)" false
lock="$HOME/.local/share/plasma/shells/org.kos.desktop/contents/lockscreen"; themes="$HOME/.local/share/nextkde-install/qylock"
is "motyw blokady po świeżej instalacji" "$(cat "$lock/.qylock")" hollowknight
[[ -f "$lock/qylock/Main.qml" && -f "$lock/NextKdeLockScreen.qml" ]]; is "pliki motywu blokady" $? 0
is "ustawienia motywu wpisane do ekranu" "$(grep -c '"font": "PixelifySans"' "$lock/LockScreen.qml")" 1
is "motyw nie wymaga modułu SDDM" "$(grep -rl 'import SddmComponents' "$themes" --include=*.qml | wc -l)" 0
is "motyw ma własną obsługę hasła" "$(grep -c 'function submit' "$lock/QylockAuthentication.qml")" 1
run --appearance-only --lockscreen coffee; is "zmiana motywu blokady" "$? $(cat "$lock/.qylock") $(ls "$themes")" "0 coffee coffee"
is "kos-settings to nasz skrypt" "$(head -c 2 "$bin")" '#!'

kwriteconfig6 --file kwinrc --group Plugins --key squashEnabled --delete
is "wykrywa podwójną animację" "$(state)" jitter
run --appearance-only; is "naprawia ją" "$(state)" current
rm "$bin"; cp "$bin.bin" "$bin"   # to samo robi aktualizacja przez kosctl
is "wykrywa nadpisane kos-settings" "$(state)" jitter
run --appearance-only; is "naprawia je" "$(state)" current
module="$HOME/.local/lib/gtk-3.0/modules/libkos-gtk-window-controls.so"
stays() { readelf -dW "$module" | grep -c NODELETE; }
is "wtyczka GTK zostaje w pamięci" "$(stays)" 1
cp "$HOME/NextKde/.build/kosctl/apps/settings/gtk-module/libkos-gtk-window-controls.so" "$module"
is "wykrywa wtyczkę GTK po aktualizacji" "$(state)" jitter
run --appearance-only; is "naprawia ją" "$(state) $(stays)" "current 1"
scrolls=("$HOME"/.config/quickshell/kos/{Kos/Ui,shared/qml}/foundation/KosKineticScroll.qml "$HOME/.local/share/shared/qml/foundation/KosKineticScroll.qml")
is "przewijanie poprawione wszędzie" "$(grep -lF 'return mode === "pixel" &&' "${scrolls[@]}" | wc -l)" 3
cp "$HOME/NextKde/shared/qml/foundation/KosKineticScroll.qml" "${scrolls[0]}"
is "wykrywa przewijanie po aktualizacji" "$(state)" jitter
run --appearance-only; is "naprawia je" "$(state) $(cmp "${scrolls[0]}" "${scrolls[1]}" && echo tak)" "current tak"

theme="$HOME/.config/Kvantum/WhiteSur-opaque"
bars() { cat "$theme"/*.kvconfig | grep -cx 'scrollbar_in_view=true'; }
is "paski przewijania poprawione od razu" "$(bars)" 2
sed -i 's/^scrollbar_in_view=true$/scrollbar_in_view=false/' "$theme"/*.kvconfig   # starszy instalator
is "wykrywa paski, przez które pada Dolphin" "$(state)" jitter
run --appearance-only; is "naprawia je" "$(state) $(bars)" "current 2"
sed -i 's/^scrollbar_in_view=.*/scrollbar_in_view=inaczej/' "$theme"/*.kvconfig
is "zmieniony motyw to nie usterka" "$(state)" current
sed -i 's/^scrollbar_in_view=.*/scrollbar_in_view=true/' "$theme"/*.kvconfig

# NextKDE zmieniło kod: poprawka ma się pominąć, a pliki zostać nietknięte
sed 's/if (!movesVertical && !movesHorizontal)/if (nothingMoves())/' "$HOME/NextKde/shared/qml/foundation/KosKineticScroll.qml" > /tmp/state/nowy.qml
cp /tmp/state/nowy.qml "${scrolls[0]}"
is "zmieniony kod przewijania to nie usterka" "$(state)" current
run --appearance-only; is "i zostaje bez zmian" "$? $(cmp "${scrolls[0]}" /tmp/state/nowy.qml && echo tak)" "0 tak"
cp "${scrolls[1]}" "${scrolls[0]}"
# Poprawka, która dałaby zepsuty plik, nie może wejść
eval "$(sed -n '/^qml_ok() {/,/^}/p; /^replace_qml() {/,/^}/p' /tmp/i.sh)"
mkdir -p /tmp/state/{kopia,cel}; cp "${scrolls[1]}" /tmp/state/cel/A.qml; sed 's/return false;/return (;/' "${scrolls[1]}" > /tmp/state/kopia/A.qml
replace_qml /tmp/state/kopia /tmp/state/cel; is "zepsuty plik odrzucony" "$? $(cmp /tmp/state/cel/A.qml "${scrolls[1]}" && echo tak)" "1 tak"
for style in none genie; do
    kwriteconfig6 --file kwinrc --group "$anim" --key HideAnimationSelection "$style"
    kwriteconfig6 --file kwinrc --group Plugins --key squashEnabled --delete
    is "styl $style zostaje bez zmian" "$(state)" current
done
kwriteconfig6 --file kwinrc --group "$anim" --key HideAnimationSelection scale

# Ciemny motyw bez "dark" w nazwie musi dać ciemny WhiteSur
kv() { get "$HOME/.config/Kvantum/kvantum.kvconfig" General theme; }
sed 's/^\(Name\|ColorScheme\)=.*/\1=Hallownest/' /usr/share/color-schemes/BreezeDark.colors > "$HOME/.local/share/color-schemes/Hallownest.colors"
plasma-apply-colorscheme Hallownest >/dev/null 2>&1
is "ciemny motyw o dowolnej nazwie jest ustawiony" "$(get kdeglobals General ColorScheme)" Hallownest
is "wykrywa jasny WhiteSur w ciemnym motywie" "$(state)" jitter
run --appearance-only
is "naprawia styl" "$(kv)" WhiteSur-opaqueDark
is "naprawia kolory" "$(get kdeglobals General ColorScheme)" WhiteSurDark
is "naprawia ikony" "$(get kdeglobals Icons Theme)" WhiteSur-dark
is "nic więcej do naprawy" "$(state)" current
plasma-apply-colorscheme BreezeLight >/dev/null 2>&1   # przełącznik jasny/ciemny w NextKDE
run --appearance-only; is "po przełączeniu na jasny" "$(kv) $(get kdeglobals Icons Theme)" "WhiteSur-opaque WhiteSur-light"

run --appearance-only --style breeze --icons breeze --lockscreen on; is "zmiana wyglądu: kod wyjścia" $? 0
is "styl Breeze" "$(get kdeglobals KDE widgetStyle)" Breeze
[[ -d "$lock" && ! -e "$lock/.qylock" ]]; is "zwykła blokada NextKDE" $? 0
is "motyw usunięty z dysku" "$(ls "$themes")" ""
# Ekran blokady: angielski domyślnie, polski na polskim systemie, bez chińskich resztek w kodzie
leftovers() { sed -E 's#(^|[[:space:]])//.*##' "$lock"/*.qml | grep -cP '[\x{3000}-\x{9fff}]'; }
is "blokada po angielsku" "$(grep -c 'qsTr("Show password")' "$lock/LockScreen.qml")" 1
is "bez chińskich resztek (en)" "$(leftovers)" 0
LANG=pl_PL.UTF-8 run --appearance-only --lockscreen on
is "blokada po polsku" "$(grep -c 'qsTr("Pokaż hasło")' "$lock/LockScreen.qml")" 1
is "bez chińskich resztek (pl)" "$(leftovers)" 0
"$HOME/NextKde/tools/kosctl" install lockscreen >/dev/null 2>&1   # tak nadpisuje ją aktualizacja
is "wykrywa chińską blokadę" "$(state)" jitter
run --appearance-only; is "tłumaczy ją" "$(state)" current
held() { grep -l pendingSecret "$HOME"/.local/share/plasma/{shells,look-and-feel}/org.kos.desktop/contents/lockscreen/WakeAuthentication.qml | wc -l; }
is "hasło czeka na pytanie systemu" "$(held)" 2
is "nie wysyła hasła za wcześnie" "$(grep -c 'authenticator.respond(root.entry)' "$lock/LockScreen.qml")" 0
LANG=zh_CN.UTF-8 run --appearance-only --lockscreen on
is "poprawka hasła też na chińskim" "$(held)" 2
is "chiński system bez zmian" "$(grep -c 'qsTr("显示密码")' "$lock/LockScreen.qml")" 1

# Nowa blokada w NextKDE, do której poprawka hasła nie pasuje
source_lock="$HOME/NextKde/apps/lockscreen/contents/lockscreen"
sed -i 's/property var channels: \[\]/property var channels: [ ]/; s/function request()/function wake()/' "$source_lock/WakeAuthentication.qml"
git -C "$HOME/NextKde" -c user.name=test -c user.email=test@localhost commit --quiet --all --message "nowa blokada"
NEXTKDE_ASK_CMD=/usr/bin/false run --appearance-only --lockscreen on
is "niepasująca poprawka nie przerywa" "$? $(grep -c '^@note Pominięto poprawki.*hasło w ekranie blokady' /tmp/state/out.log)" "0 1"
is "plik blokady zostaje oryginalny" "$(cmp "$lock/WakeAuthentication.qml" "$source_lock/WakeAuthentication.qml" && echo tak)" tak
is "to nie jest usterka" "$(state)" current
run --appearance-only --lockscreen coffee
is "motyw działa mimo nowej blokady" "$? $(cat "$lock/.qylock") $(grep -c 'function submit' "$lock/QylockAuthentication.qml")" "0 coffee 1"
git -C "$HOME/NextKde" reset --quiet --hard HEAD~1

run --appearance-only --lockscreen clockorbital; is "motyw z podkatalogu" "$? $(cat "$lock/.qylock")" "0 clockorbital"
run --appearance-only --lockscreen off; is "zwykła blokada Plasmy" "$? $([[ -d "$lock" ]]; echo $?) $(ls "$themes")" "0 1 "
run --style zly; is "zła opcja: błąd" $? 1

run --uninstall --yes; is "odinstalowanie: kod wyjścia" $? 0
is "stan po odinstalowaniu" "$(state)" none
is "nic nie zostało po kos-settings" "$(find "$HOME/.local/bin" -name 'kos-settings*' | wc -l)" 0
is "squash przywrócony" "$(get kwinrc Plugins squashEnabled)" ""
exit $bad
