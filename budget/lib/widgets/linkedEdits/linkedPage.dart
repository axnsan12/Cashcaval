import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/labels.dart' show UnsavedLabels;
import 'package:budget/struct/linkedEdits.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
import 'package:budget/widgets/transactionItems/pageItems.dart' show StartWithItems;
import 'package:flutter/material.dart';

// How the add and edit page works for a fee or money that comes back, when it was opened from the main transaction or
// from the other side of that transfer (docs/features/repeating-receipts-and-fees.md §4.10). It can be linked to `main`
// and its items alone.
class LinkedPage {
  const LinkedPage(this.main, {this.held = true, this.edit});
  final EditedMain main;
  // Whether the page of the main transaction holds what this page returns, a LinkedEdit, until its own save. Only a new
  // one is held. Otherwise this page saves.
  final bool held;
  // What the main transaction's page holds of this transaction so far.
  final LinkedEdit? edit;
}

// Opens the add page for a new transaction linked to `target`, the whole or an item of `main`. Returns what the page
// leaves for the save of the main transaction. A page that isn't `held` saves by itself and returns null. `part` is what
// an account paid of the purchase `target`: the new transaction is then in that account, and a refund starts with what it
// paid. `payer` is the account to start in when the page edits a purchase that its own account paid nothing of.
Future<LinkedEdit?> openNewLinked(
  BuildContext context,
  EditedMain main,
  Transaction target,
  TransactionLinkType type, {
  bool held = true,
  Transaction? part,
  PayerInPlace? payer,
}) async {
  if (!held && part == null) payer = await payerInPlaceOf(database, target);
  Transaction draft = type == TransactionLinkType.fee
      ? await feeDraft(database, target)
      : await refundDraft(database, target,
          amount: part?.amount,
          walletPk: part?.walletFk,
          payer: payer,
          type: type,
          linked: held ? main.linkedTo(target) : null,
          items: held && target.transactionPk == main.whole.transactionPk ? main.items : null);
  draft = draft.copyWith(walletFk: part?.walletFk ?? payer?.walletPk);
  if (!context.mounted) return null;
  dynamic result = await pushRoute(
    context,
    AddTransactionPage(
      templateTransaction: draft,
      linkTarget: target,
      linkType: type,
      linkedPage: LinkedPage(main, held: held),
      routesToPopAfterDelete: RoutesToPopAfterDelete.None,
    ),
  );
  return result is LinkedEdit ? result : null;
}

// Opens the add page for money that comes back for several items of `main`, with a linked item for each.
Future<LinkedEdit?> openNewItemizedRefund(
  BuildContext context,
  EditedMain main,
  List<Transaction> items,
) async {
  CompositeDraft draft =
      await refundItemsDraft(database, items, name: main.whole.name, linked: main.linked);
  if (!context.mounted) return null;
  dynamic result = await pushRoute(
    context,
    AddTransactionPage(
      startWithItems: StartWithItems(draft: draft),
      linkedPage: LinkedPage(main),
      routesToPopAfterDelete: RoutesToPopAfterDelete.None,
    ),
  );
  return result is LinkedEdit ? result : null;
}

// Opens the page of a new linked transaction again, which the page of `main` holds as `edit`. Returns what the page leaves,
// or null when nothing changes.
Future<LinkedEdit?> openHeldLinked(BuildContext context, EditedMain main, LinkedEdit edit) async {
  CompositeDraft? draft = edit.items?.copy();
  // Leaving the page discards what it does to the labels that were made on it before.
  if (draft != null) draft.unsavedLabels = UnsavedLabels.from(draft.unsavedLabels);
  dynamic result = await pushRoute(
    context,
    AddTransactionPage(
      transaction: edit.row,
      startWithItems: draft == null ? null : StartWithItems(draft: draft),
      linkedPage: LinkedPage(main, edit: edit),
      routesToPopAfterDelete: RoutesToPopAfterDelete.One,
    ),
  );
  return result is LinkedEdit ? result : null;
}

// Opens the page of a stored linked transaction from its main one. It saves by itself. `row` is the row that was tapped.
// When that is an item, its sheet opens too.
Future<void> openSavedLinked(BuildContext context, Transaction row) async {
  Transaction? shown = await storedTransaction(database, linkedKeyOf(row));
  CompositeDraft? draft = row.compositeFk == null ? null : await loadCompositeDraft(database, row.compositeFk!);
  // The link is to the main transaction as it is stored, whatever its page has changed so far.
  Transaction? target = await mainTransaction(database, mainKeyOf(row));
  EditedMain? main = target == null ? null : await EditedMain.stored(database, target);
  // Another device can have deleted it.
  if (shown == null || !context.mounted) return;
  await pushRoute(
    context,
    AddTransactionPage(
      transaction: shown,
      startWithItems: draft == null
          ? null
          : StartWithItems(draft: draft, openItemPk: isWholeComposite(row) ? null : row.transactionPk),
      linkedPage: main == null ? null : LinkedPage(main, held: false),
      routesToPopAfterDelete: RoutesToPopAfterDelete.One,
    ),
  );
}
