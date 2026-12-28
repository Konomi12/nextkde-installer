#!/usr/bin/env bash
# Uruchamia polecenie w piaskownicy bubblewrap: system tylko do odczytu, osobny katalog
# domowy (.sandbox/home), a sudo i pacman to atrapy z tests/stubs. Pulpit użytkownika
# jest niewidoczny. W środku: /tmp/i.sh = skrypt, /tmp/app = rozpakowany AppImage,
# /tmp/tests = ten katalog, /tmp/state = .sandbox/state (tu lądują zrzuty okna).
#   tests/sandbox.sh polecenie [argumenty]
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$root/.sandbox/home" "$root/.sandbox/state"
app=(); [[ -d "$root/.appimage-build/AppDir" ]] && app=(--ro-bind "$root/.appimage-build/AppDir" /tmp/app)
# Pakiety, których nie ma w systemie (opis w AGENTS.md)
extra=(); [[ -d "$root/.sandbox-extra/usr" ]] && extra=(--overlay-src /usr --overlay-src "$root/.sandbox-extra/usr" --ro-overlay /usr --ro-bind "$root/.sandbox-extra/pkg" /tmp/extra-pkg)
exec bwrap --clearenv --ro-bind / / --dev /dev --proc /proc --tmpfs /tmp --tmpfs /run \
    --ro-bind-try /run/systemd/resolve /run/systemd/resolve \
    --bind "$root/.sandbox/home" "$HOME" --bind "$root/.sandbox/state" /tmp/state \
    --ro-bind "$root/nextkde-install.sh" /tmp/i.sh --ro-bind "$root/tests" /tmp/tests "${app[@]}" "${extra[@]}" \
    --unshare-pid --die-with-parent --setenv HOME "$HOME" --setenv USER "$USER" --setenv LANG C.UTF-8 \
    --setenv PATH /tmp/tests/stubs:/usr/bin --setenv QT_QPA_PLATFORM offscreen --setenv KOS_SKIP_SYSTEMD 1 \
    dbus-run-session -- "$@"
