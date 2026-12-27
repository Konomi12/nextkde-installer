#!/usr/bin/env bash
# Pełny test w piaskownicy (Arch/CachyOS z Plasmą; potrzebuje bubblewrap, internetu i kilku minut).
# Test okna wymaga wcześniejszego appimage/build.sh.
set -uo pipefail
root=$(cd "$(dirname "$0")/.." && pwd); code=0
clean() { [[ -d "$root/.sandbox" ]] && chmod -R u+w "$root/.sandbox" && rm -rf "$root/.sandbox"; return 0; }
quiet() { grep -vE '^dbus-daemon|propagateSizeHints'; }
bash -n "$root/nextkde-install.sh" || exit 1
clean; echo "== skrypt"; "$root/tests/sandbox.sh" bash /tmp/tests/script.sh 2>&1 | quiet; (( PIPESTATUS[0] )) && code=1
if [[ -d "$root/.appimage-build/AppDir" ]]; then
    clean; echo "== okno"; "$root/tests/sandbox.sh" /tmp/app/python/bin/python3 -I -B /tmp/tests/window.py 2>&1 | quiet; (( PIPESTATUS[0] )) && code=1
else echo "pominięto test okna: najpierw uruchom appimage/build.sh"; fi
(( code )) && echo "TESTY NIE PRZESZŁY" || echo "TESTY PRZESZŁY"
exit $code
