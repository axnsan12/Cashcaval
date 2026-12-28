import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionItems.dart';
import 'package:budget/widgets/compositeItemSheet.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// These take the context of the page. The box of the items can scroll out of view behind a sheet, and the change would
// then be lost.

// Opens the sheet of the item at `index`, or of a new item when that is null, and takes over what the user changed.
// Returns whether an item changed.
Future<bool> editTransactionItem(
    BuildContext context, TransactionItems items, int? index) async {
  CompositeDraft draft = items.draft;
  CompositeItemDraft item =
      index == null ? await items.newItem(database) : draft.items[index];
  if (!context.mounted) return false;
  CompositeItemSheetResult? result = await openCompositeItemSheet(
    context,
    item: item,
    draft: draft,
    isNew: index == null,
    canDelete: index == null || index != draft.notItemizedIndex,
  );
  if (!context.mounted) return false;
  if (result == null) {
    // The closed sheet may have made a label that no item has.
    draft.unsavedLabels.dropUnheld();
    return false;
  }
  if (result.deleted) {
    items.removeAt(index!);
    return true;
  }
  if (index == null) {
    items.add(result.item!);
  } else {
    items.replace(index, result.item!);
  }
  if (items.rest case CompositeItemDraft rest) {
    AllWallets wallets = Provider.of<AllWallets>(context, listen: false);
    openSnackbar(SnackbarMessage(
      title: "rest-amount".tr(args: [
        convertToMoney(wallets, rest.amount,
            currencyKey: draft.currencyIn(wallets.indexedByPk[draft.walletPk]))
      ]),
      icon: appStateSettings["outlinedIcons"]
          ? Icons.receipt_long_outlined
          : Icons.receipt_long_rounded,
    ));
  }
  return true;
}

// Asks for the category of an amount that isn't itemized, which has `current` now. Returns null when the user picks none.
Future<MainAndSubcategory?> pickRestCategory(BuildContext context,
    {required bool income, TransactionCategory? current}) async {
  MainAndSubcategory selected = await selectCategorySequence(
    context,
    selectedCategory: current,
    setSelectedCategory: (_) {},
    selectedSubCategory: null,
    setSelectedSubCategory: (_) {},
    skipIfSet: false,
    selectedIncomeInitial: income,
    hideCategoryFks: const [balanceCorrectionCategoryPk],
  );
  return context.mounted && selected.main != null ? selected : null;
}

// Asks whether the items of a scanned receipt may take the place of the `count` items that are there.
Future<bool> confirmReplaceItems(BuildContext context, int count) async {
  bool replace = false;
  await openPopup(
    context,
    icon: appStateSettings["outlinedIcons"]
        ? Icons.document_scanner_outlined
        : Icons.document_scanner_rounded,
    title: count == 1
        ? "replace-item-question".tr()
        : "replace-items-question".tr(args: [count.toString()]),
    description: "replace-items-description".tr(),
    onSubmitLabel: "replace".tr(),
    onSubmit: () {
      replace = true;
      popRoute(context);
    },
    onCancelLabel: "cancel".tr(),
    onCancel: () => popRoute(context),
  );
  return replace;
}
