"""Pobiera narzędzia do budowania AppImage i sprawdza ich sumy SHA-256 podane przez GitHub."""
import hashlib
import json
import re
import sys
import tarfile
import urllib.request
from pathlib import Path

work = Path(sys.argv[1])
SOURCES = (
    ("astral-sh/python-build-standalone", "latest",
     r"cpython-3\.13\.\d+\+\d+-x86_64-unknown-linux-gnu-install_only_stripped\.tar\.gz", "python.tar.gz"),
    ("AppImage/appimagetool", "tags/continuous", r"appimagetool-x86_64\.AppImage", "appimagetool"),
    ("AppImage/type2-runtime", "tags/continuous", r"runtime-x86_64", "runtime"),
)


def fetch(url):
    request = urllib.request.Request(url, headers={"User-Agent": "nextkde-installer-build"})
    with urllib.request.urlopen(request) as answer:
        return answer.read()


(work / "dl").mkdir(parents=True, exist_ok=True)
for repo, release, pattern, name in SOURCES:
    target = work / "dl" / name
    if target.exists():
        continue
    assets = json.loads(fetch(f"https://api.github.com/repos/{repo}/releases/{release}"))["assets"]
    asset = next(a for a in assets if re.fullmatch(pattern, a["name"]))
    data = fetch(asset["browser_download_url"])
    if asset.get("digest") != "sha256:" + hashlib.sha256(data).hexdigest():
        sys.exit(f"Zła suma SHA-256: {asset['name']}")
    target.write_bytes(data)
    target.chmod(0o755)
    print("pobrano", asset["name"])
if not (work / "py").exists():
    with tarfile.open(work / "dl" / "python.tar.gz") as archive:
        archive.extractall(work / "py", filter="data")
