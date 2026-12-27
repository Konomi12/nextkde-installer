#!/usr/bin/env bash
# Buduje NextKDE-Installer-x86_64.AppImage. Potrzebuje tylko python3 i internetu;
# resztę pobiera do .appimage-build (można go usunąć po zbudowaniu).
#   appimage/build.sh [katalog roboczy] [plik wynikowy]
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd); root=$(dirname "$here")
work=${1:-$root/.appimage-build}; mkdir -p "$work"; work=$(cd "$work" && pwd)
out=$(realpath -m "${2:-$root/NextKDE-Installer-x86_64.AppImage}")
python3 -I "$here/deps.py" "$work"
if [[ ! -d "$work/site" ]]; then
    "$work/py/python/bin/python3" -m pip install --quiet --disable-pip-version-check \
        --only-binary=:all: --target "$work/site" PySide6-Essentials==6.12.1
fi
app="$work/AppDir"; rm -rf "$app"; mkdir -p "$app/python"
cp -a "$work/py/python/." "$app/python/"
cd "$app/python"
rm -rf include share lib/tcl* lib/tk* lib/itcl* lib/thread* lib/pkgconfig lib/libtcl* lib/libtk* bin/{pip,idle,pydoc,2to3}* bin/*-config
rm -rf lib/python3.*/{test,tkinter,idlelib,ensurepip,turtledemo,lib2to3,pydoc_data,config-*,site-packages}
rm -f lib/python3.*/lib-dynload/_tkinter*
site=$(echo lib/python3.*)/site-packages; mkdir -p "$site/PySide6/Qt/lib" "$site/PySide6/Qt/plugins"
src="$work/site"
cp -a "$src/shiboken6" "$site/"
cp -a "$src"/PySide6/{__init__.py,_config.py,support,QtCore.abi3.so,QtGui.abi3.so,QtWidgets.abi3.so} "$site/PySide6/"
cp -a "$src"/PySide6/libpyside6.abi3.so* "$site/PySide6/"
for lib in Core Gui Widgets DBus XcbQpa WaylandClient OpenGL; do cp -a "$src/PySide6/Qt/lib/libQt6$lib.so.6" "$site/PySide6/Qt/lib/"; done
cp -a "$src"/PySide6/Qt/lib/libicu*.so* "$site/PySide6/Qt/lib/"
for plugin in platforms/libqwayland platforms/libqxcb platforms/libqoffscreen platformthemes/libqxdgdesktopportal \
        wayland-shell-integration/libxdg-shell platforminputcontexts/libcomposeplatforminputcontextplugin imageformats/libqjpeg; do
    mkdir -p "$site/PySide6/Qt/plugins/${plugin%/*}"
    cp -a "$src/PySide6/Qt/plugins/$plugin"*.so "$site/PySide6/Qt/plugins/${plugin%/*}/"
done
find . -name '__pycache__' -prune -exec rm -rf {} + ; find . -name '*.pyi' -delete
# -B i -f: bez nich w plikach .pyc zostaje ścieżka z komputera, na którym powstał AppImage.
"$app/python/bin/python3" -I -B -m compileall -q -f --invalidation-mode unchecked-hash lib >/dev/null || true
if grep -rqF --include='*.pyc' "$work" "$app"; then echo "W plikach .pyc została ścieżka z tego komputera." >&2; exit 1; fi
cp -a "$here"/{app.py,AppRun,bin,logo.png,logo-dark.png,arrow.png,nextkde-installer.desktop} "$app/"
cp "$here/../nextkde-install.sh" "$app/"; cp -r "$here/../qylock" "$app/"
cp "$here/logo.png" "$app/nextkde-installer.png"; ln -sf nextkde-installer.png "$app/.DirIcon"
ARCH=x86_64 "$work/dl/appimagetool" --appimage-extract-and-run --no-appstream --runtime-file "$work/dl/runtime" "$app" "$out"
