import 'package:budget/database/tables.dart';
import 'package:budget/struct/external/links.dart' show entryKey;
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:drift/drift.dart';

// What a bank can charge for a payment in one row: some take the fee together with the payment, or book what comes back
// at once (docs/features/external-accounts.md §5.6). A row then fits what the entry comes to with those, as well as the
// entry alone.

// Returns, by entry key, the signed sum of the fees and the money that came back which are linked to the paid entries of
// an account, on the same day and in the same account. For a purchase that several accounts paid, those of each account
// belong to the part that it paid. `linked` holds the keys of entries with bank rows of their own,
// whose amounts the bank lists apart.
Future<Map<String, double>> linkedSums(FinanceDatabase db, String walletPk, {Set<String> linked = const {}}) async {
  Map<String, double> sums = {};
  (await linkedParts(db, walletPk)).forEach((main, parts) {
    for ((String, double) part in parts) {
      if (!linked.contains(part.$1)) sums[main] = (sums[main] ?? 0) + part.$2;
    }
  });
  return sums;
}

// Returns what linkedSums adds up: each fee and each amount that came back, with the key of its own entry.
Future<Map<String, List<(String, double)>>> linkedParts(FinanceDatabase db, String walletPk) async {
  String day(String table) => "date($table.date_created, 'unixepoch', 'localtime')";
  String onDayOf(String main) =>
      "t.wallet_fk = ? AND t.paid = 1 AND $main.wallet_fk = t.wallet_fk AND $main.paid = 1 AND ${day(main)} = ${day("t")}";
  Map<String, List<(String, double)>> parts = {};
  for (QueryRow row in await db.customSelect(
    "SELECT t.transaction_pk AS pk, t.composite_fk AS composite, t.amount AS amount, "
    "g.transaction_pk AS main, g.composite_fk AS main_composite "
    "FROM transactions t JOIN transactions g ON g.transaction_pk = t.linked_transaction_fk "
    "WHERE t.linked_transaction_fk IS NOT NULL AND ${onDayOf("g")} "
    "UNION ALL "
    "SELECT t.transaction_pk, t.composite_fk, t.amount, NULL, t.linked_composite_fk "
    "FROM transactions t WHERE t.linked_composite_fk IS NOT NULL AND EXISTS "
    "(SELECT 1 FROM transactions i WHERE i.composite_fk = t.linked_composite_fk AND ${onDayOf("i")}) "
    // The purchase is in another account, and this one paid a part of it.
    "UNION ALL "
    "SELECT t.transaction_pk, t.composite_fk, t.amount, MIN(l.transaction_pk), NULL "
    "FROM transactions t LEFT JOIN transactions g ON g.transaction_pk = t.linked_transaction_fk "
    "JOIN transactions i ON i.composite_fk = COALESCE(t.linked_composite_fk, g.composite_fk) "
    "JOIN transactions l ON l.transaction_pk = i.paired_transaction_fk "
    "WHERE (t.linked_composite_fk IS NOT NULL OR t.linked_transaction_fk IS NOT NULL) AND ${onDayOf("l")} "
    "GROUP BY t.transaction_pk",
    variables: [Variable(walletPk), Variable(walletPk), Variable(walletPk)],
    readsFrom: {db.transactions},
  ).get()) {
    String keyOf(String composite, String pk) {
      String? compositePk = row.readNullable<String>(composite);
      return entryKey(compositePk != null
          ? CashcavalEntryRef(compositePk: compositePk)
          : CashcavalEntryRef(transactionPk: row.read<String>(pk)));
    }

    String key = keyOf("composite", "pk");
    String main = keyOf("main_composite", "main");
    // The total of a receipt has the fees among its items already.
    if (key != main) parts.putIfAbsent(main, () => []).add((key, row.read<double>("amount")));
  }
  return parts;
}
