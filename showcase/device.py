"""Drives Cashcaval on an Android emulator for the showcase recordings.

A showcase is a function with steps, and a `yield` where the filming starts. `rehearse` runs them slowly and looks up each target on the screen by its text.
`record` runs the same steps again from the same data, taps the places that the rehearsal found, and films it.

An emulator doesn't draw every frame in time. A film therefore runs in slow motion: every animation of Cashcaval and of
Android, every touch and every wait takes SLOW times as long, and film.py speeds the film up again. The emulator's own
recorder films from outside, because Android's screenrecord takes the time that the app needs to draw.

The emulator needs a debuggable build of Cashcaval (debug or profile). ANDROID_SERIAL names the emulator when several
devices are attached.
"""
import html
import json
import os
import pathlib
import re
import subprocess
import time
from urllib.parse import quote, urlencode

APP = "me.cvjd.cashcaval"
BANK = "com.example.attract"
WIDTH, HEIGHT, DENSITY = 1080, 1920, 420
FILM_WIDTH = 720
SLOW = 3
# How long a film stays on its first screen, so that a viewer sees where they are before something happens.
INTRO = 1.5
SCALES = ("window_animation_scale", "transition_animation_scale", "animator_duration_scale")
# How long Android shows a notification over the app.
TIMEOUTS = ("accessibility_interactive_ui_timeout_ms", "accessibility_non_interactive_ui_timeout_ms")
DEMO = "am broadcast -a com.android.systemui.demo -e command "

# What a recording needs to look the same every time. The app fills in its defaults for the rest. Without a
# Google account in the settings, the app neither signs in nor syncs.
SETTINGS = {
    "hasOnboarded": True,
    "hasSignedIn": False,
    "backupSync": False,
    "autoBackups": False,
    "username": "Robin",
    "showUsernameWelcomeBanner": False,
    "selectedWalletPk": "attract",
    "theme": "light",
    "materialYou": False,
    "accentSystemColor": False,
    "accentColor": "0xff4b5bd6",
    "transactionEntryLayoutType": 2,
    "showNetWorth": True,
    "showPieChart": True,
    "showObjectives": True,
    "showReviewQueue": False,
    "showExternalAccounts": False,
    "exchangeRatesByDateExplained": True,
    # Keeps a whole core of the emulator busy.
    "animatedBudgetBackground": False,
    "canShowBackupReminderPopup": False,
    "canShowTransactionActionButtonTip": False,
    "dismissedStoreRating": True,
    "openedStoreRating": True,
    "cashewSupporter": True,
    "cashewThanksShown": True,
    "notifications": False,
    # The line graph of Home over all time.
    "selectedPeriodCycleTypeLineGraph": 0,
    "lineGraphDisplayType": 3,
    "cachedCurrencyExchange": {"usd": 1.0, "eur": 0.86, "gbp": 0.7482},
}


class Shell:
    """A shell on the device that stays open. A touch through it costs milliseconds, and not the start of adb."""

    def __init__(self, command):
        self.process = subprocess.Popen([*command, "shell"], stdin=subprocess.PIPE, stdout=subprocess.PIPE)

    def run(self, command):
        self.process.stdin.write(f"{command} </dev/null >/dev/null 2>&1; echo done\n".encode())
        self.process.stdin.flush()
        if not self.process.stdout.readline():
            raise RuntimeError("the shell on the device ended")


def eased(part):
    """Returns how far a finger has moved after a part of its time. It moves off at once, which keeps a slow swipe from
    counting as a long press, and slows down to a stop."""
    return part * (2 - part)


class Device:
    def __init__(self, data, output, serial=None):
        self.data = pathlib.Path(data)
        self.output = pathlib.Path(output)
        self.output.mkdir(parents=True, exist_ok=True)
        self.adb_path = os.environ.get("ADB", "adb")
        self.serial = serial or os.environ.get("ANDROID_SERIAL")
        self.places = {}
        self.step = 0
        self.taps = []
        self.readings = []
        self.waits = []
        self.started = None
        # How many times as long everything takes: 1 in a rehearsal, SLOW in a film.
        self.slow = 1
        self.command = [self.adb_path, *(["-s", self.serial] if self.serial else [])]
        self.finger = Shell(self.command)

    # The device

    def adb(self, *args, text=True, check=True, **more):
        command = [*self.command, *args]
        run = subprocess.run(command, capture_output=True, **more)
        if check and run.returncode:
            raise RuntimeError(f"{' '.join(command)}: {run.stderr.decode(errors='replace')}")
        return run.stdout.decode("utf-8", "replace") if text else run.stdout

    def shell(self, command, **more):
        return self.adb("shell", command, **more).replace("\r", "")

    def as_app(self, command, **more):
        return self.shell(f"run-as {APP} sh -c '{command}'", **more)

    def prepare_screen(self):
        """Sets the clock to the day of the data, the screen to 1080 x 1920 with gesture navigation, and the status
        bar to a full battery."""
        day = json.loads((self.data / "dataset.json").read_text(encoding="utf-8"))["date"]
        self.shell("settings put global auto_time 0")
        self.shell(f"cmd alarm set-time $(date -d '{day} 09:41:00' +%s)000")
        self.shell("cmd overlay enable-exclusive --category com.android.internal.systemui.navbar.gestural")
        self.shell(f"wm size {WIDTH}x{HEIGHT}; wm density {DENSITY}; settings put system font_scale 1.0")
        self.shell("settings put global sysui_demo_allowed 1; settings put system show_touches 0")
        # Keeps "isn't responding" windows of other apps out of the films.
        self.shell("settings put global hide_error_dialogs 1")
        self.draw_corners(False)
        for command in (
            "enter", "clock -e hhmm 0941", "battery -e level 100 -e plugged false",
            "network -e wifi show -e level 4 -e fully true", "network -e mobile hide",
        ):
            self.shell(DEMO + command, check=False)
        # Leaves the other apps' notifications where they are, and their icons out of the status bar.
        self.shell("cmd statusbar send-disable-flag notification-icons")

    def restore_screen(self):
        self.slow_down(None)
        self.draw_corners(True)
        self.shell(DEMO + "exit", check=False)
        self.shell("cmd statusbar send-disable-flag none")
        self.shell("wm size reset; wm density reset; settings delete global sysui_demo_allowed; "
                   "settings delete global hide_error_dialogs")
        self.shell("cmd overlay enable-exclusive --category com.android.internal.systemui.navbar.threebutton")
        self.shell("settings put global auto_time 1")

    def draw_corners(self, on):
        """Shows or hides the round corners and the camera hole, which the emulator draws into the picture of the
        display. Android's interface reads the property when it starts."""
        if self.shell("getprop debug.disable_screen_decorations").strip() != ("" if on else "true"):
            self.shell(f"setprop debug.disable_screen_decorations {chr(39) * 2 if on else 'true'}")
            self.shell("am crash com.android.systemui")
            time.sleep(10)

    def slow_down(self, factor):
        """Makes everything take `factor` times as long. None gives Android its own durations back."""
        self.slow = factor or 1
        for name in SCALES:
            self.shell(f"settings put global {name} {factor or 1}")
        for name in TIMEOUTS:
            self.shell(f"settings put secure {name} {5000 * factor}" if factor else f"settings delete secure {name}")

    # The app's data

    def stop(self):
        """Ends the app without `am force-stop`, which makes Android reschedule its notifications."""
        self.shell("input keyevent HOME")
        pid = self.shell(f"pidof {APP}", check=False).strip()
        if pid:
            self.as_app(f"kill -9 {pid}", check=False)
        time.sleep(0.6)

    def load(self, database="showcase.sqlite", **settings):
        """Replaces the app's database and settings. The app has to be started again."""
        self.stop()
        # An accessibility service that is on makes lookups fail.
        self.shell("settings delete secure enabled_accessibility_services; settings put secure accessibility_enabled 0")
        self.adb("push", str(self.data / database), "/data/local/tmp/showcase.sqlite")
        self.shell("chmod 644 /data/local/tmp/showcase.sqlite")
        self.as_app("cd app_flutter && rm -f db.sqlite-wal db.sqlite-shm && cp /data/local/tmp/showcase.sqlite db.sqlite")
        value = html.escape(json.dumps({**SETTINGS, "animationSpeed": float(self.slow), **settings}), quote=True)
        prefs = self.shell(f"run-as {APP} cat shared_prefs/FlutterSharedPreferences.xml", check=False)
        entry = f'<string name="flutter.userSettings">{value}</string>'
        prefs = re.sub(r'<string name="flutter\.userSettings">.*?</string>', "", prefs, flags=re.S)
        # The app asks again before the scan of a bank's app.
        prefs = re.sub(r'<boolean name="flutter\.scanDisclosureAccepted"[^>]*/>', "", prefs)
        if "</map>" not in prefs:
            prefs = "<?xml version='1.0' encoding='utf-8' standalone='yes' ?>\n<map>\n</map>"
        prefs = prefs.replace("</map>", entry + "\n</map>")
        file = self.output / "prefs.xml"
        file.write_text(prefs, encoding="utf-8")
        self.adb("push", str(file), "/data/local/tmp/prefs.xml")
        self.shell("chmod 644 /data/local/tmp/prefs.xml")
        self.as_app("cp /data/local/tmp/prefs.xml shared_prefs/FlutterSharedPreferences.xml")
        self.shell("rm /data/local/tmp/prefs.xml /data/local/tmp/showcase.sqlite")
        file.unlink()
        # The notifications that the app has seen before, of every app.
        self.as_app("rm -f shared_prefs/CashcavalNotificationQueue.xml")

    def start(self, wait=2.0):
        self.shell(f"am start -n {APP}/.MainActivity")
        self.wait(wait)

    def shows(self, text):
        return any(text.lower() in t.lower() for t, _ in self.nodes())

    def until(self, text, gone=False, seconds=60):
        """Waits until a text is on the screen, or no longer is."""
        end = time.monotonic() + seconds
        while self.shows(text) == gone:
            if time.monotonic() > end:
                raise LookupError(f"{text!r} {'stays' if gone else 'never shows'}")
            time.sleep(0.5)

    # Looking at the screen

    def nodes(self):
        """Returns the texts on the screen with their bounds. Flutter puts its texts in content-desc, and only after
        something has asked for them, so the first lookups may find none."""
        for _ in range(8):
            # Removes the last lookup first: a failed one would return it.
            self.shell("rm -f /sdcard/window.xml; uiautomator dump /sdcard/window.xml", check=False)
            page = self.shell("cat /sdcard/window.xml", check=False)
            found = []
            for node in re.findall(r"<node [^>]*>", page):
                values = dict(re.findall(r'([\w-]+)="([^"]*)"', node))
                text = html.unescape(values.get("content-desc") or values.get("text") or values.get("hint") or "")
                left, top, right, bottom = map(int, re.findall(r"-?\d+", values["bounds"]))
                if text and right > left and bottom > top:
                    found.append((text, (left, top, right, bottom)))
            if found:
                break
        return found

    def find(self, text, pick=None, tries=8):
        """Returns the middle of the element whose first line is the text, else of the smallest one that holds it.
        `pick` chooses the "top" or the "bottom" one of several with the same first line."""
        for _ in range(tries):
            matches = [(t, b) for t, b in self.nodes() if text.lower() in t.lower()]
            matches.sort(key=lambda m: (m[0].split("\n")[0].lower() != text.lower(),
                                        (m[1][2] - m[1][0]) * (m[1][3] - m[1][1]), m[1][1]))
            if pick:
                same = [m for m in matches if m[0].split("\n")[0].lower() == text.lower()] or matches
                matches = sorted(same, key=lambda m: m[1][1], reverse=pick == "bottom")
            if matches:
                left, top, right, bottom = matches[0][1]
                return (left + right) // 2, (top + bottom) // 2
            time.sleep(0.5)
        raise LookupError(f"{text!r} is not on the screen: {[t for t, _ in self.nodes()][:40]}")

    def screenshot(self, name):
        file = self.output / f"{name}.png"
        file.write_bytes(self.adb("exec-out", "screencap", "-p", text=False))
        return file

    # Steps

    def place(self, target, pick=None):
        """Returns where to tap: looked up in a rehearsal, remembered in a recording."""
        key = f"{self.step}:{target}"
        self.step += 1
        if not isinstance(target, str):
            return target
        if self.started is None:
            self.places[key] = self.find(target, pick)
        return self.places[key]

    def tap(self, target, wait=1.0, pick=None):
        x, y = self.place(target, pick)
        self.finger.run(f"input motionevent DOWN {x} {y}")
        self.taps.append((time.monotonic(), x, y, "tap"))
        self.wait(0.07)
        self.finger.run(f"input motionevent UP {x} {y}")
        self.wait(wait)

    def swipe(self, start, end, seconds=0.45, wait=0.7):
        self.finger.run(f"input motionevent DOWN {start[0]} {start[1]}")
        began = time.monotonic()
        self.taps.append((began, *start, "swipe", *end, seconds))
        part = 0
        while part < 1:
            part = min(1, (time.monotonic() - began) / (seconds * self.slow))
            x, y = (round(a + (b - a) * eased(part)) for a, b in zip(start, end))
            self.finger.run(f"input motionevent MOVE {x} {y}")
        # A finger that rests before it leaves the screen leaves the list where it is, at any speed.
        time.sleep(0.15)
        self.finger.run(f"input motionevent UP {end[0]} {end[1]}")
        self.wait(wait)

    def scroll(self, distance, seconds=0.5, wait=0.7):
        """Moves the page up by a distance in pixels, or down when it is negative."""
        middle = HEIGHT // 2
        self.swipe((WIDTH // 2, middle + distance // 2), (WIDTH // 2, middle - distance // 2), seconds, wait)

    def type(self, text, wait=0.4, pause=0.1):
        """Types like a person: letter by letter."""
        for letter in text:
            self.finger.run("input text " + {" ": "%s", "#": r"\#", "&": r"\&", "'": r"\'"}.get(letter, letter))
            self.wait(pause)
        self.wait(wait)

    def key(self, name, wait=0.5):
        self.finger.run(f"input keyevent {name}")
        self.wait(wait)

    def open(self, page, **parameters):
        """Opens a page of the app with one of its links (docs/automation-links.md)."""
        link = f"https://cashcaval.cvjd.me/{page}?{urlencode(parameters, quote_via=quote)}"
        self.shell(f"am start -a android.intent.action.VIEW -d '{link}' {APP}")
        self.wait(3)

    def wait(self, seconds):
        time.sleep(seconds * self.slow)

    def read(self, seconds):
        """Leaves the screen as it is for as long as somebody needs to read it. The cut keeps this time."""
        began = time.monotonic()
        self.wait(seconds)
        self.readings.append((began, time.monotonic()))

    def wait_for(self, text, seconds=60):
        """Waits for an answer that takes a while. It doesn't come slower than usual, so the cut shows a moment of the
        wait at its real speed, and leaves out the rest."""
        began = time.monotonic()
        self.until(text, seconds=seconds)
        self.waits.append((began, began + 1.3, time.monotonic()))

    def pay(self, shop, amount, wait=1.0):
        """Lets the mock bank take a payment, which posts its notification."""
        self.shell(f"am broadcast -n {BANK}/.PaymentReceiver -e shop '{shop}' -e amount {amount}")
        self.wait(wait)

    # Recordings

    def rehearse(self, showcase):
        """Runs a showcase without filming it, and remembers where its texts are on the screen."""
        self.places, self.started = {}, None
        steps = showcase(self)
        next(steps)
        self.step = 0
        for _ in steps:
            pass

    def record(self, name, showcase):
        """Films a rehearsed showcase: the part after its `yield`. Writes <name>.webm, and <name>.json with the taps and
        with the place of the screen in the film. All its times are those of the film at its right speed.

        The recorder stops after three minutes. A showcase that yields again goes on in another film there, <name>-2.webm,
        and film.py joins them. Nothing may move at that moment."""
        steps = showcase(self)
        next(steps)
        self.step = 0
        for old in self.output.glob(f"{name}-[0-9].*"):
            old.unlink()
        number, more = 1, True
        while more:
            more = self.record_part(f"{name}-{number}" if number > 1 else name, steps, INTRO if number == 1 else 0)
            number += 1

    def record_part(self, name, steps, intro):
        """Films the steps up to the next yield, and returns whether there are more."""
        self.taps, self.readings, self.waits = [], [], []
        self.shell(DEMO + "clock -e hhmm 0940")
        self.wait(0.3)
        file = self.output / f"{name}.webm"
        file.unlink(missing_ok=True)
        # The recorder films the whole display, with black bars where the screen of prepare_screen doesn't reach.
        width, height = map(int, re.search(r"Physical size: (\d+)x(\d+)", self.shell("wm size")).groups())
        scale = FILM_WIDTH / width
        size = f"{FILM_WIDTH}x{round(height * scale)}"
        self.adb("emu", "screenrecord", "start", "--size", size, "--fps", "60", "--bit-rate", "20M", str(file.resolve()))
        time.sleep(1.5)
        # The clock's change from 9:40 to 9:41 shows which moment of the film is which moment here.
        self.shell(DEMO + "clock -e hhmm 0941")
        marker = time.monotonic()
        time.sleep(1.5)
        self.started = started = time.monotonic()
        self.read(intro)
        more = next(steps, "end") != "end"
        ended = time.monotonic()
        if not more:
            self.started = None
        time.sleep(0.5)
        self.adb("emu", "screenrecord", "stop")

        def at(moment):
            return (moment - marker) / self.slow
        info = dict(slow=self.slow, start=at(started), length=(ended - started) / self.slow, last=not more,
                    screen=[FILM_WIDTH, round(HEIGHT * scale), 0, round((height - HEIGHT) / 2 * scale)],
                    taps=[(at(t), *rest) for t, *rest in self.taps],
                    readings=[(at(a), at(b)) for a, b in self.readings], waits=[tuple(map(at, wait)) for wait in self.waits])
        file.with_suffix(".json").write_text(json.dumps(info), encoding="utf-8")
        return more
