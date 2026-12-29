import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/openTransaction.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/widgets/bottomButtonBar.dart';
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart' hide Table;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'external_pages_harness.dart';
import 'scheduled_rows.dart';
import 'widget_harness.dart';

// Opens pages with fees and refunds that wait for the save of their main transaction, and works on them as a user does.

void setUpLinkedEdits() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await loadAppFonts();
  });

  setUp(() => loadTestSettings({
        "selectedWalletPk": "card",
        "notificationsUpcomingTransactions": false,
        "canShowTransactionActionButtonTip": false,
        "canShowBackupReminderPopup": false,
      }));
}

// Opens a page on a screen that is 360 dp wide, over a database that `seed` filled. An older fee and an older cashback
// on a transfer give new ones their categories.
Future<FinanceDatabase> openPage(
  WidgetTester tester,
  Future<void> Function(BuildContext context, FinanceDatabase db) open, {
  Future<void> Function(FinanceDatabase db)? seed,
  double scale = 1,
}) async {
  phoneScreen(tester, width: 360, height: 3200);
  FinanceDatabase db = await openTestDatabase(tester);
  await dbRun(tester, () async {
    for (String c in ["0", "phone", "tv", "fees", "games"]) {
      await db.into(db.categories).insert(CategoriesCompanion.insert(
          categoryPk: Value(c), name: c == "0" ? "Transfer" : c == "fees" ? "Bank fees" : c, order: 1));
    }
    DateTime before = DateTime(2025, 5, 2);
    await addRow(db, "old", -3, repeats: false, date: before, category: "0");
    await addRow(db, "old fee", -1, category: "fees", to: "old", repeats: false, date: before);
    await addRow(db, "old cashback", 1,
        category: "fees", to: "old", type: TransactionLinkType.cashback, repeats: false, date: before);
    await seed?.call(db);
  });
  AllComposites composites = await dbRun(tester, () => loadAllComposites(db));
  await pumpAndOpen(tester, (context) => open(context, db), textScale: scale, composites: composites);
  await settle(tester);
  return db;
}

Future<void> openRow(BuildContext context, FinanceDatabase db, String pk) async =>
    openStoredTransaction(context, await db.getTransactionFromPk(pk));

Future<void> openNew(BuildContext context, FinanceDatabase db) async => pushRoute(
    context,
    AddTransactionPage(
      selectedAmount: -480,
      selectedTitle: "Console",
      selectedCategory: await db.getCategoryInstance("games"),
      startInitialAddTransactionSequence: false,
      routesToPopAfterDelete: RoutesToPopAfterDelete.None,
    ));

Finder key(String key) => find.byKey(ValueKey(key));
Finder button(String label) =>
    find.descendant(of: find.byType(BottomButtonBar), matching: find.text(label));

Future<void> tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await settle(tester);
  await tester.tap(finder);
  await settle(tester);
}

// Types an amount in the number pad, which opens from `from`.
Future<void> enterAmount(WidgetTester tester, Finder from, String amount) async {
  await tap(tester, from);
  for (String digit in amount.split("")) {
    await tester.tap(find.text(digit).last);
    await tester.pump();
  }
  await tester.tap(find.byKey(const Key("addSuccess")).last);
  await settle(tester);
}

// Everything but the older rows.
Future<List<Transaction>> rows(WidgetTester tester, FinanceDatabase db) => dbRun(
    tester,
    () async => [
          for (Transaction t in await (db.select(db.transactions)
                ..orderBy([(t) => OrderingTerm.asc(t.amount)]))
              .get())
            if (!t.name.startsWith("old")) t
        ]);

Future<void> discard(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  await settle(tester);
  await tap(tester, find.text("Discard"));
}

CompositeDraft unsavedBill() => CompositeDraft(
      name: "Phone bill",
      walletPk: "card",
      date: DateTime.now(),
      items: [billItem("Plan", -45, "phone"), billItem("TV", -20, "tv")],
    );
