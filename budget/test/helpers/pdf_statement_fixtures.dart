import 'package:budget/struct/external/pdfText.dart';

import 'pdf_fixture.dart';

// Invented PDF statements in the layouts of the built-in issuer parsers. Each layout is a list of
// pages of text runs, which `fragmentsOf` turns into positioned words (as PDFium would give them)
// and buildFixturePdf turns into a real PDF. Every name, merchant, amount and date here is made up.

// Approximate Helvetica advance widths, in ems.
double _charWidth(String c) {
  if (RegExp(r'[0-9]').hasMatch(c)) return 0.556;
  if (" .,:;|'!iIl".contains(c)) return 0.278;
  if (c == "-" || c == "+") return 0.4;
  if (RegExp(r'[A-Z]').hasMatch(c)) return 0.667;
  if (c == "m" || c == "w") return 0.833;
  return 0.5;
}

// Returns the words of `pages` with boxes close to Helvetica's: capitals and digits from the
// baseline up to 0.72 em, and the thin boxes PDFium gives "-" and "+".
PdfStatementText fragmentsOf(List<List<PdfFixtureText>> pages, {bool protected = false}) {
  return PdfStatementText([
    for (int p = 0; p < pages.length; p++)
      PdfTextPage(
        index: p,
        width: 595,
        height: 842,
        words: [
          for (PdfFixtureText run in pages[p]) ..._wordsOf(run, p),
        ],
      ),
  ], protected: protected);
}

List<PdfTextFragment> _wordsOf(PdfFixtureText run, int page) {
  List<PdfTextFragment> words = [];
  double x = run.x;
  double size = run.size;
  for (String word in run.text.split(" ")) {
    double width = word.split("").fold(0.0, (sum, c) => sum + _charWidth(c) * size);
    if (word.isNotEmpty) {
      bool sign = word == "-" || word == "+";
      words.add(
        PdfTextFragment(
          word,
          page: page,
          left: x,
          top: sign ? run.y - 0.33 * size : run.y - 0.72 * size,
          right: x + width,
          bottom: sign ? run.y - 0.24 * size : run.y + (word.contains(RegExp('[gjpqy,]')) ? 0.2 : 0) * size,
        ),
      );
    }
    x += width + 0.278 * size;
  }
  return words;
}

// One transaction line of a BT Direct statement.
class BtLine {
  const BtLine(this.date, this.description, this.amount, {this.signApart = true, this.trailing});

  final String date;
  final String description;
  // With its sign: "-84.00" or "+400.00".
  final String amount;
  // Whether the sign sits apart from the number, as most lines draw it.
  final bool signApart;
  // Text after the amount: a page marker or barcode glyphs.
  final String? trailing;
}

// A BT Direct card statement: the summary box on the first page, then the transaction table, one
// list of lines per page. `diacritics` prints the labels with Romanian letters, which the PDF
// fixture can't encode. `overprint` draws the summary box four times, slightly offset, as real
// statements do to make it look bold, with a barcode glyph as tall as two of its lines beside it.
List<List<PdfFixtureText>> btDirectStatement({
  required String issued,
  required String due,
  required String previous,
  required String used,
  required String repaid,
  required String total,
  required List<List<BtLine>> pages,
  bool diacritics = true,
  bool overprint = false,
}) {
  String d(String withMarks, String without) => diacritics ? withMarks : without;
  List<List<PdfFixtureText>> result = [];
  for (int p = 0; p < pages.length; p++) {
    List<PdfFixtureText> page = [];
    double y;
    if (p == 0) {
      List<PdfFixtureText> summary = [
        PdfFixtureText(40, 40, "Nr. 0000000001"),
        PdfFixtureText(40, 70, d("Număr card", "Numar card")),
        PdfFixtureText(150, 70, d("Număr cont", "Numar cont")),
        PdfFixtureText(330, 70, "Valoare extras anterior"),
        PdfFixtureText(480, 70, previous),
        PdfFixtureText(40, 82, "000000******0000"),
        PdfFixtureText(150, 82, "0000000000000000"),
        PdfFixtureText(330, 82, d("Suma rambursată extras curent", "Suma rambursat extras curent")),
        PdfFixtureText(480, 82, repaid),
        PdfFixtureText(330, 94, d("Suma utilizată extras curent", "Suma utilizat extras curent")),
        PdfFixtureText(480, 94, used),
        PdfFixtureText(40, 110, "Data emiterii extrasului"),
        PdfFixtureText(150, 110, d("Data scadenței", "Data scadentei")),
        PdfFixtureText(225, 110, d("Total de plată extras curent", "Total de plata extras curent")),
        PdfFixtureText(330, 110, d("Total de plată extras curent", "Total de plata extras curent")),
        PdfFixtureText(480, 110, total),
        PdfFixtureText(45, 122, issued),
        PdfFixtureText(155, 122, due),
        PdfFixtureText(230, 122, total),
        PdfFixtureText(330, 122, d("Limită de credit", "Limita de credit")),
        PdfFixtureText(480, 122, "3000.00"),
      ];
      page.addAll(summary);
      if (overprint) {
        for (double shift in const [0.2, 0.4, 0.6]) {
          for (PdfFixtureText text in summary) {
            page.add(PdfFixtureText(text.x + shift, text.y + shift / 2, text.text, size: text.size));
          }
        }
        page.add(const PdfFixtureText(560, 95, "|", size: 24));
      }
      y = 200;
    } else {
      y = 60;
    }
    page.addAll([
      PdfFixtureText(40, y, d("Data tranzacției", "Data tranzactiei")),
      PdfFixtureText(150, y, d("Descrierea tranzacției", "Descrierea tranzactiei")),
      PdfFixtureText(505, y, "Suma"),
    ]);
    for (BtLine line in pages[p]) {
      y += 15;
      page.add(PdfFixtureText(40, y, line.date));
      page.add(PdfFixtureText(150, y, line.description));
      String sign = line.amount.substring(0, 1);
      String number = line.amount.substring(1);
      if (line.signApart) {
        page.add(PdfFixtureText(440, y, sign));
        page.add(PdfFixtureText(505, y, number));
      } else {
        page.add(PdfFixtureText(495, y, "$sign $number"));
      }
      if (line.trailing != null) page.add(PdfFixtureText(550, y, line.trailing!));
    }
    page.add(PdfFixtureText(300, 760, "${p + 1}/${pages.length}"));
    page.add(PdfFixtureText(40, 800, "BT Direct IFN SA, invented address for tests"));
    result.add(page);
  }
  return result;
}

// The November statement of the invented card "Meridian Card": 1,262.30 spent, 400.00 repaid,
// 398.40 owed before and 1,260.70 after. A barcode run follows one amount and a page marker another.
const List<List<BtLine>> btNovemberLines = [
  [
    BtLine("07.10.2026", "ZIPRIDE* TRIP", "-23.40"),
    BtLine("09.10.2026", "FRESHMART 0423", "-84.00", signApart: false),
    BtLine("12.10.2026", "CAFE LUNA", "-18.50", trailing: "IlI|lIl"),
    BtLine("15.10.2026", "PAYFLOW*GADGETHUB", "-249.00"),
    BtLine("18.10.2026", "BOOKNOOK SRL", "-61.20"),
    BtLine("21.10.2026", "Plata. Multumim", "+400.00"),
    BtLine("24.10.2026", "PETRO PLUS 112", "-210.00", trailing: "1/2"),
  ],
  [
    BtLine("28.10.2026", "FRESHMART 0423", "-132.75"),
    BtLine("30.10.2026", "ZIPRIDE* TRIP", "-31.15"),
    BtLine("01.11.2026", "HOMEWARE HUB", "-181.50"),
    BtLine("02.11.2026", "LUMEN ENERGY", "-179.30"),
    BtLine("04.11.2026", "FRESHMART 0423", "-84.00"),
    BtLine("05.11.2026", "Comision lunar de administrare", "-7.50"),
  ],
];

List<List<PdfFixtureText>> btNovember({
  List<List<BtLine>> lines = btNovemberLines,
  bool diacritics = true,
  bool overprint = false,
}) => btDirectStatement(
  issued: "05.11.2026",
  due: "30.11.2026",
  previous: "398.40",
  used: "1262.30",
  repaid: "400.00",
  total: "1260.70",
  pages: lines,
  diacritics: diacritics,
  overprint: overprint,
);

// One transaction of a UniCredit statement: its date, the description lines, and the amounts. A
// line given in `above` sits above the date, as fee lines do.
class UniLine {
  const UniLine(
    this.date,
    this.lines, {
    this.debit,
    this.credit,
    required this.balance,
    this.above,
    this.amountsOnAbove = false,
  });

  final String date;
  final List<String> lines;
  final String? debit;
  final String? credit;
  final String balance;
  final String? above;
  // Whether the amounts sit on the line above the date.
  final bool amountsOnAbove;
}

// A UniCredit current account statement: the period, the summary, then the transaction table, one
// list of transactions per page.
List<List<PdfFixtureText>> uniCreditStatement({
  required String period,
  required String opening,
  required String debits,
  required String credits,
  required String closing,
  required List<List<UniLine>> pages,
  bool diacritics = true,
}) {
  String d(String withMarks, String without) => diacritics ? withMarks : without;
  List<List<PdfFixtureText>> result = [];
  for (int p = 0; p < pages.length; p++) {
    List<PdfFixtureText> page = [];
    double y;
    if (p == 0) {
      page.addAll([
        PdfFixtureText(380, 40, "DATA EXTRAS CONT"),
        PdfFixtureText(490, 40, "04.12.2026"),
        PdfFixtureText(400, 52, "PERIOADA"),
        PdfFixtureText(450, 52, period),
        PdfFixtureText(40, 70, "NUME CLIENT: INVENTED HOLDER"),
        PdfFixtureText(380, 70, "MONEDA: RON"),
        PdfFixtureText(60, 110, "EXTRAS DE CONT"),
        PdfFixtureText(60, 130, "SUMAR CONT"),
        PdfFixtureText(60, 150, d("Sold inițial", "Sold initial")),
        PdfFixtureText(180, 150, "Sume debitate"),
        PdfFixtureText(320, 150, "Sume creditate"),
        PdfFixtureText(450, 150, "Sold final"),
        PdfFixtureText(65, 162, opening),
        PdfFixtureText(185, 162, debits),
        PdfFixtureText(325, 162, credits),
        PdfFixtureText(455, 162, closing),
        PdfFixtureText(40, 190, d("TRANZACȚII", "TRANZACTII")),
      ]);
      y = 205;
    } else {
      page.add(PdfFixtureText(300, 40, "Extras de cont INVENTED HOLDER | $period"));
      y = 70;
    }
    page.addAll([
      PdfFixtureText(40, y, "Data"),
      PdfFixtureText(150, y, "Descriere"),
      PdfFixtureText(420, y, "Debit"),
      PdfFixtureText(475, y, "Credit"),
      PdfFixtureText(530, y, "Sold(RON)"),
    ]);
    y += 6;
    for (UniLine t in pages[p]) {
      y += 20;
      double amountsY = y;
      if (t.above != null) {
        page.add(PdfFixtureText(150, y, t.above!));
        y += 11;
        if (!t.amountsOnAbove) amountsY = y;
      }
      page.add(PdfFixtureText(40, y, t.date));
      if (t.debit != null) page.add(PdfFixtureText(420, amountsY, t.debit!));
      if (t.credit != null) page.add(PdfFixtureText(475, amountsY, t.credit!));
      page.add(PdfFixtureText(530, amountsY, t.balance));
      for (int i = 0; i < t.lines.length; i++) {
        if (i > 0 || t.above != null) y += 11;
        page.add(PdfFixtureText(150, y, t.lines[i]));
      }
    }
    page.addAll([
      PdfFixtureText(40, 770, "UniCredit Bank S.A."),
      PdfFixtureText(250, 770, "Registrul Bancar RB-TEST-000"),
      PdfFixtureText(40, 782, "Capital social: 1.000.000,00 RON"),
      PdfFixtureText(520, 795, "${p + 1}/${pages.length}"),
    ]);
    result.add(page);
  }
  return result;
}

// The November statement of an invented current account: 1,500.00 at the start, 6,362.35 out,
// 5,400.00 in and 537.65 at the end. A fee line sits above its date, and a transaction at the top
// of the second page has its amounts on that line.
const List<List<UniLine>> uniNovemberLines = [
  [
    UniLine(
      "02 noiembrie 2026",
      ["Plata electronica Instant interbancara in RON 00512345678", "LUMEN ENERGY SA CONT", "factura noiembrie"],
      debit: "312.35",
      balance: "1,187.65",
    ),
    UniLine(
      "06 noiembrie 2026",
      ["+CMS CLT-0000000001", "Card 0000-00XX-XXXX-0000", "2026.11.04 BookNook", "RO-CLUJ 00000001", "CUMPARARE PRIN POS"],
      debit: "61.20",
      balance: "1,126.45",
    ),
    UniLine(
      "16 noiembrie 2026",
      ["Incasare in RON 00577000001", "ACME SOFTWARE SRL CONT", "venit proiect"],
      credit: "5,400.00",
      balance: "6,526.45",
    ),
    UniLine(
      "17 noiembrie 2026",
      ["AGENTIA TEST 001"],
      above: "PL:F/TST/17NOV26",
      debit: "12.00",
      balance: "6,514.45",
    ),
    UniLine(
      "20 noiembrie 2026",
      ["Ordin de plata programat interbancar in RON 00578000002", "Meridian Card CONT", "plata card Meridian"],
      debit: "3,750.00",
      balance: "2,764.45",
    ),
  ],
  [
    UniLine(
      "22 noiembrie 2026",
      ["AGENTIA TEST 001"],
      above: "PL:P/TST/22NOV26",
      amountsOnAbove: true,
      debit: "2.00",
      balance: "2,762.45",
    ),
    UniLine(
      "28 noiembrie 2026",
      ["Plata in RON 00578000003", "Cont vacanta CONT", "fond vacanta"],
      debit: "2,224.80",
      balance: "537.65",
    ),
  ],
];

List<List<PdfFixtureText>> uniNovember({
  List<List<UniLine>> lines = uniNovemberLines,
  bool diacritics = true,
}) => uniCreditStatement(
  period: "01.11.2026-30.11.2026",
  opening: "1,500.00",
  debits: "6,362.35",
  credits: "5,400.00",
  closing: "537.65",
  pages: lines,
  diacritics: diacritics,
);
