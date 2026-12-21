import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/scan/classifier.dart';
import 'package:budget/struct/external/scan/scanRows.dart';
import 'package:budget/struct/external/scan/scanSnapshot.dart';
import 'package:budget/struct/external/scan/snapshotAligner.dart';

// One scan from "Start scan" to "Done" (docs/features/external-accounts.md §5.4): snapshots come
// in, the classifier reads each screen, the aligner merges the rows of the transaction lists, and
// headings are carried across snapshots. The outcome feeds the preview and the import.

// Receives what the scan decides, for the diagnostics. Nothing is recorded unless a scan runs and
// a trace is attached.
abstract class ScanTrace {
  const ScanTrace();

  void snapshot(ScanSnapshot snapshot) {}
  void reading(ScreenReading reading) {}
  void alignment(int sequence, AlignDecision decision) {}
}

const String scanClassifierVersion = "scan@1";

// What a scan has read, once headings are resolved.
class ScanOutcome {
  const ScanOutcome({
    required this.transactions,
    required this.rejected,
    required this.snapshots,
    required this.transactionScreens,
    required this.otherScreens,
    required this.gaps,
    this.balance,
    this.balanceAt,
    this.iban,
    this.hidden = false,
    this.firstDay,
    this.lastDay,
  });

  // The accepted rows, in list order, each with a date.
  final List<ScanRow> transactions;
  // Rows of the transaction lists that did not parse, or that have no date.
  final List<ScanRow> rejected;
  final int snapshots;
  final int transactionScreens;
  final int otherScreens;
  // Places where rows may have been skipped, as after a fast fling.
  final int gaps;
  final ScanBalance? balance;
  final DateTime? balanceAt;
  final String? iban;
  // True when a list was found whose rows all came back empty.
  final bool hidden;
  final DateTime? firstDay;
  final DateTime? lastDay;

  int get rowCount => transactions.length;

  // The share of the list rows that did not parse, between 0 and 1.
  double get unparsedShare {
    int all = transactions.length + rejected.length;
    return all == 0 ? 0 : rejected.length / all;
  }

  bool get isEmpty => transactions.isEmpty;
}

// Merges a known row with the same row from a later snapshot: the heading that only one of them
// saw stays.
ScanRow _mergeRows(ScanRow known, ScanRow later) {
  if (known.headingDate == null && later.headingDate != null) {
    known.headingDate = later.headingDate;
    known.headingText = later.headingText;
  }
  return known;
}

class ScanSession {
  ScanSession({
    required this.context,
    ScanRowReader reader = const GenericScanRowReader(),
    this.trace = const _NoTrace(),
  })  : classifier = ScanClassifier(context: context, reader: reader),
        _aligner = SnapshotAligner<ScanRow>(key: (r) => r.key, merge: _mergeRows);

  final ScanContext context;
  final ScanClassifier classifier;
  final ScanTrace trace;
  final SnapshotAligner<ScanRow> _aligner;

  int _snapshots = 0;
  int _listScreens = 0;
  int _otherScreens = 0;
  bool _hidden = false;
  ScanBalance? _balance;
  DateTime? _balanceAt;
  String? _iban;

  // How many transaction rows the scan has so far, for the overlay's counter.
  int get rowCount => _aligner.rows.where((r) => r.kind == ScanRowKind.transaction).length;

  // Reads one snapshot. Returns what the classifier made of it.
  ScreenReading add(ScanSnapshot snapshot) {
    _snapshots++;
    trace.snapshot(snapshot);
    ScreenReading reading = classifier.classify(snapshot);
    trace.reading(reading);
    if (reading.balance != null) {
      _balance = reading.balance;
      _balanceAt = DateTime.fromMillisecondsSinceEpoch(snapshot.timeMs);
    }
    if (reading.iban != null) _iban = reading.iban;
    if (reading.verdict == ScanScreenVerdict.hidden) _hidden = true;
    if (!reading.isTransactionList) {
      _otherScreens++;
      return reading;
    }
    _listScreens++;
    List<ScanRow> items = [
      for (ScanRow row in reading.rows)
        if (row.kind == ScanRowKind.transaction || row.kind == ScanRowKind.rejected) row,
    ];
    trace.alignment(snapshot.sequence, _aligner.add(items));
    return reading;
  }

  // Returns the scan as it stands: rows with their dates resolved, and the rows that failed.
  ScanOutcome get outcome {
    List<ScanRow> accepted = [];
    List<ScanRow> rejected = [];
    for (List<ScanRow> segment in _aligner.segments) {
      DateTime? carried;
      for (ScanRow row in segment) {
        if (row.kind == ScanRowKind.rejected) {
          rejected.add(row);
          continue;
        }
        DateTime? date = row.fields!.date ?? row.headingDate ?? carried;
        if (date == null) {
          rejected.add(row.copyWith(kind: ScanRowKind.rejected, reason: ScanRejectReason.noDate));
          continue;
        }
        carried = date;
        ScanFields resolved = ScanFields(
          date: row.fields!.date ?? date,
          dateText: row.fields!.dateText,
          timeKnown: row.fields!.timeKnown,
          amount: row.fields!.amount,
          currency: row.fields!.currency,
          originalAmount: row.fields!.originalAmount,
          originalCurrency: row.fields!.originalCurrency,
          merchant: row.fields!.merchant,
          note: row.fields!.note,
          mcc: row.fields!.mcc,
          status: row.fields!.status,
          signAssumed: row.fields!.signAssumed,
          balanceAfter: row.fields!.balanceAfter,
        );
        accepted.add(row.copyWith(fields: resolved));
      }
    }
    DateTime? first;
    DateTime? last;
    for (ScanRow row in accepted) {
      DateTime day = DateTime(row.fields!.date!.year, row.fields!.date!.month, row.fields!.date!.day);
      if (first == null || day.isBefore(first)) first = day;
      if (last == null || day.isAfter(last)) last = day;
    }
    return ScanOutcome(
      transactions: accepted,
      rejected: rejected,
      snapshots: _snapshots,
      transactionScreens: _listScreens,
      otherScreens: _otherScreens,
      gaps: _aligner.gaps,
      balance: _balance,
      balanceAt: _balanceAt,
      iban: _iban,
      hidden: _hidden && accepted.isEmpty,
      firstDay: first,
      lastDay: last,
    );
  }
}

class _NoTrace extends ScanTrace {
  const _NoTrace();
}

// Turns the accepted rows into parsed rows for the account. A row in another currency than the
// account's becomes an original amount with no amount of its own, which the merge converts at the
// day's rate.
List<ParsedRow> scanParsedRows(
  ScanOutcome outcome, {
  required String accountCurrency,
  String parserVersion = scanClassifierVersion,
}) {
  String account = accountCurrency.toLowerCase();
  return [
    for (ScanRow row in outcome.transactions)
      () {
        ScanFields f = row.fields!;
        bool inAccount = f.currency == null || f.currency == account;
        return ParsedRow(
          eventDate: f.date!,
          eventTimeKnown: f.timeKnown,
          status: f.status,
          amount: inAccount ? f.amount : null,
          originalAmount: inAccount ? f.originalAmount : f.amount,
          originalCurrency: inAccount ? f.originalCurrency?.toUpperCase() : f.currency?.toUpperCase(),
          counterparty: f.merchant,
          note: f.note,
          mcc: f.mcc,
          balanceAfter: f.balanceAfter,
          lineText: row.texts.join(" | "),
          raw: {"texts": row.texts},
          parserVersion: parserVersion,
        );
      }(),
  ];
}
