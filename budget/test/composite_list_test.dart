import 'package:budget/database/searchFunctions.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/widgets/transactionItems/itemsBox.dart';
import 'package:budget/widgets/transactionEntries.dart';
import 'package:budget/widgets/transactionEntry/compositeRows.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryTag.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/settle_io.dart';
import 'helpers/widget_harness.dart';

TransactionWallet wallet(String pk, String name) => TransactionWallet(
      walletPk: pk,
      name: name,
      colour: "#ff0000",
      dateCreated: DateTime(2026),
      order: 0,
      currency: "usd",
      decimals: 2,
      archived: false,
    );

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;
  late String compositePk;
  final DateTime when = DateTime.now().subtract(const Duration(hours: 1));
  final AllWallets wallets = AllWallets(
    list: [wallet("card", "Card"), wallet("savings", "Savings")],
    indexedByPk: {
      "card": wallet("card", "Card"),
      "savings": wallet("savings", "Savings"),
    },
  );

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
  });

  // A receipt paid by card: bread and cheese in Food, soap in Home, and 20 moved to savings. A plain
  // coffee comes later the same day.
  Future<void> seed(WidgetTester tester) async {
    db = FinanceDatabase(NativeDatabase.memory(setup: registerSearchFunctions));
    global.database = db;
    await tester.runAsync(() async {
      for ((String, String) w in [("card", "Card"), ("savings", "Savings")]) {
        await db.into(db.wallets).insert(WalletsCompanion.insert(
            walletPk: Value(w.$1), name: w.$2, order: 0, currency: Value("usd")));
      }
      int order = 0;
      for ((String, String) c in [("0", "Balance Correction"), ("food", "Food"), ("home", "Home")]) {
        await db.into(db.categories).insert(CategoriesCompanion.insert(
            categoryPk: Value(c.$1), name: c.$2, order: order++));
      }
      CompositeDraft draft = CompositeDraft(
        name: "Supermarket",
        walletPk: "card",
        date: when,
        items: [
          CompositeItemDraft(
              name: "Bread", amount: -4, kind: CompositeItemKind.expense, categoryPk: "food"),
          CompositeItemDraft(
              name: "Cheese", amount: -11, kind: CompositeItemKind.expense, categoryPk: "food"),
          CompositeItemDraft(
              name: "Soap", amount: -5, kind: CompositeItemKind.expense, categoryPk: "home"),
          CompositeItemDraft(
              name: "",
              amount: -20,
              kind: CompositeItemKind.transfer,
              transferWalletPk: "savings"),
        ],
      );
      await saveComposite(db, draft);
      compositePk = draft.compositePk!;
      await db.into(db.transactions).insert(TransactionsCompanion.insert(
            transactionPk: Value("coffee"),
            name: "Coffee",
            amount: -3,
            note: "",
            categoryFk: "food",
            walletFk: Value("card"),
            paid: Value(true),
            dateCreated: Value(when.add(const Duration(minutes: 5))),
          ));
    });
  }

  Future<void> pumpList(
    WidgetTester tester, {
    Map<String, dynamic> settings = const {},
    List<String>? categoryFks,
    String search = "",
  }) async {
    await loadTestSettings({"selectedWalletPk": "card", ...settings});
    AllComposites composites =
        (await tester.runAsync(() => loadAllComposites(db)))!;
    tester.view.physicalSize = const Size(500, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(EasyLocalization(
      supportedLocales: const [Locale("en")],
      path: "unused",
      assetLoader: const EnglishTranslations(),
      fallbackLocale: const Locale("en"),
      child: Builder(
        builder: (context) => MultiProvider(
          providers: [
            Provider<AllWallets>.value(value: wallets),
            Provider<AllTags>.value(value: AllTags(list: [], byTransactionPk: {})),
            Provider<AllPeople>.value(
              value: AllPeople(list: [], byTransactionPk: {}),
            ),
            Provider<AllComposites>.value(value: composites),
          ],
          child: MaterialApp(
            localizationsDelegates: context.localizationDelegates,
            supportedLocales: context.supportedLocales,
            locale: context.locale,
            home: Scaffold(
              body: SingleChildScrollView(
                child: TransactionEntries(
                  null,
                  null,
                  renderType: TransactionEntriesRenderType.nonSlivers,
                  listID: "composites",
                  categoryFks: categoryFks,
                  search: search,
                ),
              ),
            ),
          ),
        ),
      ),
    ));
    for (int i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    addTearDown(() async {
      await tester.pumpWidget(Container());
      await tester.pump(const Duration(seconds: 1));
      await db.close();
      await tester.pump(const Duration(seconds: 1));
    });
  }

  // The name in the header of the receipt. The row of its leg has the same one.
  final Finder headerName =
      find.descendant(of: find.byType(CompositeHeaderRow), matching: find.text("Supermarket"));

  // The height the list gives a row: zero while its composite is collapsed.
  double shownHeight(WidgetTester tester, String text) => tester
      .getSize(find
          .ancestor(of: find.text(text), matching: find.byType(SizeTransition))
          .first)
      .height;

  setUp(() {
    globalExpandedComposites.value = {};
    globalSelectedID.value = {};
  });

  testWidgets('a receipt is one collapsed header with its total, its leg a row with a chip',
      (tester) async {
    await seed(tester);
    await pumpList(tester);
    expect(find.byType(CompositeHeaderRow), findsOneWidget);
    expect(headerName, findsOneWidget);
    expect(find.text("4 items"), findsOneWidget);
    expect(find.text("Food, Home, 1 transfer"), findsOneWidget);
    // A receipt that was never opened doesn't build its items.
    expect(find.byType(CompositeItemRow), findsNothing);
    // The leg in Savings is a plain row with the name of its receipt, and the account that paid in a chip.
    Finder leg = find.byWidgetPredicate((w) => w is TransactionEntry && w.transaction.walletFk == "savings");
    expect(find.descendant(of: leg, matching: find.text("Supermarket")), findsOneWidget);
    expect(find.descendant(of: leg, matching: find.text("← Card")), findsOneWidget);
    expect(tester.widget<TransactionEntry>(leg).receiptChip, isNull);
    expect(find.text("Balance Correction"), findsNothing);
    // The coffee stays a plain row without a chip.
    TransactionEntry coffee = tester.widget<TransactionEntry>(find.byWidgetPredicate(
        (w) => w is TransactionEntry && w.transaction.transactionPk == "coffee"));
    expect(coffee.receiptChip, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the header shows the category of the receipt, chosen or largest', (tester) async {
    await seed(tester);
    String? icon() => tester
        .widget<CategoryIcon>(find
            .descendant(of: find.byType(CompositeHeaderRow), matching: find.byType(CategoryIcon))
            .first)
        .category
        ?.categoryPk;
    // Bread and Cheese are Food, Soap is Home.
    await pumpList(tester);
    expect(icon(), "food");
    await tester.runAsync(() async {
      CompositeDraft draft = (await loadCompositeDraft(db, compositePk))!..categoryPk = "home";
      await saveComposite(db, draft);
    });
    await pumpList(tester);
    expect(icon(), "home");
    // The category line still names the categories of the items.
    expect(find.text("Food, Home, 1 transfer"), findsOneWidget);
    await tester.tap(find.byKey(ValueKey("composite-chevron-$compositePk")));
    await tester.pumpAndSettle();
    // Items outside the receipt's category carry a chip with theirs.
    CompositeItemRow row(String name) => tester.widget<CompositeItemRow>(find.byWidgetPredicate(
        (w) => w is CompositeItemRow && w.item.name == name));
    expect(row("Soap").mainCategoryPk, "home");
    expect(tester.takeException(), isNull);
  });

  testWidgets('the items chip shows the items in receipt order, under the header',
      (tester) async {
    await seed(tester);
    await pumpList(tester);
    // The header's total lines up with the amount of the plain coffee row.
    expect(tester.getTopRight(find.text("40 USD").first).dx,
        closeTo(tester.getTopRight(find.text("3 USD")).dx, 0.5));
    // The chevron sits in the count chip.
    expect(
        find.descendant(
            of: find.byKey(ValueKey("composite-chevron-$compositePk")),
            matching: find.text("4 items")),
        findsOneWidget);
    await tester.tap(find.byKey(ValueKey("composite-chevron-$compositePk")));
    await tester.pumpAndSettle();
    double header = tester.getTopLeft(headerName).dy;
    List<double> tops = [
      for (String name in ["Bread", "Cheese", "Soap", "To Savings"])
        tester.getTopLeft(find.text(name)).dy
    ];
    expect(tops.first, greaterThan(header));
    for (int i = 1; i < tops.length; i++) {
      expect(tops[i], greaterThan(tops[i - 1]));
    }
    expect(shownHeight(tester, "Bread"), greaterThan(20));
    // The items' amounts line up with the header's and the coffee's.
    double headerEnd = tester.getTopRight(find.text("40 USD").first).dx;
    expect(tester.getTopRight(find.text("4 USD")).dx, closeTo(headerEnd, 0.5));
    expect(tester.getTopRight(find.text("3 USD")).dx, closeTo(headerEnd, 0.5));
    // A second tap collapses them again.
    await tester.tap(find.byKey(ValueKey("composite-chevron-$compositePk")));
    await tester.pumpAndSettle();
    expect(shownHeight(tester, "Bread"), 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the category line starts level with the name and the chips', (tester) async {
    await seed(tester);
    await pumpList(tester);
    double name = tester.getTopLeft(headerName).dx;
    double chip = tester
        .getRect(find.descendant(
            of: find.descendant(
                of: find.byType(CompositeHeaderRow), matching: find.byType(AccountTag)),
            matching: find.byWidgetPredicate((w) => w is Container && w.decoration != null)))
        .left;
    double dot = tester
        .getTopLeft(find.byKey(const ValueKey("composite-category-dot")).first)
        .dx;
    expect(chip, closeTo(name, 0.5));
    expect(dot, closeTo(name, 0.5));
    expect(tester.getTopLeft(find.text("Food, Home, 1 transfer")).dx, lessThan(dot + 32));
  });

  testWidgets('an item without chips has its name level with its icon', (tester) async {
    await seed(tester);
    await pumpList(tester, settings: {"compositeItemsExpanded": true});
    Finder row(String name) =>
        find.ancestor(of: find.text(name), matching: find.byType(CompositeItemRow));
    // Bread is Food like the receipt, and Soap has a chip with its category.
    double iconMiddle = tester
        .getCenter(find.descendant(of: row("Bread"), matching: find.byType(CategoryIcon)))
        .dy;
    expect(tester.getCenter(find.text("Bread")).dy, closeTo(iconMiddle, 1.5));
    expect(tester.getSize(row("Bread")).height, tester.getSize(row("Soap")).height);
  });

  testWidgets('the List Layout setting expands every receipt', (tester) async {
    await seed(tester);
    await pumpList(tester, settings: {"compositeItemsExpanded": true});
    expect(shownHeight(tester, "Soap"), greaterThan(20));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a filtered list groups the items it shows and names the full total',
      (tester) async {
    await seed(tester);
    await pumpList(tester, categoryFks: ["food"]);
    expect(find.text("2 of 4 items"), findsOneWidget);
    expect(find.text("Receipt -40 USD"), findsOneWidget);
    // The header sums the listed items only.
    expect(find.text("15 USD"), findsOneWidget);
    // A category's list never holds transfer items.
    expect(find.text("To Savings"), findsNothing);
    expect(find.textContaining("transfer"), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a lone listed item is a plain row with a receipt chip', (tester) async {
    await seed(tester);
    await pumpList(tester, categoryFks: ["home"]);
    expect(find.byType(CompositeHeaderRow), findsNothing);
    TransactionEntry soap = tester.widget<TransactionEntry>(find.byWidgetPredicate(
        (w) => w is TransactionEntry && w.transaction.name == "Soap"));
    expect(soap.receiptChip, "Supermarket");
    expect(
        find.descendant(
            of: find.byType(TransactionEntryTag), matching: find.text("Supermarket")),
        findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a long-press on the header selects every listed item', (tester) async {
    await seed(tester);
    await pumpList(tester);
    await tester.longPress(headerName);
    await tester.pumpAndSettle();
    expect(globalSelectedID.value["composites"], hasLength(4));
    // With a selection open, a tap on the header deselects them.
    await tester.tap(headerName);
    await tester.pumpAndSettle();
    expect(globalSelectedID.value["composites"], isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a plain row swipes to reveal Split and opens the split editor past half',
      (tester) async {
    await seed(tester);
    await pumpList(tester);
    Finder coffee = find.text("Coffee");
    await tester.drag(coffee, const Offset(-70, 0));
    await tester.pumpAndSettle();
    expect(find.text("Split"), findsOneWidget);
    await tester.drag(coffee, const Offset(70, 0));
    await tester.pumpAndSettle();
    expect(find.text("Split"), findsNothing);
    // A swipe past half the row's width opens the page with the box of the items.
    await tester.drag(coffee, const Offset(-320, 0));
    await settle(tester);
    expect(find.byType(AddTransactionPage), findsOneWidget);
    expect(find.byType(TransactionItemsBox), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('legs, composite rows and vertical drags leave rows in place', (tester) async {
    await seed(tester);
    await pumpList(tester, settings: {"compositeItemsExpanded": true});
    for (Finder row in [find.text("← Card"), headerName, find.text("Bread")]) {
      await tester.drag(row, const Offset(-80, 0));
      await tester.pumpAndSettle();
      expect(find.text("Split"), findsNothing, reason: "$row");
    }
    double before = tester.getTopLeft(find.text("Coffee")).dx;
    await tester.drag(find.text("Coffee"), const Offset(-6, 80));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text("Coffee")).dx, before);
    expect(find.text("Split"), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('search finds the items of a receipt by its name and by its total', (tester) async {
    await seed(tester);
    Future<Set<String>> matches(String query) async => (await tester.runAsync(() => db
            .getTransactionCategoryWithDay(null, null,
                search: query, budgetTransactionFilters: null, memberTransactionFilters: null)
            .first))!
        .map((t) => t.transaction.name)
        .toSet();
    expect(await matches("supermarket"), {"Bread", "Cheese", "Soap", ""});
    expect(await matches("40"), containsAll(["Bread", "Cheese", "Soap"]));
    expect(await matches("coffee"), {"Coffee"});
    await tester.runAsync(() => db.close());
  });
}
