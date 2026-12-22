import 'package:budget/database/tables.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/compositeTransactionPage.dart';
import 'package:budget/struct/compositeSelection.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/compositeItemSheet.dart';
import 'package:budget/widgets/selectAmount.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
  final DateTime when = DateTime(2026, 3, 3, 18, 20);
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

  Future<void> seed(WidgetTester tester) async {
    db = FinanceDatabase(NativeDatabase.memory());
    global.database = db;
    await tester.runAsync(() async {
      for ((String, String) w in [("card", "Card"), ("savings", "Savings")]) {
        await db.into(db.wallets).insert(WalletsCompanion.insert(
            walletPk: Value(w.$1), name: w.$2, order: 0, currency: Value("usd")));
      }
      int order = 0;
      for ((String, String) c in [
        ("0", "Balance Correction"),
        ("food", "Food"),
        ("home", "Home"),
      ]) {
        await db.into(db.categories).insert(CategoriesCompanion.insert(
            categoryPk: Value(c.$1), name: c.$2, order: order++));
      }
      await db.into(db.transactions).insert(TransactionsCompanion.insert(
            transactionPk: Value("shop"),
            name: "Supermarket",
            amount: -84.2,
            note: "",
            categoryFk: "food",
            walletFk: Value("card"),
            paid: Value(true),
            dateCreated: Value(when),
          ));
    });
  }

  // Pumps a page with a button that runs `open`, and taps it.
  Future<void> pumpAndOpen(
      WidgetTester tester, Future<void> Function(BuildContext context) open) async {
    await loadTestSettings({"selectedWalletPk": "card"});
    tester.view.physicalSize = const Size(500, 1800);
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
          ],
          child: MaterialApp(
            localizationsDelegates: context.localizationDelegates,
            supportedLocales: context.supportedLocales,
            locale: context.locale,
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => open(context),
                  child: const Text("open"),
                ),
              ),
            ),
          ),
        ),
      ),
    ));
    await settle(tester);
    await tester.tap(find.text("open"));
    await settle(tester);
    addTearDown(() async {
      await tester.pumpWidget(Container());
      await tester.pump(const Duration(seconds: 1));
      await db.close();
      await tester.pump(const Duration(seconds: 1));
    });
  }

  Future<void> keypad(WidgetTester tester, String digits) async {
    for (String d in digits.split("")) {
      await tester.tap(find.descendant(
          of: find.byType(CalculatorButton), matching: find.text(d)));
      await tester.pump();
    }
  }

  Future<Transaction?> row(String pk) async =>
      (await db.select(db.transactions)..where((t) => t.transactionPk.equals(pk)))
          .getSingleOrNull();

  for ((String, double, String?) c in [
    ("a discount in an expense category counts against the receipt", 3,
        "Counts against the receipt: 3 USD less spending in Food."),
    ("an expense item in an expense category has no such line", -3, null),
  ]) {
    testWidgets(c.$1, (tester) async {
      await seed(tester);
      CompositeDraft draft = CompositeDraft(name: "Supermarket", walletPk: "card", date: when, items: []);
      await pumpAndOpen(
          tester,
          (context) => openCompositeItemSheet(context,
              item: CompositeItemDraft(
                name: "Loyalty discount",
                amount: c.$2,
                kind: c.$2 > 0 ? CompositeItemKind.income : CompositeItemKind.expense,
                categoryPk: "food",
              ),
              draft: draft,
              isNew: false));
      Finder line = find.byKey(const ValueKey("counts-against-receipt"));
      if (c.$3 == null) {
        expect(line, findsNothing);
      } else {
        expect(find.descendant(of: line, matching: find.text(c.$3!)), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a split starts with the whole amount not itemized and saves the first item',
      (tester) async {
    await seed(tester);
    Transaction shop = (await tester.runAsync<Transaction?>(() => row("shop")))!;
    await pumpAndOpen(tester, (context) => openSplitEditor(context, shop));
    expect(find.text("Split into Items"), findsOneWidget);
    expect(find.text("Not itemized"), findsOneWidget);
    expect(find.textContaining("Food · tap to change"), findsOneWidget);
    expect(find.text("Save Changes"), findsOneWidget);
    // Add Item and Scan Receipt take a line each, with a gap between them.
    Rect addItem = tester.getRect(find.byKey(const ValueKey("add-item")));
    Rect scanReceipt = tester.getRect(find.byKey(const ValueKey("scan-receipt")));
    expect(scanReceipt.top - addItem.bottom, greaterThanOrEqualTo(8));

    // Adds "Dish soap", 6.90 in Home, through the item sheet.
    await tester.tap(find.byKey(const ValueKey("add-item")));
    await settle(tester);
    expect(find.text("Add Item"), findsWidgets);
    await tester.enterText(
        find.descendant(of: find.byType(CompositeItemSheet), matching: find.byType(TextField)).first,
        "Dish soap");
    await tester.tap(find.byKey(const ValueKey("item-amount")));
    await settle(tester);
    await tester.longPress(find.byIcon(Icons.backspace_rounded));
    await tester.pump();
    await keypad(tester, "6.9");
    await tester.tap(find.text("Set Amount"));
    await settle(tester);
    expect(
        find.descendant(
            of: find.byType(CompositeItemSheet),
            matching: find.text("Balance Correction")),
        findsNothing);
    await tester.tap(find.byWidgetPredicate(
        (w) => w is CategoryIcon && w.categoryPk == "home" && w.size == 42));
    await settle(tester);
    await tester.tap(find.text("Done"));
    await settle(tester);

    expect(find.text("Dish soap"), findsOneWidget);
    expect(find.text("1 item · 1 category"), findsOneWidget);
    expect(find.text("Not itemized"), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey("composite-save")));
    await settle(tester);
    expect(find.byType(CompositeTransactionPage), findsNothing);

    // The split transaction is the rest and keeps its key; the soap is a new row.
    Transaction rest = (await tester.runAsync<Transaction?>(() => row("shop")))!;
    expect(rest.compositeFk, isNotNull);
    expect(rest.amount, closeTo(-77.3, 1e-9));
    expect(rest.categoryFk, "food");
    List<Transaction> items =
        (await tester.runAsync(() => itemsOf(db, rest.compositeFk!)))!;
    expect(items.map((t) => t.name), containsAll(["Dish soap", ""]));
    expect(items.firstWhere((t) => t.name == "Dish soap").amount, closeTo(-6.9, 1e-9));
    CompositeTransaction header = (await tester.runAsync(() =>
        (db.select(db.compositeTransactions)).getSingle()))!;
    expect(header.name, "Supermarket");
    expect(header.total, closeTo(-84.2, 1e-9));
  });

  testWidgets('with Keep Total off the total follows the items', (tester) async {
    await seed(tester);
    String compositePk = (await tester.runAsync<String?>(() => saveComposite(
        db,
        CompositeDraft(
          name: "Market",
          walletPk: "card",
          date: when,
          total: -30,
          items: [
            CompositeItemDraft(
                name: "Bread", amount: -4, kind: CompositeItemKind.expense, categoryPk: "food"),
            CompositeItemDraft(
                name: "Soap", amount: -5, kind: CompositeItemKind.expense, categoryPk: "home"),
            CompositeItemDraft(amount: -21, kind: CompositeItemKind.expense, categoryPk: "food"),
          ],
        ))))!;
    await pumpAndOpen(tester, (context) => openCompositeEditor(context, compositePk));
    expect(find.text("3 items · 2 categories"), findsOneWidget);
    // The unnamed item is the rest while the total is kept.
    expect(find.text("rest"), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey("keep-total")));
    await settle(tester);
    expect(find.text("rest"), findsNothing);
    await tester.tap(find.byKey(const ValueKey("composite-save")));
    await settle(tester);
    CompositeTransaction header = (await tester.runAsync(() =>
        (db.select(db.compositeTransactions)).getSingle()))!;
    expect(header.total, isNull);
  });

  testWidgets('items that add up to more than the total block saving', (tester) async {
    await seed(tester);
    CompositeDraft draft = CompositeDraft(
      name: "Market",
      walletPk: "card",
      date: when,
      total: -10,
      items: [
        CompositeItemDraft(
            name: "Bread", amount: -4, kind: CompositeItemKind.expense, categoryPk: "food"),
        CompositeItemDraft(
            name: "Wine", amount: -8, kind: CompositeItemKind.expense, categoryPk: "food"),
      ],
    );
    await pumpAndOpen(tester,
        (context) => Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => CompositeTransactionPage(draft: draft))));
    expect(find.text("Items are more than the total"), findsOneWidget);
    expect(find.text("Items are 2 USD more than the total"), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey("composite-save")));
    await settle(tester);
    expect(find.byType(CompositeTransactionPage), findsOneWidget);
    expect(await tester.runAsync(() => db.select(db.compositeTransactions).get()), isEmpty);
  });

  testWidgets('a transfer item needs an account other than the receipt\'s', (tester) async {
    await seed(tester);
    CompositeDraft draft = CompositeDraft(
      name: "Bistro",
      walletPk: "card",
      date: when,
      items: [
        CompositeItemDraft(
            name: "My share", amount: -45, kind: CompositeItemKind.expense, categoryPk: "food"),
        CompositeItemDraft(
            name: "Friends' share", amount: -135, kind: CompositeItemKind.expense, categoryPk: "food"),
      ],
    );
    await pumpAndOpen(tester,
        (context) => Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => CompositeTransactionPage(draft: draft))));
    await tester.tap(find.text("Friends' share"));
    await settle(tester);
    expect(find.text("Edit Item"), findsWidgets);
    await tester.tap(find.text("Transfer"));
    await settle(tester);
    expect(find.text("Choose the transfer's account"), findsOneWidget);
    // The receipt's own account is not offered.
    expect(
        find.descendant(of: find.byType(CompositeItemSheet), matching: find.text("Card")),
        findsNothing);
    await tester.tap(
        find.descendant(of: find.byType(CompositeItemSheet), matching: find.text("Savings")).hitTestable().first);
    await settle(tester);
    expect(find.text("Savings receives +135 USD"), findsOneWidget);
    await tester.tap(find.text("Done"));
    await settle(tester);
    expect(find.text("→ Savings"), findsOneWidget);
    expect(find.text("2 items · 1 category · 1 transfer"), findsOneWidget);
    expect(draft.items[1].kind, CompositeItemKind.transfer);
    expect(draft.items[1].amount, -135);
  });

  testWidgets('deleting part of a receipt names its new total and offers Move to Rest',
      (tester) async {
    await seed(tester);
    String compositePk = (await tester.runAsync<String?>(() => saveComposite(
        db,
        CompositeDraft(
          name: "Market",
          walletPk: "card",
          date: when,
          total: -30,
          items: [
            CompositeItemDraft(
                name: "Bread", amount: -4, kind: CompositeItemKind.expense, categoryPk: "food"),
            CompositeItemDraft(
                name: "Soap", amount: -5, kind: CompositeItemKind.expense, categoryPk: "home"),
            CompositeItemDraft(amount: -21, kind: CompositeItemKind.expense, categoryPk: "food"),
          ],
        ))))!;
    List<Transaction> items = (await tester.runAsync(() => itemsOf(db, compositePk)))!;
    CompositeSelection selection = (await tester.runAsync(() =>
        readSelection(db, items.where((t) => t.name == "Soap").toList())))!;
    DeletePopupAction? action;
    await pumpAndOpen(tester, (context) async {
      action = await openCompositeDeletePopup(context, selection, title: "Delete?");
    });
    expect(find.text("1 item of Market: its total becomes -25 USD"), findsOneWidget);
    await tester.tap(find.text("Move to Rest"));
    await settle(tester);
    expect(action, DeletePopupAction.Extra);
  });

  test('shared tags go on every item and come off every item', () {
    CompositeDraft draft = CompositeDraft(
      walletPk: "card",
      date: when,
      items: [
        CompositeItemDraft(amount: -1, kind: CompositeItemKind.expense, tagPks: ["a", "own"]),
        CompositeItemDraft(amount: -2, kind: CompositeItemKind.expense, tagPks: ["a"]),
      ],
    );
    setSharedTagsOf(draft, ["a", "b"]);
    expect(draft.items[0].tagPks, ["a", "own", "b"]);
    expect(draft.items[1].tagPks, ["a", "b"]);
    setSharedTagsOf(draft, ["b"]);
    expect(draft.items[0].tagPks, ["own", "b"]);
    expect(draft.items[1].tagPks, ["b"]);
    expect(sharedTags(draft.items), ["b"]);
  });
}

// Pumps frames until the page settles, also letting database work finish.
Future<void> settle(WidgetTester tester) async {
  for (int i = 0; i < 6; i++) {
    await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 20)));
    await tester.pump(const Duration(milliseconds: 200));
  }
}
