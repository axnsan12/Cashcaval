import 'package:budget/database/placeholderTransaction.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/activityPage.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// An item that loses its receipt becomes a plain transaction in full: it opens, and its page finds no
// change in it. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final DateTime march3 = DateTime(2026, 3, 3, 18, 20);

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
  });

  setUp(() => loadTestSettings({"selectedWalletPk": "card"}));

  CompositeItemDraft item(String name, double amount, String category, {double? quantity}) =>
      CompositeItemDraft(
        name: name,
        amount: amount,
        kind: amount > 0 ? CompositeItemKind.income : CompositeItemKind.expense,
        categoryPk: category,
        quantity: quantity,
        unitPrice: quantity == null ? null : amount.abs() / quantity,
      );

  Future<String> receipt(FinanceDatabase db, String name, List<CompositeItemDraft> items) async =>
      (await saveComposite(
          db, CompositeDraft(name: name, walletPk: "card", date: march3, items: items)))!;

  testWidgets('an item restored after its receipt was deleted is a plain transaction',
      (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    late Transaction milk;
    late DeleteLog log;
    await dbRun(tester, () async {
      String pk = await receipt(
          db, "Market", [item("Milk", -10, "food", quantity: 2), item("Bread", -5, "food")]);
      milk = (await itemsOf(db, pk)).first;
      await deleteComposite(db, pk);
      log = (await db.getAllDeleteLogs()).firstWhere((l) => l.entryPk == milk.transactionPk);
    });
    phoneScreen(tester);
    await pumpAndOpen(tester, (context) async => restoreTransaction(context, log, milk));
    await tester.tap(find.text("Restore"));
    await settle(tester);
    await dismissSnackbars(tester);
    await dbRun(tester, () async {
      Transaction? restored = await db.tryGetTransactionFromPk(milk.transactionPk);
      expect(restored?.name, "Milk");
      expect([restored!.compositeFk, restored.compositeOrder, restored.quantity, restored.unitPrice],
          [null, null, null, null]);
    });
  });

  testWidgets('an item restored while its receipt is there goes back into it', (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await dbRun(tester, () async {
      String pk = await receipt(db, "Market",
          [for (String name in ["Milk", "Bread", "Soap"]) item(name, -5, "food", quantity: 2)]);
      Transaction milk = (await itemsOf(db, pk)).first;
      await deleteItems(db, [milk.transactionPk]);
      Transaction restored = await transactionToRestore(db, milk);
      expect([restored.transactionPk, restored.compositeFk, restored.quantity],
          [milk.transactionPk, pk, 2]);
      restored =
          await transactionToRestore(db, milk.copyWith(transactionPk: unsavedTransactionPk));
      expect(restored.transactionPk, isNot(unsavedTransactionPk));
    });
  });

  testWidgets('the next start releases items without a receipt and leftover quantities',
      (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await dbRun(tester, () async {
      Future<void> row(String pk, String? composite) =>
          db.into(db.transactions).insert(TransactionsCompanion.insert(
                transactionPk: Value(pk),
                name: pk,
                amount: -10,
                note: "",
                categoryFk: "food",
                dateTimeModified: Value(march3),
                compositeFk: Value(composite),
                compositeOrder: Value(composite == null ? null : 0),
                quantity: Value(2),
                unitPrice: Value(5),
              ));
      String pk = await receipt(db, "Market",
          [item("Milk", -10, "food", quantity: 2), item("Bread", -5, "food")]);
      await row("restored", "gone");
      await row("dissolved", null);
      await db.releaseLeftoverItems();
      Transaction restored = (await db.tryGetTransactionFromPk("restored"))!;
      expect([restored.compositeFk, restored.compositeOrder, restored.quantity, restored.unitPrice],
          [null, null, null, null]);
      Transaction dissolved = (await db.tryGetTransactionFromPk("dissolved"))!;
      expect([dissolved.quantity, dissolved.unitPrice, dissolved.dateTimeModified],
          [null, null, march3]);
      expect((await itemsOf(db, pk)).map((t) => t.quantity), [2, null]);
    });
  });

  testWidgets('leaving the transaction that a receipt dissolved into asks nothing',
      (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    late Transaction left;
    await dbRun(tester, () async {
      String pk = await receipt(
          db, "Market", [item("Milk", -10, "food", quantity: 2), item("Bread", -5, "food")]);
      List<Transaction> items = await itemsOf(db, pk);
      await deleteItems(db, [items.last.transactionPk]);
      left = (await db.tryGetTransactionFromPk(items.first.transactionPk))!;
    });
    expect(left.compositeFk, isNull);
    phoneScreen(tester, height: 2600);
    await pumpAndOpen(
        tester,
        (context) => pushRoute(
            context,
            AddTransactionPage(
                transaction: left, routesToPopAfterDelete: RoutesToPopAfterDelete.One)));
    await tester.runAsync(() => tester.binding.handlePopRoute());
    await settle(tester);
    expect(find.text("Discard Changes?"), findsNothing);
    expect(find.byType(AddTransactionPage), findsNothing);
  });
}
