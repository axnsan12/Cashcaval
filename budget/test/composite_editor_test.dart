import 'package:budget/database/searchFunctions.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/compositeTransactionPage.dart';
import 'package:budget/struct/compositeSelection.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/categoryHeading.dart';
import 'package:budget/widgets/compositeItemSheet.dart';
import 'package:budget/widgets/selectAmount.dart';
import 'package:budget/widgets/selectCategory.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryTag.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/category_picker.dart';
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
    db = FinanceDatabase(NativeDatabase.memory(setup: registerSearchFunctions));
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
      for ((String, String) sub in [("fruit", "Fruit"), ("dairy", "Dairy")]) {
        await db.into(db.categories).insert(CategoriesCompanion.insert(
            categoryPk: Value(sub.$1),
            name: sub.$2,
            order: order++,
            mainCategoryPk: Value("food")));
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
      WidgetTester tester, Future<void> Function(BuildContext context) open,
      {Size screen = const Size(500, 1800)}) async {
    await loadTestSettings({"selectedWalletPk": "card"});
    tester.view.physicalSize = screen;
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

  // Finds a text in the coloured heading of the item sheet, its subcategory chips included.
  Finder headingText(String text) => find.descendant(
      of: find.byType(CategoryHeading), matching: find.text(text));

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
    expect(find.text("Edit Transaction"), findsWidgets);
    expect(find.text("Not itemized"), findsOneWidget);
    expect(find.textContaining("Food · tap to change"), findsOneWidget);
    expect(find.text("Save Changes"), findsOneWidget);
    // Add and Scan share a line, with a gap between them.
    Rect addItem = tester.getRect(find.byKey(const ValueKey("add-item")));
    Rect scanReceipt = tester.getRect(find.byKey(const ValueKey("scan-receipt")));
    expect(scanReceipt.left - addItem.right, greaterThanOrEqualTo(8));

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
    // The item starts in the transaction's category.
    expect(headingText("Food"), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey("category-heading")));
    await settle(tester);
    expect(categoryInPicker("0"), findsNothing);
    await tester.tap(categoryInPicker("home"));
    await settle(tester);
    expect(headingText("Home"), findsOneWidget);
    await tester.tap(find.text("Done"));
    await settle(tester);

    expect(find.text("Dish soap"), findsOneWidget);
    expect(find.text("1 item · 1 category"), findsOneWidget);
    expect(find.text("Not itemized"), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey("save-transaction")));
    await settleIo(tester, until: disappears(find.byType(AddTransactionPage)));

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
    expect(header.categoryFk, "food");
  });

  // Opens the sheet of a new item of a split of 84.20.
  Future<void> openNewItem(WidgetTester tester) async {
    await seed(tester);
    Transaction shop = (await tester.runAsync<Transaction?>(() => row("shop")))!;
    await pumpAndOpen(tester, (context) => openSplitEditor(context, shop));
    await tester.tap(find.byKey(const ValueKey("add-item")));
    await settle(tester);
  }

  Finder amountText(String amount) =>
      find.descendant(of: find.byKey(const ValueKey("item-amount")), matching: find.text(amount));

  testWidgets('the first digit replaces the amount that a new item starts with, and not a typed one',
      (tester) async {
    await openNewItem(tester);
    expect(amountText("84.20 USD"), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey("item-amount")));
    await settle(tester);
    await keypad(tester, "12");
    await tester.tap(find.text("Set Amount"));
    await settle(tester);
    expect(amountText("12 USD"), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey("item-amount")));
    await settle(tester);
    await keypad(tester, "5");
    await tester.tap(find.text("Set Amount"));
    await settle(tester);
    expect(amountText("125 USD"), findsOneWidget);
  });

  // Every way to close the item sheet without a button.
  final Map<String, Future<void> Function(WidgetTester tester)> waysOut = {
    "Back": (tester) => tester.binding.handlePopRoute(),
    "a tap outside": (tester) => tester.tapAt(const Offset(250, 5)),
    "a swipe": (tester) => tester.fling(
        find.descendant(of: find.byType(CategoryHeading), matching: find.byType(TextFont)).first,
        const Offset(0, 900),
        3000),
  };

  for (MapEntry<String, Future<void> Function(WidgetTester tester)> way in waysOut.entries) {
    testWidgets('leaving the item sheet with ${way.key} asks before typed text is lost', (tester) async {
      await openNewItem(tester);
      Finder sheet = find.byType(CompositeItemSheet);
      Finder name = find.descendant(of: sheet, matching: find.byType(TextField)).first;

      // Nothing was typed, or it was taken back.
      await way.value(tester);
      await settle(tester);
      expect(sheet, findsNothing);
      expect(find.text("Discard Changes?"), findsNothing);
      await tester.tap(find.byKey(const ValueKey("add-item")));
      await settle(tester);
      await tester.enterText(name, "Soap");
      await settle(tester);
      await tester.enterText(name, "");
      await settle(tester);
      await way.value(tester);
      await settle(tester);
      expect(sheet, findsNothing);

      await tester.tap(find.byKey(const ValueKey("add-item")));
      await settle(tester);
      await tester.enterText(name, "Soap");
      await settle(tester);
      await way.value(tester);
      await settle(tester);
      expect(find.text("Discard Changes?"), findsOneWidget);
      await tester.tap(find.text("Cancel").last);
      await settle(tester);
      expect(find.descendant(of: sheet, matching: find.text("Soap")), findsOneWidget);
      await way.value(tester);
      await settle(tester);
      await tester.tap(find.text("Discard"));
      await settle(tester);
      expect(sheet, findsNothing);
      expect(find.byType(AddTransactionPage), findsOneWidget);
      expect(find.text("Soap"), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('leaving the item sheet asks before a typed amount is lost', (tester) async {
    await openNewItem(tester);
    // A tap right after typing asks nothing.
    await tester.enterText(
        find.descendant(of: find.byType(CompositeItemSheet), matching: find.byType(TextField)).first, "Soap");
    await tester.tap(find.byKey(const ValueKey("item-amount")));
    await settle(tester);
    expect(find.text("Discard Changes?"), findsNothing);
    await keypad(tester, "12");
    await tester.tap(find.text("Set Amount"));
    await settle(tester);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.text("Discard Changes?"), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a new item of a split starts with the transaction\'s goal and budgets', (tester) async {
    await seed(tester);
    await tester.runAsync(() async {
      await db.into(db.objectives).insert(ObjectivesCompanion.insert(
          objectivePk: const Value("trip"), name: "Trip", amount: 500, order: 0));
      await db.update(db.transactions).write(const TransactionsCompanion(
            objectiveFk: Value("trip"),
            sharedReferenceBudgetPk: Value("holiday"),
            budgetFksExclude: Value(["home"]),
          ));
    });
    Transaction shop = (await tester.runAsync<Transaction?>(() => row("shop")))!;
    await pumpAndOpen(tester, (context) => openSplitEditor(context, shop));
    await tester.tap(find.byKey(const ValueKey("add-item")));
    await settle(tester);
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
    // A transfer has neither, and an item that stops being one starts with them again.
    Finder kind(String text) =>
        find.descendant(of: find.byType(CompositeItemSheet), matching: find.text(text));
    await tester.tap(kind("Transfer"));
    await settle(tester);
    await tester.tap(kind("Expense"));
    await settle(tester);
    await tester.tap(find.text("Done"));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey("save-transaction")));
    await settleIo(tester, until: disappears(find.byType(AddTransactionPage)));

    Transaction rest = (await tester.runAsync<Transaction?>(() => row("shop")))!;
    List<Transaction> items = (await tester.runAsync(() => itemsOf(db, rest.compositeFk!)))!;
    expect(items.map((t) => t.amount), unorderedEquals([closeTo(-6.9, 1e-9), closeTo(-77.3, 1e-9)]));
    for (Transaction t in items) {
      expect([t.objectiveFk, t.sharedReferenceBudgetPk, t.budgetFksExclude], [
        "trip",
        "holiday",
        ["home"]
      ]);
    }
    expect(tester.takeException(), isNull);
  });

  // Opens the sheet of `item`, of a receipt with the category Food.
  Future<void> openItem(WidgetTester tester, CompositeItemDraft item) async {
    CompositeDraft draft = CompositeDraft(
        name: "Supermarket", walletPk: "card", date: when, categoryPk: "food", items: []);
    await pumpAndOpen(
        tester,
        (context) =>
            openCompositeItemSheet(context, item: item, draft: draft, isNew: false));
  }

  testWidgets('the picker of an item offers the subcategories after the category', (tester) async {
    await seed(tester);
    CompositeDraft draft = CompositeDraft(walletPk: "card", date: when, items: []);
    CompositeItemSheetResult? result;
    await pumpAndOpen(tester, (context) async {
      result = await openCompositeItemSheet(context,
          item: CompositeItemDraft(
              name: "Apples", amount: -3, kind: CompositeItemKind.expense, categoryPk: "home"),
          draft: draft,
          isNew: false);
    });
    await tester.tap(find.byKey(const ValueKey("category-heading")));
    await settle(tester);
    await tester.tap(categoryInPicker("food"));
    await settle(tester);
    expect(find.text("Select Subcategory"), findsOneWidget);
    await tester.tap(categoryInPicker("fruit"));
    await settle(tester);
    // The heading shows the category, and its subcategories as chips with the chosen one on.
    expect(headingText("Food"), findsOneWidget);
    ChoiceChip chip(String name) => tester.widget<ChoiceChip>(find
        .ancestor(of: headingText(name).hitTestable(), matching: find.byType(ChoiceChip))
        .first);
    expect(chip("Fruit").selected, isTrue);
    expect(chip("Dairy").selected, isFalse);
    await tester.tap(find.text("Done"));
    await settle(tester);
    expect([result!.item!.categoryPk, result!.item!.subCategoryPk], ["food", "fruit"]);
    expect(result!.item!.amount, -3);
  });

  testWidgets('a discount stays a discount in another expense category', (tester) async {
    await seed(tester);
    CompositeItemSheetResult? result;
    await pumpAndOpen(tester, (context) async {
      result = await openCompositeItemSheet(context,
          item: CompositeItemDraft(
              name: "Discount", amount: 5, kind: CompositeItemKind.income, categoryPk: "food"),
          draft: CompositeDraft(walletPk: "card", date: when, items: []),
          isNew: false);
    });
    await tester.tap(find.byKey(const ValueKey("category-heading")));
    await settle(tester);
    await tester.tap(categoryInPicker("home"));
    await settle(tester);
    await tester.tap(find.text("Done"));
    await settle(tester);
    expect([result!.item!.categoryPk, result!.item!.amount, result!.item!.kind],
        ["home", 5, CompositeItemKind.income]);
  });

  testWidgets('a transfer item has no category, and gets the receipt\'s when it stops being one',
      (tester) async {
    await seed(tester);
    await openItem(
        tester,
        CompositeItemDraft(
            name: "Soap", amount: -5, kind: CompositeItemKind.expense, categoryPk: "home"));
    expect(headingText("Home"), findsOneWidget);
    await tester.tap(find.text("Transfer"));
    await settle(tester);
    expect(headingText("Home"), findsNothing);
    expect(headingText("Transfer"), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey("category-heading")));
    await settle(tester);
    expect(find.byType(SelectCategory), findsNothing);
    await tester.tap(find.text("Expense"));
    await settle(tester);
    expect(headingText("Food"), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the sheet opens with its buttons in view, below the row of subcategories',
      (tester) async {
    await seed(tester);
    await openItem(
        tester,
        CompositeItemDraft(
            name: "Milk", amount: -5, kind: CompositeItemKind.expense, categoryPk: "food"));
    expect(headingText("Fruit"), findsWidgets);
    // The sheet moves once more after the row has opened.
    await settle(tester);
    Rect done = tester.getRect(find.widgetWithText(Button, "Done"));
    Rect sheet = tester.getRect(find.byType(CompositeItemSheet));
    // The space under the buttons shows too: the sheet ends where the screen does.
    expect(sheet.bottom, closeTo(1800, 0.5));
    expect(done.bottom, lessThan(1800 - 10));
  });

  testWidgets('the heading sits above the name field', (tester) async {
    await seed(tester);
    await openItem(
        tester,
        CompositeItemDraft(
            name: "Soap", amount: -5, kind: CompositeItemKind.expense, categoryPk: "home"));
    Rect heading = tester.getRect(find.byType(CategoryHeading));
    Rect sheet = tester.getRect(find.byType(CompositeItemSheet));
    Rect name = tester.getRect(find
        .descendant(of: find.byType(CompositeItemSheet), matching: find.byType(TextField))
        .first);
    expect(heading.top, sheet.top);
    expect(heading.width, sheet.width);
    expect(heading.bottom, lessThanOrEqualTo(name.top));
    expect(tester.takeException(), isNull);
  });

  testWidgets('the receipt\'s category is picked in the header and leaves the items alone',
      (tester) async {
    await seed(tester);
    String compositePk = (await tester.runAsync<String?>(() => saveComposite(
        db,
        CompositeDraft(
          name: "Market",
          walletPk: "card",
          date: when,
          items: [
            CompositeItemDraft(
                name: "Bread", amount: -4, kind: CompositeItemKind.expense, categoryPk: "food"),
            CompositeItemDraft(
                name: "Soap", amount: -3, kind: CompositeItemKind.expense, categoryPk: "food"),
          ],
        ))))!;
    await pumpAndOpen(tester, (context) => openCompositeEditor(context, compositePk));
    String shown() => tester
        .widget<TextFont>(find.byKey(const ValueKey("composite-category-name")))
        .text;
    // It follows its items until a category is picked.
    expect(shown(), "Food");
    await tester.tap(find.byKey(const ValueKey("composite-category")));
    await settle(tester);
    await tester.tap(categoryInPicker("home"));
    await settle(tester);
    expect(shown(), "Home");
    // A new item starts there.
    await tester.tap(find.byKey(const ValueKey("add-item")));
    await settle(tester);
    expect(headingText("Home"), findsOneWidget);
    await tester.tap(find.text("Cancel"));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey("composite-save")));
    await settle(tester);
    CompositeTransaction header = (await tester.runAsync(() =>
        (db.select(db.compositeTransactions)).getSingle()))!;
    expect(header.categoryFk, "home");
    List<Transaction> items = (await tester.runAsync(() => itemsOf(db, compositePk)))!;
    expect(items.map((t) => t.categoryFk), ["food", "food"]);
  });

  testWidgets('an item without chips has its name level with its amount', (tester) async {
    await seed(tester);
    String compositePk = (await tester.runAsync<String?>(() => saveComposite(
        db,
        CompositeDraft(
          name: "Market",
          walletPk: "card",
          date: when,
          categoryPk: "food",
          items: [
            CompositeItemDraft(
                name: "Bread", amount: -4, kind: CompositeItemKind.expense, categoryPk: "food"),
            CompositeItemDraft(
                name: "Soap", amount: -3, kind: CompositeItemKind.expense, categoryPk: "home"),
          ],
        ))))!;
    await pumpAndOpen(tester, (context) => openCompositeEditor(context, compositePk));
    double middle(Finder finder) => tester.getCenter(finder).dy;
    expect(middle(find.text("Bread")), closeTo(middle(find.text("−4 USD")), 1.5));
    // Soap has a chip with its category below its name.
    expect(middle(find.text("Soap")), lessThan(middle(find.text("−3 USD")) - 5));
    // The name starts where the coloured part of the chip does, and every name starts there.
    double left(Finder finder) => tester.getRect(finder).left;
    Finder chip = find.widgetWithText(TransactionTag, "Home");
    expect(left(find.text("Soap")), closeTo(left(chip) + 3, 0.01));
    expect(left(find.text("Bread")), left(find.text("Soap")));
  });

  testWidgets('the category counts as a change only once the user picks one', (tester) async {
    await seed(tester);
    // A receipt that follows its items, as every receipt from before categories does.
    String compositePk = (await tester.runAsync<String?>(() => saveComposite(
        db,
        CompositeDraft(
          name: "Market",
          walletPk: "card",
          date: when,
          items: [
            CompositeItemDraft(
                name: "Bread", amount: -4, kind: CompositeItemKind.expense, categoryPk: "food"),
            CompositeItemDraft(
                name: "Soap", amount: -3, kind: CompositeItemKind.expense, categoryPk: "home"),
          ],
        ))))!;
    CompositeDraft draft =
        (await tester.runAsync<CompositeDraft?>(() => loadCompositeDraft(db, compositePk)))!;
    String opened = draftSignature(draft);
    await pumpAndOpen(
        tester,
        (context) => Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => CompositeTransactionPage(draft: draft))));
    // The page shows the largest category without putting it in the draft.
    expect(
        tester.widget<TextFont>(find.byKey(const ValueKey("composite-category-name"))).text,
        "Food");
    expect(draft.categoryPk, isNull);
    expect(draftSignature(draft), opened);

    await tester.tap(find.byKey(const ValueKey("composite-category")));
    await settle(tester);
    await tester.tap(categoryInPicker("home"));
    await settle(tester);
    expect(draftSignature(draft), isNot(opened));
    CompositeDraft withSub = CompositeDraft(
        walletPk: "card", date: when, categoryPk: "food", subCategoryPk: "dairy");
    CompositeDraft without =
        CompositeDraft(walletPk: "card", date: when, categoryPk: "food");
    expect(draftSignature(withSub), isNot(draftSignature(without)));
  });

  testWidgets('a receipt follows its items again when its category is deleted meanwhile',
      (tester) async {
    await seed(tester);
    CompositeDraft draft = CompositeDraft(
      name: "Market",
      walletPk: "card",
      date: when,
      total: -20,
      categoryPk: "home",
      restCategoryPk: "home",
      items: [
        CompositeItemDraft(
            name: "Bread", amount: -4, kind: CompositeItemKind.expense, categoryPk: "food"),
      ],
    );
    await pumpAndOpen(
        tester,
        (context) => Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => CompositeTransactionPage(draft: draft))));
    String shown() => tester
        .widget<TextFont>(find.byKey(const ValueKey("composite-category-name")))
        .text;
    expect(shown(), "Home");
    expect(find.textContaining("Home · tap to change"), findsOneWidget);
    // Not awaited: the page's own queries need the test's clock to go on.
    bool deleted = false;
    db.deleteCategory("home", 2).then((_) => deleted = true);
    for (int i = 0; i < 10 && !deleted; i++) {
      await settle(tester);
    }
    expect(deleted, isTrue);
    await settle(tester);
    expect(shown(), "Food");
    expect(find.textContaining("Food · tap to change"), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey("add-item")));
    await settle(tester);
    expect(headingText("Food"), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('leaving a receipt that nobody changed does not ask', (tester) async {
    await seed(tester);
    String compositePk = (await tester.runAsync<String?>(() => saveComposite(
        db,
        CompositeDraft(
          name: "Market",
          walletPk: "card",
          date: when,
          items: [
            CompositeItemDraft(
                name: "Bread", amount: -4, kind: CompositeItemKind.expense, categoryPk: "food"),
            CompositeItemDraft(
                name: "Soap", amount: -3, kind: CompositeItemKind.expense, categoryPk: "home"),
          ],
        ))))!;
    await pumpAndOpen(tester, (context) => openCompositeEditor(context, compositePk));
    expect(find.byType(CompositeTransactionPage), findsOneWidget);
    await tester.tap(find.byIcon(Icons.arrow_back_rounded));
    await settle(tester);
    expect(find.text("Discard Changes?"), findsNothing);
    expect(find.byType(CompositeTransactionPage), findsNothing);
  });

  testWidgets('merging starts from the receipt\'s category and subcategory', (tester) async {
    await seed(tester);
    String compositePk = (await tester.runAsync<String?>(() => saveComposite(
        db,
        CompositeDraft(
          name: "Market",
          walletPk: "card",
          date: when,
          categoryPk: "food",
          subCategoryPk: "dairy",
          items: [
            CompositeItemDraft(
                name: "Bread", amount: -4, kind: CompositeItemKind.expense, categoryPk: "food"),
            CompositeItemDraft(
                name: "Soap", amount: -30, kind: CompositeItemKind.expense, categoryPk: "home"),
          ],
        ))))!;
    await pumpAndOpen(tester, (context) => openCompositeEditor(context, compositePk));
    await tester.tap(find.byIcon(Icons.more_vert_rounded));
    await settle(tester);
    await tester.tap(find.text("Merge Items"));
    await settle(tester);
    expect(find.text("Food › Dairy"), findsOneWidget);
    await tester.tap(find.widgetWithText(Button, "Merge Items"));
    await settle(tester);
    Transaction merged = (await tester.runAsync(() => (db.select(db.transactions)
          ..where((t) => t.name.equals("Market"))).getSingle()))!;
    expect([merged.categoryFk, merged.subCategoryFk, merged.amount], ["food", "dairy", -34]);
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

  // Saves bread, soap and 21 USD that are not itemized, with a kept total of 30 USD.
  Future<String> marketWithRest(WidgetTester tester) async => (await tester.runAsync<String?>(
      () => saveComposite(
          db,
          CompositeDraft(name: "Market", walletPk: "card", date: when, total: -30, items: [
            CompositeItemDraft(
                name: "Bread", amount: -4, kind: CompositeItemKind.expense, categoryPk: "food"),
            CompositeItemDraft(
                name: "Soap", amount: -5, kind: CompositeItemKind.expense, categoryPk: "home"),
            CompositeItemDraft(amount: -21, kind: CompositeItemKind.expense, categoryPk: "food"),
          ]))))!;

  testWidgets('the not itemized amount has no Delete Item, and goes and comes with Keep Total',
      (tester) async {
    await seed(tester);
    String pk = await marketWithRest(tester);
    await pumpAndOpen(tester, (context) => openCompositeEditor(context, pk));
    Finder inSheet(String text) =>
        find.descendant(of: find.byType(CompositeItemSheet), matching: find.text(text));
    await tester.tap(find.text("rest"));
    await settle(tester);
    expect(inSheet("Delete Item"), findsNothing);
    await tester.tap(inSheet("Cancel"));
    await settle(tester);
    expect(find.text("rest"), findsOneWidget);
    await tester.tap(find.text("Bread"));
    await settle(tester);
    expect(inSheet("Delete Item"), findsOneWidget);
    await tester.runAsync(() => tester.binding.handlePopRoute());
    await settle(tester);

    Finder keepTotal = find.byKey(const ValueKey("keep-total"));
    await tester.tap(keepTotal);
    await settle(tester);
    expect(find.text("2 items · 2 categories"), findsOneWidget);
    expect(find.text("−9 USD"), findsOneWidget);
    await tester.tap(keepTotal);
    await settle(tester);
    expect(find.text("rest"), findsOneWidget);
    expect(find.text("−30 USD"), findsOneWidget);
    // Nothing changed after all, so leaving asks nothing.
    await tester.runAsync(() => tester.binding.handlePopRoute());
    await settle(tester);
    expect(find.text("Discard Changes?"), findsNothing);
    expect(find.byType(CompositeTransactionPage), findsNothing);
  });

  // The tests from here on load the app's fonts, which stay for the rest of the file.
  for (double textScale in [1.0, 1.5]) {
    testWidgets('deleting part of a receipt says that its total stays and offers to lower it, at $textScale',
        (tester) async {
      await seed(tester);
      await tester.runAsync(loadAppFonts);
      tester.platformDispatcher.textScaleFactorTestValue = textScale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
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
      }, screen: const Size(360, 780));
      expect(
          find.text("1 item of Market: its total stays -30 USD, and 5 USD becomes not itemized"),
          findsOneWidget);
      for (String label in ["Cancel", "Delete", "Lower the Total"]) {
        Rect button = tester.getRect(find.text(label).hitTestable());
        expect(button.left >= 0 && button.right <= 360 && button.bottom <= 780, isTrue, reason: label);
      }
      expect(tester.takeException(), isNull);
      await tester.tap(find.text("Lower the Total"));
      await settle(tester);
      expect(action, DeletePopupAction.Extra);
    });
  }

  for (double textScale in [1.0, 1.5]) {
    testWidgets('deleting only the not itemized amount says why it stays, at $textScale',
        (tester) async {
      await seed(tester);
      await tester.runAsync(loadAppFonts);
      tester.platformDispatcher.textScaleFactorTestValue = textScale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      String pk = await marketWithRest(tester);
      CompositeSelection selection = (await tester.runAsync(
          () async => readSelection(db, [(await itemsOf(db, pk)).last])))!;
      DeletePopupAction? action;
      await pumpAndOpen(tester, (context) async {
        action = await openCompositeDeletePopup(context, selection, title: "Delete?");
      }, screen: const Size(360, 780));
      expect(find.text("Not Itemized Amounts Can't Be Deleted"), findsOneWidget);
      expect(find.textContaining("no item covers (Market)"), findsOneWidget);
      expect(find.text("Delete"), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text("OK"));
      await settle(tester);
      expect(action, DeletePopupAction.Cancel);
    });
  }

  for (double textScale in [1.0, 1.5]) {
    testWidgets('Include Amount waits under More Options while it is on, at $textScale',
        (tester) async {
      await seed(tester);
      await tester.runAsync(loadAppFonts);
      tester.platformDispatcher.textScaleFactorTestValue = textScale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      CompositeDraft draft(bool paid) => CompositeDraft(
            name: "Market",
            walletPk: "card",
            date: when,
            paid: paid,
            items: [
              CompositeItemDraft(
                  name: "Bread", amount: -4, kind: CompositeItemKind.expense, categoryPk: "food"),
              CompositeItemDraft(
                  name: "Soap", amount: -5, kind: CompositeItemKind.expense, categoryPk: "home"),
            ],
          );
      Finder include = find.text("Include Amount").hitTestable();
      double top(Finder finder) => tester.getTopLeft(finder).dy;

      CompositeDraft included = draft(true);
      await pumpAndOpen(
          tester,
          (context) => Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => CompositeTransactionPage(draft: included))),
          screen: const Size(360, 3000));
      expect(include, findsNothing);
      await tester.tap(find.text("More Options"));
      await settle(tester);
      expect(top(include), greaterThan(top(find.text("Soap"))));
      await tester.tap(include);
      await settle(tester);
      expect(included.paid, isFalse);
      expect(tester.takeException(), isNull);

      // A receipt that isn't counted says so above its items.
      await tester.pumpWidget(Container());
      CompositeDraft excluded = draft(false);
      await pumpAndOpen(
          tester,
          (context) => Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => CompositeTransactionPage(draft: excluded))),
          screen: const Size(360, 3000));
      expect(top(include), lessThan(top(find.text("Bread"))));
      await tester.tap(include);
      await settle(tester);
      expect(excluded.paid, isTrue);
      expect(include, findsOneWidget, reason: "it stays where the user turned it on");
      await tester.tap(find.text("More Options"));
      await settle(tester);
      expect(include, findsOneWidget);
      expect(top(include), greaterThan(top(find.text("Soap"))));
      expect(tester.takeException(), isNull);
    });
  }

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
