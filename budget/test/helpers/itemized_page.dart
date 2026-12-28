import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
import 'package:budget/widgets/transactionItems/itemsBox.dart';
import 'package:budget/widgets/transactionItems/pageItems.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Opens the page on the items of `draft`, saved or not, with the sheet of `openItemPk` when it is given. The page edits
/// `draft` itself, so a test can look at it afterwards.
Future<void> openDraft(BuildContext context, CompositeDraft draft, {String? openItemPk}) async {
  Transaction? whole = draft.compositePk == null
      ? null
      : await mainTransaction(database, wholeCompositeKey(draft.compositePk!));
  if (!context.mounted) return;
  await pushRoute(
    context,
    AddTransactionPage(
      transaction: whole,
      startWithItems: StartWithItems(draft: draft, openItemPk: openItemPk),
      routesToPopAfterDelete:
          whole == null ? RoutesToPopAfterDelete.None : RoutesToPopAfterDelete.One,
    ),
  );
}

/// The items on the page that is open.
CompositeDraft draftOnPage(WidgetTester tester) =>
    tester.widget<TransactionItemsBox>(find.byType(TransactionItemsBox)).items.draft;

final Finder saveButton = find.byKey(const ValueKey("save-transaction"));

/// The category's icon in the header of the page.
final Finder headerCategory =
    find.byWidgetPredicate((w) => w is CategoryIcon && w.size == 60 && w.noBackground);

/// The category that the header of the page shows.
String? headerCategoryPk(WidgetTester tester) =>
    tester.widget<CategoryIcon>(headerCategory).category?.categoryPk;
