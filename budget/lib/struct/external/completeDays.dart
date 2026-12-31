import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/external/reconcile.dart' show BalanceRowInput, addDays, dayNumber, slateEndOf;
import 'package:budget/struct/external/scannedDays.dart';

// The days of which an account's sources list every transaction of the bank's (docs/features/balance-checks.md §5.1). Only
// on those days can the bank's transactions contradict a balance.

// How long after an update of the bank connection its days still count, because the next update brings them.
const int bankUpdateDays = 2;

class CompleteDays {
  const CompleteDays._(this._ranges, {this.scannedUntil}) : _all = false;
  const CompleteDays._all()
      : _ranges = const [],
        scannedUntil = null,
        _all = true;

  // For an account whose sources never miss anything.
  static const CompleteDays always = CompleteDays._all();
  static const CompleteDays none = CompleteDays._([]);

  // Joins ranges of days, given by their first and last day.
  factory CompleteDays.of(Iterable<(DateTime, DateTime)> ranges, {DateTime? scannedUntil}) {
    List<(int, int)> days = [
      for (var (DateTime from, DateTime to) in ranges) (dayNumber(from), dayNumber(to)),
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    List<(int, int)> joined = [];
    for ((int, int) range in days) {
      if (range.$2 < range.$1) continue;
      if (joined.isEmpty || range.$1 > joined.last.$2 + 1) {
        joined.add(range);
      } else if (range.$2 > joined.last.$2) {
        joined.last = (joined.last.$1, range.$2);
      }
    }
    return CompleteDays._(joined, scannedUntil: scannedUntil);
  }

  // Reads the days from an account's sources and applied imports: the period of a complete statement, the days that a
  // scan read in full, and the days that the bank connection fetched. `lastSuccess` has the last update of the bank
  // connection, by source: one that finds nothing new stores no import.
  factory CompleteDays.ofSources(
    List<ExternalSource> sources,
    List<ExternalImport> imports, {
    required Map<String, DateTime?> lastSuccess,
    required Map<String, dynamic> Function(ExternalSource source) configOf,
  }) {
    Map<String, ExternalSourceKind> kinds = {
      for (ExternalSource s in sources) s.externalSourcePk: s.kind,
    };
    ExternalSource? scan = sources.where((s) => s.kind == ExternalSourceKind.scan).firstOrNull;
    ScannedDays scanned =
        scan == null ? ScannedDays.none : ScannedDays.fromConfig(configOf(scan)[scannedDaysKey]);
    // The first and the last day that each bank connection read. Every update starts some days before the newest payment
    // that it knows, so there are no days in between that it never read.
    Map<String, (DateTime, DateTime)> fetched = {};
    List<(DateTime, DateTime)> listed = [];
    for (ExternalImport i in imports) {
      if (i.status != ExternalImportStatus.applied) continue;
      ExternalSourceKind? kind = kinds[i.externalSourceFk];
      if (kind == ExternalSourceKind.psd2) {
        var (DateTime from, DateTime to) =
            fetched[i.externalSourceFk] ?? (i.periodStart, lastSuccess[i.externalSourceFk] ?? i.periodEnd);
        fetched[i.externalSourceFk] = (
          i.periodStart.isBefore(from) ? i.periodStart : from,
          i.periodEnd.isAfter(to) ? i.periodEnd : to,
        );
      } else if (i.complete && (kind == ExternalSourceKind.statement || kind == ExternalSourceKind.api)) {
        listed.add((i.periodStart, i.periodEnd));
      }
    }
    return CompleteDays.of([
      ...listed,
      for (var (DateTime from, DateTime to) in fetched.values) (from, addDays(to, bankUpdateDays)),
      ...scanned.ranges,
    ], scannedUntil: scanned.until);
  }

  // The first and the last day of each range, as day numbers, in order and with a gap between them.
  final List<(int, int)> _ranges;
  // The moment up to which the latest app scan saw every payment of its own day, which wasn't over then.
  final DateTime? scannedUntil;
  final bool _all;

  // Whether the checks are those of the bank's transactions alone.
  bool get isAlways => _all;

  // Whether every day is complete on which something can have happened between the balances `from` and `to`. Without
  // `from`, the days count from `since` on, or only the day of `to`.
  bool covers(BalanceRowInput? from, DateTime to, {DateTime? since, bool scanned = false}) {
    if (_all) return true;
    int last = dayNumber(to);
    // Nothing of its day comes after a balance for the end of a day.
    int first = from == null
        ? min(dayNumber(since ?? to), last)
        : dayNumber(from.time) + (from.time.isBefore(slateEndOf(from.time)) ? 0 : 1);
    // On the day of the scan, what the app showed is complete up to that moment.
    if (scannedUntil case DateTime until
        when dayNumber(until) == last && (scanned || !to.isAfter(until))) {
      last--;
    }
    if (first > last) return true;
    return _ranges.any((r) => r.$1 <= first && last <= r.$2);
  }

  // The first of the complete days that lead up to `day`, as a day number. Null when `day` isn't complete, and for an
  // account whose sources never miss anything.
  int? firstDayWith(DateTime day) {
    int number = dayNumber(day);
    return _ranges.where((r) => r.$1 <= number && number <= r.$2).firstOrNull?.$1;
  }
}
