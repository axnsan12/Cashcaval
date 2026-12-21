import 'dart:math' as math;

import 'package:budget/struct/external/issuers/issuerParser.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/pdfText.dart';
import 'package:budget/struct/external/statementTotals.dart';

// UniCredit current account statements. The header prints the period
// ("PERIOADA dd.mm.yyyy-dd.mm.yyyy") and a summary ("SUMAR CONT"): the opening balance, the total
// debits, the total credits and the closing balance, each under its label. The transaction table
// has the columns Data, Descriere, Debit, Credit and Sold: a date such as "03 octombrie 2026", a
// description of several lines, the amount in Debit or Credit, and the balance after the row. A
// description line can sit above its date, and a transaction can start on one page and go on at the
// top of the next. Amounts read "1,234.56".
class UniCreditStatementParser extends StatementIssuerParser {
  const UniCreditStatementParser();

  @override
  String get id => "uniCredit";
  @override
  String get name => "UniCredit";
  @override
  int get version => 1;

  static final RegExp _brand = RegExp(r'unicredit', caseSensitive: false);
  static final RegExp _opening = statementLabel("Sold inițial");
  static final RegExp _closing = statementLabel("Sold final");
  static final RegExp _debits = statementLabel("Sume debitate");
  static final RegExp _credits = statementLabel("Sume creditate");
  static final RegExp _period = RegExp(
    r'PERIOADA\s+(\d{2}[./-]\d{2}[./-]\d{4})\s*-\s*(\d{2}[./-]\d{2}[./-]\d{4})',
    caseSensitive: false,
  );
  static final RegExp _footer = RegExp(
    r'Capital social|Registrul|Prezentul extras|Fondul de Garantare|Cod SWIFT|Operator de date',
    caseSensitive: false,
  );
  static final RegExp _cardLine = RegExp(r'^(\d{4})\.(\d{2})\.(\d{2})\s+(.+)$');
  static final RegExp _transferLine = RegExp(
    r'^(Incasare|Încasare|Plata|Plată|Transfer|Ordin de plat)',
    caseSensitive: false,
  );

  @override
  bool recognises(PdfStatementText text) =>
      _brand.hasMatch(text.text) &&
      _debits.hasMatch(text.text) &&
      _credits.hasMatch(text.text) &&
      _closing.hasMatch(text.text);

  @override
  PdfStatementParse parse(PdfStatementText text) {
    List<PdfTextRow> rows = text.rows;
    double? opening = _amountBelow(rows, _opening);
    StatementPrintedTotals printed = StatementPrintedTotals(
      openingBalance: opening,
      closingBalance: _amountBelow(rows, _closing),
      totalDebits: _amountBelow(rows, _debits),
      totalCredits: _amountBelow(rows, _credits),
    );
    RegExpMatch? period = _period.firstMatch(text.text);

    List<_Transaction> transactions = [];
    for (PdfTextPage page in text.pages) {
      _readPage(page, transactions);
    }
    if (!_balancesAgree(transactions, opening)) {
      _assignInOrder(transactions, opening);
    }

    List<ParsedRow> parsed = [];
    List<String> issues = [];
    for (_Transaction transaction in transactions) {
      ParsedRow? row = _rowOf(transaction);
      if (row == null) {
        issues.add(transaction.text);
      } else {
        parsed.add(row);
      }
    }
    return PdfStatementParse(
      parser: this,
      rows: parsed,
      issues: issues,
      printed: printed,
      periodStart: period == null ? null : pdfStatementDate(period[1]!),
      periodEnd: period == null ? null : pdfStatementDate(period[2]!),
    );
  }

  // Returns the amount under `label` in the summary: in the first row below that holds amounts,
  // the one nearest to the label's centre.
  double? _amountBelow(List<PdfTextRow> rows, RegExp label) {
    PdfTextMatch? match = findLabel(rows, label);
    if (match == null) return null;
    for (PdfTextRow below in rowsBelow(rows, match.row)) {
      PdfTextFragment? word = nearestWord(
        below,
        match.centerX,
        (text) => pdfStatementAmount(text) != null,
      );
      if (word != null) return pdfStatementAmount(word.text);
    }
    return null;
  }

  // Reads the transactions of one page into `transactions`. Rows below the table header and above
  // the footer form blocks, split where the gap between rows is wider than one and a half lines.
  // Each date row starts a transaction. The rows of a block before its first date row belong to
  // that date, and a block without a date continues the transaction before it, which may have
  // started on the previous page.
  void _readPage(PdfTextPage page, List<_Transaction> transactions) {
    List<PdfTextRow> rows = page.rows;
    int header = rows.indexWhere(_isHeader);
    if (header == -1) return;
    _Columns columns = _Columns(rows[header]);
    List<PdfTextRow> area = [];
    for (PdfTextRow row in rows.skip(header + 1)) {
      if (_footer.hasMatch(row.text)) break;
      area.add(row);
    }
    if (area.isEmpty) return;

    List<double> pitches = [
      for (int i = 1; i < area.length; i++)
        if (area[i].top - area[i - 1].top > 0) area[i].top - area[i - 1].top,
    ]..sort();
    double pitch = pitches.isEmpty ? 0 : pitches[pitches.length ~/ 2];

    List<List<_Line>> blocks = [];
    for (int i = 0; i < area.length; i++) {
      _Line line = _Line.read(area[i], columns);
      bool split = i == 0 || pitch == 0 || area[i].top - area[i - 1].top > 1.5 * pitch;
      if (split) {
        blocks.add([line]);
      } else {
        blocks.last.add(line);
      }
    }

    for (List<_Line> block in blocks) {
      int first = block.indexWhere((line) => line.date != null);
      if (first == -1) {
        if (transactions.isNotEmpty) transactions.last.lines.addAll(block);
        continue;
      }
      _Transaction? current;
      for (int i = 0; i < block.length; i++) {
        _Line line = block[i];
        if (line.date != null) {
          current = _Transaction(line.date!, [if (i == first) ...block.sublist(0, first), line]);
          transactions.add(current);
        } else if (i > first) {
          current!.lines.add(line);
        }
      }
    }
  }

  bool _isHeader(PdfTextRow row) {
    Set<String> words = {for (PdfTextFragment w in row.words) w.text.toLowerCase()};
    return words.contains("descriere") && words.contains("debit") && words.contains("credit");
  }

  // Returns whether every transaction has one amount, at most one balance, and balances that
  // follow from `opening` and the amounts.
  bool _balancesAgree(List<_Transaction> transactions, double? opening) {
    double? balance = opening;
    for (_Transaction t in transactions) {
      if (t.debits.length + t.credits.length != 1 || t.balances.length > 1) return false;
      if (t.balances.isEmpty) {
        balance = null;
        continue;
      }
      double after = t.balances.single;
      if (balance != null && ((balance + t.amount!) - after).abs() >= 0.005) return false;
      balance = after;
    }
    return true;
  }

  // Assigns the amounts by their order when their positions don't add up: the balances in reading
  // order, one per transaction, and each change of balance taken from the next debit or the next
  // credit, which must equal it. Leaves the transactions as they were when that doesn't work out.
  void _assignInOrder(List<_Transaction> transactions, double? opening) {
    if (opening == null) return;
    List<double> debits = [for (_Transaction t in transactions) ...t.debits];
    List<double> credits = [for (_Transaction t in transactions) ...t.credits];
    List<double> balances = [for (_Transaction t in transactions) ...t.balances];
    if (balances.length != transactions.length ||
        debits.length + credits.length != transactions.length) {
      return;
    }
    List<(List<double>, List<double>)> assigned = [];
    int nextDebit = 0;
    int nextCredit = 0;
    double previous = opening;
    for (double balance in balances) {
      double change = balance - previous;
      if (change < 0 && nextDebit < debits.length && (debits[nextDebit] + change).abs() < 0.005) {
        assigned.add(([debits[nextDebit++]], const []));
      } else if (change >= 0 &&
          nextCredit < credits.length &&
          (credits[nextCredit] - change).abs() < 0.005) {
        assigned.add((const [], [credits[nextCredit++]]));
      } else {
        return;
      }
      previous = balance;
    }
    for (int i = 0; i < transactions.length; i++) {
      transactions[i]
        ..debits = assigned[i].$1
        ..credits = assigned[i].$2
        ..balances = [balances[i]];
    }
  }

  ParsedRow? _rowOf(_Transaction t) {
    double? amount = t.amount;
    if (amount == null) return null;
    List<String> lines = [
      for (_Line line in t.lines)
        if (line.description.isNotEmpty) line.description,
    ];
    DateTime? cardDate;
    String? counterparty;
    String? note;
    String? kind;
    for (String line in lines) {
      RegExpMatch? card = _cardLine.firstMatch(line);
      if (card == null) continue;
      cardDate = pdfStatementDate("${card[1]}.${card[2]}.${card[3]}");
      if (cardDate != null) {
        counterparty = card[4]!.trim();
        kind = "card";
        break;
      }
    }
    String first = lines.isEmpty ? "" : _withoutReference(lines.first);
    if (counterparty == null && lines.length > 1 && _transferLine.hasMatch(first)) {
      counterparty = lines[1].replaceFirst(RegExp(r'\s+CONT\b.*$', caseSensitive: false), "").trim();
      note = first;
      kind = "transfer";
    }
    counterparty ??= first;
    return ParsedRow(
      eventDate: cardDate ?? t.date,
      eventDateFromBooking: cardDate == null,
      bookingDate: t.date,
      amount: amount,
      counterparty: counterparty.isEmpty ? null : counterparty,
      note: note,
      balanceAfter: t.balances.length == 1 ? t.balances.single : null,
      kindHint: kind,
      lineText: lines.join(" "),
      raw: {"page": t.lines.first.row.page + 1, "lines": lines},
      parserVersion: parserVersion,
    );
  }

  // Drops a long reference number at the end of a line: "Incasare in RON 00512345678".
  String _withoutReference(String line) => line.replaceFirst(RegExp(r'\s+\d{6,}$'), "").trim();
}

// The x positions of the transaction table's columns, from its header row.
class _Columns {
  _Columns(PdfTextRow header) {
    PdfTextFragment? word(bool Function(String) test) {
      for (PdfTextFragment w in header.words) {
        if (test(w.text.toLowerCase())) return w;
      }
      return null;
    }

    PdfTextFragment? description = word((t) => t == "descriere");
    PdfTextFragment debit = word((t) => t == "debit")!;
    PdfTextFragment credit = word((t) => t == "credit")!;
    PdfTextFragment? balance = word((t) => t.startsWith("sold"));
    descriptionLeft = description?.left ?? header.left;
    amountsLeft = debit.left - 0.5 * math.max(0, debit.left - (description?.right ?? debit.left));
    debitCredit = (debit.centerX + credit.centerX) / 2;
    creditBalance = balance == null
        ? double.infinity
        : (credit.centerX + balance.centerX) / 2;
  }

  // Where the description column starts.
  late final double descriptionLeft;
  // Amounts sit right of this line.
  late final double amountsLeft;
  // The boundary between the Debit and Credit columns, by the centre of an amount.
  late final double debitCredit;
  // The boundary between the Credit and Sold columns.
  late final double creditBalance;
}

// One row of the table: its date, the description text, and the amounts in each column.
class _Line {
  _Line(this.row, this.date, this.description, this.debits, this.credits, this.balances);

  factory _Line.read(PdfTextRow row, _Columns columns) {
    List<PdfTextFragment> words = row.words;
    DateTime? date;
    int start = 0;
    for (int take in [3, 1]) {
      if (words.length < take || words[take - 1].right > columns.descriptionLeft + 2) continue;
      DateTime? read = pdfStatementDate(words.take(take).map((w) => w.text).join(" "));
      if (read != null) {
        date = read;
        start = take;
        break;
      }
    }
    List<String> description = [];
    List<double> debits = [];
    List<double> credits = [];
    List<double> balances = [];
    for (PdfTextFragment word in words.skip(start)) {
      double? amount = word.right > columns.amountsLeft ? pdfStatementAmount(word.text) : null;
      if (amount == null) {
        description.add(word.text);
      } else if (word.centerX < columns.debitCredit) {
        debits.add(amount.abs());
      } else if (word.centerX < columns.creditBalance) {
        credits.add(amount.abs());
      } else {
        balances.add(amount);
      }
    }
    return _Line(row, date, description.join(" ").trim(), debits, credits, balances);
  }

  final PdfTextRow row;
  final DateTime? date;
  final String description;
  final List<double> debits;
  final List<double> credits;
  final List<double> balances;
}

// A transaction and its lines. Its amounts are those of its lines until _assignInOrder sets them.
class _Transaction {
  _Transaction(this.date, this.lines);

  final DateTime date;
  final List<_Line> lines;
  List<double>? _debits;
  List<double>? _credits;
  List<double>? _balances;

  List<double> get debits => _debits ?? [for (_Line l in lines) ...l.debits];
  set debits(List<double> values) => _debits = values;
  List<double> get credits => _credits ?? [for (_Line l in lines) ...l.credits];
  set credits(List<double> values) => _credits = values;
  List<double> get balances => _balances ?? [for (_Line l in lines) ...l.balances];
  set balances(List<double> values) => _balances = values;

  // The signed amount: the credit, or minus the debit. Null unless there is exactly one.
  double? get amount {
    if (debits.length + credits.length != 1) return null;
    return credits.isNotEmpty ? credits.single : -debits.single;
  }

  String get text => lines.map((line) => line.row.text).join(" ");
}
