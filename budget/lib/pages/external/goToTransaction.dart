import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalTransactionsPage.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/reviewActions.dart';
import 'package:budget/pages/transactionFilters.dart';
import 'package:budget/pages/transactionsSearchPage.dart';
import 'package:budget/struct/compositeTransactions.dart' show itemsOf;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:drift/drift.dart' hide Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// "Go to Transaction" and "Go to Candidate" of the review queue (§5.6): they open the list that holds
// a bank row or a Cashcaval entry, scrolled to it, so the user sees what is around it.

// Opens the transactions of the bank row's external account (EA-22) at the row.
Future<void> goToBankRow(BuildContext context, ExternalTransaction x) async {
  ExternalAccount? account = await database.externalAccountsDao.getAccount(x.externalAccountFk);
  if (account == null || !context.mounted) return;
  await pushRoute(context, ExternalTransactionsPage(account: account, scrollTo: x));
}

// Opens the search page at a Cashcaval entry, with all time and all accounts, because what the other accounts have around
// it helps to recognize it.
Future<void> goToEntry(BuildContext context, ReviewEntry entry) async {
  List<String> pks = entry.ref.transactionPk != null
      ? [entry.ref.transactionPk!]
      : [for (Transaction t in await itemsOf(database, entry.ref.compositePk!)) t.transactionPk];
  if (!context.mounted) return;
  await goToTransactions(context, pks, date: entry.resolved.date, compositePk: entry.ref.compositePk);
}

// Opens the search page at transactions of one day, with all time, and with all accounts or only `walletPk`. The items of
// `compositePk` are one row there.
Future<void> goToTransactions(
  BuildContext context,
  List<String> pks, {
  required DateTime date,
  String? walletPk,
  String? compositePk,
}) async {
  Expression<int> count = database.transactions.transactionPk.count();
  int newer =
      await (database.selectOnly(database.transactions)
            ..addColumns([count])
            ..where(
              // The whole day, so that its total and its transfers are complete.
              database.transactions.dateCreated.isBiggerOrEqualValue(date.justDay()) &
                  (walletPk == null
                      ? const Constant(true)
                      : database.transactions.walletFk.equals(walletPk)),
            ))
          .map((row) => row.read(count) ?? 0)
          .getSingle();
  if (!context.mounted) return;
  await pushRoute(
    context,
    TransactionsSearchPage(
      initialFilters: SearchFilters(walletPks: [?walletPk]),
      scrollTo: SearchPageTarget(
        date: date,
        transactionPks: pks,
        newerRows: newer,
        compositePk: compositePk,
      ),
    ),
  );
}

// Returns the entry with the latest date, or null without entries. The last one wins a tie.
ReviewEntry? newestEntry(List<ReviewEntry> entries) {
  ReviewEntry? newest;
  for (ReviewEntry e in entries) {
    if (newest == null || !e.resolved.date.isBefore(newest.resolved.date)) newest = e;
  }
  return newest;
}

// The "Go to" options of a review sheet.

enum ReviewGoTo { bankRow, entry }

ReviewOption goToBankRowOption(VoidCallback onTap) => ReviewOption(
  key: const ValueKey("review-go-to-transaction"),
  icon: externalIcon(Icons.receipt_long_outlined, Icons.receipt_long_rounded),
  title: "review-go-to-transaction".tr(),
  description: "review-go-to-transaction-description".tr(),
  onTap: onTap,
);

// `linked` names an entry the bank row is linked to already; `bankRow` says that the candidate is a
// row of another external account.
ReviewOption goToEntryOption(
  VoidCallback onTap, {
  bool linked = false,
  bool bankRow = false,
}) => ReviewOption(
  key: const ValueKey("review-go-to-candidate"),
  icon: externalIcon(Icons.manage_search_outlined, Icons.manage_search_rounded),
  title: (linked ? "review-go-to-linked" : "review-go-to-candidate").tr(),
  description: (bankRow
          ? "review-go-to-transaction-description"
          : "review-go-to-candidate-description")
      .tr(),
  onTap: onTap,
);
