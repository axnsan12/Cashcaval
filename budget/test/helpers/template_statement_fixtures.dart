import 'package:budget/struct/external/pdfText.dart';

import 'pdf_fixture.dart';
import 'pdf_statement_fixtures.dart';

// An invented statement in a layout that no built-in parser reads, and the answers Gemini could give
// for it. Every name, merchant, amount and date is made up.

// The statement's transactions as (date, description, amount): money out is negative.
const List<(String, String, String)> auroraRows = [
  ("03.11.2026", "FRESHMART STORE", "-45.20"),
  ("07.11.2026", "SALARY ACME LTD", "+2,000.00"),
  ("12.11.2026", "BOOKNOOK", "-30.00"),
];

// "Aurora Bank" monthly statement: a header, the period, the opening balance, the transaction table
// and the printed totals. `debits` is the printed total of money out.
PdfStatementText auroraStatement({
  String debits = "75.20",
  String closing = "2,924.80",
  bool protected = false,
}) {
  double y = 60;
  List<PdfFixtureText> run(List<(double, String)> cells) {
    y += 14;
    return [for (var cell in cells) PdfFixtureText(cell.$1, y, cell.$2)];
  }

  return fragmentsOf(protected: protected, [
    [
      ...run([(40, "Aurora Bank"), (200, "Account statement")]),
      ...run([(40, "Period 01.11.2026 - 30.11.2026")]),
      ...run([(40, "Opening balance"), (300, "1,000.00")]),
      ...run([(40, "Date"), (130, "Description"), (400, "Amount")]),
      for ((String, String, String) row in auroraRows)
        ...run([(40, row.$1), (130, row.$2), (400, row.$3)]),
      ...run([(40, "Total debits"), (300, debits)]),
      ...run([(40, "Total credits"), (300, "2,000.00")]),
      ...run([(40, "Closing balance"), (300, closing)]),
    ],
  ]);
}

// A template answer that reads the statement above and its totals.
Map<String, Object?> auroraAnswer({
  String? debitsPattern = r"Total debits\s+(?<value>[\d.,]+)",
  String rowPattern = r"^(?<date>\d{2}\.\d{2}\.\d{4})\s{2}(?<description>.+?)\s{2}(?<amount>[+-]?[\d.,]+)$",
  List<String> recognise = const ["Aurora Bank", "Account statement"],
}) => {
  "issuer": "Aurora Bank",
  "recognise": recognise,
  "row_pattern": rowPattern,
  "date_format": "dd.MM.yyyy",
  "decimal_separator": ".",
  "unsigned_are": "debit",
  "credit_signs": null,
  "debit_signs": null,
  "opening_pattern": r"Opening balance\s+(?<value>[\d.,]+)",
  "closing_pattern": r"Closing balance\s+(?<value>[\d.,]+)",
  "debits_pattern": debitsPattern,
  "credits_pattern": r"Total credits\s+(?<value>[\d.,]+)",
  "negate_balances": false,
  "period_pattern": r"Period\s+(?<start>\d{2}\.\d{2}\.\d{4})\s*-\s*(?<end>\d{2}\.\d{2}\.\d{4})",
};

// A statement of single-cell lines, one per row.
PdfStatementText auroraStatementLike(List<String> lines) {
  double y = 60;
  return fragmentsOf([
    [
      for (String line in lines)
        ...() {
          y += 14;
          // Two or more spaces between cells, as in the fixtures above.
          return [
            for (var part in _cells(line)) PdfFixtureText(part.$1, y, part.$2),
          ];
        }(),
    ],
  ]);
}

List<(double, String)> _cells(String line) {
  List<(double, String)> cells = [];
  double x = 40;
  for (String cell in line.split(RegExp(r"\s{2,}"))) {
    cells.add((x, cell));
    x += 60 + cell.length * 6.0;
  }
  return cells;
}
