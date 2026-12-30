import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/compositeCurrency.dart' show currencyOfItems;
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/linkedFollow.dart' show isDue;
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:drift/drift.dart';

// What the pages of scheduled transactions list as one entry: a transaction, or an itemized one with the items that
// the list has and the rows that its transfer items name.
class ScheduledEntry {
  ScheduledEntry(this.compositePk);
  // Null for a plain transaction.
  final String? compositePk;
  final List<Transaction> rows = [];
  final List<Transaction> legs = [];

  Transaction get first => rows.first;

  // The rows as one transaction with their sum, for a heading that shows one amount.
  Transaction get summed {
    if (compositePk == null) return first;
    Transaction sum =
        withoutTransactionCurrency(first, amount: sumOf(rows.map((t) => t.amount)));
    TransactionCurrency? currency =
        rows.every((t) => t.originalAmount != null) ? currencyOfItems(rows) : null;
    return currency == null ? sum : withTransactionCurrency(sum, currency);
  }
}

// Gathers the rows of a list into entries, each at the place of its first row. A row that a transfer item names belongs
// to the entry of its composite when the list has that.
List<ScheduledEntry> scheduledEntries(List<Transaction> rows, AllComposites composites) {
  Set<String> listed = {for (Transaction t in rows) ?t.compositeFk};
  Map<String, ScheduledEntry> entries = {};
  for (Transaction t in rows) {
    String? ofLeg = t.compositeFk == null
        ? composites.itemByLegPk[t.transactionPk]?.compositeFk
        : null;
    if (!listed.contains(ofLeg)) ofLeg = null;
    String? compositePk = t.compositeFk ?? ofLeg;
    ScheduledEntry entry = entries.putIfAbsent(
        compositePk ?? t.transactionPk, () => ScheduledEntry(compositePk));
    (ofLeg == null ? entry.rows : entry.legs).add(t);
  }
  for (ScheduledEntry entry in entries.values) {
    entry.rows.sort((a, b) => (a.compositeOrder ?? 0).compareTo(b.compositeOrder ?? 0));
  }
  return entries.values.toList();
}

// The rows that the transfer items among `rows` name. An item has the day and the state of its composite, so a list of
// scheduled transactions holds all items of each composite that it has. Every change to a transaction asks for the
// reminders, and reading all composites each time would take long.
AllComposites _legsNamedIn(List<Transaction> rows) => AllComposites(
      byPk: const {},
      totals: const {},
      itemCounts: const {},
      categoryByComposite: const {},
      itemByLegPk: {
        for (Transaction t in rows)
          if (t.compositeFk != null && t.categoryFk == balanceCorrectionCategoryPk && t.pairedTransactionFk != null)
            t.pairedTransactionFk!: t,
      },
    );

// The transactions among `rows` that get a reminder of their own. An itemized one gets one reminder, with its name.
// A row that a transfer item names gets none, and neither does a linked transaction that is due on the day of its main
// one, which reminds of both.
Future<List<Transaction>> transactionsToRemind(FinanceDatabase db, List<Transaction> rows) async {
  List<Transaction> result = [];
  List<Transaction> firsts = [
    for (ScheduledEntry entry in scheduledEntries(rows, _legsNamedIn(rows))) entry.first
  ];
  Map<String, Transaction> mains = await mainTransactions(db, [
    for (Transaction t in firsts) ...[
      ?mainKeyOf(t),
      if (t.compositeFk != null) wholeCompositeKey(t.compositeFk!),
    ]
  ]);
  for (Transaction t in firsts) {
    Transaction? main = mains[mainKeyOf(t)];
    if (main != null && isDue(main) && main.dateCreated.justDay() == t.dateCreated.justDay()) continue;
    result.add(t.compositeFk == null ? t : mains[wholeCompositeKey(t.compositeFk!)] ?? t);
  }
  return result;
}

// Turns the reminder of a transaction on or off. For an itemized one, it sets every item.
Future<void> setReminder(FinanceDatabase db, Transaction t, bool enabled) async {
  await (db.update(db.transactions)
        ..where((row) => isWholeComposite(t)
            ? row.compositeFk.equals(t.compositeFk!)
            : row.transactionPk.equals(t.transactionPk)))
      .write(TransactionsCompanion(
          upcomingTransactionNotification: Value(enabled),
          dateTimeModified: Value(DateTime.now())));
}
