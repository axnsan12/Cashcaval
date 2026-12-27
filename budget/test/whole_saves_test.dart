import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/struct/balanceTransfer.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/widgets/bottomButtonBar.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/navigationFramework.dart' show navigatorKey;
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
import 'package:budget/widgets/watchAllWallets.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart' hide Table;
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/scheduled_rows.dart';
import 'helpers/widget_harness.dart';

// Fails the write of one transaction, as if the app had been closed there.
class _StopsAtWrite extends QueryInterceptor {
  int? stopAt;
  int writes = 0;

  @override
  Future<int> runInsert(QueryExecutor executor, String statement, List<Object?> args) {
    if (statement.contains('INTO "transactions"') && writes++ == stopAt) {
      throw StateError("the app was closed");
    }
    return executor.runInsert(statement, args);
  }
}

// A save writes all of its rows or none, and the pages behind it hear about it once. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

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

  Future<void> addCategories(FinanceDatabase db) async {
    for (String c in ["0", "fees"]) {
      await db
          .into(db.categories)
          .insert(CategoriesCompanion.insert(categoryPk: Value(c), name: c, order: 1));
    }
  }

  testWidgets("a transfer that is cut off leaves none of its sides and fees", (tester) async {
    _StopsAtWrite writes = _StopsAtWrite();
    FinanceDatabase db = await openTestDatabase(tester, interceptor: writes);
    Future<void> save() => saveBalanceTransfer(
          legs: const BalanceTransferLegs(sourceAmount: -66, destinationAmount: 66),
          source: testWallets.first,
          destination: testWallets.last,
          dateTime: DateTime(2026, 12, 27, 9),
          note: "",
          sourceTitle: "Out",
          destinationTitle: "In",
          sourceFees: const [TransferFee(amount: 0.5, categoryPk: "fees")],
          destinationFees: const [TransferFee(amount: 1, categoryPk: "fees")],
        );
    await dbRun(tester, () async {
      await addCategories(db);
      for (int stopAt = 0; stopAt < 4; stopAt++) {
        writes
          ..writes = 0
          ..stopAt = stopAt;
        await expectLater(save(), throwsStateError);
        expect(await db.select(db.transactions).get(), isEmpty, reason: "stopped at row $stopAt");
      }
      writes.stopAt = null;
      await save();
      expect(await db.select(db.transactions).get(), hasLength(4));
    });
  });

  testWidgets("a new transaction and its title reach the pages behind it in one update", (tester) async {
    phoneScreen(tester, width: 360, height: 3200);
    FinanceDatabase db = await openTestDatabase(tester);
    Transaction lunch = await dbRun(tester, () async {
      await addCategories(db);
      return addRow(db, "Lunch", -12, category: "food", repeats: false);
    });
    await pumpAndOpen(
      tester,
      (context) async => pushRoute(
        context,
        AddTransactionPage(templateTransaction: lunch, routesToPopAfterDelete: RoutesToPopAfterDelete.None),
      ),
    );
    await settle(tester);
    List<Set<TableUpdate>> updates = [];
    StreamSubscription<Set<TableUpdate>> heard = db
        .tableUpdates(TableUpdateQuery.onAllTables([db.transactions, db.associatedTitles, db.categories]))
        .listen(updates.add);
    await tester.tap(find.descendant(of: find.byType(BottomButtonBar), matching: find.text("Add Transaction")));
    await settle(tester, rounds: 12);
    expect(find.byType(AddTransactionPage), findsNothing);
    await dbRun(tester, () async {
      expect([for (Transaction t in await db.select(db.transactions).get()) t.name], ["Lunch", "Lunch"]);
      expect((await db.select(db.associatedTitles).getSingle()).title, "Lunch");
      await heard.cancel();
    });
    expect(updates, hasLength(1));
    await dismissSnackbars(tester);
  });

  testWidgets("an amount that can't be saved leaves no title behind", (tester) async {
    phoneScreen(tester, width: 360, height: 3200);
    FinanceDatabase db = await openTestDatabase(tester);
    await dbRun(tester, () => addCategories(db));
    await pumpAndOpen(
      tester,
      (context) async => pushRoute(
        context,
        AddTransactionPage(
          templateTransaction: Transaction(
            transactionPk: "-1",
            name: "Endless lunch",
            amount: double.nan,
            note: "",
            categoryFk: "food",
            walletFk: "card",
            dateCreated: DateTime(2026, 12, 27),
            income: false,
            paid: true,
            skipPaid: false,
          ),
          routesToPopAfterDelete: RoutesToPopAfterDelete.None,
        ),
      ),
    );
    await settle(tester);
    await tester.tap(find.descendant(of: find.byType(BottomButtonBar), matching: find.text("Add Transaction")));
    await settle(tester, rounds: 12);
    await dbRun(tester, () async {
      expect(await db.select(db.transactions).get(), isEmpty);
      expect(await db.select(db.associatedTitles).get(), isEmpty);
    });
    await dismissSnackbars(tester);
  });

  testWidgets("a transaction opens with its category in the first frame", (tester) async {
    phoneScreen(tester, width: 360, height: 1200);
    FinanceDatabase db = await openTestDatabase(tester);
    late TransactionCategory food;
    Transaction row = await dbRun(tester, () async {
      food = await db.getCategoryInstance("food");
      return addRow(db, "lunch", -12, category: "food", repeats: false);
    });
    await pumpExternalApp(tester, const Scaffold());
    unawaited(navigatorKey.currentState!.push(MaterialPageRoute(
      builder: (context) => Provider<AllCategories>.value(
        value: AllCategories({"food": food}),
        child: AddTransactionPage(transaction: row, routesToPopAfterDelete: RoutesToPopAfterDelete.One),
      ),
    )));
    await tester.pump();
    expect(tester.widgetList<CategoryIcon>(find.byType(CategoryIcon, skipOffstage: false)).map((icon) => icon.category?.categoryPk),
        contains("food"));
    await settle(tester);
  });
}
