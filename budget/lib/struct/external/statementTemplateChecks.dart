import 'package:budget/struct/dateWords.dart';
import 'package:budget/database/externalEnums.dart';
import 'package:budget/struct/external/issuers/issuerParser.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/pdfText.dart';
import 'package:budget/struct/external/printedDates.dart';
import 'package:budget/struct/external/statementTableParser.dart' show detectDecimalSeparator, parseStatementAmount;
import 'package:budget/struct/external/statementTextTemplate.dart';
import 'package:budget/struct/external/statementTotals.dart';

// What the device can tell about a statement template that Gemini drafted, without asking again
// (docs/features/external-accounts.md §7.8, "Statement templates"): the order of day and month, the
// decimal separator, the lines that print the totals, the direction of unsigned amounts, a row pattern
// that is too narrow, and whether the template reads the next statement of the layout too.

// A template run on the statement it was drafted for.
class StatementTemplateResult {
  const StatementTemplateResult(this.template, this.parse, this.totals);

  final StatementTextTemplate template;
  final PdfStatementParse parse;
  final StatementTotalsResult totals;

  // Whether the totals cover money out and money in, so a missing row or a wrong sign would show: both
  // sums agree, or the closing balance does.
  bool get fullyChecked =>
      totals.check == ExternalTotalsCheck.passed &&
      (totals.closing?.passed == true || (totals.debits.passed == true && totals.credits.passed == true));
}

// Runs `template` on `text`.
StatementTemplateResult runStatementTemplate(
  StatementTextTemplate template,
  PdfStatementText text, {
  required int decimals,
}) {
  PdfStatementParse parse = template.parse(text);
  StatementPeriod? period = statementPeriod(parse.rows, start: parse.periodStart, end: parse.periodEnd);
  return StatementTemplateResult(
    template,
    parse,
    checkStatementTotals(
      parse.rows,
      printed: parse.printed,
      periodStart: period?.start,
      periodEnd: period?.end,
      decimals: decimals,
    ),
  );
}

// Returns `template` with the date format and the decimal separator that the statement's own rows prove,
// when Gemini's differ. Another order of day and month can still reproduce the totals, so only the dates
// show it.
StatementTextTemplate withProvenFormats(StatementTextTemplate template, PdfStatementText text) {
  PrintedDateOrder order = PrintedDateOrder.of([for (PdfTextRow row in text.rows) row.text]);
  Set<String> formats = {
    for (PdfTextRow row in text.rows)
      if (template.dateTextOf(row.text) case String date) ?order.certainFormat(date),
  };
  return template.copyWith(
    dateFormat: formats.length == 1 ? formats.single : null,
    decimalSeparator: detectDecimalSeparator([
      for (PdfTextRow row in text.rows) ...template.amountTextsOf(row.text),
    ]),
  );
}

// Runs `template` and, while the statement's totals don't check it fully, looks for them in the lines
// that are no transactions. Returns the first result that they check: with the lines found, with
// unsigned amounts read the other way, or with a wider row pattern. Returns the template's own result
// when none does.
StatementTemplateResult checkedAgainstPrintedTotals(
  StatementTextTemplate template,
  PdfStatementText text, {
  required int decimals,
}) {
  StatementTemplateResult own = runStatementTemplate(template, text, decimals: decimals);
  String other = template.unsignedAre == "debit" ? "credit" : "debit";
  // The pattern that takes any description comes first, because the next statement names other shops.
  for (String pattern in {
    if (widerRowPatterns(template.rowPattern) case [String anyText, ...]) anyText,
    template.rowPattern,
    ...widerRowPatterns(template.rowPattern),
  }) {
    for (String unsigned in [template.unsignedAre, other]) {
      StatementTemplateResult read = runStatementTemplate(
        template.copyWith(rowPattern: pattern, unsignedAre: unsigned),
        text,
        decimals: decimals,
      );
      if (read.fullyChecked) return read;
      StatementTextTemplate? found = _withFoundTotals(read, text, decimals);
      if (found == null) continue;
      read = runStatementTemplate(found, text, decimals: decimals);
      if (read.fullyChecked) return read;
    }
  }
  return own;
}

// Returns wider versions of `rowPattern`, each wider than the one before: any text as the description,
// then a sign that can be missing, then an amount of any digits and separators. Gemini writes patterns
// that fit the lines it looks at and miss a deposit without a sign or an amount above a thousand. Only
// the statement's totals tell whether a wider pattern reads the right lines.
List<String> widerRowPatterns(String rowPattern) {
  List<String> wider = [];
  String pattern = rowPattern;
  for (var (String group, String body, bool optional) in const [
    ("description", ".+?", false),
    ("sign", "", true),
    ("amount", r"[-+\u2212]?\d[\d.,']*", false),
  ]) {
    String next = _withGroup(pattern, group, body: body, optional: optional);
    if (next == pattern) continue;
    pattern = next;
    if (statementPatternProblem(pattern) == null) wider.add(pattern);
  }
  return wider;
}

// Returns `pattern` with `body` in its group `name`, unless `body` is empty, and with the group made
// optional when `optional` is set. Returns `pattern` as it is without such a group.
String _withGroup(String pattern, String name, {required String body, required bool optional}) {
  String opening = "(?<$name>";
  int start = pattern.indexOf(opening);
  if (start < 0) return pattern;
  int depth = 0;
  bool inClass = false;
  for (int i = start; i < pattern.length; i++) {
    String char = pattern[i];
    if (char == r"\") {
      i++;
    } else if (inClass) {
      inClass = char != "]";
    } else if (char == "[") {
      inClass = true;
    } else if (char == "(") {
      depth++;
    } else if (char == ")" && --depth == 0) {
      String rest = pattern.substring(i + 1);
      String group = body.isEmpty ? pattern.substring(start, i + 1) : "$opening$body)";
      bool repeats = rest.startsWith(RegExp(r"[?*{]"));
      return "${pattern.substring(0, start)}$group${optional && !repeats ? "?" : ""}$rest";
    }
  }
  return pattern;
}

// A line that prints one amount and is no transaction.
class _AmountLine {
  const _AmountLine(this.label, this.amount);
  final String label;
  final double amount;

  // Reads the same line of a later statement: other digits, another month and other spacing fit.
  String get pattern {
    String words = RegExp.escape(label.trim())
        .replaceAll(RegExp(r"\d+"), r"\d+")
        .replaceAll(RegExp(r"\s+"), r"\s+");
    return "^\\s*$words[^\\w+-]*(?<value>[-+\u2212]?[^\\w+-]*\\d[\\d.,']*)";
  }
}

List<_AmountLine> _amountLines(StatementTemplateResult read, PdfStatementText text, int decimals) {
  RegExp amount = RegExp("[-+\u2212]?[\$\u20ac\u00a3]?\\d[\\d.,']*[.,]\\d{$decimals}(?!\\d)");
  Set<Object?> rows = {for (ParsedRow row in read.parse.rows) (row.raw as Map?)?["line"]};
  List<_AmountLine> lines = [];
  for (PdfTextRow row in text.rows) {
    if (rows.contains(row.text)) continue;
    List<RegExpMatch> amounts = amount.allMatches(row.text).toList();
    if (amounts.length != 1) continue;
    String label = row.text.substring(0, amounts.single.start);
    if (!RegExp(r"[^\W\d_]{3}").hasMatch(label) || holdsPrintedDate(label, read.template.words)) continue;
    double? value = parseStatementAmount(
      amounts.single[0]!.replaceAll(RegExp("[\$\u20ac\u00a3]"), ""),
      decimalSeparator: read.template.decimalSeparator,
    );
    if (value != null) lines.add(_AmountLine(label, value));
  }
  return lines;
}

// Returns the template with patterns for the lines whose amounts the rows reproduce, or null when no
// line fits. An amount that equals the sum of many rows is hardly there by chance. A figure without
// such a line keeps Gemini's pattern, so a printed total that the rows miss still fails the check.
StatementTextTemplate? _withFoundTotals(StatementTemplateResult read, PdfStatementText text, int decimals) {
  // Without decimals an amount looks like any other number.
  if (decimals == 0) return null;
  List<_AmountLine> lines = _amountLines(read, text, decimals);
  double unit = 1;
  for (int i = 0; i < decimals; i++) {
    unit /= 10;
  }
  bool equal(double a, double b) => (a - b).abs() < unit / 2;
  double out = 0, into = 0;
  for (ParsedRow row in read.parse.rows) {
    double amount = row.amount ?? 0;
    if (amount < 0) out -= amount;
    if (amount > 0) into += amount;
  }
  _AmountLine? line(double sum) {
    for (_AmountLine line in lines) {
      if (equal(line.amount.abs(), sum)) return line;
    }
    return null;
  }

  _AmountLine? debits = line(out), credits = line(into);
  if (identical(debits, credits)) debits = credits = null;
  _AmountLine? opening, closing;
  bool negate = false;
  if (!equal(out, into)) {
    for (int i = 0; i < lines.length && opening == null; i++) {
      for (int j = i + 1; j < lines.length; j++) {
        double change = lines[j].amount - lines[i].amount;
        if (!equal(change, into - out) && !equal(change, out - into)) continue;
        opening = lines[i];
        closing = lines[j];
        negate = equal(change, out - into);
        break;
      }
    }
  }
  if (debits == null && credits == null && opening == null) return null;
  StatementTemplateTotals given = read.template.totals;
  bool balances = opening != null && closing != null;
  StatementTemplateTotals totals = StatementTemplateTotals(
    opening: balances ? opening.pattern : given.opening,
    closing: balances ? closing.pattern : given.closing,
    debits: debits?.pattern ?? given.debits,
    credits: credits?.pattern ?? given.credits,
  );
  if (totals.patterns.any((pattern) => statementPatternProblem(pattern) != null)) return null;
  return read.template.copyWith(totals: totals, negateBalances: balances ? negate : null);
}

// Returns the lines that print an amount and are no transactions, for the report of a repair round.
List<String> unreadAmountLines(StatementTemplateResult read, PdfStatementText text) {
  Set<Object?> rows = {for (ParsedRow row in read.parse.rows) (row.raw as Map?)?["line"]};
  return [
    for (PdfTextRow row in text.rows)
      if (!rows.contains(row.text) && RegExp(r"\d[.,]\d{2}(?!\d)").hasMatch(row.text)) row.text,
  ];
}

// Returns a line that the template reads and would no longer read next month, as that month would print
// it, or null when it reads them all. Its pattern then names a month or a year.
String? lineMissedNextMonth(StatementTemplateResult read, PdfStatementText text) {
  PrintedDateOrder order = PrintedDateOrder.of([for (PdfTextRow row in text.rows) row.text]);
  for (ParsedRow row in read.parse.rows) {
    Object? line = (row.raw as Map?)?["line"];
    if (line is! String) continue;
    String later = withLaterDates(line, order, read.template.words);
    if (later != line && read.template.dateTextOf(later) == null) return later;
  }
  return null;
}

// Returns the recognise words that the next statement of the layout prints too. Gemini can copy a word
// from the masked text, such as "Bank400" for "Bank365": `masked` finds the place, and `text` what it
// really prints there. A word with a date or an amount, or one that the statement doesn't hold, is left
// out. Returns `words` as they are when none is left.
List<String> usableRecogniseWords(
  List<String> words, {
  required String text,
  required String masked,
  required DateWords dates,
}) {
  String real = text.toLowerCase(), shown = masked.toLowerCase();
  List<String> usable = [];
  for (String word in words) {
    String lower = word.trim().toLowerCase();
    if (lower.isEmpty) continue;
    int place = shown.length == real.length ? shown.indexOf(lower) : -1;
    String? found = real.contains(lower)
        ? word.trim()
        : place < 0
            ? null
            : text.substring(place, place + lower.length);
    if (found == null || holdsPrintedDate(found, dates) || RegExp(r"\d[.,]\d{2}(?!\d)").hasMatch(found)) continue;
    if (!usable.contains(found)) usable.add(found);
  }
  return usable.isEmpty ? words : usable;
}
