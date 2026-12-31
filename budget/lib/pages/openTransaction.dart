import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/external/cleanSlateSheet.dart' show openSlateOfCorrection;
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/receiptPhotos.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
import 'package:budget/widgets/transactionItems/pageItems.dart' show StartWithItems;
import 'package:flutter/material.dart';

// Opens the edit page of a saved transaction with items, with the sheet of item `itemPk` open when it is given. Without a
// context the page opens on the app's navigator. Returns what the page returns.
Future<Object?> openCompositeEditor(BuildContext? context, String compositePk,
    {String? itemPk, String? openedFrom}) async {
  CompositeDraft? draft = await loadCompositeDraft(database, compositePk);
  Transaction? whole = await storedTransaction(database, wholeCompositeKey(compositePk));
  if (draft == null || whole == null || context != null && !context.mounted) return null;
  return await pushRoute(
    context,
    AddTransactionPage(
      transaction: whole,
      startWithItems: StartWithItems(draft: draft, openItemPk: itemPk),
      openedFrom: openedFrom,
      routesToPopAfterDelete: RoutesToPopAfterDelete.One,
    ),
  );
}

// Opens the page of a stored transaction: for an item of a composite, and for the other side of a transfer
// item, the edit page of the whole transaction with the item's sheet. `openedFrom` is the key of the transaction whose
// page opens it and stays under it. Without a context the page opens on the app's navigator. Returns what the page
// returns: `true` when the user went back to `openedFrom` from the card that lists it.
Future<Object?> openStoredTransaction(BuildContext? context, Transaction t, {String? openedFrom}) async {
  // The balance correction of a clean slate belongs to it: the clean slate says what it is.
  if (context != null &&
      (await openSlateOfCorrection(context, t.transactionPk) || !context.mounted)) return null;
  if (isWholeComposite(t)) return openCompositeEditor(context, t.compositeFk!, openedFrom: openedFrom);
  Transaction? item = t.compositeFk != null
      ? t
      : t.categoryFk == balanceCorrectionCategoryPk
          ? await itemOfLeg(database, t.transactionPk)
          : null;
  if (context != null && !context.mounted) return null;
  if (item != null) {
    return openCompositeEditor(context, item.compositeFk!,
        itemPk: item.transactionPk, openedFrom: openedFrom);
  }
  return await pushRoute(
    context,
    AddTransactionPage(
      transaction: t,
      openedFrom: openedFrom,
      routesToPopAfterDelete: RoutesToPopAfterDelete.One,
    ),
  );
}

// Opens the edit page of a transaction with the box of the items, to split it. Nothing is saved until the user saves.
// Without a context the page opens on the app's navigator. With `scan`, the page starts a receipt scan as it opens, from
// `scanPhotos` when they are given.
Future<void> openSplitEditor(BuildContext? context, Transaction transaction,
    {bool scan = false, ReceiptPhotoSet? scanPhotos}) async {
  if (!canSplit(transaction)) return;
  await pushRoute(
    context,
    AddTransactionPage(
      transaction: transaction,
      startWithItems: StartWithItems(scan: scan, photos: scanPhotos),
      routesToPopAfterDelete: RoutesToPopAfterDelete.One,
    ),
  );
}
