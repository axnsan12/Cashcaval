import 'dart:math';

import 'package:budget/database/externalEnums.dart';
import 'package:budget/struct/dateWords.dart';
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
    this.unreadListRows = 0,
    this.balance,
    this.balanceAt,
    this.iban,
    this.hidden = false,
    this.firstDay,
    this.lastDay,
    this.readDays = const {},
    this.fullDays = const {},
    this.shownUntil,
    this.dateLanguages = const [],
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
  // The most rows with a word and a number that failed on one screen that was not taken for a
  // transaction list. `rejected` leaves these rows out.
  final int unreadListRows;
  final ScanBalance? balance;
  final DateTime? balanceAt;
  final String? iban;
  // True when a list was found whose rows all came back empty.
  final bool hidden;
  final DateTime? firstDay;
  final DateTime? lastDay;
  // The days the scan read from their first row to their last. Only on these days does a stored row
  // that the scan lacks count as gone.
  final Set<DateTime> readDays;
  // The days before the scan's own that it shows every payment of, for the merge (§7.2.3). Other than
  // `readDays`, they include the newest day when the scan saw the top of the list, and a place where rows may
  // have been skipped takes away only the days around it.
  final Set<DateTime> fullDays;
  // When the scan showed every payment of its own day up to that moment. Null when it may lack one.
  final DateTime? shownUntil;
  // The languages that read the most of the dates which the scan's own languages don't. Several when they read
  // the same dates, and none when every date was read.
  final List<String> dateLanguages;

  int get rowCount => transactions.length;

  // The share of the list rows that did not parse, between 0 and 1.
  double get unparsedShare {
    int all = transactions.length + rejected.length;
    return all == 0 ? 0 : rejected.length / all;
  }

  bool get isEmpty => transactions.isEmpty;
}

// Returns the days a list was read in full, given each row's day in list order, null for a row that
// did not parse. The oldest and the newest day are left out, because the scan may have started or
// stopped inside them. A row that did not parse may belong to the day above it or be a day heading
// that was not understood, so it leaves out the days from the last known one to the next different
// one. A list that is not in date order, such as one with its pending rows on top, gives no days:
// the rows of one day may then be in a part that the scan did not reach.
Set<DateTime> scanReadDays(List<DateTime?> rowDays) {
  List<DateTime> known = [
    for (DateTime? d in rowDays)
      if (d != null) d,
  ];
  if (known.isEmpty) return {};
  bool falls = false;
  bool rises = false;
  for (int i = 1; i < known.length; i++) {
    if (known[i].isBefore(known[i - 1])) falls = true;
    if (known[i].isAfter(known[i - 1])) rises = true;
  }
  if (falls && rises) return {};
  DateTime oldest = known.first.isBefore(known.last) ? known.first : known.last;
  DateTime newest = known.first.isBefore(known.last) ? known.last : known.first;
  Set<DateTime> days = {};
  for (DateTime d = _nextDay(oldest); d.isBefore(newest); d = _nextDay(d)) {
    days.add(d);
  }
  for (int i = 0; i < rowDays.length; i++) {
    if (rowDays[i] != null) continue;
    DateTime above = known.first;
    for (int j = i - 1; j >= 0; j--) {
      if (rowDays[j] != null) {
        above = rowDays[j]!;
        break;
      }
    }
    DateTime below = known.last;
    for (int j = i + 1; j < rowDays.length; j++) {
      if (rowDays[j] != null && rowDays[j] != above) {
        below = rowDays[j]!;
        break;
      }
    }
    DateTime from = above.isBefore(below) ? above : below;
    DateTime to = above.isBefore(below) ? below : above;
    days.removeWhere((d) => !d.isBefore(from) && !d.isAfter(to));
  }
  return days;
}

// Returns the days up to `today` that the parts of a list show in full. A part was read without a break, so
// rows are missing only above and below it. Each of `parts` gives its rows' days in list order, null for a row
// that did not parse, whether the row is pending, and when the part was seen to start with the first row of the
// list, if it was.
//
// The rows of a part that starts at the top reach up to the day it was seen on. Pending rows at the end of a part
// can be a group that the app prints above newer payments, so they prove nothing. Nor does a day of which
// another part shows a row, since the list is then not in date order.
Set<DateTime> scanFullDays(List<(List<(DateTime? day, bool pending)>, DateTime? topAt)> parts, DateTime today) {
  Set<DateTime> full = {};
  for (int p = 0; p < parts.length; p++) {
    var (List<(DateTime?, bool)> rows, DateTime? topAt) = parts[p];
    int end = rows.lastIndexWhere((r) => r.$1 != null && !r.$2) + 1;
    List<DateTime?> days = [for ((DateTime?, bool) r in rows.take(end)) r.$1];
    if (topAt != null && days.isNotEmpty) {
      DateTime above = _nextDay(topAt);
      for (DateTime d in days.whereType<DateTime>()) {
        if (d.isAfter(above)) above = d;
      }
      days.insert(0, above);
    }
    Set<DateTime> elsewhere = {
      for (int o = 0; o < parts.length; o++)
        if (o != p) ...parts[o].$1.map((r) => r.$1).whereType<DateTime>(),
    };
    full.addAll(scanReadDays(days).difference(elsewhere).where((d) => !d.isAfter(today)));
  }
  return full;
}

DateTime _nextDay(DateTime d) => DateTime(d.year, d.month, d.day + 1);

// Returns whether two rows with the same texts are different payments: the days of both are known and
// differ. A row whose heading has scrolled out has no day yet and fits either.
bool _onDifferentDays(ScanRow known, ScanRow later) {
  DateTime? a = known.date;
  DateTime? b = later.date;
  return a != null && b != null && (a.year != b.year || a.month != b.month || a.day != b.day);
}

// Merges a known row with the same row from a later snapshot: the heading that only one of them
// saw stays, and so does the last time that the row was the first of the list. A row that is cut off gives way
// to the whole one.
ScanRow _mergeRows(ScanRow known, ScanRow later) {
  if (known.cut && !later.cut) (known, later) = (later, known);
  known.firstAt = later.firstAt ?? known.firstAt;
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
        _aligner = SnapshotAligner<ScanRow>(key: (r) => r.key, conflicts: _onDifferentDays, merge: _mergeRows);

  final ScanContext context;
  final ScanClassifier classifier;
  final ScanTrace trace;
  final SnapshotAligner<ScanRow> _aligner;

  int _snapshots = 0;
  int _listScreens = 0;
  int _otherScreens = 0;
  int _unreadListRows = 0;
  bool _hidden = false;
  ScanBalance? _balance;
  DateTime? _balanceAt;
  String? _iban;
  // The languages of the dates that the scan's languages don't read, by the key of the row.
  final Map<String, List<String>> _dateLanguages = {};

  // How many transaction rows the scan has so far, for the overlay's counter.
  int get rowCount => _aligner.rows.where((r) => r.kind == ScanRowKind.transaction && !r.cut).length;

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
    for (ScanRow row in reading.rows) {
      if (row.dateLanguages.isNotEmpty && (reading.isTransactionList || row.fields != null)) {
        _dateLanguages[row.key] = row.dateLanguages;
      }
    }
    if (!reading.isTransactionList) {
      _otherScreens++;
      _unreadListRows = max(_unreadListRows, reading.unreadPayments.length);
      return reading;
    }
    _listScreens++;
    // A snapshot of a moving list can hold rows from several parts of it. Each part is placed on its own, so
    // that what is missing between them counts as a gap until another snapshot shows it.
    List<ScanRow> part = [];
    bool first = reading.fromTop;
    // The rows that the edges cut off help to place the others, unless their texts agree with no other snapshot.
    void place() {
      int from = part.indexWhere((r) => !r.cut);
      if (from >= 0) {
        List<ScanRow> whole = part.sublist(from, part.lastIndexWhere((r) => !r.cut) + 1);
        bool link = _aligner.fits(part) || !_aligner.fits(whole);
        trace.alignment(snapshot.sequence, _aligner.add(link ? part : whole));
      }
      part = [];
    }

    for (ScanRow row in reading.rows) {
      if (row.apart) place();
      if (row.apart || row.cut || row.unsteady) first = false;
      if (row.whole case ScanRow whole when whole.kind == ScanRowKind.transaction || whole.kind == ScanRowKind.rejected) {
        part.add(whole);
        if (part.any((r) => !r.cut)) {
          place();
          part.add(whole.copyWith());
        }
        continue;
      }
      if (row.kind == ScanRowKind.transaction || row.kind == ScanRowKind.rejected) {
        if (first) row.firstAt = DateTime.fromMillisecondsSinceEpoch(snapshot.timeMs);
        first = false;
        part.add(row);
      }
    }
    place();
    return reading;
  }

  // The parts of the list that were read without a break. A row that no snapshot shows whole is missing, so a part
  // ends there.
  List<List<ScanRow>> get _wholeParts {
    List<List<ScanRow>> parts = [];
    for (List<ScanRow> segment in _aligner.segments) {
      List<ScanRow> part = [];
      for (ScanRow row in segment) {
        if (!row.cut) {
          part.add(row);
        } else if (part.isNotEmpty) {
          parts.add(part);
          part = [];
        }
      }
      if (part.isNotEmpty) parts.add(part);
    }
    return parts;
  }

  // Returns the scan as it stands: rows with their dates resolved, and the rows that failed.
  ScanOutcome get outcome {
    List<List<ScanRow>> segments = _wholeParts;
    // In a list whose payments all print their own date, a row with neither a date nor an amount is no payment and
    // no heading that was not understood, such as a tip of the bank's. The days around it are complete.
    bool datedRows = segments.expand((s) => s).where((r) => r.isTransaction).every((r) => r.fields!.date != null);
    List<ScanRow> accepted = [];
    List<ScanRow> rejected = [];
    List<DateTime?> listDays = [];
    List<(List<(DateTime?, bool)>, DateTime?)> parts = [];
    // How often each payment was read in one segment, at most. Two segments may show the same part of the
    // list, so a payment that both hold counts as often as the one with more of it says.
    Map<String, int> most = {};
    for (List<ScanRow> segment in segments) {
      Map<String, int> here = {};
      List<(DateTime?, bool)> rowDays = [];
      parts.add((rowDays, segment.first.firstAt));
      DateTime? carried;
      for (ScanRow row in segment) {
        if (row.kind == ScanRowKind.rejected) {
          // The rows below one with an unread date can belong to that date.
          if (row.reason == ScanRejectReason.dateLanguage) carried = null;
          rejected.add(row);
          listDays.add(null);
          if (!row.bare || !datedRows) rowDays.add((null, false));
          continue;
        }
        DateTime? date = row.fields!.date ?? row.headingDate ?? carried;
        if (date == null) {
          rejected.add(row.copyWith(kind: ScanRowKind.rejected, reason: ScanRejectReason.noDate));
          listDays.add(null);
          rowDays.add((null, false));
          continue;
        }
        carried = date;
        DateTime day = DateTime(date.year, date.month, date.day);
        listDays.add(day);
        rowDays.add((day, row.fields!.status == ExternalRowStatus.pending));
        String payment = "${row.key}|${date.year}-${date.month}-${date.day}";
        int count = here[payment] = (here[payment] ?? 0) + 1;
        if (count <= (most[payment] ?? 0)) continue;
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
      for (MapEntry<String, int> e in here.entries) {
        most[e.key] = max(most[e.key] ?? 0, e.value);
      }
    }
    DateTime? first;
    DateTime? last;
    for (ScanRow row in accepted) {
      DateTime day = DateTime(row.fields!.date!.year, row.fields!.date!.month, row.fields!.date!.day);
      if (first == null || day.isBefore(first)) first = day;
      if (last == null || day.isAfter(last)) last = day;
    }
    DateTime today = DateTime(context.today.year, context.today.month, context.today.day);
    Set<DateTime> fullDays = scanFullDays(parts, today);
    // Its own day isn't over: the scan knows of it only what was there when it saw the top of the list.
    List<DateTime> topAt = [for ((List<(DateTime?, bool)>, DateTime?) part in parts) ?part.$2]..sort();
    bool knowsToday = fullDays.remove(today);
    int gaps = max(0, segments.length - 1);
    return ScanOutcome(
      transactions: accepted,
      rejected: rejected,
      snapshots: _snapshots,
      transactionScreens: _listScreens,
      otherScreens: _otherScreens,
      gaps: gaps,
      unreadListRows: _unreadListRows,
      balance: _balance,
      balanceAt: _balanceAt,
      iban: _iban,
      hidden: _hidden && accepted.isEmpty,
      firstDay: first,
      lastDay: last,
      readDays: gaps > 0 ? const {} : scanReadDays(listDays),
      fullDays: fullDays,
      shownUntil: knowsToday ? topAt.firstOrNull : null,
      dateLanguages: mostCommonLanguages(_dateLanguages.values),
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
