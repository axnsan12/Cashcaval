import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/balanceTransfer.dart' show roundToDecimals;
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/currencyFunctions.dart' show amountRatioFromToCurrency;
import 'package:budget/struct/repeatDay.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/struct/upcomingTransactionsFunctions.dart' show updatePredictableKey;
import 'package:drift/drift.dart';

// Linked transactions go along with their main one when they are on its day: they move, are paid and are skipped with
// it. Nothing goes the other way. The rules are the same for every kind of link.

// One row for each linked transaction of the main ones with the given keys that is on `day`: an itemized one counts
// once, by its first item.
Future<List<Transaction>> linkedOnDay(
    FinanceDatabase db, Iterable<String> mainKeys, DateTime day) async {
  Map<CashcavalEntryRef, Transaction> found = {};
  for (String key in mainKeys) {
    for (Transaction t in await linkedRowsOf(db, key)) {
      if (t.dateCreated.justDay() == day.justDay()) found.putIfAbsent(entryRefOf(t), () => t);
    }
  }
  return found.values.toList();
}

// Whether a transaction waits for its payment.
bool isDue(Transaction t) => !t.paid && !t.skipPaid && isScheduledType(t.type);

// The key of the occurrence after the main transaction with the key `mainKey`.
String nextMainKey(String mainKey) {
  String whole = wholeCompositeKey("");
  return mainKey.startsWith(whole)
      ? wholeCompositeKey(updatePredictableKey(mainKey.substring(whole.length)))
      : updatePredictableKey(mainKey);
}

// Links the next occurrences of what is linked to a main transaction to its own next one, when both exist. Runs after
// either of them is added, because each series adds its own.
Future<void> linkNextOccurrences(FinanceDatabase db, String mainKey) async {
  Transaction? next = await mainTransaction(db, nextMainKey(mainKey));
  if (next == null) return;
  for (Transaction t in await linkedRowsOf(db, mainKey, ofItems: false)) {
    Transaction? row = await db.tryGetTransactionFromPk(updatePredictableKey(t.transactionPk));
    if (row == null || isLinked(row) || t.linkType == null) continue;
    if (!linkFits(next, income: row.income, type: t.linkType!)) continue;
    await db.into(db.transactions).insert(
        withLink(row, next, t.linkType)
            .copyWith(dateTimeModified: Value(DateTime.now()))
            .toCompanion(true),
        mode: InsertMode.insertOrReplace);
  }
}

// The same for each item of a composite whose next occurrence was added, and for the composite as a whole.
Future<void> linkNextOccurrencesOfComposite(FinanceDatabase db, CompositeDraft draft) async {
  await linkNextOccurrences(db, wholeCompositeKey(draft.compositePk!));
  for (CompositeItemDraft item in draft.items) {
    if (item.transactionPk != null) await linkNextOccurrences(db, item.transactionPk!);
  }
}

// What a change of a main transaction means for the linked ones that go along: its new day, its new schedule and its
// new account.
class MainChange {
  const MainChange({required this.before, required this.after, required this.day, required this.schedule, required this.account});

  factory MainChange.between(Transaction before, Transaction after) {
    CompositeSchedule was = CompositeSchedule.of(before), now = CompositeSchedule.of(after);
    return MainChange(
      before: before,
      after: after,
      day: before.dateCreated.justDay() != after.dateCreated.justDay(),
      schedule: was.type != now.type ||
          (now.type != null &&
              now.type != TransactionSpecialType.upcoming &&
              (was.reoccurrence != now.reoccurrence ||
                  was.periodLength != now.periodLength ||
                  repeatDayOf(before) != repeatDayOf(after) ||
                  was.endDate != now.endDate)),
      account: before.walletFk != after.walletFk,
    );
  }

  final Transaction before;
  final Transaction after;
  final bool day;
  final bool schedule;
  final bool account;

  bool get isEmpty => !day && !schedule && !account;

  // Whether the change would change the linked `t`. A new account concerns only the ones in the old account.
  bool concerns(Transaction t) => day || schedule || t.walletFk == before.walletFk;

  // What the amounts of a linked transaction are multiplied by when it follows into an account in another currency.
  // They change as the amount of the main transaction did, which an edit can leave as it is. Without an amount to
  // go by, the current rate counts.
  double _ratio(String from, String to) => before.amount != 0 && after.amount != 0
      ? after.amount.abs() / before.amount.abs()
      : amountRatioFromToCurrency(from, to) ?? 1;

  // Gives `t`, or the itemized transaction it is an item of, the new day, schedule and account. It keeps its time.
  Future<void> applyTo(FinanceDatabase db, Transaction t) async {
    DateTime date = day
        ? after.dateCreated.copyWith(
            hour: t.dateCreated.hour, minute: t.dateCreated.minute, second: t.dateCreated.second)
        : t.dateCreated;
    CompositeDraft? draft =
        t.compositeFk == null ? null : await loadCompositeDraft(db, t.compositeFk!);
    if (t.compositeFk != null && draft == null) return;
    // A transfer item can't go to the account of its composite, so a composite with a transfer to the new account
    // stays in its own.
    bool moves = account &&
        t.walletFk == before.walletFk &&
        (draft == null || draft.items.every((item) => item.transferWalletPk != after.walletFk));
    TransactionWallet? to = await db.getWalletInstanceOrNull(moves ? after.walletFk : t.walletFk);
    TransactionWallet? from = moves ? await db.getWalletInstanceOrNull(before.walletFk) : null;
    bool converts = moves && from != null && to != null && from.currency != to.currency;

    // Returns the row as it reads in the new account. One in another currency goes by its original amount. A fixed rate
    // is per unit of the account's currency, so it goes.
    Transaction inNewAccount(Transaction row) {
      row = row.copyWith(dateCreated: date, walletFk: after.walletFk);
      Transaction? payment = row.originalAmount == null
          ? null
          : movedToAccountCurrency(row,
              accountCurrency: to!.currency ?? "", decimals: to.decimals);
      if (payment != null) return payment;
      double amount = roundToDecimals(
          row.amount * _ratio(from!.currency ?? "", to!.currency ?? ""), to.decimals);
      double? quantity = row.quantity;
      return row.copyWith(
        amount: amount,
        unitPrice: Value(quantity == null || quantity <= 0 ? row.unitPrice : amount.abs() / quantity),
        originalAmount: const Value(null),
        originalCurrency: const Value(null),
        amountSource: const Value(null),
        exchangeRate: const Value(null),
        exchangeRateCurrency: const Value(null),
        exchangeRateOrigin: const Value(null),
      );
    }

    if (draft != null) {
      if (converts) {
        DateTime now = DateTime.now();
        await db.updateBatchTransactionsOnly([
          for (Transaction item in await itemsOf(db, t.compositeFk!))
            inNewAccount(item).copyWith(dateTimeModified: Value(now))
        ]);
        await totalsFollowItems(db, {t.compositeFk!}, modifiedAt: now);
        draft = (await loadCompositeDraft(db, t.compositeFk!))!;
      }
      draft.date = date;
      if (moves) draft.walletPk = after.walletFk;
      toRateOfItsDay(draft, to, copied: false);
      if (schedule) {
        draft
          ..schedule = CompositeSchedule.of(after)
          ..paid = after.paid
          ..skipPaid = after.skipPaid;
      }
      await saveComposite(db, draft, keepEmptyRest: true);
      return;
    }
    Transaction row = converts
        ? inNewAccount(t)
        : atRateOfItsDay(
            t.copyWith(dateCreated: date, walletFk: moves ? after.walletFk : t.walletFk),
            account: to,
            copied: false);
    if (schedule) {
      row = CompositeSchedule.of(after)
          .on(row)
          .copyWith(paid: after.paid, skipPaid: after.skipPaid);
    }
    await db.createOrUpdateTransaction(row, originalTransaction: t);
  }
}

// Emits the other side of the transfer that `transactionPk` is a side of, with its fees, and null for any other
// transaction. Emits again after each change.
Stream<(Transaction, List<Transaction>)?> watchOtherSide(FinanceDatabase db, String transactionPk) => db
    .customSelect(
      "SELECT COUNT(*) AS other_side FROM transactions WHERE transaction_pk = ? AND category_fk = '0'",
      variables: [Variable.withString(transactionPk)],
      readsFrom: {db.transactions},
    )
    .watch()
    .asyncMap((rows) async {
  if (rows.single.read<int>("other_side") == 0) return null;
  Transaction? own = await db.tryGetTransactionFromPk(transactionPk);
  Transaction? other =
      own == null ? null : await db.getCloselyRelatedBalanceCorrectionTransaction(own);
  if (other == null) return null;
  return (other, await linkedRowsOf(db, other.transactionPk));
});
