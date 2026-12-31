import 'package:budget/database/searchFunctions.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/openTransaction.dart' show openSplitEditor;
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/secureSecrets.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionItems.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/compositeItemSheet.dart';
import 'package:budget/widgets/externalTransactionChip.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/incomeExpenseTabSelector.dart';
import 'package:budget/widgets/noteLabelWidgets.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/navigationFramework.dart' show snackbarKey;
import 'package:budget/widgets/selectAmount.dart';
import 'package:budget/widgets/selectChips.dart';
import 'package:budget/widgets/transactionItems/itemRows.dart';
import 'package:budget/widgets/transactionItems/itemsBox.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes/memory_secret_store.dart';
import 'helpers/category_picker.dart';
import 'helpers/itemized_page.dart' show headerCategory;
import 'helpers/settle_io.dart';
import 'helpers/widget_harness.dart';

// The items on the add and edit page (docs/features/transaction-editor.md, TE-01 to TE-05 and TE-09).
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;
  final DateTime when = DateTime(2026, 3, 3, 18, 20);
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
  final List<TransactionWallet> accounts = [wallet("card", "Card"), wallet("savings", "Savings")];

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await loadAppFonts();
    // Only a key lets a scan start.
    secretStore = MemorySecretStore()..values[geminiApiKeySecret] = "fake-gemini-key-1234";
  });

  Future<void> seed(WidgetTester tester) async {
    db = FinanceDatabase(NativeDatabase.memory(setup: registerSearchFunctions));
    global.database = db;
    await tester.runAsync(() async {
      for (TransactionWallet w in accounts) {
        await db.into(db.wallets).insert(WalletsCompanion.insert(
            walletPk: Value(w.walletPk), name: w.name, order: 0, currency: const Value("usd")));
      }
      int order = 0;
      for ((String, String) c in [("0", "Balance Correction"), ("food", "Food"), ("home", "Home")]) {
        await db.into(db.categories).insert(CategoriesCompanion.insert(
            categoryPk: Value(c.$1), name: c.$2, order: order++, income: const Value(false)));
      }
      await db.into(db.budgets).insert(BudgetsCompanion.insert(
            budgetPk: const Value("ski"),
            name: "Ski trip",
            amount: 500,
            startDate: DateTime(2026),
            endDate: DateTime(2027),
            periodLength: 1,
            order: 0,
            addedTransactionsOnly: const Value(true),
          ));
      await db.into(db.transactions).insert(TransactionsCompanion.insert(
            transactionPk: const Value("shop"),
            name: "Supermarket",
            amount: -84.2,
            note: "",
            categoryFk: "food",
            walletFk: const Value("card"),
            paid: const Value(true),
            dateCreated: Value(when),
          ));
    });
  }

  Future<void> pumpAndOpen(WidgetTester tester, Future<void> Function(BuildContext context) open,
      {Size screen = const Size(360, 2400),
      double textScale = 1,
      Map<String, dynamic> settings = const {}}) async {
    await loadTestSettings({
      "selectedWalletPk": "card",
      // Its sheet opens before the first save of a scheduled transaction.
      "canShowTransactionActionButtonTip": false,
      ...settings,
    });
    tester.view.physicalSize = screen;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(EasyLocalization(
      supportedLocales: const [Locale("en")],
      path: "unused",
      assetLoader: const EnglishTranslations(),
      fallbackLocale: const Locale("en"),
      child: Builder(
        builder: (context) => MultiProvider(
          providers: [
            Provider<AllWallets>.value(
                value: AllWallets(
                    list: accounts,
                    indexedByPk: {for (TransactionWallet w in accounts) w.walletPk: w})),
            Provider<AllTags>.value(value: AllTags(list: [], byTransactionPk: {})),
            Provider<AllPeople>.value(value: AllPeople(list: [], byTransactionPk: {})),
          ],
          child: MaterialApp(
            localizationsDelegates: context.localizationDelegates,
            supportedLocales: context.supportedLocales,
            locale: context.locale,
            builder: (context, child) =>
                Stack(children: [child!, GlobalSnackbar(key: snackbarKey)]),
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

  Future<void> openAddPage(BuildContext context) => Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => AddTransactionPage(
          startInitialAddTransactionSequence: false,
          routesToPopAfterDelete: RoutesToPopAfterDelete.None,
        ),
      ));

  Future<void> tapAndSettle(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pump();
    await tester.tap(finder);
    await settle(tester);
  }

  Finder key(String name) => find.byKey(ValueKey(name));

  Future<void> keypad(WidgetTester tester, String digits) async {
    for (String d in digits.split("")) {
      await tester.tap(find.descendant(of: find.byType(CalculatorButton), matching: find.text(d)));
      await tester.pump();
    }
    await settle(tester);
  }

  // Whether the kind chips of the page offer `type`. The row scrolls, so a chip can be out of view.
  bool offersType(WidgetTester tester, TransactionSpecialType type) => tester
      .widgetList(find.byWidgetPredicate((w) => w is SelectChips))
      .any((chips) => ((chips as dynamic).items as List).contains(type));

  // Waits until the save has closed the page. A message on the page names what went wrong instead.
  Future<void> expectClosed(WidgetTester tester) async {
    await settleIo(tester, until: () async =>
        find.byType(AddTransactionPage).evaluate().isEmpty ||
        find.text("Cannot Create Transaction").evaluate().isNotEmpty);
    expect(find.text("Cannot Create Transaction"), findsNothing);
    expect(find.byType(AddTransactionPage), findsNothing);
  }

  Finder amountOf(String name, String amount) =>
      find.descendant(of: key(name), matching: find.textContaining(amount));

  Future<void> addItem(WidgetTester tester, String name, String amount) async {
    await tapAndSettle(tester, key("add-item"));
    await tester.enterText(
        find.descendant(of: find.byType(CompositeItemSheet), matching: find.byType(TextField)).first,
        name);
    await tapAndSettle(tester, key("item-amount"));
    await keypad(tester, amount);
    await tapAndSettle(tester, find.text("Set Amount"));
    await tapAndSettle(tester, find.text("Done"));
  }

  Future<List<Transaction>> rows(WidgetTester tester) async =>
      (await tester.runAsync(() => (db.select(db.transactions)
            ..orderBy([(t) => OrderingTerm.asc(t.compositeOrder)]))
          .get()))!;

  CompositeDraft draftOf(WidgetTester tester) =>
      tester.widget<TransactionItemsBox>(find.byType(TransactionItemsBox)).items.draft;

  Future<Transaction> shop(WidgetTester tester) async =>
      (await tester.runAsync(() => db.getTransactionFromPk("shop")))!;

  for (double textScale in [1.0, 1.5]) {
    testWidgets('the box opens between the title and the note, at $textScale', (tester) async {
      await seed(tester);
      await pumpAndOpen(tester, openAddPage, textScale: textScale);
      expect(find.byType(TransactionItemsBox), findsNothing);
      expect(offersType(tester, TransactionSpecialType.credit), isTrue);
      double tagsBefore = tester.getTopLeft(find.byType(NoteLabelRow).first).dy;

      await tapAndSettle(tester, find.text("More Options"));
      await tapAndSettle(tester, key("split-into-items"));
      Rect box = tester.getRect(find.byType(TransactionItemsBox));
      expect(tester.getRect(find.byType(TitleInput)).bottom, lessThanOrEqualTo(box.top));
      expect(tester.getRect(find.byType(TransactionNotesTextInput)).top, greaterThanOrEqualTo(box.bottom));
      expect(tester.getTopLeft(find.byType(NoteLabelRow).first).dy, greaterThan(tagsBefore));
      // What has no items is gone.
      expect(offersType(tester, TransactionSpecialType.credit), isFalse);
      expect(offersType(tester, TransactionSpecialType.debt), isFalse);
      expect(offersType(tester, TransactionSpecialType.subscription), isTrue);
      // The two buttons share a line.
      Rect add = tester.getRect(key("add-item"));
      Rect scan = tester.getRect(key("scan-receipt"));
      expect(add.center.dy, scan.center.dy);
      expect(add.width, closeTo(scan.width, 1));
      expect(tester.takeException(), isNull);

      await tapAndSettle(tester, key("undo-split"));
      expect(find.byType(TransactionItemsBox), findsNothing);
      expect(offersType(tester, TransactionSpecialType.credit), isTrue);
    });
  }

  testWidgets('a transaction is added with items, a budget for all of them, and a repetition', (tester) async {
    await seed(tester);
    await pumpAndOpen(
        tester,
        (context) => Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => AddTransactionPage(
                startInitialAddTransactionSequence: false,
                selectedAmount: -30,
                selectedTitle: "Phone",
                selectedDate: when,
                routesToPopAfterDelete: RoutesToPopAfterDelete.None,
              ),
            )));
    await tapAndSettle(tester, find.text("Select Category"));
    await tapAndSettle(tester, categoryInPicker("food"));
    await tapAndSettle(tester, find.text("Subscription"));
    await tapAndSettle(tester, find.text("More Options"));
    await tapAndSettle(tester, key("split-into-items"));
    expect(find.text("Not itemized"), findsOneWidget);
    await addItem(tester, "Plan", "20");
    await addItem(tester, "TV", "10");
    expect(find.text("Not itemized"), findsNothing);
    await tapAndSettle(tester, find.text("Ski trip"));
    expect([for (CompositeItemDraft i in draftOf(tester).items) i.manualBudgetFk], ["ski", "ski"]);

    await tapAndSettle(tester, key("save-transaction"));
    await expectClosed(tester);
    List<Transaction> saved = [
      for (Transaction t in await rows(tester))
        if (t.transactionPk != "shop") t
    ];
    expect([for (Transaction t in saved) (t.name, t.amount)], [("Plan", -20.0), ("TV", -10.0)]);
    expect({for (Transaction t in saved) (t.type, t.reoccurrence, t.sharedReferenceBudgetPk, t.dateCreated)},
        {(TransactionSpecialType.subscription, BudgetReoccurence.monthly, "ski", when)});
    expect({for (Transaction t in saved) t.compositeFk}, hasLength(1));
    CompositeTransaction header =
        (await tester.runAsync(() => db.select(db.compositeTransactions).getSingle()))!;
    expect((header.name, header.total), ("Phone", -30.0));
    await dismissSnackbars(tester);
  });

  testWidgets('the edit page splits from its menu, saves nothing before the user does, and keeps the row',
      (tester) async {
    await seed(tester);
    Transaction before = await shop(tester);
    await pumpAndOpen(
        tester,
        (context) => Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => AddTransactionPage(
                transaction: before,
                routesToPopAfterDelete: RoutesToPopAfterDelete.One,
              ),
            )));
    await tapAndSettle(tester, find.text("More Options"));
    for (String text in ["Split into Items", "Duplicate and Edit"]) {
      expect(find.text(text), findsNothing);
    }
    await tapAndSettle(tester, find.byIcon(Icons.more_vert_rounded));
    expect(find.text("Duplicate and Edit"), findsOneWidget);
    // They are under More Options too.
    for (String text in ["Add Refund", "Add Fee"]) {
      expect(find.text(text), findsNWidgets(2));
    }
    expect(find.text("Delete"), findsNothing);
    // One for the page and one for More Options. One of the two shows the box.
    expect(find.byType(ExternalTransactionChip), findsNWidgets(2));
    await tapAndSettle(tester, find.text("Split into Items"));
    // The category of the whole transaction can't make it a transfer.
    await tapAndSettle(
        tester,
        find
            .descendant(of: find.byType(AddTransactionPage), matching: find.byType(CategoryIcon))
            .first);
    expect(categoryInPicker("home"), findsOneWidget);
    expect(categoryInPicker("0"), findsNothing);
    await tapAndSettle(tester, categoryInPicker("food"));
    await addItem(tester, "Dish soap", "6.9");
    expect(await rows(tester), [before]);
    // The box of the bank transaction stays while the items wait for the save.
    expect(find.byType(ExternalTransactionChip), findsNWidgets(2));

    // Leaving asks, because the items would be lost.
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.text("Discard Changes?"), findsOneWidget);
    await tapAndSettle(tester, find.text("Cancel"));

    await tapAndSettle(tester, key("save-transaction"));
    await expectClosed(tester);
    List<Transaction> saved = await rows(tester);
    expect({for (Transaction t in saved) t.name: t.amount}, {"Dish soap": -6.9, "": -77.3});
    expect(saved.firstWhere((t) => t.name == "").transactionPk, "shop");
  });

  testWidgets('the swipe on a row opens the edit page with the box, and leaving it untouched asks nothing',
      (tester) async {
    await seed(tester);
    Transaction before = await shop(tester);
    await pumpAndOpen(tester, (context) => openSplitEditor(context, before));
    expect(find.text("Edit Transaction"), findsWidgets);
    expect(find.byType(TransactionItemsBox), findsOneWidget);
    expect(amountOf("not-itemized", "84.20"), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.text("Discard Changes?"), findsNothing);
    expect(find.byType(AddTransactionPage), findsNothing);
    expect(await rows(tester), [before]);
  });

  testWidgets('a box without items saves the transaction as it is', (tester) async {
    await seed(tester);
    Transaction before = await shop(tester);
    await pumpAndOpen(tester, (context) => openSplitEditor(context, before));
    // The category of the whole amount is the transaction's, which the header picks.
    await tapAndSettle(tester, headerCategory);
    await tapAndSettle(tester, categoryInPicker("home"));
    await tapAndSettle(tester, key("save-transaction"));
    await expectClosed(tester);
    Transaction saved = (await rows(tester)).single;
    expect((saved.transactionPk, saved.categoryFk, saved.compositeFk, saved.amount), ("shop", "home", null, -84.2));
  });

  testWidgets('an item needs a name, and keeps its amount while others are added', (tester) async {
    await seed(tester);
    Transaction before = await shop(tester);
    await pumpAndOpen(tester, (context) => openSplitEditor(context, before));
    await tapAndSettle(tester, key("add-item"));
    Finder sheet = find.byType(CompositeItemSheet);
    Finder name = find.descendant(of: sheet, matching: find.byType(TextField)).first;
    expect(find.text("Done"), findsNothing);
    bool nameHasFocus() => tester.widget<TextField>(name).focusNode!.hasFocus;
    expect(nameHasFocus(), isFalse);
    await tapAndSettle(tester, find.text("Enter Name"));
    expect(sheet, findsOneWidget);
    expect(nameHasFocus(), isTrue);
    await tester.enterText(name, "Milk");
    await settle(tester);
    expect(find.text("Done"), findsOneWidget);
    await tester.enterText(name, " ");
    await settle(tester);
    expect(find.text("Done"), findsNothing);
    // A transfer is called after its account.
    await tapAndSettle(tester, find.descendant(of: sheet, matching: find.text("Transfer")));
    expect(find.text("Enter Name"), findsNothing);
    await tapAndSettle(tester, find.descendant(of: sheet, matching: find.text("Expense")));
    await tester.enterText(name, "Milk");
    await tapAndSettle(tester, key("item-amount"));
    await keypad(tester, "6.9");
    await tapAndSettle(tester, find.text("Set Amount"));
    await tapAndSettle(tester, find.text("Done"));
    await addItem(tester, "Bread", "10");
    expect({for (CompositeItemDraft i in draftOf(tester).items) i.name: i.amount}, {"Milk": -6.9, "Bread": -10.0});
    expect(amountOf("not-itemized", "67.30"), findsOneWidget);
    expect(find.text("rest"), findsNothing);
  });

  testWidgets('budgets that differ select nothing on the page and show on the items', (tester) async {
    await seed(tester);
    Transaction before = await shop(tester);
    await pumpAndOpen(tester, (context) => openSplitEditor(context, before));
    await addItem(tester, "Milk", "4.2");
    await tapAndSettle(tester, find.text("Milk"));
    await tapAndSettle(
        tester, find.descendant(of: find.byType(CompositeItemSheet), matching: find.text("Ski trip")));
    await tapAndSettle(tester, find.text("Done"));
    expect(
        find.descendant(of: find.byType(TransactionItemRow), matching: find.text("Ski trip")), findsOneWidget);
    SelectAddedBudget row = tester.widget(find.byType(SelectAddedBudget));
    expect((row.selectedBudgetPk, row.severalSelected), (null, true));

    // The amount that is not itemized shows what it has too, when that is not what the page shows.
    TransactionItems items = tester.widget<TransactionItemsBox>(find.byType(TransactionItemsBox)).items;
    items.draft.newItemGoalAndBudgets = (objectiveFk: null, manualBudgetFk: "ski", budgetFksExclude: null);
    items.draft.items.single.manualBudgetFk = null;
    items.tookReceipt();
    await settle(tester);
    expect(find.descendant(of: find.byType(TransactionItemRow), matching: find.text("Ski trip")), findsNothing);
    expect(find.descendant(of: key("not-itemized"), matching: find.text("Ski trip")), findsOneWidget);

    // Choosing it on the page gives it to all, and no chip is left.
    await tapAndSettle(tester, find.text("Ski trip").first);
    expect(find.descendant(of: find.byType(TransactionItemRow), matching: find.text("Ski trip")), findsNothing);
    expect(find.descendant(of: key("not-itemized"), matching: find.text("Ski trip")), findsNothing);
    expect(draftOf(tester).newItemGoalAndBudgets?.manualBudgetFk, "ski");
    expect(draftOf(tester).items.single.manualBudgetFk, "ski");
    row = tester.widget(find.byType(SelectAddedBudget));
    expect((row.selectedBudgetPk, row.severalSelected), ("ski", false));
  });

  testWidgets('the other tab turns every item around, and the total follows the items', (tester) async {
    await seed(tester);
    Transaction before = await shop(tester);
    await pumpAndOpen(tester, (context) => openSplitEditor(context, before));
    await addItem(tester, "Milk", "4.2");
    await tapAndSettle(
        tester, find.descendant(of: find.byType(IncomeExpenseTabSelector), matching: find.text("Income")));
    expect(draftOf(tester).items.single.amount, 4.2);
    expect(draftOf(tester).total, 84.2);
    await tapAndSettle(
        tester, find.descendant(of: find.byType(IncomeExpenseTabSelector), matching: find.text("Expense")));
    expect(draftOf(tester).items.single.amount, -4.2);

    await tapAndSettle(tester, key("keep-total"));
    expect(amountOf("transaction-amount", "4.20"), findsOneWidget);
    expect(amountOf("transaction-amount", "84.20"), findsNothing);
    await tapAndSettle(tester, key("keep-total"));
    expect(amountOf("transaction-amount", "84.20"), findsOneWidget);
  });

  testWidgets('items without a category give the reason on the button', (tester) async {
    await seed(tester);
    await pumpAndOpen(tester, openAddPage);
    await tapAndSettle(tester, find.text("More Options"));
    await tapAndSettle(tester, key("split-into-items"));
    await tapAndSettle(tester, key("add-item"));
    await tester.enterText(
        find.descendant(of: find.byType(CompositeItemSheet), matching: find.byType(TextField)).first, "Milk");
    await settle(tester);
    expect(find.text("An item needs a category"), findsOneWidget);
    expect(find.text("Done"), findsNothing);
    await tapAndSettle(tester, find.text("Cancel"));

    // A scanned item can come without one.
    TransactionItems items = tester.widget<TransactionItemsBox>(find.byType(TransactionItemsBox)).items;
    items.draft.items.add(CompositeItemDraft(name: "Milk", amount: -4.2, kind: CompositeItemKind.expense));
    items.tookReceipt();
    await settle(tester);
    expect(find.descendant(of: key("save-transaction"), matching: find.text("An item needs a category")),
        findsOneWidget);
    await tapAndSettle(tester, key("save-transaction"));
    expect(find.byType(AddTransactionPage), findsOneWidget);
    expect(await rows(tester), hasLength(1));
  });

  testWidgets('clearing the amount of an income keeps it an income', (tester) async {
    await seed(tester);
    Transaction before = await shop(tester);
    await pumpAndOpen(tester, (context) => openSplitEditor(context, before));
    await tapAndSettle(
        tester, find.descendant(of: find.byType(IncomeExpenseTabSelector), matching: find.text("Income")));
    TransactionItems items = tester.widget<TransactionItemsBox>(find.byType(TransactionItemsBox)).items;
    items.draft.items.add(CompositeItemDraft(
        name: "Tax", amount: -5, kind: CompositeItemKind.expense, categoryPk: "food"));
    items.tookReceipt();
    await settle(tester);
    await tapAndSettle(tester, key("transaction-amount"));
    for (int i = 0; i < 6; i++) {
      await tester.tap(find.byIcon(Icons.backspace_rounded));
      await tester.pump();
    }
    await keypad(tester, "600");
    await tapAndSettle(tester, find.text("Set Amount"));
    expect((items.total, items.income), (600, true));
    expect(tester.widget<IncomeExpenseTabSelector>(find.byType(IncomeExpenseTabSelector)).initialTabIsIncome,
        isTrue);
    expect(amountOf("not-itemized", "605"), findsOneWidget);
  });

  testWidgets('an amount that passes the sum of the items while it is typed changes nothing else', (tester) async {
    await seed(tester);
    Transaction before = await shop(tester);
    await pumpAndOpen(tester, (context) => openSplitEditor(context, before));
    await addItem(tester, "Milk", "4.2");
    TransactionItems items = tester.widget<TransactionItemsBox>(find.byType(TransactionItemsBox)).items;
    // The amount that is not itemized is in a budget of its own.
    items.draft.newItemGoalAndBudgets = (objectiveFk: null, manualBudgetFk: "ski", budgetFksExclude: null);
    items.draft.newItemTagPks = ["own"];
    items.tookReceipt();
    await settle(tester);
    await tapAndSettle(tester, key("transaction-amount"));
    for (int i = 0; i < 5; i++) {
      await tester.tap(find.byIcon(Icons.backspace_rounded));
      await tester.pump();
    }
    await keypad(tester, "4.25");
    await tapAndSettle(tester, find.text("Set Amount"));
    expect(items.total, -4.25);
    expect(items.draft.newItemGoalAndBudgets?.manualBudgetFk, "ski");
    expect(items.draft.newItemTagPks, ["own"]);
  });

  testWidgets('a scan asks before it replaces items', (tester) async {
    await seed(tester);
    Transaction before = await shop(tester);
    await pumpAndOpen(tester, (context) => openSplitEditor(context, before));
    await addItem(tester, "Milk", "4.2");
    await tapAndSettle(tester, key("scan-receipt"));
    expect(find.text("Replace the Item?"), findsOneWidget);
    await tapAndSettle(tester, find.text("Cancel"));
    await addItem(tester, "Bread", "3");
    await tapAndSettle(tester, key("scan-receipt"));
    expect(find.text("Replace the 2 Items?"), findsOneWidget);
    await tapAndSettle(tester, find.text("Cancel"));
    expect(draftOf(tester).items, hasLength(2));
  });

  testWidgets('the amount step has Split beside the button that saves', (tester) async {
    await seed(tester);
    await pumpAndOpen(
        tester,
        (context) => Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => AddTransactionPage(routesToPopAfterDelete: RoutesToPopAfterDelete.None),
            )),
        settings: {
          "askForTransactionTitle": false,
          "askForTransactionCategory": false,
          "askForTransactionAmount": true,
          "addTransactionAfterPrompts": true,
        });
    expect(find.byType(SelectAmount), findsOneWidget);
    await keypad(tester, "30");
    Rect split = tester.getRect(key("amount-second"));
    Rect save = tester.getRect(find.text("Add Transaction").last);
    expect(split.right, lessThan(save.left));
    expect((split.center.dy - save.center.dy).abs(), lessThan(4));
    await tapAndSettle(tester, key("amount-second"));
    expect(find.byType(SelectAmount), findsNothing);
    expect(draftOf(tester).total, -30);
    expect(await rows(tester), hasLength(1));
  });

  testWidgets('a long receipt shows all of its items', (tester) async {
    await seed(tester);
    Transaction before = await shop(tester);
    await pumpAndOpen(tester, (context) => openSplitEditor(context, before));
    for (int i = 0; i < 9; i++) {
      draftOf(tester).items.add(CompositeItemDraft(
          name: "Item $i", amount: -1, kind: CompositeItemKind.expense, categoryPk: "food"));
    }
    tester.widget<TransactionItemsBox>(find.byType(TransactionItemsBox)).items.tookReceipt();
    await settle(tester);
    expect(find.byType(TransactionItemRow), findsNWidgets(9));
    expect(appStateSettings["selectedWalletPk"], "card");
  });
}
