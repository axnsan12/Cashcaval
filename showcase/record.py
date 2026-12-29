# /// script
# requires-python = ">=3.11"
# dependencies = ["imageio-ffmpeg", "pillow"]
#
# [[tool.uv.index]]
# url = "https://pypi.org/simple"
# default = true
# ///
"""Records the showcases of Cashcaval on an Android emulator (showcase/README.md).

    uv run showcase/record.py <data folder> <output folder> [names...]

Each showcase below prepares the app, yields, and then runs the steps that are filmed. Every film starts with INTRO
seconds of the screen as the preparation leaves it. A showcase runs twice: a rehearsal finds the places to tap, and the
second run is the film. The output folder gets <name>.webm with a picture <name>.webp,
and <name>.png for the showcases that are a picture.
"""
import argparse
import json
import pathlib
import sys
import time

from PIL import Image

import film
from device import APP, BANK, SLOW, Device

ATTEMPTS = 3
# What the forms of Google Play and Play Protect get: the films of the two permissions, and one video of the whole way.
FORMS = ["notifications-ask", "notifications", "notifications-off",
         "scan-disclosure", "scan-not-now", "app-scan", "scan-off"]
DECLARATION = "google-play-accessibility"
RECEIPT_SLOW = 6
SHOWCASES = {}
PICTURES = {}


def showcase(name, expect, database="showcase.sqlite", settings=None, rehearse=True, slow=SLOW, **cut):
    """Adds a film. `expect` is a text that the last screen shows, or a function that checks it. `cut` goes to film.cut:
    the second of the still picture, how long nothing may move. `slow` is higher for a film in which Cashcaval saves or
    imports something, or Android opens its settings, because that work takes as long as ever."""
    def add(steps):
        SHOWCASES[name] = dict(steps=steps, database=database, settings=settings or {}, expect=expect,
                               rehearse=rehearse, slow=slow, cut=cut)
        return steps
    return add


def picture(name, database="showcase.sqlite", settings=None):
    def add(steps):
        PICTURES[name] = dict(steps=steps, database=database, settings=settings or {})
        return steps
    return add


def key_of(d, name, nth=0):
    """Returns the key of a transaction in the data set."""
    rows = json.loads((d.data / "dataset.json").read_text(encoding="utf-8"))["transactions"]
    return [t["key"] for t in rows if t["name"] == name][nth]


def tab(d, name, sign):
    """Opens a page of the bar at the bottom, and makes sure that it is there."""
    while not d.shows(sign):
        d.tap(name, pick="bottom", wait=1.5)


def add_page(d, **parameters):
    """Opens the page of a new transaction, filled in, and closes its question for a title."""
    d.open("addTransactionPage", **parameters)
    d.until("Enter Title")
    while d.shows("Enter Title"):
        d.tap((540, 250))


def external_account(d):
    d.tap("More")
    d.scroll(900)
    d.tap("Shadow Accounts", wait=2)
    d.tap("Attract", wait=2.5)


def statement_preview(d):
    """Uploads this month's statement. The file picker shows other files too, so no film shows it."""
    month = json.loads((d.data / "dataset.json").read_text(encoding="utf-8"))["date"][:7]
    name = f"attract-{month}.xlsx"
    d.adb("push", str(d.data / "statements" / name), f"/sdcard/Download/{name}")
    # Android's list of recent files leaves out a file that it hasn't looked at yet.
    d.shell(f"content call --uri content://media/ --method scan_file --arg /storage/emulated/0/Download/{name}")
    external_account(d)
    d.scroll(420)
    d.tap("Upload Statement", wait=2.5)
    d.until(name)
    d.tap(name, wait=2)
    d.until("Closing balance")


# Pictures

@picture("home")
def home(d):
    pass


@picture("goals")
def goals(d):
    d.tap("More")
    d.tap("Goals", wait=5)


@picture("subscriptions")
def subscriptions(d):
    d.tap("More")
    d.tap("Subscriptions", wait=2.5)


@picture("refunds")
def refunds(d):
    d.open("transactionPage", transactionPk=key_of(d, "Allen & Key"))
    while not d.shows("Add Refund"):
        d.scroll(600, wait=1.5)
    d.scroll(d.find("Add Refund")[1] - 1590, wait=1.5)


@picture("transactions", database="itemized.sqlite",
         settings={"showAccountLabelTagInTransactionEntry": True, "compositeItemsExpanded": True})
def transactions(d):
    tab(d, "Transactions", "Search Transactions")
    # Past what is still to come. The payments of today and the days before are from several accounts.
    d.scroll(800, wait=1.5)
    d.scroll(d.find("Past Transactions")[1] - 200, wait=1.5)
    # Leaves the "+" between two rows, where it covers no amount of a payment.
    d.scroll(60, wait=1.5)


@picture("budget")
def budget(d):
    d.tap("Budgets", wait=2)
    d.tap("Food and Coffee", wait=4)
    # Moves the first category above the "+". The swipe stays off the chart, where a touch selects a category.
    d.swipe((540, 1650), (540, 1592), 0.5, 1.5)


@picture("currency")
def currency(d):
    d.open("transactionPage", transactionPk=key_of(d, "The Quid & Pro"))


@picture("statement")
def statement(d):
    statement_preview(d)


@picture("review", database="review.sqlite")
def review(d):
    external_account(d)
    d.tap("Review", wait=3)


@picture("bank-transactions", database="review.sqlite")
def bank_transactions(d):
    external_account(d)
    d.tap("Bank Transactions", wait=3)


@picture("shared-bill")
def shared_bill(d):
    tab(d, "Transactions", "Search Transactions")
    while not d.shows("Trattoria Al Dentist"):
        d.scroll(900, wait=1)
    # Away from the bar at the bottom, which covers the last row.
    d.scroll(300, wait=1)
    d.tap("Trattoria Al Dentist", wait=3)
    # Puts the title at the top, which leaves room for the box of the items, the note and the tags. The first scroll
    # shrinks the heading of the page.
    d.scroll(400, wait=1.5)
    d.scroll(d.find("Trattoria Al Dentist", pick="top")[1] - 350, wait=1.5)


# Films

@showcase("budgets", expect="Current Period", still=2.2)
def budgets(d):
    d.tap("Budgets", wait=2)
    yield
    d.tap("Food and Coffee", wait=1.6)
    # Beside the pie chart, which selects the part that a finger touches.
    d.swipe((120, 1400), (120, 880), seconds=0.5, wait=0.8)
    d.key("BACK", wait=0.9)
    d.tap((968, 1114), wait=1.6)
    d.read(1.8)


@showcase("tags", expect="Search Transactions", slow=5)
def tags(d):
    tab(d, "Transactions", "Search Transactions")
    d.scroll(1250)
    add_page(d, amount="-19.90", title="Photo Book", category="Gifts", account="Attract")
    d.scroll(620)
    d.tap("Notes", wait=0.8)
    d.type("Prints ")
    d.swipe((300, 900), (300, 560), wait=1)
    yield
    d.type("#lon", wait=0.4)
    d.tap("#london-weekend", pick="top", wait=0.7)
    d.type("@fre", wait=0.4)
    d.tap("@Freja", pick="top", wait=0.8)
    d.key("BACK", wait=1.0)
    d.read(0.5)
    d.tap("Add Transaction", pick="bottom", wait=2.4)
    d.read(1.4)


@showcase("currencies", expect="£46.50")
def currencies(d):
    add_page(d, amount="0", title="The Quid & Pro", category="Eating Out", account="Attract")
    d.tap("Expense")
    d.tap("€0", wait=1.5)
    yield
    for figure in "46.50":
        d.tap(figure, wait=0.25)
    d.read(0.4)
    d.tap("EUR", wait=1.1)
    d.read(0.4)
    d.tap("GBP", wait=1.0)
    d.read(1.0)
    d.tap("Set Amount", wait=1.4)
    d.read(1.4)


@showcase("statements", database="typed.sqlite", expect="Unmatched", still=0.8, slow=5)
def statements(d):
    statement_preview(d)
    yield
    d.scroll(620, wait=0.6)
    d.read(0.6)
    d.tap("Import", wait=1.6)
    d.tap("Done", wait=2.6)
    d.read(0.5)
    d.tap("Review", pick="bottom", wait=1.6)
    d.read(1.6)


# Leaves the photo out, because the data set has no storage for files.
@showcase("receipts", expect="Keep Total", settings={"aiFeatures": {"receiptScan": True}, "receiptScanAttachPhoto": False},
          slow=RECEIPT_SLOW)
def receipts(d):
    """Photographs the invented receipt that the emulator's camera sees (--camera), and sends it to the AI model whose
    key the app has. The clock has to be right for that, so the data set must end today."""
    # Opens the camera once, which makes it quick in the film.
    d.shell("am start -a android.media.action.IMAGE_CAPTURE")
    d.wait(6)
    d.key("BACK", wait=1)
    d.start()
    add_page(d)
    d.scroll(700)
    yield
    d.tap("Scan Receipt", wait=1.0)
    d.read(0.3)
    d.tap("Take Photo", wait=1.2)
    d.read(1.6)
    # The shutter, and the tick that keeps the photo.
    d.tap((540, 1758), wait=0.8)
    d.read(0.4)
    d.tap((540, 1758), wait=2.0)
    d.read(1.2)
    d.tap("Agree and Send", wait=0.5)
    d.wait_for("Review Receipt")
    d.read(1.4)
    d.scroll(700, wait=0.6)
    d.read(0.6)
    d.tap("Use Items", wait=1.6)
    d.read(1.4)


# Payments from notifications. The page that chooses the app lists other apps' notifications too, so no film shows it.

LISTENER = f"{APP}/{APP}.CashcavalNotificationListener"
SCANNER = f"{APP}/{APP}.CashcavalScanService"


def pages_of_attract(d):
    """Adds the bank account's shadow account in a data set that doesn't know the bank, up to the list of sources."""
    d.tap("More")
    d.scroll(900)
    d.tap("Shadow Accounts", wait=2)
    d.tap("Add Shadow Account", wait=1.5)
    d.tap("Attract", wait=1.5)
    d.scroll(700)


def close_settings(d):
    """Lets Android's settings open on the page that is asked for, not on the one that was left. Opening them once more
    here makes them quick in the film."""
    d.shell("am force-stop com.android.settings")
    d.shell("am start -a android.settings.ACCESSIBILITY_SETTINGS")
    d.wait(3.5)
    d.key("BACK", wait=1)
    d.start(1.5)


def has_notification_access(d):
    return LISTENER in d.shell("settings get secure enabled_notification_listeners")


def has_scan_access(d):
    return SCANNER in d.shell("settings get secure enabled_accessibility_services")


def notification_access(d, on):
    close_settings(d)
    d.shell(f"cmd notification {'allow' if on else 'disallow'}_listener {LISTENER}")
    d.wait(1.5)


def notification_settings(d):
    """Opens Android's page with the switch, as Cashcaval's Open Settings button does."""
    d.shell("am start -a android.settings.NOTIFICATION_LISTENER_DETAIL_SETTINGS --es "
            f"android.provider.extra.NOTIFICATION_LISTENER_COMPONENT_NAME {LISTENER}")
    d.wait(2.5)


def notification_template(d):
    """Goes through the setup up to the page that marks the words of a message."""
    notification_access(d, True)
    d.shell(f"am broadcast -n {BANK}/.PaymentReceiver -e reset 1")
    d.pay("Floorblues", "7.20", wait=7)
    pages_of_attract(d)
    d.tap("Notifications", wait=2.5)
    d.scroll(900)
    d.tap("Attract", pick="bottom")
    d.tap("Next", wait=2.5)


@showcase("notifications-ask", database="unlinked.sqlite", expect=lambda d: has_notification_access(d), still=0.3,
          hold=0.2)
def notifications_ask(d):
    notification_access(d, False)
    pages_of_attract(d)
    d.tap("Notifications", wait=2.5)
    yield
    d.read(0.7)
    d.tap("Allow Access", wait=1.2)
    d.read(1.5)
    d.tap("Open Settings", wait=5)
    d.read(0.6)
    d.tap("Allow notification access", wait=1.6)
    d.read(1.6)
    d.tap("Allow", wait=1.4)
    d.read(1.0)


@showcase("notifications", rehearse=False, database="unlinked.sqlite", expect="€4.65", slow=5)
def notifications(d):
    notification_template(d)
    for word in ("7.20", "Merchant", "Floorblues"):
        d.tap(word, wait=0.6)
    d.scroll(1150)
    d.tap("Save", wait=3)
    for _ in range(4):
        d.key("BACK", wait=0.7)
    d.start()
    tab(d, "Transactions", "Search Transactions")
    d.scroll(800, wait=1.5)
    yield
    # No other payment has this amount, so Cashcaval doesn't ask whether it is one of them.
    d.pay("Sundollars", "4.65", wait=4)
    d.read(1.4)


@showcase("notifications-off", expect=lambda d: not has_notification_access(d), still=0.2, slow=5)
def notifications_off(d):
    notification_access(d, True)
    notification_settings(d)
    yield
    d.tap("Allow notification access", wait=1.4)
    d.read(1.0)
    d.tap("Turn off", wait=1.4)
    d.read(1.0)


# The scan of a bank's app. Looking up a text pauses the scan's service, and makes Android's page for it load again and
# miss the next tap. These steps tap fixed places, and need no rehearsal.

def scan_access(d, on):
    close_settings(d)
    d.shell(f"settings put secure enabled_accessibility_services {SCANNER if on else chr(39) * 2}")
    d.shell(f"settings put secure accessibility_enabled {int(on)}")
    d.wait(1)


def scan_page(d):
    external_account(d)
    d.scroll(420)
    d.tap("Add Source", wait=2)
    d.tap("App scan", wait=2.5)


@showcase("scan-disclosure", rehearse=False, expect=lambda d: has_scan_access(d), still=0.3, slow=5,
          hold=0.2)
def scan_disclosure(d):
    scan_access(d, False)
    scan_page(d)
    yield
    d.read(0.8)
    # Turn on in Settings, Cashcaval scan, Use Cashcaval scan and Allow.
    # Android's settings can take ten seconds to open while the screen is filmed.
    d.tap((540, 1500), wait=9)
    d.tap((400, 497), wait=6)
    d.tap((540, 421), wait=4)
    d.read(1.4)
    d.tap((540, 1382), wait=4)
    d.read(0.9)


@showcase("scan-not-now", expect="Turn on in Settings", still=0.3, hold=0.2)
def scan_not_now(d):
    scan_access(d, False)
    external_account(d)
    d.scroll(420)
    yield
    d.tap("Add Source", wait=1.0)
    d.tap("App scan", wait=1.4)
    d.read(2.0)
    d.tap("Not now", wait=1.2)
    d.tap("Add Source", wait=1.0)
    d.tap("App scan", wait=1.4)
    d.read(1.2)


@showcase("scan-off", rehearse=False, expect=lambda d: not has_scan_access(d), still=0.2, slow=5)
def scan_off(d):
    scan_access(d, True)
    d.shell("am start -a android.settings.ACCESSIBILITY_SETTINGS")
    d.wait(2.5)
    yield
    d.tap((540, 520), wait=2.0)
    d.read(0.5)
    d.tap((985, 420), wait=1.6)
    d.read(0.8)
    d.tap((838, 1062), wait=1.4)
    d.read(0.8)


def scan_attract(d):
    """Starts the scan, scrolls through the payments in the bank's app, taps Done, and looks at the result."""
    d.tap((540, 1306), wait=2.2)
    for _ in range(4):
        d.swipe((540, 1520), (540, 1100), seconds=0.6, wait=0.5)
    d.tap((785, 315), wait=2.5)
    d.read(1.0)
    d.scroll(620, wait=0.6)


@showcase("app-scan", rehearse=False, expect=lambda d: scan_access(d, False) or d.shows("New"), hold=0.1)
def app_scan(d):
    d.shell(f"am broadcast -n {BANK}/.PaymentReceiver -e reset 1")
    d.shell(f"am force-stop {BANK}")
    scan_access(d, False)
    scan_page(d)
    # Agrees to the disclosure, and turns the access on without Android's pages.
    d.tap("Turn on in Settings", wait=2)
    scan_access(d, True)
    d.start(4)
    d.tap((558, 748), wait=2.5)
    d.tap((558, 1049), wait=2)
    yield
    scan_attract(d)


@showcase(DECLARATION, expect=lambda d: scan_access(d, False) or d.shows("New"), still=0.3, hold=0.8, width=720,
          quality=28)
def google_play_accessibility(d):
    """The video of Google Play's accessibility declaration, in one take from Home: the way to the disclosure, saying no,
    coming back, saying yes, Android's own question, and the scan. The site doesn't show it."""
    d.shell(f"am broadcast -n {BANK}/.PaymentReceiver -e reset 1")
    d.shell(f"am force-stop {BANK}")
    scan_access(d, False)
    yield
    d.read(0.5)
    d.tap("More", wait=1.0)
    d.scroll(900)
    d.read(0.5)
    d.tap("Shadow Accounts", wait=1.4)
    d.read(0.5)
    d.tap("Attract", wait=1.4)
    d.read(0.5)
    d.scroll(420)
    d.tap("Add Source", wait=1.0)
    d.read(1.0)
    d.tap("App scan", wait=1.4)
    d.read(6.0)
    d.tap("Not now", wait=1.4)
    d.read(0.8)
    d.tap("Add Source", wait=1.0)
    d.tap("App scan", wait=1.4)
    d.read(1.5)
    yield
    d.tap("Turn on in Settings", wait=3)
    d.read(1.0)
    # From here on a lookup would disturb the service. Cashcaval scan, Use Cashcaval scan and Allow.
    d.tap((400, 497), wait=2)
    d.read(1.2)
    d.tap((540, 421), wait=2)
    d.read(3.0)
    d.tap((540, 1382), wait=1.5)
    d.read(1.0)
    d.key("BACK", wait=1.2)
    d.key("BACK", wait=2)
    d.read(1.0)
    # The app to read, and Attract in the list of apps.
    d.tap((558, 748), wait=1.5)
    d.read(0.8)
    d.tap((558, 1049), wait=1.5)
    d.read(1.2)
    scan_attract(d)
    d.read(1.2)


def prepare(d, entry, slow=1):
    d.slow_down(slow)
    # Takes down the bank's notifications of an earlier run, and ends the access to them. With the access, Android starts
    # Cashcaval again while its data is replaced, and Cashcaval writes the old ones back.
    d.shell(f"am force-stop {BANK}; cmd notification disallow_listener {LISTENER}")
    d.load(entry["database"], **entry["settings"])
    d.start()
    d.until("Net Worth")
    # The numbers on Home count up first.
    d.wait(4)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("data", type=pathlib.Path)
    parser.add_argument("output", type=pathlib.Path)
    parser.add_argument("names", nargs="*")
    parser.add_argument("--no-screen", action="store_true", help="leave the screen as an earlier run prepared it")
    parser.add_argument("--forms", action="store_true", help="only write the GIFs and the video for the stores' forms, to <output>/forms")
    parser.add_argument("--camera", action="store_true", help="only write <output>/camera.mp4, the receipt that the emulator's camera sees")
    parser.add_argument("--cut", action="store_true", help="only cut the films again, without a device")
    args = parser.parse_args()
    d = Device(args.data, args.output / "raw")
    names = args.names or [*PICTURES, *SHOWCASES]
    if args.camera:
        film.camera(args.data / "receipts" / "crossroads-table.jpg", args.output / "camera.mp4", RECEIPT_SLOW)
        return
    if args.forms:
        folder = args.output / "forms"
        folder.mkdir(exist_ok=True)
        for name in FORMS:
            film.gif(args.output / f"{name}.webm", folder / f"{name}.gif")
        film.mp4(args.output / f"{DECLARATION}.webm", folder / f"{DECLARATION}.mp4")
        return
    if args.cut:
        for name in names:
            length = film.cut(d.output / f"{name}.webm", args.output / name, **SHOWCASES[name]["cut"])
            print(f"{name}: {length:.1f} s")
        return
    if not args.no_screen:
        d.prepare_screen()
    for name in names:
        began = time.time()
        if name in PICTURES:
            entry = PICTURES[name]
            d.places, d.started = {}, None
            prepare(d, entry)
            entry["steps"](d)
            file = d.screenshot(name)
            Image.open(file).convert("RGB").save(args.output / f"{name}.png", optimize=True)
        else:
            entry = SHOWCASES[name]
            for attempt in range(1, ATTEMPTS + 1):
                try:
                    if entry["rehearse"]:
                        prepare(d, entry)
                        d.rehearse(entry["steps"])
                    prepare(d, entry, entry["slow"])
                    d.record(name, entry["steps"])
                    expect = entry["expect"]
                    if d.shows(expect) if isinstance(expect, str) else expect(d):
                        break
                    problem = "the last screen isn't the expected one"
                except LookupError as error:
                    problem = str(error)
                d.screenshot(f"{name}-problem")
                print(f"{name}, attempt {attempt}: {problem[:300]}", flush=True)
            else:
                sys.exit(1)
            length = film.cut(d.output / f"{name}.webm", args.output / name, **entry["cut"])
            size = (args.output / f"{name}.webm").stat().st_size // 1024
            usual, longest = film.smoothness(args.output / f"{name}.webm")
            print(f"{name}: {length:.1f} s, {size} KB, a new picture every {usual} ms (9 of 10 within {longest}), "
                  f"jumps at {film.jumps(args.output / f'{name}.webm')},", end=" ")
        print(f"{name} took {time.time() - began:.0f} s", flush=True)


if __name__ == "__main__":
    main()
