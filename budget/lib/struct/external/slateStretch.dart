import 'package:budget/database/tables.dart' show ExternalBalanceType;
import 'package:budget/struct/external/balanceLines.dart';
import 'package:budget/struct/external/reconcile.dart';

// The stretch before a clean slate (docs/features/external-accounts.md §5.11 and §7.9.9): what lies between it
// and the clean slate before it. The review of the older mismatches works on one stretch at a time, while the
// clean slate stays in place. It is worked out from the account's balance check on each read, and nothing of it
// is stored.

class SlateStretch {
  const SlateStretch({
    required this.slate,
    required this.start,
    required this.data,
    required this.rows,
    required this.correction,
    required this.beforeStart,
    this.corrected = true,
    this.reported = false,
  });

  // The clean slate that ends the stretch.
  final BalanceLine slate;
  // The clean slate that it starts from. Null when there is none, and the stretch starts with the first
  // external transaction.
  final BalanceLine? start;
  // The balance check as it was at `slate`, which counts here as an ordinary balance. Its difference is the
  // correction.
  final BalanceCheckData data;
  // The keys of the external transactions in the stretch.
  final Set<String> rows;
  // The balance correction of `slate`: what no transaction explains. Without one, how far Cashcaval's account is from it.
  final double correction;
  // Whether the account has that correction.
  final bool corrected;
  // Whether the account differs from the bank now because it has none.
  final bool reported;
  // The part of the correction that comes from before a start without a balance, whose value is worked back.
  // No transaction of the stretch can explain it.
  final double beforeStart;

  String get key => slate.row.key;

  BalanceCheck get check => data.check;

  // How many balances in the stretch don't match their transactions.
  int get differing => data.reconciler.lines.differing.length;

  // Whether the transactions of the stretch explain all that they can: nothing is left to correct, or only the
  // part from before the start. Cashcaval's own transactions can make up for that part, such as an opening balance
  // dated after the start. A clean slate that is off while the account is right now needs no explanation.
  bool get explained =>
      check.transactionsMatch &&
      (data.reconciler.minorOf(correction) == 0 ||
          (!corrected && !reported) ||
          data.reconciler.minorOf(correction) == data.reconciler.minorOf(beforeStart));
}

// Returns the stretch that ends at the clean slate `slateKey`, or null when the account has no such clean slate
// with a balance.
SlateStretch? stretchBefore(BalanceCheckData data, String slateKey) {
  BalanceReconciler reconciler = data.reconciler;
  BalanceLine? slate = reconciler.lines.lines
      .where((line) => line.row.key == slateKey && line.row.cleanSlate && !line.row.startOnly)
      .firstOrNull;
  if (slate == null) return null;
  DateTime end = slate.time;
  Map<String, Set<String>> bySlate = reconciler.lines.heldBySlates;
  Set<String> held = bySlate[slateKey]!;
  DateTime until(DateTime date) => date.isAfter(end) ? end : date;
  // The database keeps whole seconds.
  int moment(DateTime time) => time.millisecondsSinceEpoch ~/ 1000;
  // The clean slates that follow Cashcaval's account come with the balance that they have in the check up to now.
  BalanceRowInput settledRow(BalanceRowInput b) =>
      reconciler.follows(b) ? b.withAmount(reconciler.balanceOf(b)) : b;
  List<BalanceRowInput> older = [
    for (BalanceRowInput b in data.input.balances)
      if (b.cleanSlate ? compareSlates(b, slate.row) < 0 : moment(b.time) < moment(end)) settledRow(b),
  ];
  Map<String, Set<String>> settled = {
    slateKey: held,
    for (BalanceRowInput b in older)
      if (b.cleanSlate) b.key: ?bySlate[b.key],
  };
  Map<String, double> corrections = reconciler.slateCorrections();
  Map<String, List<CashcavalRowInput>> paid = {};
  for (CashcavalRowInput k in data.input.cashcaval) {
    if (k.paid && !k.correction) paid.putIfAbsent(k.entryKey, () => []).add(k);
  }
  BalanceCheckInput input = BalanceCheckInput(
    shown: data.input.shown,
    decimals: data.input.decimals,
    card: data.input.card,
    linkedParts: data.input.linkedParts,
    balances: [
      ...older,
      BalanceRowInput(
        key: slateKey,
        type: slate.row.type == ExternalBalanceType.statementClosing
            ? ExternalBalanceType.closingBooked
            : slate.row.type,
        // A booked balance of the user's has no offset, so a statement's closing comes as the balance that it is.
        amount: slate.row.type == ExternalBalanceType.statementClosing
            ? reconciler.balanceOf(slate.row)
            : settledRow(slate.row).amount,
        referenceDate: slate.row.referenceDate,
        enteredByUser: true,
      ),
    ],
    externals: [
      // Also those that only an older clean slate holds: the balances after it have to leave them out.
      for (ExternalRowInput x in data.input.externals)
        if (held.contains(x.key))
          x.on(until(x.eventDate))
        else if (settled.values.any((keys) => keys.contains(x.key)))
          x,
    ],
    cashcaval: [
      // What the clean slate holds, and the pending entries, which may be paid by one of its rows. The older
      // corrections come as they should be: a stored one follows a change only after the next match run.
      for (CashcavalRowInput k in data.input.cashcaval)
        if (!k.correction && !k.paid) k,
      for (MapEntry<String, List<CashcavalRowInput>> e in paid.entries)
        if (reconciler.heldOf(slate, e.key) case double amount)
          // An entry of which only a part was paid by then counts as one transaction with that part.
          if (reconciler.agrees(amount, e.value.fold(0, (sum, k) => sum + k.amount)))
            for (CashcavalRowInput k in e.value) k.on(until(k.date))
          else
            e.value.first.on(until(e.value.first.date), amount: amount),
      for (BalanceRowInput b in older)
        if (corrections[b.key] case double amount when amount != 0)
          correctionRow(b, amount),
    ],
    periods: data.input.periods,
    complete: data.input.complete,
    hasSource: data.input.hasSource,
    postingDelay: data.input.postingDelay,
    closing: slateKey,
    held: settled,
  );
  BalanceCheckData then = data.asOf(end, input);
  BalanceLine? start = then.reconciler.lines.slate;
  return SlateStretch(
    slate: slate,
    start: start,
    data: then,
    rows: reconciler.lines.stretchOf(slateKey),
    correction: corrections[slateKey] ?? reconciler.slateDifferences()[slateKey]!,
    corrected: corrections.containsKey(slateKey),
    reported: data.offFromSlate(slateKey) != null,
    beforeStart: start != null && start.row.startOnly
        ? reconciler.ofMinor(reconciler.minorOf(start.balance) -
            reconciler.minorOf(then.reconciler.heldBySlate(start)) -
            // The older corrections are in Cashcaval's balance at the start.
            older.fold(0, (sum, b) => sum + reconciler.minorOf(corrections[b.key] ?? 0)))
        : 0,
  );
}

// Returns the stretch before the clean slate that applies, or null while the account has only a start without
// a balance.
SlateStretch? newestStretch(BalanceCheckData data) =>
    data.input.slate == null ? null : stretchBefore(data, data.input.slate!.key);
