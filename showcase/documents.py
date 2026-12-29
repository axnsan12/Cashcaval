# /// script
# requires-python = ">=3.11"
# dependencies = ["openpyxl", "pillow"]
#
# [[tool.uv.index]]
# url = "https://pypi.org/simple"
# default = true
# ///
"""Writes the invented paperwork of the showcase: bank statements and receipts.

    uv run showcase/documents.py <folder with dataset.json>

Statements of the bank Attract go to statements/, one per month as CSV, XLSX and PDF, with a period, an
opening and a closing balance. Receipts go to receipts/ as pictures. The bank, the shops and the numbers
don't exist, and every document says that it is a sample.
"""
import csv
import datetime as dt
import html
import json
import pathlib
import random
import sys
from concurrent.futures import ThreadPoolExecutor

from openpyxl import Workbook
from openpyxl.styles import Alignment, Font, PatternFill
from PIL import Image, ImageDraw, ImageFilter, ImageFont

from browser import draw

ROOT = pathlib.Path(__file__).resolve().parent.parent
FONTS = ROOT / "budget" / "assets" / "fonts"
ATTRACT = "F2545B"
SAMPLE = "Sample document. Attract is an invented bank."


def booked_on(when, today):
    """The bank books a payment on the next day, but within its month, so that each statement is complete. It has booked
    today's payments already."""
    day = when.date() + dt.timedelta(days=1)
    return day if day.month == when.month and day <= today else when.date()


def months_of(data):
    """Splits the bank's rows into statements by the day they were booked."""
    today = dt.date.fromisoformat(data["date"])
    balance = data["bank"]["opening"]
    rows = []
    for row in data["bank"]["rows"]:
        when = dt.datetime.fromisoformat(row["when"])
        rows.append({**row, "paid": when.date(), "booked": booked_on(when, today)})
    rows.sort(key=lambda r: (r["booked"], r["when"]))
    months = {}
    for row in rows:
        if row["booked"] > today:
            continue
        balance = round(balance + row["amount"], 2)
        months.setdefault(row["booked"].strftime("%Y-%m"), []).append({**row, "balance": balance})
    opening = data["bank"]["opening"]
    for month, entries in months.items():
        first = entries[0]["booked"].replace(day=1)
        last = (first + dt.timedelta(days=32)).replace(day=1) - dt.timedelta(days=1)
        yield dict(month=month, start=first, end=min(last, today), opening=opening, closing=entries[-1]["balance"], rows=entries)
        opening = entries[-1]["balance"]


HEADER = ["Booking date", "Purchase date", "Description", "Amount", "Balance"]


def write_csv(statement, path):
    with open(path, "w", newline="", encoding="utf-8") as file:
        writer = csv.writer(file)
        writer.writerow(HEADER)
        for r in statement["rows"]:
            writer.writerow([r["booked"], r["paid"], r["text"], f"{r['amount']:.2f}", f"{r['balance']:.2f}"])


def write_xlsx(statement, data, path):
    book = Workbook()
    sheet = book.active
    sheet.title = "Statement"
    sheet.append(["Attract"])
    sheet["A1"].font = Font(bold=True, size=18, color=ATTRACT)
    sheet.append([f"{data['holder']} · {data['iban']}"])
    sheet.append([f"{statement['start']:%d.%m.%Y} to {statement['end']:%d.%m.%Y}"])
    sheet.append([SAMPLE])
    sheet.append([])
    sheet.append(HEADER)
    for cell in sheet[6]:
        cell.font = Font(bold=True, color="FFFFFF")
        cell.fill = PatternFill("solid", fgColor=ATTRACT)
    for r in statement["rows"]:
        sheet.append([r["booked"], r["paid"], r["text"], r["amount"], r["balance"]])
    for row in sheet.iter_rows(min_row=7):
        row[0].number_format = row[1].number_format = "dd.mm.yyyy"
        row[3].number_format = row[4].number_format = "#,##0.00"
        row[3].alignment = row[4].alignment = Alignment(horizontal="right")
    for column, width in zip("ABCDE", (12, 12, 40, 12, 12)):
        sheet.column_dimensions[column].width = width
    book.save(path)


def write_pdf(statement, data, path):
    rows = "".join(f"<tr><td>{r['booked']:%d.%m.%Y}<td>{r['paid']:%d.%m.%Y}<td>{html.escape(r['text'])}"
                   f"<td>{r['amount']:,.2f}<td>{r['balance']:,.2f}" for r in statement["rows"])
    draw(f"""<title>Attract statement {statement['month']}</title><style>
      @page {{ size: A4; margin: 14mm; }}
      body {{ margin: 0; font: 9pt Arial, Helvetica, sans-serif; color: #23233f; -webkit-print-color-adjust: exact; }}
      header, section {{ display: flex; justify-content: space-between; align-items: center; }}
      header {{ background: #{ATTRACT}; color: #fff; padding: 5mm; }}
      h1 {{ margin: 0; font-size: 22pt; }}
      section {{ margin: 5mm 0; line-height: 1.6; }}
      section div:last-child {{ text-align: right; }}
      table {{ width: 100%; border-collapse: collapse; }}
      th {{ text-align: left; border-bottom: 1px solid; }}
      th, td {{ padding: 1mm 0; }}
      th:nth-child(n+4), td:nth-child(n+4) {{ text-align: right; }}
      </style><header><h1>Attract</h1>Account statement {statement['start']:%d.%m.%Y} - {statement['end']:%d.%m.%Y}</header>
      <section><div>{data['holder']}<br>{data['iban']}</div>
      <div>Opening balance {statement['opening']:,.2f} EUR<br>Closing balance {statement['closing']:,.2f} EUR</div></section>
      <table><thead><tr>{''.join(f'<th>{h}' for h in HEADER)}</thead>{rows}</table><p><i>{SAMPLE}</i>""", path)


# name, quantity, unit, price of one, amount
CROSSROADS_ITEMS = [
    ("OAT MILK 1L", 2, "", 1.89, 3.78),
    ("SOURDOUGH LOAF", 1, "", 3.20, 3.20),
    ("MOUNTAIN CHEESE", 0.312, "kg", 24.90, 7.77),
    ("CHERRY TOMATOES 500G", 1, "", 2.49, 2.49),
    ("RIGATONI 500G", 2, "", 1.35, 2.70),
    ("CAT FOOD SALMON 12X85G", 1, "", 8.99, 8.99),
    ("SHOWER GEL CITRUS", 1, "", 2.79, 2.79),
    ("SPARKLING WATER 1.5L", 1, "", 0.95, 0.95),
    ("BOTTLE DEPOSIT", 1, "", 0.25, 0.25),
    ("CLUB DISCOUNT CHEESE", 1, "", -1.20, -1.20),
]


def font(size, bold=False):
    return ImageFont.truetype(str(FONTS / f"Inconsolata-{'Bold' if bold else 'Regular'}.ttf"), size)


def receipt(lines, path, room=0):
    """Draws a till receipt on a table, a little crooked, the way a phone photographs it. `room` adds that much table on
    every side, for a camera that moves over it."""
    width, line = 620, 34
    paper = Image.new("RGB", (width, 80 + sum(l.get("height", line) for l in lines) + 60), "#fdfcf8")
    draw = ImageDraw.Draw(paper)
    y = 50
    for l in lines:
        f = font(l.get("size", 27), l.get("bold", False))
        if l.get("rule"):
            draw.line([(36, y + 12), (width - 36, y + 12)], fill="#8a8a86", width=2)
        elif "right" in l:
            draw.text((36, y), l["text"], font=f, fill="#2a2a2c")
            draw.text((width - 36, y), l["right"], font=f, fill="#2a2a2c", anchor="ra")
        else:
            draw.text((width / 2, y), l["text"], font=f, fill=l.get("fill", "#2a2a2c"), anchor="ma")
        y += l.get("height", line)
    # A torn lower edge.
    teeth = random.Random(3)
    for x in range(0, width, 14):
        draw.polygon([(x, paper.height), (x + 7, paper.height - teeth.randint(8, 13)), (x + 14, paper.height)], fill="#6d5846")
    table = Image.new("RGB", (900 + 2 * room, paper.height + 260 + 2 * room), "#6d5846")
    grain = ImageDraw.Draw(table)
    rng = random.Random(9)
    for _ in range(240 * table.height // (paper.height + 260)):
        gy = rng.randint(0, table.height)
        shade = rng.choice(["#665240", "#745f4c", "#6a5643", "#78634f"])
        grain.line([(0, gy), (table.width, gy + rng.randint(-14, 14))], fill=shade, width=rng.randint(1, 5))
    table = table.filter(ImageFilter.GaussianBlur(1.6))
    layer = Image.new("RGBA", table.size, (0, 0, 0, 0))
    layer.paste(paper, ((table.width - width) // 2, 130 + room))
    layer = layer.rotate(-1.6, resample=Image.BICUBIC)
    shadow = Image.new("RGBA", table.size, (0, 0, 0, 0))
    shadow.paste(Image.new("RGBA", table.size, (20, 12, 6, 120)), (12, 16), layer.split()[3])
    table.paste(shadow.filter(ImageFilter.GaussianBlur(14)), (0, 0), shadow.filter(ImageFilter.GaussianBlur(14)))
    table.paste(layer, (0, 0), layer)
    table.save(path, quality=90)


def write_receipts(data, folder):
    today = dt.date.fromisoformat(data["date"])
    total = round(sum(i[4] for i in CROSSROADS_ITEMS), 2)
    lines = [dict(text="CROSSROADS", size=58, bold=True, height=64, fill="#2E7D4F"),
             dict(text="Market Square 4 · Store 0412"), dict(text="Sample receipt, invented shop", size=22), dict(rule=True)]
    for name, quantity, unit, price, amount in CROSSROADS_ITEMS:
        lines.append(dict(text=name, right=f"{amount:.2f}"))
        if unit:
            lines.append(dict(text=f"  {quantity:.3f} {unit} x {price:.2f}", right="", size=24, height=30))
        elif quantity > 1:
            lines.append(dict(text=f"  {quantity} x {price:.2f}", right="", size=24, height=30))
    lines += [dict(rule=True), dict(text="TOTAL EUR", right=f"{total:.2f}", size=40, bold=True, height=52),
              dict(text="CARD ATTRACT", right=f"**** {data['card']}"), dict(rule=True),
              dict(text=f"{today:%d.%m.%Y}  10:47   Till 3"), dict(text="Thank you, and mind the traffic.", size=24)]
    receipt(lines, folder / "crossroads.jpg")
    receipt(lines, folder / "crossroads-table.jpg", room=500)

    lines = [dict(text="TRATTORIA", size=34, bold=True, height=36), dict(text="AL DENTIST", size=56, bold=True, height=62, fill="#B3372B"),
             dict(text="Molar Street 32"), dict(text="Sample receipt, invented place", size=22), dict(rule=True)]
    dinner = [("RIGATONI AL DENTE", 14.50), ("LASAGNA DELLA NONNA", 16.00), ("RISOTTO WISDOM", 17.00), ("HOUSE RED 0.75L", 21.00),
              ("STILL WATER", 4.00), ("TIRAMISU X2", 13.00)]
    lines += [dict(text=n, right=f"{a:.2f}") for n, a in dinner]
    lines += [dict(rule=True), dict(text="TOTAL EUR", right=f"{sum(a for _, a in dinner):.2f}", size=40, bold=True, height=52),
              dict(text="Three guests. Please floss.", size=24)]
    receipt(lines, folder / "al-dentist.jpg")
    return total


def main():
    folder = pathlib.Path(sys.argv[1])
    data = json.loads((folder / "dataset.json").read_text(encoding="utf-8"))
    statements = folder / "statements"
    receipts = folder / "receipts"
    statements.mkdir(exist_ok=True)
    receipts.mkdir(exist_ok=True)
    index, pdfs = [], []
    for s in months_of(data):
        base = statements / f"attract-{s['month']}"
        write_csv(s, f"{base}.csv")
        write_xlsx(s, data, f"{base}.xlsx")
        pdfs.append((s, data, f"{base}.pdf"))
        index.append({k: str(s[k]) if k in ("start", "end") else s[k] for k in ("month", "start", "end", "opening", "closing")})
    with ThreadPoolExecutor(4) as pool:
        list(pool.map(lambda pdf: write_pdf(*pdf), pdfs))
    (statements / "index.json").write_text(json.dumps(index, indent=1), encoding="utf-8")
    print(f"{len(index)} statements, Crossroads receipt of {write_receipts(data, receipts):.2f}")


if __name__ == "__main__":
    main()
