import 'package:budget/database/tables.dart';
import 'package:budget/struct/external/matching.dart';
import 'package:budget/struct/transactionCurrency.dart' show hasEstimatedAmount;
import 'package:budget/struct/transactionLinks.dart';
import 'package:drift/drift.dart';

// Loads the purchases that pass 13 of the matching engine compares money in with (docs/features/external-accounts.md
// §7.4.2): transactions, items of composites, and whole composites.

// Returns the purchases that one of `externals` may give back: those with exactly its amount as their net, in any account,
// from 60 days before the first of `externals` on. `currencies` are the lower-case ones of the accounts, by key. Reads nothing when none of
// `externals` is money in that can be a refund.
Future<List<MatchPurchase>> purchasesToGiveBack(
  FinanceDatabase db,
  MatchAccount account,
  List<MatchExternal> externals, {
  required Map<String, String> currencies,
}) async {
  List<MatchExternal> refunds = [for (MatchExternal x in externals) if (x.mayGiveBack) x];
  if (refunds.isEmpty) return const [];
  DateTime dayOf(MatchExternal x) => DateTime(x.eventDate.year, x.eventDate.month, x.eventDate.day);
  DateTime first = refunds.map(dayOf).reduce((a, b) => a.isBefore(b) ? a : b);
  DateTime last = refunds.map(dayOf).reduce((a, b) => a.isAfter(b) ? a : b);
  Set<String> amounts = {
    for (MatchExternal x in refunds)
      for (MapEntry<String, double> amount in refundAmounts(x, account.currency).entries)
        refundAmountKey(account, amount.key, amount.value),
  };

  List<Transaction> bought = await (db.select(db.transactions)
        ..where((t) =>
            t.paid.equals(true) &
            t.income.equals(false) &
            t.dateCreated.isBiggerOrEqualValue(DateTime(first.year, first.month, first.day - refundByAmountDays)) &
            t.dateCreated.isSmallerThanValue(DateTime(last.year, last.month, last.day + 1))))
      .get();
  Map<String, Transaction> wholes = await mainTransactions(db, {
    for (Transaction t in bought)
      if (t.compositeFk != null) wholeCompositeKey(t.compositeFk!),
  });
  List<Transaction> targets = [...bought, ...wholes.values].where(isPurchase).toList();
  Map<String, MoneyBack> linked = await netsOfLinked(db, targets);
  MoneyBack netOfTarget(Transaction t) => linked[t.transactionPk] ?? netOf(t, null);

  List<MatchPurchase> purchases = [];
  for (Transaction t in targets) {
    MoneyBack net = netOfTarget(t);
    bool isItem = t.compositeFk != null && !isWholeComposite(t);
    Transaction? whole = isItem ? wholes[wholeCompositeKey(t.compositeFk!)] : null;
    // What came back for the whole composite came back for its items too.
    if (whole != null && isPurchase(whole) && netOfTarget(whole).account < net.account - 0.005) continue;
    Map<String, double> nets = {
      // An estimate is no amount that a refund can have exactly.
      if (currencies[t.walletFk] case String currency when net.account > 0 && !hasEstimatedAmount(t))
        currency: net.account,
      if (net.currency != null && (net.original ?? 0) > 0) net.currency!: net.original!,
    };
    if (!nets.entries.any((n) => amounts.contains(refundAmountKey(account, n.key, n.value)))) continue;
    purchases.add(MatchPurchase(
      key: isWholeComposite(t) ? "c:" + t.compositeFk! : "t:" + t.transactionPk,
      compositePk: t.compositeFk,
      date: t.dateCreated,
      walletPk: t.walletFk,
      names: [
        for (String? name in [t.name, whole?.name])
          if ((name ?? "").trim() != "") name!,
      ],
      nets: nets,
      originalCurrency: net.original == null ? null : net.currency,
      partly: linked.containsKey(t.transactionPk),
    ));
  }
  return purchases;
}
