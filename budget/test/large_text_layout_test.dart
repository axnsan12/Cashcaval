import 'dart:async';
import 'dart:math';

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/budgetPage.dart';
import 'package:budget/pages/editWalletsPage.dart';
import 'package:budget/pages/homePage/homePageBudgets.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/widgets/budgetContainer.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:carousel_slider/carousel_slider.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:drift/native.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

// A phone screen in logical pixels, and one wide enough for the sidebar.
const Size phone = Size(411, 900);
const Size tablet = Size(1000, 900);

const List<double> textScales = [1.0, 1.5, 2.0];

TransactionWallet wallet(String pk, String name) => TransactionWallet(
      walletPk: pk,
      name: name,
      dateCreated: DateTime(2026),
      order: int.parse(pk),
      currency: "usd",
      decimals: 2,
      archived: false,
    );

final List<TransactionWallet> wallets = [
  wallet("0", "Checking"),
  wallet("1", "Savings"),
];

final AllWallets allWallets = AllWallets(
  list: wallets,
  indexedByPk: {for (TransactionWallet w in wallets) w.walletPk: w},
);

Budget budget(String pk, String name, {int order = 0}) => Budget(
      budgetPk: pk,
      name: name,
      amount: 1500,
      startDate: DateTime(2026, 1, 1),
      endDate: DateTime(2026, 1, 31),
      income: false,
      archived: false,
      addedTransactionsOnly: false,
      periodLength: 1,
      reoccurrence: BudgetReoccurence.monthly,
      dateCreated: DateTime(2026),
      pinned: true,
      order: order,
      walletFk: "0",
      budgetTransactionFilters: const [
        BudgetTransactionFilters.defaultBudgetTransactionFilters
      ],
      isAbsoluteSpendingLimit: false,
    );

// The budget cards in the row on Home, leaving out the invisible copies that
// set its height. The row is a carousel on a phone and a horizontal list on a
// wide screen.
Finder carouselCards() => find.descendant(
    of: find.byWidgetPredicate((widget) =>
        widget is CarouselSlider ||
        widget is ListView && widget.scrollDirection == Axis.horizontal),
    matching: find.byType(BudgetContainer));

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await initializeDateFormatting("en");
    await loadAppFonts();
  });

  Future<void> seed(
    WidgetTester tester, {
    Size size = phone,
    Future<void> Function()? rows,
  }) async {
    await loadTestSettings({"selectedWalletPk": "0"});
    db = FinanceDatabase(NativeDatabase.memory());
    global.database = db;
    await tester.runAsync(() async {
      for (TransactionWallet w in wallets) {
        await db.into(db.wallets).insert(w);
      }
      await rows?.call();
    });
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  Future<void> pumpFrames(WidgetTester tester) async {
    for (int i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  // Shows [page] with the text scaled by [textScale]. Setting the notifier
  // later changes only the text scale, as the system setting does while the
  // app is open.
  Future<void> pumpPage(WidgetTester tester, Widget page,
      {required ValueNotifier<double> textScale}) async {
    await tester.pumpWidget(EasyLocalization(
      supportedLocales: [Locale("en")],
      startLocale: Locale("en"),
      fallbackLocale: Locale("en"),
      saveLocale: false,
      path: "unused",
      assetLoader: const EnglishTranslations(),
      child: MultiProvider(
        providers: [
          Provider<AllWallets>.value(value: allWallets),
          Provider<AllTags>.value(value: AllTags(list: [], byTransactionPk: {})),
          Provider<AllPeople>.value(
            value: AllPeople(list: [], byTransactionPk: {}),
          ),
          ChangeNotifierProvider<SelectedWalletPk>.value(
              value: SelectedWalletPk(selectedWalletPk: "0")),
        ],
        // EasyLocalization loads the strings through its delegate.
        child: Builder(
          builder: (context) => MaterialApp(
            navigatorKey: navigatorKey,
            theme: getLightTheme(),
            localizationsDelegates: context.localizationDelegates,
            supportedLocales: context.supportedLocales,
            locale: context.locale,
            builder: (context, child) => ValueListenableBuilder<double>(
              valueListenable: textScale,
              builder: (context, scale, _) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(scale)),
                child: child!,
              ),
            ),
            home: page,
          ),
        ),
      ),
    ));
    await pumpFrames(tester);
  }

  Future<void> closePage(WidgetTester tester) async {
    // Unmounts the streams and closes the database inside the fake clock,
    // so drift's cleanup timers run before the test ends.
    await tester.pumpWidget(Container());
    await tester.pump(const Duration(seconds: 1));
    db.close();
    await tester.pump(const Duration(seconds: 1));
  }

  group("Edit Accounts", () {
    // A three-digit count, as on an account in use for a while.
    Future<void> insertTransactions() => db.batch((batch) {
          batch.insertAll(db.transactions, [
            for (int i = 0; i < 619; i++)
              TransactionsCompanion.insert(
                transactionPk: Value("t$i"),
                name: "Row $i",
                amount: -10,
                note: "",
                categoryFk: "0",
                walletFk: Value("0"),
                dateCreated: Value(DateTime(2026, 12, 1)),
              ),
          ]);
        });

    for (double textScale in textScales) {
      testWidgets("the primary account row fits (text scale $textScale)",
          (tester) async {
        await seed(tester, rows: insertTransactions);
        await pumpPage(tester, EditWalletsPage(),
            textScale: ValueNotifier(textScale));
        expect(find.text("Primary"), findsOneWidget);
        expect(find.text("619 transactions"), findsOneWidget);
        expect(tester.takeException(), isNull);
        await closePage(tester);
      });
    }
  });

  group("Home budgets", () {
    Widget home() => Scaffold(
          body: SingleChildScrollView(
            child: Column(children: [HomePageBudgets()]),
          ),
        );

    // Two budgets, the second with a name that wraps at large text.
    Future<void> insertBudgets() async {
      await db.into(db.budgets).insert(budget("b1", "Groceries"));
      await db.into(db.budgets).insert(
          budget("b2", "Weekend trips and restaurants", order: 1));
    }

    // Checks that each card in the row shows its whole timeline: the
    // per-day line ends inside the card.
    void expectCardsFit(WidgetTester tester) {
      expect(tester.takeException(), isNull);
      Finder cards = carouselCards();
      expect(cards, findsNWidgets(2));
      for (int i = 0; i < 2; i++) {
        Finder perDay = find.descendant(
            of: find.descendant(
                of: cards.at(i), matching: find.byType(DaySpending)),
            matching: find.textContaining("/day"));
        expect(perDay, findsOneWidget);
        expect(tester.getRect(perDay).bottom,
            lessThanOrEqualTo(tester.getRect(cards.at(i)).bottom));
      }
    }

    for (Size size in [phone, tablet]) {
      String screen = size == phone ? "phone" : "wide screen";
      for (double textScale in textScales) {
        testWidgets("the cards fit their row ($screen, text scale $textScale)",
            (tester) async {
          await seed(tester, size: size, rows: insertBudgets);
          await pumpPage(tester, home(),
              textScale: ValueNotifier(textScale));
          expectCardsFit(tester);
          await closePage(tester);
        });
      }
    }

    testWidgets("the row follows a text scale change while Home is open",
        (tester) async {
      await seed(tester, rows: insertBudgets);
      ValueNotifier<double> textScale = ValueNotifier(1.0);
      await pumpPage(tester, home(), textScale: textScale);
      expectCardsFit(tester);
      double rowAtOne = tester.getSize(find.byType(CarouselSlider)).height;
      textScale.value = 2.0;
      await pumpFrames(tester);
      expectCardsFit(tester);
      expect(tester.getSize(find.byType(CarouselSlider)).height,
          greaterThan(rowAtOne));
      await closePage(tester);
    });

    // Home lists its sections lazily and keeps the budgets alive once built.
    // A kept-alive section scrolled out of view is rebuilt but not laid out,
    // so cards added there, as by a sync, wait for layout until it scrolls
    // back. WidgetSize must not read their size before that.
    testWidgets("budgets added out of view log no errors", (tester) async {
      await seed(tester,
          rows: () => db.into(db.budgets).insert(budget("b1", "Groceries")));
      ScrollController scroll = ScrollController();
      List<String> printed = [];
      await runZoned(() async {
        await pumpPage(
            tester,
            Scaffold(
              body: ListView(controller: scroll, children: [
                SizedBox(height: 3000),
                HomePageBudgets(),
                SizedBox(height: 3000),
              ]),
            ),
            textScale: ValueNotifier(1.0));
        scroll.jumpTo(2800);
        await pumpFrames(tester);
        expect(find.byType(HomePageBudgets), findsOneWidget);
        scroll.jumpTo(0);
        await pumpFrames(tester);
        expect(find.byType(HomePageBudgets, skipOffstage: false),
            findsOneWidget);
        await tester.runAsync(() => db.into(db.budgets).insert(
            budget("b2", "Weekend trips and restaurants", order: 1)));
        await pumpFrames(tester);
        scroll.jumpTo(2800);
        await pumpFrames(tester);
      },
          zoneSpecification: ZoneSpecification(
            print: (self, parent, zone, line) {
              printed.add(line);
              parent.print(zone, line);
            },
          ));
      expect(printed.where((line) => line.contains("Cannot get size")),
          isEmpty);
      expectCardsFit(tester);
      await closePage(tester);
    });
  });

  group("Budget page header", () {
    // A title with descenders, above the total the budget page shows.
    const String title = "Yearly Income Target";

    Future<void> insertBudget() =>
        db.into(db.budgets).insert(budget("b1", title));

    // Compares the boxes the texts are drawn in, which TextFont shifts below
    // their layout boxes.
    void expectTitleAboveTotal(WidgetTester tester) {
      expect(tester.takeException(), isNull);
      Rect titleRect = tester.getRect(find.descendant(
          of: find.byType(FlexibleSpaceBar), matching: find.text(title)));
      Iterable<Rect> totalTexts = find
          .descendant(of: find.byType(TotalSpent), matching: find.byType(Text))
          .evaluate()
          .map((element) => tester.getRect(find.byElementPredicate(
              (candidate) => candidate == element)));
      expect(totalTexts, hasLength(2));
      expect(titleRect.bottom,
          lessThanOrEqualTo(totalTexts.map((rect) => rect.top).reduce(min)));
    }

    for (double textScale in textScales) {
      testWidgets("the title stays above the total (text scale $textScale)",
          (tester) async {
        await seed(tester, rows: insertBudget);
        await pumpPage(tester, BudgetPage(budgetPk: "b1"),
            textScale: ValueNotifier(textScale));
        expectTitleAboveTotal(tester);
        await closePage(tester);
      });
    }

    testWidgets("the title follows a text scale change", (tester) async {
      await seed(tester, rows: insertBudget);
      ValueNotifier<double> textScale = ValueNotifier(1.0);
      await pumpPage(tester, BudgetPage(budgetPk: "b1"), textScale: textScale);
      expectTitleAboveTotal(tester);
      textScale.value = 2.0;
      await pumpFrames(tester);
      expectTitleAboveTotal(tester);
      await closePage(tester);
    });
  });
}
