import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/pdfText.dart';
import 'package:budget/struct/external/statementTableParser.dart' show parseStatementAmount;
import 'package:budget/struct/external/statementTotals.dart';

// Built-in parsers for the PDF statements of known issuers (docs/features/external-accounts.md
// §5.4 item 3). Each one recognises its issuer by the statement's text and turns
// the positioned text into rows and the totals the statement prints, which the totals check then
// compares (statementTotals.dart).

// What a parser read from a PDF statement.
class PdfStatementParse {
  const PdfStatementParse({
    required this.parser,
    required this.rows,
    this.issues = const [],
    this.printed = const StatementPrintedTotals(),
    this.periodStart,
    this.periodEnd,
  });

  final StatementIssuerParser parser;
  // The transactions, in the statement's order.
  final List<ParsedRow> rows;
  // Lines that look like transactions but couldn't be read, as printed.
  final List<String> issues;
  final StatementPrintedTotals printed;
  // The period the statement prints. Null when it prints no start or no end.
  final DateTime? periodStart;
  final DateTime? periodEnd;
}

abstract class StatementIssuerParser {
  const StatementIssuerParser();

  // A stable identifier, stored with each import as its parser.
  String get id;
  // The issuer's name, which the preview shows.
  String get name;
  int get version;
  String get parserVersion => "$id@$version";

  // Returns whether `text` is a statement in this issuer's layout.
  bool recognises(PdfStatementText text);

  PdfStatementParse parse(PdfStatementText text);
}

// Letters that Romanian statements print with diacritics.
const String _diacritics = "ăâîșşțţĂÂÎȘŞȚŢ";

// Returns a pattern for a label as a statement prints it. Case is ignored and any run of spaces
// matches a space. A letter with a diacritic matches that letter, any other single character, or
// nothing, because some statements use fonts without a Unicode map for those letters.
RegExp statementLabel(String label) {
  StringBuffer pattern = StringBuffer();
  for (String character in label.split("")) {
    if (character.trim().isEmpty) {
      pattern.write(r"\s+");
    } else if (_diacritics.contains(character)) {
      pattern.write(r"(?:\s?\S)?");
    } else {
      pattern.write(RegExp.escape(character));
    }
  }
  return RegExp(pattern.toString(), caseSensitive: false);
}

final RegExp _amountPattern = RegExp(r'^[+-]?\d{1,3}(?:[.,]?\d{3})*[.,]\d{2}$');

// Returns the amount a statement prints in `text`: digits with two decimals, optional thousands
// separators and an optional sign, such as "1,204.50", "1.204,50" or "-84.00". Null for anything
// else, so reference numbers and years are never read as amounts.
double? pdfStatementAmount(String text) {
  String core = text.trim().replaceAll("\u2212", "-").replaceAll(RegExp(r'[\s\u00A0]'), "");
  if (!_amountPattern.hasMatch(core)) return null;
  return parseStatementAmount(core);
}

const Map<String, int> _romanianMonths = {
  "ianuarie": 1,
  "ian": 1,
  "februarie": 2,
  "feb": 2,
  "martie": 3,
  "mar": 3,
  "aprilie": 4,
  "apr": 4,
  "mai": 5,
  "iunie": 6,
  "iun": 6,
  "iulie": 7,
  "iul": 7,
  "august": 8,
  "aug": 8,
  "septembrie": 9,
  "sep": 9,
  "sept": 9,
  "octombrie": 10,
  "oct": 10,
  "noiembrie": 11,
  "noi": 11,
  "nov": 11,
  "decembrie": 12,
  "dec": 12,
};

DateTime? _validDate(int year, int month, int day) {
  if (month < 1 || month > 12 || day < 1 || day > 31) return null;
  DateTime date = DateTime(year, month, day);
  return date.month == month && date.day == day ? date : null;
}

// Returns the date in `text`: "dd.mm.yyyy" (or with "/" or "-"), "yyyy.mm.dd", or a day, a
// Romanian month name and a year, such as "03 octombrie 2026". Null for anything else.
DateTime? pdfStatementDate(String text) {
  String value = text.trim();
  RegExpMatch? match = RegExp(r'^(\d{1,2})[./-](\d{1,2})[./-](\d{4})$').firstMatch(value);
  if (match != null) {
    return _validDate(
      int.parse(match[3]!),
      int.parse(match[2]!),
      int.parse(match[1]!),
    );
  }
  match = RegExp(r'^(\d{4})[./-](\d{1,2})[./-](\d{1,2})$').firstMatch(value);
  if (match != null) {
    return _validDate(
      int.parse(match[1]!),
      int.parse(match[2]!),
      int.parse(match[3]!),
    );
  }
  match = RegExp(r'^(\d{1,2})\s+(\S+?)\.?\s+(\d{4})$').firstMatch(value);
  if (match != null) {
    int? month = _romanianMonths[match[2]!.toLowerCase()];
    if (month == null) return null;
    return _validDate(int.parse(match[3]!), month, int.parse(match[1]!));
  }
  return null;
}

// Returns the first match of `label` in `rows`, or null.
PdfTextMatch? findLabel(List<PdfTextRow> rows, RegExp label) {
  for (PdfTextRow row in rows) {
    PdfTextMatch? match = row.find(label);
    if (match != null) return match;
  }
  return null;
}

// Returns the amount printed right of `label` on the label's row: the nearest amount word after
// the label. Null when the label is missing or has no amount beside it.
double? amountRightOf(List<PdfTextRow> rows, RegExp label) {
  for (PdfTextRow row in rows) {
    PdfTextMatch? match = row.find(label);
    if (match == null) continue;
    for (PdfTextFragment word in row.words) {
      if (word.left < match.right - 0.5) continue;
      double? amount = pdfStatementAmount(word.text);
      if (amount != null) return amount;
    }
  }
  return null;
}

// Returns the rows after `row` on its page, top to bottom, at most `limit` of them.
List<PdfTextRow> rowsBelow(List<PdfTextRow> rows, PdfTextRow row, {int limit = 3}) {
  int index = rows.indexOf(row);
  if (index == -1) return const [];
  return [
    for (int i = index + 1; i < rows.length && i <= index + limit; i++)
      if (rows[i].page == row.page) rows[i],
  ];
}

// Returns the word of `row` that `read` accepts and whose centre is nearest to `centerX`, within
// `reach` points. Null when there is none.
PdfTextFragment? nearestWord(
  PdfTextRow row,
  double centerX,
  bool Function(String text) read, {
  double reach = 120,
}) {
  PdfTextFragment? best;
  double bestDistance = reach;
  for (PdfTextFragment word in row.words) {
    if (!read(word.text)) continue;
    double distance = (word.centerX - centerX).abs();
    if (distance <= bestDistance) {
      best = word;
      bestDistance = distance;
    }
  }
  return best;
}
