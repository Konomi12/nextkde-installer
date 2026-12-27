"""Okienkowy instalator NextKDE. Całą pracę wykonuje nextkde-install.sh."""
import fcntl
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import termios

HERE = Path(__file__).resolve().parent
SCRIPT = HERE / "nextkde-install.sh"

# Środowisko użytkownika bez śladów AppImage; dostają je wszystkie podprocesy.
USER_ENV = {k: v for k, v in os.environ.items() if k not in ("APPDIR", "APPIMAGE", "ARGV0", "OWD")}

if len(sys.argv) > 1 and sys.argv[1] == "--cli":
    os.execvpe("bash", ["bash", str(SCRIPT), *sys.argv[2:]], USER_ENV)

# Dołączone Qt nie może ładować wtyczek ani stylów z systemowego Qt.
for name in ("QT_PLUGIN_PATH", "QT_STYLE_OVERRIDE", "QT_QPA_PLATFORMTHEME", "QML2_IMPORT_PATH", "QML_IMPORT_PATH"):
    os.environ.pop(name, None)

from PySide6.QtCore import QSocketNotifier, Qt, QTimer
from PySide6.QtGui import QGuiApplication, QIcon, QPixmap
from PySide6.QtWidgets import (QApplication, QComboBox, QDialog, QGridLayout, QHBoxLayout, QLabel, QLineEdit,
                               QPlainTextEdit, QProgressBar, QPushButton, QVBoxLayout, QWidget)

STATE_DIR = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local/state") / "nextkde-install"
STEPS = ("Sprawdzam komputer", "Pobieram najnowszy main", "Pakiety", "Kompiluję",
         "Instaluję", "Zmieniam wygląd", "Pobieram motyw", "Uruchamiam NextKDE")
CANCELLABLE = ("Sprawdzam komputer", "Pobieram najnowszy main", "Kompiluję")
ANSI = re.compile(r"\x1b(\[[0-9;?]*[A-Za-z]|\][^\x07]*\x07|[()][A-Z0-9])")

STATES = {
    "none": ("Gotowe do instalacji", "Zostanie pobrana i zbudowana najnowsza wersja main.", "Zainstaluj"),
    "outdated": ("Dostępna jest nowsza wersja", "Twoje ustawienia NextKDE zostaną zachowane.", "Zaktualizuj"),
    "rebuild": ("Efekty wymagają przebudowania", "KWin został zaktualizowany i wtyczki NextKDE do niego nie pasują.", "Napraw"),
    "current": ("NextKDE jest aktualne", "Możesz tu zmienić wygląd.", "Zastosuj wygląd"),
    "jitter": ("Znaleziono drobną usterkę", "Wygląd albo animacje nie są w pełni poprawnie ustawione. Szczegóły są w dzienniku.", "Napraw"),
    "unknown": ("NextKDE jest zainstalowane", "Nie udało się sprawdzić, czy jest nowsza wersja.", "Zaktualizuj"),
}

STYLES = (("whitesur", "WhiteSur (jak macOS)"), ("breeze", "Breeze (domyślny KDE)"))
LOCKS = (("off", "Zwykły (Plasma)"), ("on", "NextKDE"))
ICONS = (("whitesur", "WhiteSur (jak macOS)"), ("papirus", "Papirus"), ("breeze", "Breeze (domyślne KDE)"))


def is_dark():
    return QGuiApplication.styleHints().colorScheme() == Qt.ColorScheme.Dark


def stylesheet():
    if is_dark():
        bg, card, text, dim, line, press = "#1c1c21", "#26262d", "#f2f2f5", "#a0a0ab", "#3a3a44", "#32323b"
    else:
        bg, card, text, dim, line, press = "#f7f7fa", "#ffffff", "#1d1d22", "#64646f", "#d9d9e0", "#ececf1"
    return f"""
        QWidget {{ background: {bg}; color: {text}; font-size: 10pt; }}
        QLabel#title {{ font-size: 16pt; font-weight: 600; }}
        QLabel#dim {{ color: {dim}; }}
        QPushButton {{ background: {card}; border: 1px solid {line}; border-radius: 10px; padding: 8px 18px; }}
        QPushButton:hover, QPushButton:pressed {{ background: {press}; }}
        QPushButton:focus {{ border: 1px solid #4f7cff; }}
        QPushButton#primary {{ background: #3d6bf5; border: 1px solid #3d6bf5; color: white; font-weight: 600; padding: 10px 26px; }}
        QPushButton#primary:hover, QPushButton#primary:pressed {{ background: #2f5be0; }}
        QPushButton#primary:focus {{ border: 1px solid {text}; }}
        QPushButton:disabled, QPushButton#primary:disabled {{ background: {card}; border-color: {line}; color: {dim}; }}
        QPushButton#link {{ background: transparent; border: 1px solid transparent; color: {dim}; padding: 6px 10px; }}
        QPushButton#link:hover {{ color: {text}; }}
        QPushButton#link:focus {{ border: 1px solid {line}; }}
        QProgressBar {{ background: {line}; border: none; border-radius: 3px; max-height: 6px; min-height: 6px; }}
        QProgressBar::chunk {{ background: #3d6bf5; border-radius: 3px; }}
        QPlainTextEdit {{ background: {card}; border: 1px solid {line}; border-radius: 10px; padding: 8px;
                          font-family: monospace; font-size: 9pt; }}
        QScrollBar:vertical {{ background: transparent; width: 8px; margin: 0; }}
        QScrollBar::handle:vertical {{ background: {line}; border-radius: 4px; min-height: 24px; }}
        QScrollBar::add-line:vertical, QScrollBar::sub-line:vertical {{ height: 0; }}
        QScrollBar::add-page:vertical, QScrollBar::sub-page:vertical {{ background: transparent; }}
        QComboBox {{ background: {card}; border: 1px solid {line}; border-radius: 8px; padding: 6px 10px; }}
        QComboBox:focus {{ border: 1px solid #4f7cff; }}
        QComboBox::drop-down {{ border: none; width: 26px; }}
        QComboBox::down-arrow {{ image: url({(HERE / "arrow.png").as_posix()}); width: 10px; height: 6px; }}
        QComboBox QAbstractItemView {{ background: {card}; border: 1px solid {line}; outline: none;
                                       selection-background-color: #3d6bf5; selection-color: white; }}
        QLineEdit {{ background: {card}; border: 1px solid {line}; border-radius: 10px; padding: 9px 12px; }}
        QLineEdit:focus {{ border: 1px solid #4f7cff; }}
    """


def label(text="", name=None, center=True):
    widget = QLabel(text)
    widget.setWordWrap(True)
    widget.setTextFormat(Qt.TextFormat.PlainText)
    if name:
        widget.setObjectName(name)
    if center:
        widget.setAlignment(Qt.AlignmentFlag.AlignCenter)
    return widget


def button(text, name=None, action=None):
    widget = QPushButton(text)
    if name:
        widget.setObjectName(name)
    if action:
        widget.clicked.connect(action)
    return widget


class Prompt(QDialog):
    """Pytanie tak/nie albo o hasło."""

    def __init__(self, title, text, accept, reject, password=False, parent=None):
        super().__init__(parent)
        self.setWindowTitle(title)
        self.setMinimumWidth(400)
        box = QVBoxLayout(self)
        box.setContentsMargins(26, 24, 26, 20)
        box.setSpacing(16)
        box.addWidget(label(text, center=False))
        self.field = None
        if password:
            self.field = QLineEdit(echoMode=QLineEdit.EchoMode.Password)
            self.field.setPlaceholderText("Hasło")
            self.field.setAccessibleName("Hasło administratora")
            box.addWidget(self.field)
            self.show_button = button("Pokaż hasło", "link", self.toggle_password)
            self.show_button.setAutoDefault(False)
            box.addWidget(self.show_button, alignment=Qt.AlignmentFlag.AlignLeft)
        row = QHBoxLayout()
        row.addStretch()
        row.addWidget(button(reject, action=self.reject))
        yes = button(accept, "primary", self.accept)
        yes.setDefault(password)
        row.addWidget(yes)
        box.addLayout(row)
        if self.field:
            self.field.setFocus()

    def toggle_password(self):
        hidden = self.field.echoMode() == QLineEdit.EchoMode.Password
        self.field.setEchoMode(QLineEdit.EchoMode.Normal if hidden else QLineEdit.EchoMode.Password)
        self.show_button.setText("Ukryj hasło" if hidden else "Pokaż hasło")
        self.field.setFocus()


def password_text():
    """Treść okna hasła: ile prób zostało, zanim system zablokuje konto."""
    text = "Podaj hasło, którym logujesz się do tego komputera. Jest potrzebne do pakietów i wtyczek KWin."
    try:
        out = subprocess.run(["bash", str(SCRIPT), "--password-tries"], env=USER_ENV, capture_output=True, text=True, timeout=5).stdout
        count, limit, left = map(int, out.split())
    except (OSError, ValueError, subprocess.TimeoutExpired):
        return text
    if left:
        minutes = f"Odczekaj {(left + 59) // 60} min" if left > 0 else "Poproś administratora o odblokowanie"
        return f"System zablokował konto po {count} nieudanych próbach i odrzuca teraz nawet dobre hasło.\n\n{minutes}, a na razie wybierz Anuluj."
    if count and limit:
        text += (f"\n\nNieudane próby: {count} z {limit}. Potem system zablokuje konto na kilka minut, "
                 "więc sprawdź hasło przyciskiem poniżej.")
    return text


class Window(QWidget):
    def __init__(self):
        super().__init__()
        self.setWindowTitle("Instalator NextKDE")
        self.process = self.master = self.notifier = None
        self.mode = "check"
        self.state = self.step = self.error = self.note = ""
        self.pending = b""

        self.logo = QLabel(alignment=Qt.AlignmentFlag.AlignCenter)
        self.title = label("NextKDE", "title")
        self.text = label("", "dim")
        self.bar = QProgressBar(textVisible=False, maximum=1000)
        self.style_box, self.icons_box = QComboBox(), QComboBox()
        self.lock_box, self.locks = QComboBox(), []
        self.preview = QLabel(alignment=Qt.AlignmentFlag.AlignCenter)
        self.preview.hide()
        self.options = QWidget()
        grid = QGridLayout(self.options)
        grid.setContentsMargins(0, 4, 0, 4)
        grid.setColumnStretch(1, 1)
        grid.setHorizontalSpacing(16)
        for row, (text, combo) in enumerate((("Styl aplikacji", self.style_box), ("Ikony", self.icons_box), ("Ekran blokady", self.lock_box))):
            name = label(text, center=False)
            name.setBuddy(combo)
            combo.setAccessibleName(text)
            combo.currentIndexChanged.connect(self.on_choice)
            grid.addWidget(name, row, 0)
            grid.addWidget(combo, row, 1)
        grid.addWidget(self.preview, 3, 0, 1, 2)
        self.current = {"style": "", "icons": "", "lock": ""}
        self.main_button = button("Zainstaluj", "primary", self.on_main)
        self.cancel_button = button("Anuluj", action=self.cancel)
        self.details_button = button("Szczegóły", "link", self.toggle_details)
        self.apply_button = button("Tylko wygląd", action=self.on_apply)
        self.reinstall_button = button("Zainstaluj ponownie", "link", self.on_reinstall)
        self.remove_button = button("Odinstaluj", "link", self.on_remove)
        self.log = QPlainTextEdit(readOnly=True, maximumBlockCount=3000)
        self.log.setFixedHeight(200)
        self.log.setAccessibleName("Dziennik instalacji")
        self.log.hide()
        for widget in (self.text, self.bar, self.log, self.options):
            widget.setFixedWidth(392)  # stała szerokość okna w każdym stanie

        box = QVBoxLayout(self)
        box.setContentsMargins(34, 30, 34, 18)
        box.setSpacing(12)
        box.addWidget(self.logo)
        box.addStrut(392)
        box.addWidget(self.title)
        box.addWidget(self.text)
        box.addSpacing(4)
        box.addWidget(self.bar)
        box.addWidget(self.options)
        row = QHBoxLayout()
        row.addStretch()
        row.addWidget(self.main_button)
        row.addWidget(self.apply_button)
        row.addWidget(self.cancel_button)
        row.addStretch()
        box.addLayout(row)
        links = QHBoxLayout()
        links.addStretch()
        links.addWidget(self.details_button)
        links.addWidget(self.reinstall_button)
        links.addWidget(self.remove_button)
        links.addStretch()
        box.addLayout(links)
        box.addWidget(self.log)
        box.setSizeConstraint(QVBoxLayout.SizeConstraint.SetFixedSize)

        self.build_timer = QTimer(self, interval=700)
        self.build_timer.timeout.connect(self.update_build_progress)
        self.apply_theme()
        QGuiApplication.styleHints().colorSchemeChanged.connect(self.apply_theme)
        self.check()

    def apply_theme(self, *_):
        QApplication.instance().setStyleSheet(stylesheet())
        pixmap = QPixmap(str(HERE / ("logo-dark.png" if is_dark() else "logo.png")))
        ratio = self.devicePixelRatioF()
        pixmap = pixmap.scaled(int(72 * ratio), int(72 * ratio), Qt.AspectRatioMode.KeepAspectRatio,
                               Qt.TransformationMode.SmoothTransformation)
        pixmap.setDevicePixelRatio(ratio)
        self.logo.setPixmap(pixmap)

    # ── Uruchamianie skryptu ────────────────────────────────────────────────
    def run(self, mode, *args):
        self.mode, self.step, self.error, self.note, self.pending = mode, "", "", "", b""
        env = dict(USER_ENV, NO_COLOR="1", NEXTKDE_ASK_CMD=str(HERE / "bin/ask"), SUDO_ASKPASS=str(HERE / "bin/askpass"))
        self.master, slave = os.openpty()

        def controlling_tty():
            # Własny terminal sprawia, że sudo pamięta hasło przez całą instalację.
            fcntl.ioctl(slave, termios.TIOCSCTTY, 0)

        self.process = subprocess.Popen(["bash", str(SCRIPT), *args], stdin=subprocess.DEVNULL, stdout=slave,
                                        stderr=slave, env=env, cwd=Path.home(), start_new_session=True,
                                        preexec_fn=controlling_tty)
        os.close(slave)
        self.notifier = QSocketNotifier(self.master, QSocketNotifier.Type.Read, self)
        self.notifier.activated.connect(self.on_output)
        self.refresh()

    def on_output(self, *_):
        try:
            data = os.read(self.master, 65536)
        except OSError:  # EIO: wszystkie procesy zamknęły terminal
            data = b""
        if data:
            *lines, self.pending = (self.pending + data).split(b"\n")
            for line in lines:
                self.on_line(line.decode("utf-8", "replace"))
            return
        if self.pending:
            self.on_line(self.pending.decode("utf-8", "replace"))
        self.notifier.setEnabled(False)
        self.notifier.deleteLater()
        os.close(self.master)
        code = self.process.wait()
        self.process = None
        self.build_timer.stop()
        self.finished(code)

    def on_line(self, raw):
        line = ANSI.sub("", raw).rstrip("\r").split("\r")[-1]
        if line.startswith("@state "):
            self.state = line.split()[1]
            self.locks = []
            return
        if line.startswith("@option "):
            self.locks.append(tuple(line.split(" ", 2)[1:]))
            return
        if line.startswith(("@style ", "@icons ", "@lock ")):
            key, value = line[1:].split()
            self.current[key] = value
            return
        if line.startswith("@note "):
            self.note = line[6:]
            return
        self.log.appendPlainText(line)
        if line.startswith("==> "):
            step = line[4:]
            if step.startswith("Uprawnienia"):
                return
            self.step = next((s for s in STEPS if step.startswith(s)), self.step)
            if self.step == "Kompiluję":
                self.build_timer.start()
            else:
                self.build_timer.stop()
            self.refresh()
        elif line.startswith("BŁĄD: "):
            self.error = line[6:]

    def update_build_progress(self):
        try:
            with open(STATE_DIR / "build.log", "rb") as stream:
                stream.seek(max(0, os.fstat(stream.fileno()).st_size - 8192))
                found = re.findall(rb"\[(\d+)/(\d+)\]", stream.read())
        except OSError:
            return
        # Druga, krótka kompilacja (efekt szkła) nie może cofać paska.
        if found and int(found[-1][1]) > 100:
            done, total = map(int, found[-1])
            self.text.setText(f"To najdłuższy etap: {100 * done // total}%")
            self.bar.setValue(int(300 + 400 * done / total))

    # ── Wygląd zależny od stanu ─────────────────────────────────────────────
    def refresh(self):
        busy = self.process is not None
        checking = busy and self.mode == "check"
        self.bar.setVisible(busy)
        self.main_button.setVisible(not busy)
        self.cancel_button.setVisible(busy and self.mode == "install" and self.step in CANCELLABLE)
        self.details_button.setVisible(not checking)
        ready = not busy and self.mode == "check" and self.state != ""
        installed = ready and self.state != "none"
        self.remove_button.setVisible(installed)
        self.reinstall_button.setVisible(ready and self.state in ("current", "jitter"))
        self.options.setVisible(ready)
        self.apply_button.setVisible(installed and self.state not in ("current", "jitter") and self.choices() != [])
        if checking or (busy and self.mode in ("remove", "look")):
            self.bar.setMaximum(0)
            title, text = {"check": ("Sprawdzam komputer…", ""),
                           "remove": ("Odinstalowuję…", "Przywracam zwykły pulpit Plasmy."),
                           "look": ("Zmieniam wygląd…", "Pierwsze pobranie ikon może chwilę potrwać.")}[self.mode]
            self.title.setText(title)
            self.text.setText(text)
        elif busy:
            self.bar.setMaximum(1000)
            start = {"Pobieram najnowszy main": 50, "Pakiety": 120, "Kompiluję": 300, "Instaluję": 720,
                     "Zmieniam wygląd": 850, "Uruchamiam NextKDE": 950}.get(self.step, 10)
            self.bar.setValue(start)
            self.title.setText((self.step or STEPS[0]) + "…")
            self.text.setText({"Kompiluję": "To najdłuższy etap, zwykle kilka minut.",
                               "Pakiety": "Instaluję to, czego brakuje.",
                               "Instaluję": "Nie wyłączaj teraz komputera."}.get(self.step, ""))
        self.text.setVisible(bool(self.text.text()))

    def fill_options(self):
        """Pokazuje obecny wygląd; przy pierwszej instalacji proponuje WhiteSur."""
        fresh = self.state == "none"
        for combo, items, now in ((self.style_box, STYLES, self.current["style"]), (self.icons_box, ICONS, self.current["icons"]),
                                  (self.lock_box, [*LOCKS, *self.locks], self.current["lock"])):
            combo.blockSignals(True)
            combo.clear()
            if now not in dict(items):
                combo.addItem("Zostaw obecny", "keep")
            for key, text in items:
                combo.addItem(text, key)
            combo.setCurrentIndex(max(0, combo.findData(("hollowknight" if combo is self.lock_box else "whitesur") if fresh else now)))
            combo.blockSignals(False)
        self.show_preview()

    def show_preview(self):
        """Podgląd motywu blokady; pliki są w AppImage w qylock/previews."""
        picture = QPixmap(str(HERE / "qylock/previews" / f"{self.lock_box.currentData()}.jpg"))
        self.preview.setVisible(not picture.isNull())
        if not picture.isNull():
            ratio = self.devicePixelRatioF()
            picture = picture.scaledToWidth(int(256 * ratio), Qt.TransformationMode.SmoothTransformation)
            picture.setDevicePixelRatio(ratio)
            self.preview.setPixmap(picture)

    def choices(self):
        """Argumenty skryptu tylko dla tego, co różni się od obecnego stanu."""
        args = []
        for option, now, value in (("--style", self.current["style"], self.style_box.currentData()),
                                   ("--icons", self.current["icons"], self.icons_box.currentData()),
                                   ("--lockscreen", self.current["lock"], self.lock_box.currentData())):
            if value and value not in ("keep", now):
                args += [option, value]
        return args

    def on_choice(self, *_):
        self.show_preview()
        if self.process is None and self.mode == "check":
            changed = self.choices() != []
            self.main_button.setEnabled(self.state != "current" or changed)
            self.apply_button.setVisible(changed and self.state not in ("", "none", "current", "jitter"))

    def finished(self, code):
        if self.mode == "check" and code == 0:
            self.fill_options()
        self.refresh()
        self.main_button.setEnabled(True)
        if self.mode == "check" and code == 0 and self.state in STATES:
            title, text, action = STATES[self.state]
        elif self.mode == "check":
            title, text, action = "Nie można zainstalować", self.error or "Nie udało się sprawdzić komputera.", "Sprawdź ponownie"
            self.state = ""
            self.refresh()
        elif code == 0:
            title, action = ("NextKDE odinstalowane" if self.mode == "remove" else "Gotowe"), "Zamknij"
            text = "Zapisz otwarte rzeczy, wyloguj się i zaloguj ponownie. Dopiero wtedy zmiany będą widoczne w całości."
            if self.mode == "look":
                title, text, action = "Naprawione" if self.state == "jitter" else "Wygląd zmieniony", "Otwarte aplikacje mogą wymagać ponownego uruchomienia.", "Wróć"
                if self.state == "jitter":
                    text = "Pełny efekt zobaczysz po ponownym zalogowaniu."
            if self.note:
                text = f"{self.note}\n\n{text}"
        elif code < 0:
            title, text, action = "Anulowano", "Pulpit nie został zmieniony.", "Wróć"
        else:
            title, text, action = "Nie udało się", self.error or "Szczegóły są w dzienniku poniżej.", "Wróć"
            if not self.error and not self.log.isVisible():
                self.toggle_details()
        self.title.setText(title)
        self.text.setText(text)
        self.text.setVisible(True)
        self.main_button.setText(action)
        self.on_choice()
        if self.main_button.isEnabled():
            self.main_button.setFocus()

    # ── Przyciski ───────────────────────────────────────────────────────────
    def check(self):
        self.state = ""
        self.run("check", "--check")

    def on_main(self):
        action = self.main_button.text()
        if action == "Zamknij":
            self.close()
        elif action in ("Wróć", "Sprawdź ponownie"):
            self.check()
        else:
            self.log.clear()
            if self.state in ("current", "jitter"):
                self.on_apply()
            else:
                # Pierwsza instalacja: jawne wartości, bo skrypt ma wtedy własne domyślne.
                keep = ["--style", "keep", "--icons", "keep"] if self.state == "none" else []
                self.run("install", *keep, *self.choices())

    def on_apply(self):
        self.log.clear()
        self.run("look", "--appearance-only", *self.choices())

    def on_reinstall(self):
        self.log.clear()
        self.run("install", "--force", *self.choices())

    def on_remove(self):
        dialog = Prompt("Odinstalowanie", "Odinstalować NextKDE i przywrócić zwykły pulpit Plasmy? "
                        "Twoje ustawienia i dane NextKDE zostaną na dysku.", "Odinstaluj", "Anuluj", parent=self)
        if dialog.exec():
            self.log.clear()
            self.run("remove", "--uninstall", "--yes")

    def cancel(self):
        if self.process and self.step in CANCELLABLE:
            os.killpg(self.process.pid, signal.SIGTERM)

    def toggle_details(self):
        self.log.setVisible(not self.log.isVisible())
        self.details_button.setText("Ukryj szczegóły" if self.log.isVisible() else "Szczegóły")

    def closeEvent(self, event):
        if self.process is None:
            event.accept()
        elif self.mode == "check" or self.step in CANCELLABLE:
            os.killpg(self.process.pid, signal.SIGTERM)
            event.accept()
        else:
            # Przerwanie pacmana lub wgrywania plików mogłoby uszkodzić system.
            self.text.setText("Poczekaj, tego etapu nie można bezpiecznie przerwać.")
            self.text.setVisible(True)
            event.ignore()


def main():
    app = QApplication(sys.argv[:1])
    app.setStyle("Fusion")
    app.setApplicationName("nextkde-installer")
    app.setDesktopFileName("nextkde-installer")
    app.setWindowIcon(QIcon(str(HERE / "logo.png")))
    command = sys.argv[1] if len(sys.argv) > 1 else ""
    if command in ("--ask", "--askpass"):
        app.setStyleSheet(stylesheet())
    if command == "--ask":
        return 0 if Prompt("Instalator NextKDE", sys.argv[2], "Tak", "Nie").exec() else 1
    if command == "--askpass":
        dialog = Prompt("Potrzebne hasło", password_text(), "Dalej", "Anuluj", password=True)
        if not dialog.exec():
            return 1
        print(dialog.field.text())
        return 0
    if command:
        print("Użycie: NextKDE-Installer.AppImage [--cli [opcje skryptu]]", file=sys.stderr)
        return 2
    window = Window()
    window.show()
    return app.exec()


if __name__ == "__main__":
    sys.exit(main())
