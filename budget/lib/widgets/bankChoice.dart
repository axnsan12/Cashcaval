import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/externalTransactionsPage.dart' show externalTransactionName;
import 'package:budget/pages/external/externalWidgets.dart' show externalIcon;
import 'package:budget/pages/external/reviewActions.dart' show reviewLinkRows, reviewSnackbar, runReviewAction;
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef, entryRefOf;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/bankChoice.dart';
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/links.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Runs once the save is done: finishes the links that `linkBankChoice` wrote, or pays a transaction that waits to be paid
// with the bank's amount and day. Says so when a bank transaction was taken by something else in the meantime, or when
// something fails here: the transaction itself is saved.
Future<void> settleBankChoice(BankChoice choice, Transaction saved, List<String> linked) =>
    runReviewAction(() => _settle(choice, saved, linked));

Future<void> _settle(BankChoice choice, Transaction saved, List<String> linked) async {
  if (!choice.fits(saved)) return;
  CashcavalEntryRef ref = entryRefOf(saved);
  if (isPendingEntry(saved)) {
    linked = await stillAsChosen(database, choice.linkedTo);
    if (linked.isNotEmpty) await reviewLinkRows(linked, ref, name: saved.name, asPayment: true);
  } else {
    await settleChosen(database, linked, choice.linkedTo, ref);
  }
  List<String> taken = [
    for (ExternalTransaction x in choice.rows)
      if (!linked.contains(x.externalTransactionPk)) externalTransactionName(x),
  ];
  if (taken.isEmpty) return;
  reviewSnackbar(
    "review-not-linked".tr(),
    description: "external-chosen-taken".tr(args: [taken.join(", ")]),
    icon: externalIcon(Icons.link_off_outlined, Icons.link_off_rounded),
  );
}
