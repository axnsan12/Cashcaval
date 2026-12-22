import 'dart:math' as math;

import 'package:budget/database/externalEnums.dart';
import 'package:budget/struct/external/parsedRow.dart';

// A statement's period, the check that its rows reproduce its totals, and the check that it
// continues the previous statement (docs/features/external-accounts.md §5.4, items 5, 6 and 8).
// The preview shows each figure with ✓ or ✗; when the rows don't add up, it names the first figure
// that fails and how much is missing.

// The figures a statement prints about itself. Each is null when the statement doesn't print it.
// A table statement prints none, and its balance column stands in for the opening and closing
// balances.
class StatementPrintedTotals {
  const StatementPrintedTotals({
    this.openingBalance,
    this.closingBalance,
    this.totalDebits,
    this.totalCredits,
  });

  final double? openingBalance;
  final double? closingBalance;
  // Money out, as a positive number.
  final double? totalDebits;
  // Money in, as a positive number.
  final double? totalCredits;
}

// The days a statement covers: first and last day, inclusive, as local dates at midnight.
class StatementPeriod {
  const StatementPeriod(this.start, this.end, {this.fromRows = false});

  final DateTime start;
  final DateTime end;
  // True when the rows' dates set the start or the end.
  final bool fromRows;
}

DateTime _day(DateTime date) => DateTime(date.year, date.month, date.day);

// Returns the day `row` posted: its booking date, else its event date. Statements list payments by
// the day they posted (§7.7).
DateTime statementRowDay(ParsedRow row) => _day(row.bookingDate ?? row.eventDate);

// Returns the period of a statement. A given `start` or `end` wins; the first and last posting days
// of `rows` fill in what is missing. Returns null when an end is missing and there are no rows.
StatementPeriod? statementPeriod(List<ParsedRow> rows, {DateTime? start, DateTime? end}) {
  DateTime? first;
  DateTime? last;
  for (ParsedRow row in rows) {
    DateTime day = statementRowDay(row);
    if (first == null || day.isBefore(first)) first = day;
    if (last == null || day.isAfter(last)) last = day;
  }
  DateTime? periodStart = start == null ? first : _day(start);
  DateTime? periodEnd = end == null ? last : _day(end);
  if (periodStart == null || periodEnd == null) return null;
  return StatementPeriod(periodStart, periodEnd, fromRows: start == null || end == null);
}

enum StatementTotalKind { opening, debits, credits, closing }

// One figure of the totals check.
class StatementTotalLine {
  const StatementTotalLine(this.kind, {this.statement, this.rows, this.passed});

  final StatementTotalKind kind;
  // What the statement says: a printed figure, or for the balances, what the balance column says.
  // Null when the statement says nothing.
  final double? statement;
  // What the rows give. For debits and credits, the sums of the rows. For the closing balance, the
  // opening balance plus every row. For the opening balance, the balance column when the statement
  // prints the opening balance too, else the printed closing balance less the printed credits plus
  // the printed debits. Null when nothing gives it.
  final double? rows;
  // Whether `statement` and `rows` agree within half a minor unit. Null when one of them is
  // missing.
  final bool? passed;

  // Returns `statement` less `rows`, or null when one of them is missing.
  double? get difference => statement == null || rows == null ? null : statement! - rows!;
}

class StatementTotalsResult {
  const StatementTotalsResult({
    required this.period,
    required this.debits,
    required this.credits,
    this.opening,
    this.closing,
    required this.decimals,
  });

  // Null when there are no rows and no period was given.
  final StatementPeriod? period;
  final StatementTotalLine debits;
  final StatementTotalLine credits;
  // Null when neither a printed opening balance nor a balance column gives one.
  final StatementTotalLine? opening;
  // Null when neither a printed closing balance nor a balance column gives one.
  final StatementTotalLine? closing;
  final int decimals;

  // The lines in the order the preview shows them: opening, debits, credits, closing.
  List<StatementTotalLine> get lines => [?opening, debits, credits, ?closing];

  // Passed when every line that can be checked passes, failed when one fails, and notApplicable
  // when no line can be checked.
  ExternalTotalsCheck get check {
    List<bool> checked = [
      for (StatementTotalLine line in lines)
        if (line.passed != null) line.passed!,
    ];
    if (checked.isEmpty) return ExternalTotalsCheck.notApplicable;
    return checked.every((passed) => passed)
        ? ExternalTotalsCheck.passed
        : ExternalTotalsCheck.failed;
  }

  // Returns the line the failure message names: the first that fails, in the order debits,
  // credits, closing, opening. Null when none fails.
  StatementTotalLine? get firstFailure {
    for (StatementTotalLine? line in [debits, credits, closing, opening]) {
      if (line?.passed == false) return line;
    }
    return null;
  }

  // Returns how much the rows lack against the statement on the first failing line, as a positive
  // number: "22.20 is missing". Null when nothing fails.
  double? get missing {
    double? difference = firstFailure?.difference;
    return difference == null ? null : _round(difference.abs(), decimals);
  }

  // The figures an import stores (external_imports): the statement's, else the rows' sums.
  double? get openingBalance => opening?.statement;
  double? get closingBalance => closing?.statement;
  double get totalDebits => debits.statement ?? debits.rows!;
  double get totalCredits => credits.statement ?? credits.rows!;

  // The check and its figures, for a diagnostics report.
  Map<String, Object?> toJson() => {
    "check": check.name,
    "lines": [
      for (StatementTotalLine line in lines)
        {
          "kind": line.kind.name,
          "statement": line.statement,
          "rows": line.rows,
          "passed": line.passed,
        },
    ],
  };
}

double _round(double value, int decimals) {
  num factor = math.pow(10, decimals);
  return (value * factor).round() / factor;
}

// Returns whether a statement continues the one before it: its opening balance equals the previous
// statement's closing balance within half a minor unit of `decimals`. Consecutive statements chain
// in the bank's records, so a break means a statement is missing in between or one was misread.
bool statementChains(double previousClosing, double opening, {int decimals = 2}) =>
    (previousClosing - opening).abs() < 0.5 * math.pow(10, -decimals);

// Returns `rows` from the oldest to the newest. Statements list rows oldest first or newest first.
// The order whose consecutive balances follow the amounts better wins; on a tie, the dates decide.
List<ParsedRow> _oldestFirst(List<ParsedRow> rows, bool Function(double, double) equal) {
  List<int> balanced = [
    for (int i = 0; i < rows.length; i++)
      if (rows[i].balanceAfter != null) i,
  ];
  int forward = 0;
  int backward = 0;
  for (int k = 0; k + 1 < balanced.length; k++) {
    int from = balanced[k];
    int to = balanced[k + 1];
    double change = rows[to].balanceAfter! - rows[from].balanceAfter!;
    double laterRows = 0;
    for (int i = from + 1; i <= to; i++) {
      laterRows += rows[i].amount ?? 0;
    }
    double earlierRows = 0;
    for (int i = from; i < to; i++) {
      earlierRows += rows[i].amount ?? 0;
    }
    if (equal(change, laterRows)) forward++;
    if (equal(-change, earlierRows)) backward++;
  }
  bool newestFirst =
      backward > forward ||
      (backward == forward &&
          rows.isNotEmpty &&
          statementRowDay(rows.first).isAfter(statementRowDay(rows.last)));
  return newestFirst ? rows.reversed.toList() : rows;
}

// Checks that `rows` reproduce the statement's figures. Debits and credits are checked against the
// printed totals. The opening and closing balances come from the printed totals, else from the
// balance column: the opening is the first balance less the rows up to it, and the closing is the
// last balance plus the rows after it. The closing balance is checked against the opening balance
// plus every row. Two figures agree within half a minor unit of `decimals`. Rows without an amount
// in the account's currency count as zero. `periodStart` and `periodEnd` set the period; the rows'
// posting days fill in what they leave out.
StatementTotalsResult checkStatementTotals(
  List<ParsedRow> rows, {
  StatementPrintedTotals printed = const StatementPrintedTotals(),
  DateTime? periodStart,
  DateTime? periodEnd,
  int decimals = 2,
}) {
  double halfUnit = 0.5 * math.pow(10, -decimals);
  bool equal(double a, double b) => (a - b).abs() < halfUnit;
  double round(double value) => _round(value, decimals);
  bool? agree(double? a, double? b) => a == null || b == null ? null : equal(a, b);

  double debits = 0;
  double credits = 0;
  for (ParsedRow row in rows) {
    double amount = row.amount ?? 0;
    if (amount < 0) debits -= amount;
    if (amount > 0) credits += amount;
  }
  double? printedDebits = printed.totalDebits?.abs();
  double? printedCredits = printed.totalCredits?.abs();

  double? balanceOpening;
  double? balanceClosing;
  List<ParsedRow> ordered = _oldestFirst(rows, equal);
  int first = ordered.indexWhere((row) => row.balanceAfter != null);
  if (first != -1) {
    int last = ordered.lastIndexWhere((row) => row.balanceAfter != null);
    double upToFirst = 0;
    for (int i = 0; i <= first; i++) {
      upToFirst += ordered[i].amount ?? 0;
    }
    double afterLast = 0;
    for (int i = last + 1; i < ordered.length; i++) {
      afterLast += ordered[i].amount ?? 0;
    }
    balanceOpening = ordered[first].balanceAfter! - upToFirst;
    balanceClosing = ordered[last].balanceAfter! + afterLast;
  }

  StatementTotalLine? opening;
  double? openingValue = printed.openingBalance ?? balanceOpening;
  if (openingValue != null) {
    double? fromOthers;
    if (printed.openingBalance != null && balanceOpening != null) {
      fromOthers = balanceOpening;
    } else if (printed.openingBalance != null &&
        printed.closingBalance != null &&
        printedDebits != null &&
        printedCredits != null) {
      fromOthers = printed.closingBalance! - printedCredits + printedDebits;
    }
    opening = StatementTotalLine(
      StatementTotalKind.opening,
      statement: round(openingValue),
      rows: fromOthers == null ? null : round(fromOthers),
      passed: agree(openingValue, fromOthers),
    );
  }

  StatementTotalLine? closing;
  double? closingValue = printed.closingBalance ?? balanceClosing;
  if (closingValue != null) {
    double? fromRows = openingValue == null ? null : openingValue + credits - debits;
    closing = StatementTotalLine(
      StatementTotalKind.closing,
      statement: round(closingValue),
      rows: fromRows == null ? null : round(fromRows),
      passed: agree(closingValue, fromRows),
    );
  }

  return StatementTotalsResult(
    period: statementPeriod(rows, start: periodStart, end: periodEnd),
    debits: StatementTotalLine(
      StatementTotalKind.debits,
      statement: printedDebits == null ? null : round(printedDebits),
      rows: round(debits),
      passed: agree(printedDebits, debits),
    ),
    credits: StatementTotalLine(
      StatementTotalKind.credits,
      statement: printedCredits == null ? null : round(printedCredits),
      rows: round(credits),
      passed: agree(printedCredits, credits),
    ),
    opening: opening,
    closing: closing,
    decimals: decimals,
  );
}
