import 'dart:math';

import 'package:budget/database/tables.dart' show ExternalBalanceType;
import 'package:budget/struct/external/balanceLines.dart';
import 'package:budget/struct/external/latePayments.dart';
import 'package:budget/struct/external/postingDelay.dart' show longestBooking;
import 'package:budget/struct/external/reconcile.dart';

// The line of a first balance when the sources list everything before it (docs/features/balance-checks.md §5.7). It starts
// at the last day on which the bank and Cashcaval agreed, as if there were a balance on that day. The bank's transactions
// since then are checked against it, as on every later line.

// The balance that such a line starts from.
class FirstStart {
  const FirstStart({required this.time, required this.agreed, required this.balance, this.bank});

  // The end of the last day on which both sides agreed. Without one, and for a balance that agrees itself, the end of the
  // day before Cashcaval's first transaction, or before a clean slate without a balance.
  final DateTime time;
  final bool agreed;
  // What the line starts from: Cashcaval's balance or, before a balance that agrees, the bank's.
  final double balance;
  // What the bank had then, when Cashcaval had something else and both never agreed since. Null otherwise, and when the
  // bank's transactions don't tell for sure.
  final double? bank;

  // The first day after it.
  DateTime get nextDay => addDays(dayOfTime(time), 1);
}

// Returns the line of the first balance `line`. `slate` is the clean slate without a balance that it comes after, when the
// sources list everything since then. `before` and `held` have the keys of the external transactions that the clean slate
// and the balance hold.
BalanceLine startedFirst(
  BalanceReconciler reconciler,
  BalanceLine line, {
  required BalanceLine? slate,
  required Set<String> before,
  required Set<String> held,
}) {
  _WalkBack walk = _WalkBack(reconciler, line.row, held);
  int balance = reconciler.minorOf(line.balance);
  double cashcaval = reconciler.ofMinor(walk.cashcaval);
  bool matches = walk.difference(balance) == 0;
  if (walk.isEmpty && slate == null) {
    return line.startingFrom(null, rows: const [], cashcaval: cashcaval, gap: reconciler.ofMinor(-balance), matches: matches);
  }

  // Adds the bank's transactions since the start up to the balance.
  BalanceLine since(FirstStart start, List<ExternalRowInput> rows) {
    int sum = rows.fold(0, (sum, x) => sum + reconciler.minorOf(x.sumAmount ?? 0));
    int gap = reconciler.minorOf(start.balance) + sum - balance;
    int tolerance = rows.fold(0, (sum, x) => sum + reconciler.toleranceOf(x));
    return settleLatePayments(
      reconciler,
      line.startingFrom(start,
          rows: rows, cashcaval: cashcaval, gap: reconciler.ofMinor(gap), matches: gap.abs() <= tolerance),
      const [],
    );
  }

  int last = dayNumber(line.time);
  int floor = slate != null
      ? dayNumber(slate.time) - 1
      : max(walk.firstDay, reconciler.input.complete.firstDayWith(reconciler.firstEntry ?? line.time) ?? walk.firstDay) - 1;
  DateTime time = walk.endOf(floor).time;
  // The clean slate divides the transactions by their own dates.
  List<ExternalRowInput> sinceFloor() => slate == null ? walk.postedAfter(floor) : walk.without(before);
  if (matches) {
    List<ExternalRowInput> rows = sinceFloor();
    int sum = rows.fold(0, (sum, x) => sum + reconciler.minorOf(x.sumAmount ?? 0));
    return since(FirstStart(time: time, agreed: false, balance: reconciler.ofMinor(balance - sum)), rows);
  }

  // The clean slate stands at the start of its day, and its own balance is compared below.
  int? day = walk.lastMatch(balance, from: last - 1, to: slate == null ? floor : floor + 1);
  if (day != null) {
    return since(
      FirstStart(time: walk.endOf(day).time, agreed: true, balance: reconciler.ofMinor(walk.cashcaval)),
      walk.postedAfter(day),
    );
  }
  walk.backTo(floor);
  List<ExternalRowInput> rows = sinceFloor();
  int then = walk.cashcaval;
  int bank = walk.bank(balance);
  bool known = walk.known;
  bool agreed = false;
  if (slate != null) {
    then = walk.cashcavalAt(slate.row, before);
    bank = reconciler.minorOf(slate.balance);
    int unsure = rows.where((x) => x.statusUnknown).fold(0, (sum, x) => sum + reconciler.minorOf(x.sumAmount ?? 0));
    int tolerance = rows.fold(0, (sum, x) => sum + reconciler.toleranceOf(x));
    bool amounts = rows.every((x) => x.sumAmount != null);
    known = amounts && unsure == 0;
    agreed = amounts && ((then - bank).abs() <= tolerance || (then - bank - unsure).abs() <= tolerance);
  }
  return since(
    FirstStart(
      time: time,
      agreed: agreed,
      balance: reconciler.ofMinor(then),
      bank: agreed || !known ? null : reconciler.ofMinor(bank),
    ),
    rows,
  );
}

// Both sides of an account on the days before a balance, from the newest day back. It steps from one day on which something
// moved to the next, and works out only the entries that moved on it.
class _WalkBack {
  _WalkBack(this.reconciler, this.balance, this.heldByBalance) {
    for (ExternalRowInput x in reconciler.externalsOf(heldByBalance)) {
      if (x.voided || reconciler.comesLaterThatDay(balance, x)) continue;
      _held.add(x.key);
      _rows.putIfAbsent(dayNumber(reconciler.postedIn(balance, x)), () => []).add(x);
      // Cashcaval has no entry for a payment and the refund that cancels it out. A balance can hold the first one alone.
      if (reconciler.cancelsOut(x)) cashcaval += reconciler.minorOf(x.sumAmount ?? 0);
    }
    int? first;
    void moves(int day, String entryKey) {
      _entries.putIfAbsent(day, () => []).add(entryKey);
      if (first == null || day < first!) first = day;
    }

    for (String key in reconciler.paidEntries()) {
      int amount = reconciler.heldAt(balance, heldByBalance, key) ?? 0;
      _amounts[key] = amount;
      cashcaval += amount;
      List<ExternalRowInput> payments = reconciler.paymentsOf(key);
      bool byDate = payments.isEmpty;
      for (ExternalRowInput x in payments) {
        if (_held.contains(x.key)) moves(dayNumber(reconciler.postedIn(balance, x)), key);
        byDate = byDate || x.sumAmount == null;
      }
      if (!byDate) continue;
      DateTime entered = reconciler.dateOfEntry(key)!;
      if (!entered.isAfter(balance.time)) moves(dayNumber(entered), key);
    }
    _days = {..._rows.keys, ..._entries.keys}.toList()..sort();
    isEmpty = _days.isEmpty;
    firstDay = first ?? _days.firstOrNull ?? 0;
  }

  final BalanceReconciler reconciler;
  final BalanceRowInput balance;
  final Set<String> heldByBalance;

  // The keys of the external transactions that the bank had by the end of the day.
  final Set<String> _held = {};
  // What Cashcaval had then, in the minor unit.
  int cashcaval = 0;
  // What the bank's transactions since then add up to.
  int _since = 0;
  // The part of the transactions since then that only a notification or the user told of. The bank lists everything, so it
  // doesn't have them, unless they are too new for its list.
  int _unsure = 0;
  // How far estimated amounts since then may be off.
  int _tolerance = 0;
  // Whether the amounts of all transactions since then are known, and whether they tell for sure what the bank had.
  bool _amountsKnown = true;
  bool known = true;

  // The first day on which Cashcaval's balance moved, or the bank's when Cashcaval's never did.
  late final int firstDay;
  // Whether nothing ever moved before the balance.
  late final bool isEmpty;

  // The external transactions of the balance by the day on which the bank posted them, and Cashcaval's entries by the days on
  // which their amount in the balance moved.
  final Map<int, List<ExternalRowInput>> _rows = {};
  final Map<int, List<String>> _entries = {};
  // The days of both that are still to come, the oldest first.
  late final List<int> _days;
  // What Cashcaval's balance has of each entry.
  final Map<String, int> _amounts = {};

  // The external transactions of the balance that the bank posted after `day`, the oldest first.
  List<ExternalRowInput> postedAfter(int day) => _sorted([
        for (MapEntry<int, List<ExternalRowInput>> posted in _rows.entries)
          if (posted.key > day) ...posted.value,
      ]);

  // Those that aren't in `before`, the oldest first.
  List<ExternalRowInput> without(Set<String> before) => _sorted([
        for (List<ExternalRowInput> posted in _rows.values)
          for (ExternalRowInput x in posted)
            if (!before.contains(x.key)) x,
      ]);

  List<ExternalRowInput> _sorted(List<ExternalRowInput> rows) => rows
    ..sort((a, b) {
      int byDate = a.eventDate.compareTo(b.eventDate);
      return byDate != 0 ? byDate : a.key.compareTo(b.key);
    });

  // What the bank had then, by its balance `balance`, and how much more Cashcaval had.
  int bank(int balance) => balance - _since;
  int difference(int balance) => cashcaval - bank(balance);

  // What Cashcaval had by a balance that holds the external transactions `held`.
  int cashcavalAt(BalanceRowInput b, Set<String> held) => [
        for (String key in _amounts.keys) reconciler.heldAt(b, held, key) ?? 0,
        for (ExternalRowInput x in reconciler.externalsOf(held))
          if (!x.voided && reconciler.cancelsOut(x)) reconciler.minorOf(x.sumAmount ?? 0),
      ].fold(0, (sum, amount) => sum + amount);

  // The end of a day, as a balance.
  BalanceRowInput endOf(int day) => BalanceRowInput(
        key: "",
        type: ExternalBalanceType.closingBooked,
        amount: 0,
        referenceDate: addDays(_day, day - _number),
      );
  late final DateTime _day = dayOfTime(balance.time);
  late final int _number = dayNumber(balance.time);

  // Goes back day by day and returns the first one of which both sides agree at the end, or null without one.
  int? lastMatch(int balance, {required int from, required int to}) {
    int day = from;
    while (day >= to) {
      backTo(day);
      int off = difference(balance);
      if (_amountsKnown && (off.abs() <= _tolerance || (off + _unsure).abs() <= _tolerance)) return day;
      if (_days.isEmpty) return null;
      // Nothing changes before the next day on which something moved.
      day = _days.last - 1;
    }
    return null;
  }

  // Goes back to the end of `day`.
  void backTo(int day) {
    while (_days.isNotEmpty && _days.last > day) {
      int moved = _days.removeLast();
      (_rows[moved] ?? const []).forEach(_take);
      BalanceRowInput end = endOf(moved - 1);
      for (String key in {...?_entries[moved]}) {
        int amount = reconciler.heldAt(end, _held, key) ?? 0;
        cashcaval += amount - _amounts[key]!;
        _amounts[key] = amount;
      }
    }
  }

  void _take(ExternalRowInput x) {
    _held.remove(x.key);
    int amount = reconciler.minorOf(x.sumAmount ?? 0);
    if (reconciler.cancelsOut(x)) {
      cashcaval -= amount;
      _since += amount;
    } else if (x.sumAmount == null) {
      known = _amountsKnown = false;
    } else if (x.statusUnknown) {
      _unsure += amount;
      if (_number - dayNumber(x.eventDate) <= longestBooking) known = false;
    } else {
      _since += amount;
      _tolerance += reconciler.toleranceOf(x);
    }
  }
}
