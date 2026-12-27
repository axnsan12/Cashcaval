# /// script
# requires-python = ">=3.11"
# ///
"""Makes the invented year of Robin Nickels, which every showcase of Cashcaval uses.

    python showcase/dataset.py <output folder> [--date 2026-12-27]

Writes dataset.json. `budget/tool/showcase/seed_showcase.dart` turns it into a database, `documents.py` into
bank statements and receipts, and `companion_apps.py` into the lists that the mock bank app shows. All
dates count back from --date, and the same date always gives the same data.

Every name in here is invented. Keep it that way: no real bank, shop, person, account number or amount.
"""
import argparse
import datetime as dt
import json
import pathlib
import random

DAY = dt.timedelta(days=1)

ACCOUNTS = [
    # key, name, currency, colour, icon, balance on the day of the data
    ("attract", "Attract", "eur", "f2545b", "bank.png", 2146.37),
    ("savings", "Attract Savings", "eur", "f29a3f", "piggy-bank.png", 6350.00),
    ("otherwise", "Otherwise", "gbp", "8a4fc4", "earth.png", 214.60),
    ("broker", "Trade Kingdom", "eur", "2b8a6c", "increase.png", 8412.55),
    ("cash", "Cash", "eur", "5c8fd6", "money.png", 63.20),
    ("pending", "Owed by friends", "eur", "8d99ae", "exchange-arrows.png", None),
]

CATEGORIES = [
    # key, name, colour, icon, income
    ("0", "Balance Correction", "607d8b", "charts.png", False),
    ("groceries", "Groceries", "4caf50", "groceries.png", False),
    ("dining", "Eating Out", "ff7043", "cutlery.png", False),
    ("coffee", "Coffee", "a1795a", "coffee-cup.png", False),
    ("home", "Home", "5c6bc0", "house.png", False),
    ("bills", "Bills", "26a69a", "bills.png", False),
    ("transport", "Transport", "f6b73c", "tram.png", False),
    ("shopping", "Shopping", "ec407a", "shopping.png", False),
    ("fun", "Fun", "42a5f5", "popcorn.png", False),
    ("health", "Health", "ef5350", "healthcare-and-medical.png", False),
    ("cat", "Cat", "8d6e63", "cat.png", False),
    ("travel", "Travel", "29b6c8", "plane.png", False),
    ("gifts", "Gifts", "ab47bc", "gift.png", False),
    ("loans", "Loans", "78909c", "loan.png", False),
    ("salary", "Salary", "66bb6a", "money-bag.png", True),
]

TAGS = [
    ("london-weekend", "london-weekend", "29b6c8", "🎡"),
    ("new-kitchen", "new-kitchen", "5c6bc0", "🔧"),
    ("date-night", "date-night", "ec407a", "🌙"),
    ("pasta-night", "pasta-night", "ffa726", "🍝"),
    ("half-marathon", "half-marathon", "ff7043", "🏃"),
    ("birthday", "birthday", "ab47bc", "🎂"),
    ("office-lunch", "office-lunch", "f6b73c", "🥡"),
    ("tax-deductible", "tax-deductible", "607d8b", "🧾"),
]

PEOPLE = [
    ("freja", "Freja", "26a69a"),
    ("luca", "Luca", "5c6bc0"),
    ("noor", "Noor", "ec407a"),
    ("tomas", "Tomás", "f29a3f"),
    ("mum", "Mum", "ab47bc"),
]

# What the bank's own texts call a merchant.
BANK_TEXT = {
    "Crossroads": "CROSSROADS 0412",
    "Buyland": "BUYLAND SUPERSTORE 77",
    "Rye & Shine": "RYE AND SHINE BAKERY",
    "Sundollars": "SUNDOLLARS COFFEE 1138",
    "Wok Around the Clock": "WOK AROUND THE CLOCK",
    "Trattoria Al Dentist": "TRATTORIA AL DENTIST",
    "Mitten": "MITTEN*DELIVERY 8H2K",
    "Unter": "UNTER *TRIP",
    "MetroGnome": "METROGNOME CITY PASS",
    "Husk": "HUSK STATION 23",
    "Allen & Key": "ALLEN AND KEY FURNITURE",
    "Orinoco": "ORINOCO.EXAMPLE*MKTPLACE",
    "Hem & Haw": "HEM AND HAW 09",
    "Pentathlon": "PENTATHLON SPORT",
    "Nuts & Volts": "NUTS AND VOLTS",
    "Floorblues": "FLOORBLUES PHARMACY 5",
    "Barely Fit": "BARELY FIT MEMBERSHIP",
    "Watt Now": "WATT NOW ENERGY",
    "Fibre Optimist": "FIBRE OPTIMIST INTERNET",
    "Clementine Mobile": "CLEMENTINE MOBILE",
    "Knock on Wood": "KNOCK ON WOOD INSURANCE",
    "Bingebox": "BINGEBOX.EXAMPLE",
    "Earworm": "EARWORM MUSIC",
    "Vapour": "VAPOUR GAMES",
    "Reel Deal": "REEL DEAL CINEMA",
    "Whoosh Air": "WHOOSH AIR",
    "Paws & Effect": "PAWS AND EFFECT VET",
    "Petal Pushers": "PETAL PUSHERS",
    "Prose & Cons": "PROSE AND CONS BOOKS",
    "Hair Today": "HAIR TODAY",
    "The Quid & Pro": "THE QUID AND PRO LONDON",
    "Pillow Talk Hotel": "PILLOW TALK HOTEL LONDON",
    "Mind the Snack": "MIND THE SNACK LONDON",
    "Museum of Lost Umbrellas": "MUSEUM LOST UMBRELLAS",
    "Perpetual Motion": "SALARY PERPETUAL MOTION",
    "Rent": "STANDING ORDER RENT",
}

# Near the real rate, because the app downloads that one when it is online.
GBP_PER_EUR = 0.838


def cents(value):
    return round(value + (1e-9 if value > 0 else -1e-9), 2)


class Year:
    def __init__(self, today):
        self.today = today
        self.random = random.Random(4711)
        self.start = (today.replace(day=1) - 350 * DAY).replace(day=1)
        self.rows = []
        self.composites = []
        self.transfers = []

    def day(self, date):
        """Midday of a date."""
        return dt.datetime(date.year, date.month, date.day, 12)

    def ago(self, days, time="12:00"):
        hour, minute = map(int, time.split(":"))
        d = self.today - days * DAY
        return dt.datetime(d.year, d.month, d.day, hour, minute)

    def add(self, when, name, amount, category, **more):
        """Adds a transaction. `amount` is negative for an expense."""
        row = dict(key=f"t{len(self.rows)}", when=when.isoformat(), name=name, amount=cents(amount),
                   category=category, account="attract", tags=[], people=[], note="")
        row.update(more)
        self.rows.append(row)
        return row

    def months(self):
        month = self.start
        while month <= self.today:
            yield month
            month = (month + 32 * DAY).replace(day=1)

    def price(self, low, high):
        value = self.random.uniform(low, high)
        return cents(int(value) + self.random.choice([.0, .2, .35, .49, .5, .65, .8, .95, .99]))


# The last days before the date of the data are written by hand: they are what the lists show first.
HAND_WRITTEN_DAYS = 11


def monthly(year):
    r = year.random
    for month in year.months():
        at = lambda day, time: dt.datetime(month.year, month.month, day, *map(int, time.split(":")))
        summer, winter = month.month in (6, 7, 8), month.month in (11, 12, 1, 2)
        plan = [
            (1, "07:00", "Rent", -780, "home", {}),
            (5, "08:10", "Knock on Wood", -12.40, "bills", {}),
            (8, "08:30", "Watt Now", -(38.20 if summer else 71.60 if winter else 52.90) - r.randint(0, 60) / 10, "bills", {}),
            (23, "09:00", "Perpetual Motion", 2310 if month.month >= 6 else 2210, "salary", dict(name="Salary")),
        ]
        for day, time, name, amount, category, more in plan:
            if at(day, time) < year.day(year.today):
                year.add(at(day, time), more.get("name", name), amount, category, bank=BANK_TEXT[name])
        if at(26, "10:00") < year.day(year.today):
            year.transfers.append(dict(when=at(26, "10:00").isoformat(), source="attract", target="savings",
                                       amount=250.0, title="To savings", goal="kitchen"))
        if at(9, "10:00") < year.day(year.today) and month > year.start:
            year.transfers.append(dict(when=at(9, "10:00").isoformat(), source="attract", target="savings",
                                       amount=65.0, title="Interrail money", goal="interrail"))
        if 270 * DAY <= year.today - month < 300 * DAY:
            year.add(at(15, "10:00"), "Mum", 1500, "loans", loan="mum", people=["mum"], bank="TRANSFER MUM")
        elif year.today - month < 270 * DAY and at(15, "10:00") < year.day(year.today):
            year.add(at(15, "10:00"), "Mum", -100, "loans", loan="mum", people=["mum"], bank="TRANSFER MUM")
        if at(12, "10:00") < year.day(year.today):
            year.transfers.append(dict(when=at(12, "10:00").isoformat(), source="attract", target="broker",
                                       amount=150.0, title="World index fund", goal=None))
            year.add(at(28 if month.month == 2 else 29, "18:00"), "Market value", cents(r.uniform(-60, 175)), "0",
                     account="broker") if at(28, "18:00") < year.day(year.today) else None


def everyday(year):
    """Fills the days up to the hand-written ones."""
    r = year.random
    date = year.start
    last = year.today - HAND_WRITTEN_DAYS * DAY
    london = {year.today - n * DAY for n in range(34, 38)}
    while date <= last:
        at = lambda time: dt.datetime(date.year, date.month, date.day, *map(int, time.split(":")))
        weekday = date.weekday()
        if date in london:
            date += DAY
            continue
        if weekday == 5:
            year.add(at("10:42"), "Crossroads", -year.price(44, 79), "groceries")
        if weekday == 2:
            year.add(at("18:21"), "Buyland", -year.price(12, 33), "groceries")
        if weekday in (0, 3) and r.random() < .75:
            year.add(at("08:%02d" % r.randint(5, 50)), "Sundollars", -r.choice([3.4, 4.2, 4.8, 5.1, 6.3]), "coffee")
        if weekday == 6 and r.random() < .7:
            year.add(at("09:15"), "Rye & Shine", -r.choice([3.8, 5.6, 6.4, 7.2]), "groceries")
        if weekday == 1 and r.random() < .55:
            year.add(at("12:%02d" % r.randint(20, 50)), "Wok Around the Clock", -year.price(9, 15), "dining",
                     tags=["office-lunch"], people=["noor"] if r.random() < .5 else [])
        if weekday == 4 and r.random() < .45:
            year.add(at("20:05"), "Mitten", -year.price(16, 29), "dining")
        if weekday == 4 and r.random() < .5:
            year.add(at("23:%02d" % r.randint(5, 50)), "Unter", -year.price(7, 15), "transport")
        if date.day == 6:
            year.add(at("19:02"), "Paws & Effect", -year.price(27, 42), "cat")
        if date.day == 11:
            year.add(at("17:44"), "Floorblues", -year.price(7, 23), "health")
        if date.day == 13 and date.month % 2:
            year.add(at("16:10"), "Hem & Haw", -year.price(29, 84), "shopping")
        if date.day == 16:
            year.add(at("21:12"), "Orinoco", -year.price(12, 58), "shopping")
        if date.day == 19:
            year.add(at("17:30"), "Hair Today", -24, "health")
        if date.day == 20 and date.month % 2 == 0:
            year.add(at("20:15"), "Reel Deal", -19, "fun", tags=["date-night"], people=["luca"])
        if date.day == 22 and date.month % 3 == 0:
            year.add(at("18:05"), "Pentathlon", -year.price(24, 79), "shopping", tags=["half-marathon"])
        if date.day == 24 and date.month % 2:
            year.add(at("15:20"), "Prose & Cons", -year.price(11, 27), "fun")
        if date.day == 27:
            year.add(at("11:35"), "Husk", -year.price(41, 56), "transport")
        date += DAY


def subscriptions(year):
    """Repeating payments, the paid ones of the year and the next one of each, which waits to be paid."""
    for name, day, amount, category, time in [
        ("MetroGnome", 2, -49.00, "transport", "07:15"),
        ("Barely Fit", 3, -29.99, "health", "06:00"),
        ("Fibre Optimist", 10, -34.90, "bills", "08:00"),
        ("Clementine Mobile", 14, -18.00, "bills", "08:00"),
        ("Bingebox", 17, -11.99, "fun", "06:30"),
        ("Earworm", 29, -10.99, "fun", "06:30"),
    ]:
        pending = False
        for month in [*year.months(), (year.today.replace(day=1) + 32 * DAY).replace(day=1)]:
            if month.month == 2 and day > 28:
                continue
            when = dt.datetime(month.year, month.month, day, *map(int, time.split(":")))
            paid = when.date() <= year.today
            if pending:
                break
            pending = not paid
            year.add(when, name, amount, category, repeats="monthly", paid=paid)
    # A yearly one and a single bill that is due.
    due = year.today + 6 * DAY
    year.add(dt.datetime(due.year, due.month, due.day, 9), "Cat vaccination", -46.0, "cat", upcoming=True, paid=False)


def london(year):
    """A weekend paid in pounds from the euro account."""
    who = dict(tags=["london-weekend"], people=["freja"])
    year.add(year.ago(71, "21:05"), "Whoosh Air", -94.60, "travel", note="Two seats #london-weekend @Freja", **who)

    def pounds(ago, time, name, amount, category, **more):
        year.add(year.ago(ago, time), name, -cents(amount / GBP_PER_EUR * 1.006), category,
                 original=[-amount, "gbp"], **who, **more)
    pounds(37, "16:40", "Pillow Talk Hotel", 168.00, "travel")
    pounds(37, "19:55", "The Quid & Pro", 46.50, "dining", note="Pie and two ales #london-weekend @Freja")
    pounds(36, "10:20", "Museum of Lost Umbrellas", 24.00, "fun")
    pounds(36, "13:10", "Mind the Snack", 13.80, "dining")
    pounds(35, "11:30", "Sundollars", 8.90, "coffee")
    year.add(year.ago(36, "18:30"), "Freja's half", 98.20, "travel", account="attract",
             bank="TRANSFER FREJA", tags=["london-weekend"], people=["freja"])


def kitchen(year):
    fronts = year.add(year.ago(58, "14:25"), "Allen & Key", -389.00, "home", tags=["new-kitchen"],
                      note="Cabinet fronts #new-kitchen")
    year.add(year.ago(41, "11:02"), "Allen & Key", 59.00, "home", tags=["new-kitchen"], links=fronts["key"],
             link_type="refund", note="Two fronts too many")
    year.add(year.ago(24, "13:48"), "Nuts & Volts", -72.40, "home", tags=["new-kitchen"], note="Lights under the cabinets")


def last_days(year):
    """The newest days, one by one."""
    year.add(year.ago(10, "18:32"), "Buyland", -27.35, "groceries")
    year.add(year.ago(9, "08:22"), "Sundollars", -4.80, "coffee")
    year.add(year.ago(8, "10:51"), "Crossroads", -58.62, "groceries")
    year.add(year.ago(8, "21:48"), "Orinoco", -38.99, "gifts", tags=["birthday"], people=["tomas"],
             note="Lego set for @Tomás #birthday")
    year.composites.append(dict(
        key="dinner", when=year.ago(7, "21:20").isoformat(), name="Trattoria Al Dentist", total=-85.50,
        category="dining", tags=["pasta-night"], people=["freja", "luca"], account="attract",
        note="Carbonara and tiramisu #pasta-night",
        items=[
            dict(name="My pasta and wine", amount=-28.50, category="dining", people=[]),
            dict(name="Freja's share", amount=-31.00, transfer="pending", people=["freja"]),
            dict(name="Luca's share", amount=-26.00, transfer="pending", people=["luca"]),
        ]))
    year.add(year.ago(6, "12:35"), "Wok Around the Clock", -13.50, "dining", tags=["office-lunch"], people=["noor"])
    year.add(year.ago(6, "19:10"), "Pentathlon", -64.95, "shopping", tags=["half-marathon"], note="Trail shoes #half-marathon")
    shoes = year.rows[-1]["key"]
    year.transfers.append(dict(when=year.ago(5, "17:45").isoformat(), source="pending", target="attract",
                               amount=31.0, title="Freja paid her share", goal=None))
    year.add(year.ago(5, "08:05"), "Sundollars", -5.10, "coffee")
    year.add(year.ago(4, "18:44"), "Paws & Effect", -34.50, "cat")
    year.add(year.ago(3, "17:20"), "Petal Pushers", -22.00, "gifts", people=["mum"], note="Flowers for @Mum")
    year.add(year.ago(3, "11:20"), "Buyland", -41.18, "groceries")
    year.add(year.ago(2, "23:12"), "Unter", -11.30, "transport", people=["luca"])
    year.add(year.ago(2, "20:15"), "Reel Deal", -19.00, "fun", tags=["date-night"], people=["luca"])
    year.add(year.ago(1, "11:06"), "Floorblues", -8.95, "health", hidden=True)
    year.add(year.ago(1, "15:30"), "Prose & Cons", -16.90, "fun")
    year.add(year.ago(0, "09:12"), "Rye & Shine", -6.40, "groceries", account="cash")
    return shoes


def balances(year):
    """Opening balances that lead to the balances in ACCOUNTS."""
    opening = {}
    for key, _, _, _, _, target in ACCOUNTS:
        if target is None:
            continue
        moved = sum(t["amount"] for t in year.rows if t["account"] == key and t.get("paid", True))
        moved += sum(c["total"] for c in year.composites if c["account"] == key)
        moved += sum(t["amount"] * ((t["target"] == key) - (t["source"] == key)) for t in year.transfers)
        opening[key] = cents(target - moved)
    return opening


def bank_rows(year):
    """What the bank Attract booked, oldest first: its statements and its app list these."""
    rows = []
    for t in year.rows:
        if t["account"] != "attract" or not t.get("paid", True):
            continue
        rows.append(dict(when=t["when"], text=t.get("bank") or BANK_TEXT.get(t["name"], t["name"].upper()),
                         name=t["name"], amount=t["amount"], original=t.get("original"), hidden=t.get("hidden", False)))
    for c in year.composites:
        rows.append(dict(when=c["when"], text=BANK_TEXT[c["name"]], name=c["name"], amount=c["total"], original=None,
                         hidden=False))
    for t in year.transfers:
        for side, sign in (("source", -1), ("target", 1)):
            if t[side] == "attract":
                rows.append(dict(when=t["when"], text="TRANSFER " + t["title"].upper(), name=t["title"],
                                 amount=sign * t["amount"], original=None, hidden=False))
    rows.sort(key=lambda row: row["when"])
    return rows


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("output", type=pathlib.Path)
    parser.add_argument("--date", type=dt.date.fromisoformat, default=dt.date.today())
    args = parser.parse_args()
    year = Year(args.date)
    monthly(year)
    everyday(year)
    subscriptions(year)
    london(year)
    kitchen(year)
    last_days(year)
    # The market moves only up to the last whole month.
    opening = balances(year)
    month = args.date.replace(day=1)
    data = dict(
        date=args.date.isoformat(), start=year.start.isoformat(), user="Robin",
        holder="Robin Nickels", iban="XX00 ATRC 0000 4821 0973", card="4821",
        gbp_per_eur=GBP_PER_EUR,
        accounts=[dict(key=k, name=n, currency=c, colour=col, icon=i, opening=opening.get(k)) for k, n, c, col, i, _ in ACCOUNTS],
        categories=[dict(key=k, name=n, colour=c, icon=i, income=inc) for k, n, c, i, inc in CATEGORIES],
        tags=[dict(key=k, name=n, colour=c, emoji=e) for k, n, c, e in TAGS],
        people=[dict(key=k, name=n, colour=c) for k, n, c in PEOPLE],
        goals=[
            dict(key="kitchen", name="New Kitchen", amount=6000, colour="5c6bc0", icon="cottage.png", income=True,
                 end=(month + 250 * DAY).isoformat()),
            dict(key="interrail", name="Interrail Summer", amount=1200, colour="29b6c8", icon="locomotive.png", income=True,
                 end=(month + 190 * DAY).isoformat()),
            # A loan's amount is what its first transaction brought in.
            dict(key="mum", name="Pay Back Mum", amount=0, colour="ab47bc", icon="heart.png", income=False, loan=True,
                 end=None),
        ],
        budgets=[
            dict(key="month", name="Monthly Spending", amount=2150, colour="4b5bd6", start=year.start.isoformat(), every="monthly",
                 limits=dict(groceries=380, dining=180, fun=90, shopping=160), exclude=[]),
            dict(key="food", name="Food and Coffee", amount=560, colour="4caf50", start=year.start.isoformat(), every="monthly",
                 categories=["groceries", "dining", "coffee"], limits={},
                 earlier=[[(month - DAY).replace(day=1).isoformat(), 480]]),
            dict(key="london", name="London Weekend", amount=520, colour="29b6c8", start=(args.date - 37 * DAY).isoformat(),
                 end=(args.date - 34 * DAY).isoformat(), every=None, categories=["travel", "dining", "fun", "coffee"], limits={},
                 pinned=False),
        ],
        transactions=[t for t in year.rows if not t.get("hidden")],
        composites=year.composites,
        transfers=year.transfers,
        bank=dict(name="Attract", opening=opening["attract"], rows=bank_rows(year)),
    )
    args.output.mkdir(parents=True, exist_ok=True)
    (args.output / "dataset.json").write_text(json.dumps(data, ensure_ascii=False, indent=1), encoding="utf-8")
    spent = {}
    for t in data["transactions"]:
        if t["when"][:7] == args.date.isoformat()[:7] and t["amount"] < 0 and t.get("paid", True) and t["category"] != "0":
            spent[t["category"]] = cents(spent.get(t["category"], 0) + t["amount"])
    print(f"{len(data['transactions'])} transactions from {year.start}, {len(data['bank']['rows'])} bank rows")
    print("this month:", {k: v for k, v in sorted(spent.items(), key=lambda kv: kv[1])}, "opening:", opening)


if __name__ == "__main__":
    main()
