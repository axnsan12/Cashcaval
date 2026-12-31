import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionItems.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/transactionLinksSection.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// Asks before it deletes a saved transaction with its items, and about the ones that are linked to it. The question names
// the other side of each transfer among the items, which goes too.
Future<void> deleteItemizedPopup(
  BuildContext context,
  Transaction whole, {
  required List<Transaction> linked,
  required RoutesToPopAfterDelete routesToPopAfterDelete,
}) async {
  CompositeDraft? draft = await loadCompositeDraft(database, whole.compositeFk!);
  if (draft == null || !context.mounted) return;
  AllWallets wallets = Provider.of<AllWallets>(context, listen: false);
  // As many items as the page shows.
  int count = TransactionItems.opened(draft.copy()).shownItems.length;
  String title = switch (count) {
    0 => "delete-transaction-question".tr(),
    1 => "delete-composite-question-one".tr(),
    _ => "delete-composite-question".tr(args: [count.toString()]),
  };
  List<String> legs = [
    for (CompositeItemDraft t in draft.items)
      if (t.isTransfer && t.transferWalletPk != null)
        "and-amount-in-account".tr(args: [
          convertToMoney(wallets, t.savedLegAmount ?? -t.amount,
              currencyKey: wallets.indexedByPk[t.transferWalletPk]?.currency,
              decimals: wallets.indexedByPk[t.transferWalletPk]?.decimals),
          wallets.indexedByPk[t.transferWalletPk]?.name ?? "",
        ])
  ];
  String? alsoGone = legs.isEmpty ? null : legs.join("\n");
  bool delete = false;
  bool withLinked = false;
  if (linked.isNotEmpty) {
    TargetDeleteChoice? choice = await openTargetDeletePopup(
      context,
      linked: linked,
      title: title,
      subtitle: alsoGone,
      walletPk: draft.walletPk,
    );
    delete = choice != null;
    withLinked = choice == TargetDeleteChoice.all;
  } else {
    await openPopup(
      context,
      title: title,
      description: alsoGone,
      icon: appStateSettings["outlinedIcons"]
          ? Icons.delete_outlined
          : Icons.delete_rounded,
      onSubmitLabel: "delete".tr(),
      onSubmit: () {
        delete = true;
        popRoute(context);
      },
      onCancelLabel: "cancel".tr(),
      onCancel: () => popRoute(context),
    );
  }
  if (!delete) return;
  await database.transaction(() async {
    await deleteComposite(database, draft.compositePk!);
    if (withLinked) await deleteLinked(database, linked);
  });
  if (!context.mounted) return;
  if (routesToPopAfterDelete == RoutesToPopAfterDelete.All) {
    popAllRoutes(context);
  } else {
    popPage(context);
  }
}
