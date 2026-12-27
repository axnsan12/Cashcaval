import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/aboutPage.dart';
import 'package:budget/pages/addButton.dart';
import 'package:budget/pages/calendarPage.dart';
import 'package:budget/pages/creditDebtTransactionsPage.dart';
import 'package:budget/pages/walletDetailsPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/bottomNavBar.dart';
import 'package:budget/widgets/fab.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:budget/widgets/viewAllTransactionsButton.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// The end of each page can scroll clear of what covers it: the system navigation bar, the app's floating one
// and the action button. Data is invented.

const Size phone = Size(360, 731);

// The height of Android's navigation bar with three buttons, and with gestures.
const double threeButtons = 48;
const double gestures = 24;

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await loadAppFonts();
  });

  setUp(() => loadTestSettings({"selectedWalletPk": "card"}));

  void setScreen(WidgetTester tester, double systemBar) {
    tester.view.physicalSize = phone;
    tester.view.devicePixelRatio = 1;
    tester.view.viewPadding = FakeViewPadding(top: 24, bottom: systemBar);
    tester.view.padding = FakeViewPadding(top: 24, bottom: systemBar);
    addTearDown(tester.view.reset);
  }

  // Opens `page` over another one, or, with `floatingBar`, as a tab above the app's floating bar.
  Future<void> open(
    WidgetTester tester,
    Widget page, {
    bool floatingBar = false,
  }) async {
    setScreen(tester, threeButtons);
    if (floatingBar) {
      appStateSettings["androidFloatingTabBar"] = true;
      await pumpExternalApp(
        tester,
        NavigationBarScaffold(
          body: page,
          bottomNavigationBar: BottomNavBar(
            currentNavigationStackedIndex: 0,
            onChanged: (_) {},
          ),
        ),
      );
    } else {
      await pumpAndOpen(tester, (context) async => pushRoute(context, page));
    }
    await settle(tester);
  }

  // Scrolls the list on the screen to its end.
  Future<void> toEnd(WidgetTester tester) async {
    for (int i = 0; i < 8; i++) {
      await tester.dragFrom(const Offset(120, 500), const Offset(0, -400));
      await settle(tester);
    }
  }

  // Returns the top of what covers the end of the page.
  double coveredFrom(WidgetTester tester, {bool floatingBar = false}) =>
      floatingBar
          ? tester.getRect(find.byType(FloatingNavigationBarCard)).top
          : phone.height - threeButtons;

  Future<void> insertRow(
    FinanceDatabase db,
    int i, {
    TransactionSpecialType? type,
    DateTime? date,
    String category = "food",
  }) =>
      db.into(db.transactions).insert(TransactionsCompanion.insert(
            transactionPk: Value("row-$i"),
            name: "Row $i",
            amount: -10.0 - i,
            note: "",
            categoryFk: category,
            walletFk: const Value("card"),
            paid: const Value(true),
            type: Value(type),
            dateCreated: Value(date ?? DateTime(2026, 3, 1, 0, i)),
          ));

  group("the action button", () {
    for (double systemBar in [0, gestures, threeButtons]) {
      testWidgets(
          "is as far from a system bar of $systemBar as from the side",
          (tester) async {
        setScreen(tester, systemBar);
        await tester.pumpWidget(MaterialApp(
          theme: getLightTheme(),
          home: PageFramework(
            title: "Page",
            floatingActionButton: const AddFAB(),
            listWidgets: [
              for (int i = 0; i < 30; i++)
                SizedBox(key: ValueKey("row-$i"), height: 50),
            ],
          ),
        ));
        await tester.pumpAndSettle();
        Rect button = tester.getRect(find.byType(AddFAB));
        expect(phone.width - button.right, 15);
        expect(phone.height - systemBar - button.bottom, 15);
      });
    }
  });

  for (bool floatingBar in [false, true]) {
    String over = floatingBar ? "the floating bar" : "the system bar";

    testWidgets("an account's page ends above $over", (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      // The page lists the categories of its transactions, enough of them to scroll.
      await dbRun(tester, () async {
        for (int i = 0; i < 12; i++) {
          await db.into(db.categories).insert(CategoriesCompanion.insert(
              categoryPk: Value("category-$i"),
              name: "Category $i",
              order: i,
              iconName: const Value("groceries.png")));
          await insertRow(db, i, category: "category-$i");
        }
      });
      await open(
        tester,
        WalletDetailsPage(wallet: testAllWallets.list.first),
        floatingBar: floatingBar,
      );
      await toEnd(tester);
      expect(
        tester.getRect(find.byType(ViewAllTransactionsButton)).bottom,
        lessThan(coveredFrom(tester, floatingBar: floatingBar) - 20),
      );
    });

    testWidgets("one-time loans end above the action button over $over",
        (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      await dbRun(tester, () async {
        for (int i = 0; i < 20; i++) {
          await insertRow(db, i, type: TransactionSpecialType.debt);
        }
      });
      await open(tester, CreditDebtTransactions(isCredit: null),
          floatingBar: floatingBar);
      await toEnd(tester);
      expect(
        tester.getRect(find.byType(TransactionEntry).last).bottom,
        lessThan(tester.getRect(find.byType(AddFAB)).top),
      );
      expect(
        tester.getRect(find.byType(AddFAB)).bottom,
        lessThan(coveredFrom(tester, floatingBar: floatingBar)),
      );
    });

    testWidgets("long-term loans end above the action button over $over",
        (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      await dbRun(tester, () async {
        for (int i = 0; i < 12; i++) {
          await db.into(db.objectives).insert(ObjectivesCompanion.insert(
                name: "Loan $i",
                amount: 100,
                order: i,
                type: const Value(ObjectiveType.loan),
                walletFk: const Value("card"),
              ));
        }
      });
      appStateSettings["loansLastPage"] = 1;
      await open(tester, CreditDebtTransactions(isCredit: null),
          floatingBar: floatingBar);
      await toEnd(tester);
      expect(
        tester.getRect(find.byType(AddButton)).bottom,
        lessThan(tester.getRect(find.byType(AddFAB)).top),
      );
    });

    testWidgets("the Calendar ends above the action button over $over",
        (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      DateTime now = DateTime.now();
      await dbRun(tester, () async {
        for (int i = 0; i < 20; i++) {
          await insertRow(db, i,
              date: DateTime(now.year, now.month, now.day, 0, i));
        }
      });
      await open(tester, const CalendarPage(), floatingBar: floatingBar);
      await toEnd(tester);
      expect(
        tester.getRect(find.byType(TransactionEntry).last).bottom,
        lessThan(tester.getRect(find.byType(AddFAB)).top),
      );
    });
  }

  testWidgets("the About page ends above the system bar", (tester) async {
    await openTestDatabase(tester);
    await open(tester, AboutPage());
    for (int i = 0; i < 12; i++) {
      await tester.dragFrom(const Offset(120, 600), const Offset(0, -550));
      await settle(tester);
    }
    double end = [
      for (Element card in find.byType(TranslationInfoBox).evaluate())
        tester.getRect(find.byWidget(card.widget)).bottom,
    ].reduce((a, b) => a > b ? a : b);
    expect(end, lessThanOrEqualTo(phone.height - threeButtons));
    // The last cards are on the screen, so the page is at its end.
    expect(end, greaterThan(phone.height - threeButtons - 60));
  });
}
