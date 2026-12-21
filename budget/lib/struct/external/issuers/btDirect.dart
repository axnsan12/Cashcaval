import 'package:budget/struct/external/issuers/issuerParser.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/pdfText.dart';
import 'package:budget/struct/external/statementTotals.dart';

// BT Direct credit card statements. The first page holds a summary box: the
// previous statement's total ("Valoare extras anterior"), the amount used and the amount repaid in
// this cycle, the total due, and the statement's date ("Data emiterii extrasului") above its value.
// The transaction table has three columns: the transaction date (dd.mm.yyyy), the description, and
// the amount with its sign ("- 84.00", "+ 400.00"), which the PDF may draw apart from the number.
// A page marker ("1/2") or a run of barcode glyphs can follow the amount on a line.
//
// The cycle runs from the previous statement's date to this one's, and the statement prints only
// this one's date: the period ends there and starts where the previous import ends. The total due
// is the previous total plus the amount used less the amount repaid, so as balances the opening is
// minus the previous total and the closing is minus the total due.
class BtDirectStatementParser extends StatementIssuerParser {
  const BtDirectStatementParser();

  @override
  String get id => "btDirect";
  @override
  String get name => "BT Direct";
  @override
  int get version => 1;

  static final RegExp _brand = RegExp(r'bt\s*direct', caseSensitive: false);
  static final RegExp _previous = statementLabel("Valoare extras anterior");
  static final RegExp _used = statementLabel("Suma utilizată extras curent");
  static final RegExp _repaid = statementLabel("Suma rambursată extras curent");
  static final RegExp _totalDue = statementLabel("Total de plată extras curent");
  static final RegExp _issued = statementLabel("Data emiterii extrasului");
  static final RegExp _tableHeader = statementLabel("Data tranzacției");
  static final RegExp _date = RegExp(r'^\d{2}\.\d{2}\.\d{4}$');

  @override
  bool recognises(PdfStatementText text) =>
      _brand.hasMatch(text.text) && _previous.hasMatch(text.text) && _totalDue.hasMatch(text.text);

  @override
  PdfStatementParse parse(PdfStatementText text) {
    List<PdfTextRow> rows = text.rows;
    double? previous = amountRightOf(rows, _previous);
    double? used = amountRightOf(rows, _used);
    double? repaid = amountRightOf(rows, _repaid);
    double? totalDue = amountRightOf(rows, _totalDue) ?? _amountBelow(rows, _totalDue);

    List<ParsedRow> parsed = [];
    List<String> issues = [];
    for (PdfTextRow row in _transactionRows(text)) {
      List<PdfTextFragment> words = row.words;
      if (!_date.hasMatch(words.first.text)) continue;
      DateTime? date = pdfStatementDate(words.first.text);
      ParsedRow? read = date == null ? null : _readRow(row, date);
      if (read == null) {
        issues.add(row.text);
      } else {
        parsed.add(read);
      }
    }

    return PdfStatementParse(
      parser: this,
      rows: parsed,
      issues: issues,
      printed: StatementPrintedTotals(
        openingBalance: previous == null ? null : -previous,
        closingBalance: totalDue == null ? null : -totalDue,
        totalDebits: used,
        totalCredits: repaid,
      ),
      periodEnd: _issueDate(rows),
    );
  }

  // Returns the rows after the first transaction table header ("Data tranzacției"), which the
  // later pages repeat. Without a header anywhere, every row.
  List<PdfTextRow> _transactionRows(PdfStatementText text) {
    List<PdfTextRow> found = [];
    bool inTable = false;
    for (PdfTextRow row in text.rows) {
      if (row.find(_tableHeader) != null) {
        inTable = true;
        continue;
      }
      if (inTable) found.add(row);
    }
    return inTable ? found : text.rows;
  }

  // Reads one transaction line: the date, the description, then the sign and the amount. Words after
  // the amount, such as a page marker or barcode glyphs, are left out. Returns null when the line
  // has no signed amount.
  ParsedRow? _readRow(PdfTextRow row, DateTime date) {
    List<PdfTextFragment> rest = row.words.sublist(1);
    int at = rest.lastIndexWhere((word) => pdfStatementAmount(word.text) != null);
    if (at == -1) return null;
    String amountText = rest[at].text.trim();
    double value = pdfStatementAmount(amountText)!.abs();
    int descriptionEnd = at;
    String? sign;
    if (amountText.startsWith(RegExp('[-+\u2212]'))) {
      sign = amountText[0];
    } else if (at > 0 && RegExp('^[-+\u2212]\$').hasMatch(rest[at - 1].text.trim())) {
      sign = rest[at - 1].text.trim();
      descriptionEnd = at - 1;
    }
    if (sign == null) return null;
    double amount = sign == "+" ? value : -value;
    String description = rest
        .sublist(0, descriptionEnd)
        .map((word) => word.text)
        .join(" ")
        .trim();
    return ParsedRow(
      eventDate: date,
      amount: amount,
      counterparty: description.isEmpty ? null : description,
      lineText: description,
      kindHint: _kindHint(description, amount),
      raw: {"page": row.page + 1, "line": row.text},
      parserVersion: parserVersion,
    );
  }

  String? _kindHint(String description, double amount) {
    String lower = description.toLowerCase();
    if (amount < 0) {
      if (lower.startsWith("comision")) return "fee";
      if (lower.contains("dobanda") || lower.contains("dobânda")) return "interest";
      return "card";
    }
    if (lower.contains("bonus") || lower.contains("cashback")) return "cashback";
    if (lower.startsWith("plata")) return "transfer";
    return "refund";
  }

  // Returns the statement's date: the date under "Data emiterii extrasului", the one whose left
  // edge is nearest to the label's. The due date sits under the next label.
  DateTime? _issueDate(List<PdfTextRow> rows) {
    PdfTextMatch? label = findLabel(rows, _issued);
    if (label == null) return null;
    for (PdfTextRow below in rowsBelow(rows, label.row)) {
      PdfTextFragment? best;
      for (PdfTextFragment word in below.words) {
        if (!_date.hasMatch(word.text)) continue;
        double distance = (word.left - label.left).abs();
        if (distance <= 40 && (best == null || distance < (best.left - label.left).abs())) {
          best = word;
        }
      }
      if (best != null) return pdfStatementDate(best.text);
    }
    return null;
  }

  // Returns the amount under `label` in the summary box, for a statement that prints the total due
  // only as a column.
  double? _amountBelow(List<PdfTextRow> rows, RegExp label) {
    PdfTextMatch? match = findLabel(rows, label);
    if (match == null) return null;
    for (PdfTextRow below in rowsBelow(rows, match.row)) {
      PdfTextFragment? word = nearestWord(
        below,
        match.centerX,
        (text) => pdfStatementAmount(text) != null,
        reach: 80,
      );
      if (word != null) return pdfStatementAmount(word.text);
    }
    return null;
  }
}
