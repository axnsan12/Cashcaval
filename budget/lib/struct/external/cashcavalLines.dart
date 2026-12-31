import 'package:budget/database/tables.dart' show ExternalBalanceType;
import 'package:budget/struct/external/balanceLines.dart';
import 'package:budget/struct/external/completeDays.dart';
import 'package:budget/struct/external/firstBalance.dart';
import 'package:budget/struct/external/latePayments.dart';
import 'package:budget/struct/external/reconcile.dart';

// Checks balances by Cashcaval's transactions where no source lists all of the bank's (docs/features/balance-checks.md §2
// and §5): an incomplete source can confirm a balance, and can't contradict one. Works on the lines that the bank's
// transactions make (balanceLines.dart), which also settle what each clean slate holds.

// One Cashcaval entry, or a payment without one, that moves Cashcaval's balance between two lines.
class CashcavalLineEntry {
  const CashcavalLineEntry({required this.amount, required this.date, this.entryKey, this.externalKey});

  final double amount;
  final DateTime date;
  // The stored ref of the entry.
  final String? entryKey;
  // A payment that a later refund cancels out. Cashcaval has no entry for it, and the balance holds it.
  final String? externalKey;
}

// Returns `lines` with each line checked by what the account has for it.
BalanceLines checkedByCashcaval(BalanceReconciler reconciler, BalanceLines lines) {
  CompleteDays complete = reconciler.input.complete;
  List<BalanceLine> checked = [];
  // The external transactions that the line before holds.
  Set<String> held = const {};
  for (BalanceLine line in lines.lines) {
    // A line is always checked against the one right before it.
    BalanceLine? previous = line.previous == null ? null : checked.last;
    checked.add(switch (line.status) {
      BalanceLineStatus.before => line.after(previous),
      BalanceLineStatus.start => line.holding(
          line.row.startOnly || checked.isNotEmpty || complete.covers(null, line.time)
              ? null
              : reconciler.entriesHeldBy(line),
        ),
      _ => _checked(reconciler, line, previous, held),
    });
    held = _heldBy(lines, line, held);
  }
  int start = checked.indexWhere((line) => line.status == BalanceLineStatus.start);
  List<BalanceLine> byBank = [
    for (BalanceLine line in checked.skip(start + 1))
      if (!line.byCashcaval) line,
  ];
  BalanceRowInput? last = lines.expected == null ? null : lines.last?.row;
  bool upToNow = complete.covers(last, reconciler.now);
  // Nothing comes after the balance that ends the check of a past stretch.
  bool sinceComplete = upToNow || reconciler.input.closing != null;
  Map<String, double> newer =
      last == null || sinceComplete ? const {} : reconciler.entriesAfter(last, held);
  double sumOf(Map<String, double> entries) => entries.values.fold(0, (sum, amount) => sum + amount);
  if (newer.isNotEmpty) {
    // As for a line, the bank's transactions can confirm Cashcaval's balance alone. Then Cashcaval has them all, also those
    // that nothing pairs with an entry yet.
    double booked = lines.expected! + (checked.lastOrNull?.notBookedSum ?? 0);
    int off = reconciler.minorOf(booked) - reconciler.minorOf(reconciler.cashcavalAt(reconciler.now));
    bool agrees(int off) => off.abs() <= reconciler.minorOf(lines.expectedTolerance);
    if (agrees(off) && !agrees(off + reconciler.minorOf(sumOf(newer)))) newer = const {};
  }
  double? expected = lines.expected == null ? null : lines.expected! + sumOf(newer);
  int gaps = 0;
  int off = 0;
  for (BalanceLine line in byBank) {
    // A first balance says nothing about the bank's transactions.
    if (line.listed) continue;
    if (line.status != BalanceLineStatus.matches && line.status != BalanceLineStatus.differs) continue;
    int gap = reconciler.minorOf(line.gap);
    gaps += gap;
    if (line.status == BalanceLineStatus.differs) off += gap;
  }
  return lines.copyWith(
    lines: checked,
    slate: start < 0 ? null : checked[start],
    expected: expected,
    // What the bank has yet to book isn't among its transactions, although the user typed it as one of them.
    transactions: lines.slate == null || expected == null
        ? lines.transactions -
            (checked.lastOrNull?.notBooked ?? const [])
                .where((e) => e.externalKey != null)
                .fold<double>(0, (sum, e) => sum + e.amount)
        : expected + reconciler.ofMinor(gaps),
    offBy: reconciler.ofMinor(off),
    sinceComplete: sinceComplete,
    entriesSince: newer,
    // Without any source there is nothing that Transactions ± could add up.
    showsTransactions: byBank.isNotEmpty || (upToNow && reconciler.input.hasSource),
  );
}

// Whether an app scan read the balance.
bool readByScan(BalanceRowInput row) => row.type == ExternalBalanceType.appScreen && !row.enteredByUser;

// The external transactions that a line holds, by those of the line before it.
Set<String> _heldBy(BalanceLines lines, BalanceLine line, Set<String> before) =>
    lines.heldBySlates[line.row.key] ??
    {
      ...before.difference(line.released),
      for (ExternalRowInput x in line.rows)
        if (!line.released.contains(x.key)) x.key,
    };

BalanceLine _checked(
  BalanceReconciler reconciler,
  BalanceLine line,
  BalanceLine? previous,
  Set<String> held,
) {
  // Nothing says what the bank had at a start without a balance.
  BalanceLine? from = previous == null || previous.row.startOnly ? null : previous;
  List<CashcavalLineEntry> late = from?.notBooked ?? const [];
  // The first balance has Cashcaval's transactions from the first one on before it, or those since a start without a
  // balance. A source that reaches back to a few months ago doesn't list all of them. Without any, only the day of the
  // balance has to be listed.
  DateTime? first = reconciler.firstEntry;
  DateTime? since = first == null || first.isAfter(line.time)
      ? null
      : previous != null && previous.time.isAfter(first)
          ? previous.time
          : first;
  bool completeSince(DateTime? since) =>
      reconciler.input.complete.covers(from?.row, line.time, since: since, scanned: readByScan(line.row));
  bool complete = completeSince(since);
  if (complete && from == null) {
    return startedFirst(
      reconciler,
      line,
      slate: previous != null && completeSince(previous.time) ? previous : null,
      before: held,
      held: _heldBy(reconciler.bankLines, line, held),
    );
  }
  if (complete) return settleLatePayments(reconciler, line.after(previous), late);
  if (from != null) {
    BalanceLine byBank = settleLatePayments(reconciler, line.after(previous), late);
    if (byBank.status == BalanceLineStatus.matches && byBank.rows.isNotEmpty) return byBank;
  }
  Set<String> heldNow = _heldBy(reconciler.bankLines, line, held);
  List<CashcavalLineEntry> entries = reconciler.entriesBetween(
    from?.row,
    line.row,
    from == null ? reconciler.externalsOf(heldNow) : line.rows,
    heldByFrom: held,
    heldByTo: heldNow,
  );
  int gap = entries.fold(0, (sum, e) => sum + reconciler.minorOf(e.amount)) -
      reconciler.minorOf(line.balance) +
      (from == null ? 0 : reconciler.minorOf(from.balance));
  return settleLatePayments(
    reconciler,
    line.byEntries(
      entries,
      previous: from,
      gap: reconciler.ofMinor(gap),
      matches: gap == 0,
    ),
    late,
  );
}
