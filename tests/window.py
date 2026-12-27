"""Sprawdza okno w piaskownicy: stany, przyciski i zrzuty do .sandbox/state."""
import importlib.util
import os
import subprocess
import sys
import time

sys.argv = ["app"]
spec = importlib.util.spec_from_file_location("app", "/tmp/app/app.py")
app = importlib.util.module_from_spec(spec)
spec.loader.exec_module(app)
qt = app.QApplication(["test"])
qt.setStyle("Fusion")
window = app.Window()
window.show()
bad = 0


def settle(name):
    start = time.time()
    while window.process is not None:
        qt.processEvents()
        time.sleep(0.01)
        if time.time() - start > 900:
            sys.exit(f"ŹLE  {name}: brak odpowiedzi\n{window.log.toPlainText()[-1500:]}")
    for _ in range(5):
        qt.processEvents()
    window.grab().save(f"/tmp/state/{name}.png")


def check(name, title, button, enabled=True):
    global bad
    now = (window.title.text(), window.main_button.text(), window.main_button.isEnabled())
    good = now == (title, button, enabled)
    bad |= not good
    print("ok  " if good else "ŹLE ", name, "" if good else f"jest {now}", flush=True)


settle("1-start")
check("start", "Gotowe do instalacji", "Zainstaluj")
window.on_main()
settle("2-zainstalowane")
check("instalacja", "Gotowe", "Zamknij")
window.check()
settle("3-aktualne")
check("aktualne", "NextKDE jest aktualne", "Zastosuj wygląd", False)
window.lock_box.setCurrentIndex(window.lock_box.findData("coffee"))
settle("4b-podglad")
good = window.lock_box.count() == 46 and window.preview.isVisible() and window.choices()[-2:] == ["--lockscreen", "coffee"]
bad |= not good
print("ok  " if good else "ŹLE ", "lista i podgląd blokad", flush=True)
window.fill_options()
window.icons_box.setCurrentIndex(window.icons_box.findData("breeze"))
window.on_main()
settle("4-wyglad")
check("zmiana wyglądu", "Wygląd zmieniony", "Wróć")
subprocess.run(["kwriteconfig6", "--file", "kwinrc", "--group", "Plugins", "--key", "squashEnabled", "--delete"], check=True)
window.on_main()
settle("5-usterka")
check("usterka", "Znaleziono drobną usterkę", "Napraw")
window.on_main()
settle("6-naprawione")
check("naprawa", "Naprawione", "Wróć")
sys.exit(int(bad))
