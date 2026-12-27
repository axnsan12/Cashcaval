import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show popPage, pushRoute;
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/compositeTransactionPage.dart';
import 'package:budget/pages/correctBalancePage.dart';
import 'package:budget/pages/transferBalancePage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/widgets/bottomButtonBar.dart';
import 'package:budget/widgets/compositeItemSheet.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
import 'package:budget/widgets/selectCategory.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart' hide Table;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/scheduled_rows.dart';
import 'helpers/widget_harness.dart';

// The pages that save a transaction: a tap while one saves opens nothing and saves nothing twice, and the page closes
// also when something opened above it. Data is invented.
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

  group("popPage", () {
    Future<BuildContext> openTwo(WidgetTester tester, void Function(Object?) onClosed) async {
      late BuildContext page;
      await tester.pumpWidget(MaterialApp(home: Text("home")));
      NavigatorState navigator = tester.state(find.byType(Navigator));
      unawaited(navigator.push(MaterialPageRoute<dynamic>(builder: (context) => Text("below"))));
      unawaited(navigator
          .push(MaterialPageRoute<dynamic>(builder: (context) {
            page = context;
            return Text("page");
          }))
          .then(onClosed));
      await tester.pumpAndSettle();
      return page;
    }

    testWidgets("closes its page and what opened above it, with the result", (tester) async {
      Object? result;
      BuildContext page = await openTwo(tester, (r) => result = r);
      unawaited(showModalBottomSheet(context: page, builder: (context) => Text("sheet")));
      await tester.pumpAndSettle();
      expect(find.text("sheet"), findsOneWidget);
      popPage(page, "saved");
      await tester.pumpAndSettle();
      expect(find.text("sheet"), findsNothing);
      expect(find.text("page"), findsNothing);
      expect(find.text("below"), findsOneWidget);
      expect(result, "saved");
    });

    testWidgets("leaves the page below alone when its page is closing already", (tester) async {
      BuildContext page = await openTwo(tester, (_) {});
      Navigator.of(page).pop();
      await tester.pump();
      expect(page.mounted, isTrue);
      popPage(page);
      await tester.pumpAndSettle();
      expect(find.text("below"), findsOneWidget);
    });
  });

  Future<FinanceDatabase> openPage(
      WidgetTester tester, Future<void> Function(BuildContext context, FinanceDatabase db) open) async {
    phoneScreen(tester, width: 360, height: 3200);
    FinanceDatabase db = await openTestDatabase(tester);
    await dbRun(tester, () async {
      for (String c in ["0", "phone", "tv", "fees", "games"]) {
        await db.into(db.categories).insert(
            CategoriesCompanion.insert(categoryPk: Value(c), name: c == "0" ? "Transfer" : c, order: 1));
      }
      await addRow(db, "game", -480, repeats: false);
    });
    await pumpAndOpen(tester, (context) => open(context, db));
    await settle(tester);
    return db;
  }

  Finder button(String label) =>
      find.descendant(of: find.byType(BottomButtonBar), matching: find.text(label));

  // Taps the button that saves and then `then`, while another write to the database holds the save up.
  Future<void> saveAndTap(WidgetTester tester, FinanceDatabase db, String save, Finder then) async {
    Offset at = tester.getCenter(then);
    Completer<void> written = Completer();
    Future<void> writing = db.transaction(() async {
      await db.customStatement("UPDATE categories SET name = name");
      await written.future;
    });
    await tester.pump();
    await tester.tap(button(save));
    await tester.pump();
    await tester.tapAt(at);
    await tester.pump();
    written.complete();
    await settle(tester, rounds: 12);
    await writing;
    await dismissSnackbars(tester);
  }

  Future<List<double>> amounts(WidgetTester tester, FinanceDatabase db) => dbRun(tester, () async => [
        for (Transaction t in await (db.select(db.transactions)
              ..where((t) => t.transactionPk.equals("game").not())
              ..orderBy([(t) => OrderingTerm.asc(t.amount)]))
            .get())
          t.amount
      ]);

  for (bool again in [false, true]) {
    String what = again ? "a second tap on the button" : "a tap on another field";

    testWidgets("$what while a new transaction is added", (tester) async {
      FinanceDatabase db = await openPage(tester, (context, db) async {
        pushRoute(
          context,
          AddTransactionPage(
            templateTransaction: await db.getTransactionFromPk("game"),
            routesToPopAfterDelete: RoutesToPopAfterDelete.None,
          ),
        );
      });
      await saveAndTap(tester, db, "Add Transaction", again ? button("Add Transaction") : find.text("games").first);
      expect(find.byType(AddTransactionPage), findsNothing);
      expect(find.byType(SelectCategory), findsNothing);
      expect(await amounts(tester, db), [-480]);
    });

    testWidgets("$what while an itemized transaction is saved", (tester) async {
      late String bill;
      FinanceDatabase db = await openPage(tester, (context, db) async {
        bill = await addBill(db, repeats: false);
        if (context.mounted) openCompositeEditor(context, bill);
      });
      await saveAndTap(tester, db, "Save Changes", again ? button("Save Changes") : find.text("Plan"));
      expect(find.byType(CompositeTransactionPage), findsNothing);
      expect(find.byType(CompositeItemSheet), findsNothing);
      expect(await amounts(tester, db), [-45, -20]);
    });
  }

  for (bool again in [false, true]) {
    testWidgets("${again ? "a second tap on the button" : "a tap on an account"} while a transfer is saved",
        (tester) async {
      FinanceDatabase db = await openPage(
        tester,
        (context, db) async => openTransferBalancePage(context,
            walletFrom: testWallets.first, initialWalletTo: testWallets.last, initialAmount: 1000),
      );
      await saveAndTap(tester, db, "Transfer Amount",
          again ? button("Transfer Amount") : find.textContaining(testWallets.last.name).first);
      expect(find.byType(TransferBalancePage), findsNothing);
      expect(find.byType(PopupFramework), findsNothing);
      expect(await amounts(tester, db), [-1000, 1000]);
    });
  }

  testWidgets("a second tap on the button while a balance is corrected", (tester) async {
    FinanceDatabase db = await openPage(
      tester,
      (context, db) async => pushRoute(context, CorrectBalancePage(wallet: testWallets.first)),
    );
    await tester.tap(find.text("Enter Amount").last);
    await settle(tester);
    await tester.tap(find.text("9").last);
    await tester.pump();
    await tester.tap(find.byKey(const Key("addSuccess")).last);
    await settle(tester);
    await saveAndTap(tester, db, "Update Total Balance", button("Update Total Balance"));
    expect(find.byType(CorrectBalancePage), findsNothing);
    expect(await amounts(tester, db), hasLength(1));
  });
}
