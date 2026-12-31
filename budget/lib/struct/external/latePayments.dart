import 'package:budget/struct/external/balanceLines.dart';
import 'package:budget/struct/external/cashcavalLines.dart';
import 'package:budget/struct/external/postingDelay.dart' show longestBooking;
import 'package:budget/struct/external/reconcile.dart';

// Payments that the bank books days after they were made, such as the repayment of a credit card (docs/features/
// balance-checks.md §5.6). Until then the bank's balance lacks them, while Cashcaval and a transaction that the user typed
// by hand have the day they were made.

// How many of them a line may leave out, besides all of those that the line before left out.
const int _mostLate = 3;
// How many of them are looked at, the nearest to the balance first.
const int _mostTried = 12;

// Settles a checked line with the payments that the line before it, `before`, didn't have yet: they are booked by now, or
// still not. When the line doesn't match, looks for payments whose booking may still be to come and that make up the whole
// gap. Nothing is left out when they don't.
BalanceLine settleLatePayments(
  BalanceReconciler reconciler,
  BalanceLine line,
  List<CashcavalLineEntry> before,
) {
  if (line.status != BalanceLineStatus.matches && line.status != BalanceLineStatus.differs) return line;
  // The bank's transactions check a line without Cashcaval's entries, and the other way round.
  List<CashcavalLineEntry> waited = [
    for (CashcavalLineEntry e in before)
      if ((line.byCashcaval ? e.entryKey : e.externalKey) != null) e,
  ];
  if (line.status == BalanceLineStatus.matches && waited.isEmpty) return line;

  int day = dayNumber(line.time);
  bool mayBeLate(CashcavalLineEntry e) {
    int age = day - dayNumber(e.date);
    return age >= 0 && age <= longestBooking;
  }

  List<CashcavalLineEntry> candidates = [
    for (CashcavalLineEntry e in [...waited, ..._newOnes(reconciler, line)])
      if (mayBeLate(e)) e,
  ]..sort((a, b) {
      int byDate = b.date.compareTo(a.date);
      return byDate != 0 ? byDate : _keyOf(a).compareTo(_keyOf(b));
    });
  int minor(CashcavalLineEntry e) => reconciler.minorOf(e.amount);
  int sumOf(Iterable<CashcavalLineEntry> list) => list.fold(0, (sum, e) => sum + minor(e));
  // A line that matches within the tolerance of its estimated amounts is not off.
  bool matched = line.status == BalanceLineStatus.matches;
  int gap = (matched ? 0 : reconciler.minorOf(line.gap)) + sumOf(waited);
  List<CashcavalLineEntry>? late = _find(candidates, waited, gap, minor);
  // Without an answer they all count as booked, and the line says how far it is off.
  Set<String> left = {for (CashcavalLineEntry e in late ?? const <CashcavalLineEntry>[]) _keyOf(e)};
  // The line knows the ones that the user typed for the bank only by their entries.
  Set<String?> leftEntries = {for (CashcavalLineEntry e in late ?? const <CashcavalLineEntry>[]) ?e.entryKey};
  List<CashcavalLineEntry> booked = [
    for (CashcavalLineEntry e in waited)
      if (!left.contains(_keyOf(e))) e,
  ];
  int gapLeft = gap - sumOf(late ?? const []);
  return line.booking(
    rows: line.byCashcaval
        ? line.rows
        : ([
            for (ExternalRowInput x in line.rows)
              if (!left.contains(x.key)) x,
            ...reconciler.externalsOf({for (CashcavalLineEntry e in booked) e.externalKey!}),
          ]..sort((a, b) => a.eventDate.compareTo(b.eventDate))),
    entries: !line.byCashcaval
        ? line.entries
        : ([
            for (CashcavalLineEntry e in line.entries)
              if (!left.contains(_keyOf(e)) && !leftEntries.contains(e.entryKey)) e,
            ...booked,
          ]..sort((a, b) => a.date.compareTo(b.date))),
    notBooked: late ?? const [],
    gap: matched && gapLeft == 0 ? line.gap : reconciler.ofMinor(gapLeft),
    matches: gapLeft == 0,
  );
}

// The key that tells a payment on both kinds of lines: its bank transaction's, or its entry's when it has none.
String _keyOf(CashcavalLineEntry e) => e.externalKey ?? e.entryKey!;

// The payments of the line itself that may be booked later: those that only the user typed as the bank's, and money that
// comes in and only Cashcaval has. Where the balance leaves out pending payments, also what goes out.
List<CashcavalLineEntry> _newOnes(BalanceReconciler reconciler, BalanceLine line) {
  if (!line.byCashcaval) {
    return [
      for (ExternalRowInput x in line.rows)
        if (x.byHand && !line.released.contains(x.key) && x.sumAmount != null)
          CashcavalLineEntry(
              externalKey: x.key, entryKey: x.linkKey, amount: x.sumAmount!, date: x.eventDate),
    ];
  }
  bool outgoing = !reconciler.shown.includesPending(line.row);
  return [
    for (CashcavalLineEntry e in line.entries)
      if (e.entryKey case String key)
        ?switch (reconciler.paymentsOf(key)) {
          [] when e.amount > 0 || outgoing => e,
          [ExternalRowInput x]
              when x.byHand && reconciler.minorOf(x.sumAmount ?? 0) == reconciler.minorOf(e.amount) =>
            CashcavalLineEntry(externalKey: x.key, entryKey: key, amount: e.amount, date: x.eventDate),
          _ => null,
        },
  ];
}

// Returns the payments that make up `gap`: none, those that waited before, or else up to three of `candidates`, as few as
// possible and the newest first. Null when nothing does.
List<CashcavalLineEntry>? _find(
  List<CashcavalLineEntry> candidates,
  List<CashcavalLineEntry> waited,
  int gap,
  int Function(CashcavalLineEntry e) minor,
) {
  if (gap == 0) return const [];
  Set<String> waiting = {for (CashcavalLineEntry e in waited) _keyOf(e)};
  List<CashcavalLineEntry> still = [
    for (CashcavalLineEntry e in candidates)
      if (waiting.contains(_keyOf(e))) e,
  ];
  if (still.isNotEmpty && still.fold<int>(0, (sum, e) => sum + minor(e)) == gap) return still;
  List<CashcavalLineEntry> tried = candidates.take(_mostTried).toList();
  List<CashcavalLineEntry>? pick(int size, int from, int gap) {
    if (size == 0) return gap == 0 ? [] : null;
    for (int i = from; i <= tried.length - size; i++) {
      List<CashcavalLineEntry>? rest = pick(size - 1, i + 1, gap - minor(tried[i]));
      if (rest != null) return [tried[i], ...rest];
    }
    return null;
  }

  for (int size = 1; size <= _mostLate; size++) {
    if (pick(size, 0, gap) case List<CashcavalLineEntry> found) return found;
  }
  return null;
}
