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
run --yes; is "świeża instalacja: kod wyjścia" $? 0
is "stan po instalacji" "$(state)" current
is "styl" "$(get kdeglobals KDE widgetStyle)" kvantum
[[ "$(get kdeglobals Icons Theme)" == WhiteSur* ]]; is "ikony WhiteSur" $? 0
is "squash wyłączony" "$(get kwinrc Plugins squashEnabled)" false
is "kos-settings to nasz skrypt" "$(head -c 2 "$bin")" '#!'

kwriteconfig6 --file kwinrc --group Plugins --key squashEnabled --delete
is "wykrywa podwójną animację" "$(state)" jitter
run --appearance-only; is "naprawia ją" "$(state)" current
rm "$bin"; cp "$bin.bin" "$bin"   # to samo robi aktualizacja przez kosctl
is "wykrywa nadpisane kos-settings" "$(state)" jitter
run --appearance-only; is "naprawia je" "$(state)" current
for style in none genie; do
    kwriteconfig6 --file kwinrc --group "$anim" --key HideAnimationSelection "$style"
    kwriteconfig6 --file kwinrc --group Plugins --key squashEnabled --delete
    is "styl $style zostaje bez zmian" "$(state)" current
done
kwriteconfig6 --file kwinrc --group "$anim" --key HideAnimationSelection scale

run --appearance-only --style breeze --icons breeze --lockscreen on; is "zmiana wyglądu: kod wyjścia" $? 0
is "styl Breeze" "$(get kdeglobals KDE widgetStyle)" Breeze
[[ -d "$HOME/.local/share/plasma/shells/org.kos.desktop/contents/lockscreen" ]]; is "ekran blokady włączony" $? 0
run --style zly; is "zła opcja: błąd" $? 1

run --uninstall --yes; is "odinstalowanie: kod wyjścia" $? 0
is "stan po odinstalowaniu" "$(state)" none
is "nic nie zostało po kos-settings" "$(find "$HOME/.local/bin" -name 'kos-settings*' | wc -l)" 0
is "squash przywrócony" "$(get kwinrc Plugins squashEnabled)" ""
exit $bad
