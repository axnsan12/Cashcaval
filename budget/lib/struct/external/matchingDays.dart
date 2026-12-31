import 'package:budget/database/tables.dart' show ExternalBalanceType;
import 'package:budget/struct/external/balanceLines.dart';
import 'package:budget/struct/external/cashcavalLines.dart' show CashcavalLineEntry, readByScan;
import 'package:budget/struct/external/reconcile.dart';
import 'package:flutter/foundation.dart' show setEquals;

// The days at the end of which Cashcaval's account has what the bank has (docs/features/external-accounts.md §7.9.10).
// Each day goes by a balance near it, with the bank's transactions in between, as the balance lines do. A clean slate in
// Cashcaval's balance at the end of such a day leaves the next balance as it is.
//
// The two sides are added up once for all days, on the first question. Each question then looks up two sums.
class MatchingDays {
  MatchingDays(this._reconciler) {
    _addUpBalances();
    if (_points.isNotEmpty) _addUpDays();
  }

  final BalanceReconciler _reconciler;

  // The balances to go by, the oldest first.
  final List<_Point> _points = [];
  // The days on which something moved, as day numbers in order, and both sides at the end of each.
  final List<int> _moved = [];
  final List<_Day> _days = [];
  // The bank's transactions by the day that the list has them under.
  late final Map<int, List<ExternalRowInput>> _rowsOfDay = () {
    Map<int, List<ExternalRowInput>> rows = {};
    for (ExternalRowInput x in _reconciler.input.externals) {
      if (!x.voided) rows.putIfAbsent(dayNumber(x.eventDate), () => []).add(x);
    }
    return rows;
  }();
  // The entries that no transaction of the bank's stands for, by their dates, the oldest first.
  final List<(DateTime, int)> _unlisted = [];
  // The first day that can match.
  int _first = 0;

  late final int _today = dayNumber(_reconciler.now);

  // Whether both sides agree at the end of `day`. False for a day up to the clean slate that applies, for one that isn't
  // over, and without a balance to go by. The last balance of the day decides, else the first one after it, else the last
  // of all.
  bool matches(DateTime day) {
    int number = dayNumber(day);
    if (_points.isEmpty || number < _first || number >= _today) return false;
    // The balances after the day come from `next` on. The last one of the day itself goes first.
    int next = _firstWhere(_points.length, (i) => _points[i].day > number);
    if (next > 0 && (next == _points.length || _points[next - 1].day == number)) {
      return switch (_compare(number, _points[next - 1])) {
        _Result.agrees => true,
        _Result.differs => false,
        // Only a later balance can tell that the bank has these entries too.
        _Result.agreesWithEntries => next < _points.length && _compare(number, _points[next]) != _Result.differs,
      };
    }
    return _compare(number, _points[next]) != _Result.differs;
  }

  // Compares both sides at the end of `day`, with what the bank had by the balance `point`.
  _Result _compare(int day, _Point point) {
    _Day? then = _dayAt(day);
    if (then == null || !setEquals(then.rows.unknown, point.rows.unknown)) return _Result.differs;

    BalanceRowInput end = _endOf(day);
    int late(bool Function(CashcavalLineEntry e) counts) => point.line.notBooked
        .where((e) => counts(e) && dayNumber(e.date) > day)
        .fold(0, (sum, e) => sum + _reconciler.minorOf(e.amount));
    // The balance without the transactions since the day, or with those up to its end.
    int bank = point.balance - point.rows.sum + then.rows.sum + late((e) => e.externalKey != null);
    int off = then.cashcaval - bank;
    int tolerance = (then.rows.tolerance - point.rows.tolerance).abs();
    // A transaction that only a notification or the user told of may not be in the balance after it.
    bool before = day < point.day;
    int unsure = before ? point.rows.unsure - then.rows.unsure : 0;
    bool agrees(int off) => off.abs() <= tolerance || (off - unsure).abs() <= tolerance;
    if (agrees(off)) return _Result.agrees;

    // Where no source lists everything, an entry that the bank's transactions don't have contradicts nothing.
    bool complete = before
        ? _reconciler.input.complete.covers(end, point.line.time, scanned: readByScan(point.line.row))
        : _reconciler.input.complete.covers(point.line.row, end.time);
    if (complete) return _Result.differs;
    int entries = _unlistedUntil(point.line.row) - _unlistedUntil(end) - late((e) => e.externalKey == null);
    return agrees(off + entries) ? _Result.agreesWithEntries : _Result.differs;
  }

  // Both sides at the end of a day. Null before anything moved.
  _Day? _dayAt(int day) {
    int after = _firstWhere(_moved.length, (i) => _moved[i] > day);
    return after == 0 ? null : _days[after - 1];
  }

  // What the unlisted entries up to a balance add up to.
  int _unlistedUntil(BalanceRowInput b) {
    int after = _firstWhere(_unlisted.length, (i) => !b.includes(_unlisted[i].$1));
    return after == 0 ? 0 : _unlisted[after - 1].$2;
  }

  // Reads the balances from the clean slate on, each with the transactions of the bank's that it holds.
  void _addUpBalances() {
    List<BalanceLine> lines = _reconciler.lines.lines;
    // These have the bank's transactions of every line, also of one that Cashcaval's transactions check.
    List<BalanceLine> byBank = _reconciler.bankLines.lines;
    int slate = lines.indexWhere((line) => line.status == BalanceLineStatus.start);
    _Rows held = const _Rows();
    Set<String> keys = {};
    void add(ExternalRowInput x) {
      held = held.add(_reconciler, x);
      keys.add(x.key);
    }

    void remove(ExternalRowInput x) {
      held = held.remove(_reconciler, x);
      keys.remove(x.key);
    }

    for (int i = slate < 0 ? 0 : slate; i < lines.length; i++) {
      if (i == slate) {
        for (ExternalRowInput x in _reconciler.externalsOf(_reconciler.bankLines.beforeSlate)) {
          if (!x.voided) add(x);
        }
      }
      for (ExternalRowInput x in byBank[i].rows) {
        byBank[i].released.contains(x.key) ? remove(x) : add(x);
      }
      // Nothing says what the bank had at a clean slate without a balance.
      if (lines[i].row.startOnly) continue;
      _Rows rows = held;
      // Where the bank's transactions don't settle it, the entry tells that a payment came later on the day of the balance.
      if (lines[i].byCashcaval || lines[i].previous == null) {
        for (ExternalRowInput x in _rowsOfDay[dayNumber(lines[i].time)] ?? const []) {
          if (keys.contains(x.key) && _reconciler.comesLaterThatDay(lines[i].row, x)) {
            rows = rows.remove(_reconciler, x);
          }
        }
      }
      _points.add(_Point(lines[i], balance: _reconciler.minorOf(lines[i].balance), rows: rows));
    }
    if (slate >= 0) _first = dayNumber(lines[slate].time) + 1;
  }

  // Goes through the days on which something moved. The bank's transactions count by their own day. An entry
  // counts with those that stand for it, so a pair moves both sides on the same day (balance-checks.md §5.2).
  void _addUpDays() {
    Map<int, Set<String>> entries = {};
    List<(DateTime, String)> alone = [];
    for (String key in _reconciler.paidEntries()) {
      List<ExternalRowInput> payments = _reconciler.paymentsOf(key);
      for (ExternalRowInput x in payments) {
        entries.putIfAbsent(dayNumber(x.eventDate), () => {}).add(key);
      }
      if (payments.isEmpty || payments.any((x) => x.sumAmount == null)) {
        DateTime entered = _reconciler.dateOfEntry(key)!;
        entries.putIfAbsent(dayNumber(entered), () => {}).add(key);
        if (payments.isEmpty) alone.add((entered, key));
      }
    }
    _moved.addAll({..._rowsOfDay.keys, ...entries.keys});
    _moved.sort();

    // The corrections of the clean slates are older than every day that counts.
    int cashcaval = _reconciler.input.cashcaval
        .where((k) => k.correction && k.paid)
        .fold(0, (sum, k) => sum + _reconciler.minorOf(k.amount));
    Set<String> held = {};
    Map<String, int> amounts = {};
    _Rows sums = const _Rows();
    for (int day in _moved) {
      for (ExternalRowInput x in _rowsOfDay[day] ?? const []) {
        held.add(x.key);
        sums = sums.add(_reconciler, x);
        // Cashcaval has no entry for a payment and the refund that cancels it out.
        if (_reconciler.cancelsOut(x)) cashcaval += _reconciler.minorOf(x.sumAmount ?? 0);
      }
      BalanceRowInput end = _endOf(day);
      for (String key in entries[day] ?? const {}) {
        int amount = _reconciler.heldAt(end, held, key) ?? 0;
        cashcaval += amount - (amounts[key] ?? 0);
        amounts[key] = amount;
      }
      _days.add(_Day(cashcaval, sums));
    }
    alone.sort((a, b) => a.$1.compareTo(b.$1));
    int sum = 0;
    for (var (DateTime entered, String key) in alone) {
      _unlisted.add((entered, sum += amounts[key]!));
    }

    // Before Cashcaval's first transaction, an agreement would only say that the bank had nothing.
    if (_reconciler.lines.slate?.row.startOnly ?? true) {
      int begins = entries.isEmpty ? _today : entries.keys.reduce((a, b) => a < b ? a : b);
      if (begins > _first) _first = begins;
    }
  }

  // The end of a day, as a balance.
  BalanceRowInput _endOf(int day) {
    DateTime utc = DateTime.fromMillisecondsSinceEpoch(day * Duration.millisecondsPerDay, isUtc: true);
    return BalanceRowInput(
      key: "",
      type: ExternalBalanceType.closingBooked,
      amount: 0,
      referenceDate: DateTime(utc.year, utc.month, utc.day),
    );
  }

  // The first index below `length` for which `after` holds, or `length`. Once it holds, it holds for all that follow.
  static int _firstWhere(int length, bool Function(int index) after) {
    int low = 0;
    int high = length;
    while (low < high) {
      int mid = (low + high) >> 1;
      if (after(mid)) {
        high = mid;
      } else {
        low = mid + 1;
      }
    }
    return low;
  }
}

// How both sides compare. The entries are those that the bank's transactions don't have, although no source lists them all.
enum _Result { agrees, agreesWithEntries, differs }

// What some of the bank's transactions add up to, in the minor unit.
class _Rows {
  const _Rows({this.sum = 0, this.unsure = 0, this.tolerance = 0, this.unknown = const {}});

  final int sum;
  // The part of those that only a notification or the user told of.
  final int unsure;
  // How far estimated amounts may be off.
  final int tolerance;
  // The keys of those whose worth isn't known.
  final Set<String> unknown;

  _Rows add(BalanceReconciler reconciler, ExternalRowInput x) =>
      _with(reconciler, x, 1, x.sumAmount == null ? {...unknown, x.key} : unknown);
  _Rows remove(BalanceReconciler reconciler, ExternalRowInput x) =>
      _with(reconciler, x, -1, x.sumAmount == null ? unknown.difference({x.key}) : unknown);

  _Rows _with(BalanceReconciler reconciler, ExternalRowInput x, int sign, Set<String> unknown) {
    int amount = sign * reconciler.minorOf(x.sumAmount ?? 0);
    return _Rows(
      sum: sum + amount,
      unsure: x.statusUnknown ? unsure + amount : unsure,
      tolerance: tolerance + sign * reconciler.toleranceOf(x),
      unknown: unknown,
    );
  }
}

// A balance, and the bank's transactions that it holds.
class _Point {
  _Point(this.line, {required this.balance, required this.rows}) : day = dayNumber(line.time);

  final BalanceLine line;
  final int day;
  final int balance;
  final _Rows rows;
}

// Both sides at the end of a day: Cashcaval's balance, and the bank's transactions up to then.
class _Day {
  const _Day(this.cashcaval, this.rows);
  final int cashcaval;
  final _Rows rows;
}
