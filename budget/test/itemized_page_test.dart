import 'package:budget/database/tables.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/openTransaction.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/widgets/compositeItemSheet.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/navigationFramework.dart' show navigatorKey, snackbarKey;
import 'package:budget/widgets/transactionItems/itemRows.dart';
import 'package:budget/widgets/transactionItems/itemsBox.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:budget/database/searchFunctions.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/itemized_page.dart';
import 'helpers/settle_io.dart';
import 'helpers/widget_harness.dart';

// A saved transaction with items on the edit page (docs/features/transaction-editor.md, TE-05 to TE-11).
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;
  final DateTime when = DateTime(2026, 3, 3, 18, 20);
  TransactionWallet wallet(String pk, String name) => TransactionWallet(
      walletPk: pk, name: name, colour: "#ff0000", dateCreated: DateTime(2026), order: 0, currency: "usd", decimals: 2, archived: false);
  final List<TransactionWallet> accounts = [wallet("card", "Card"), wallet("pending", "Pending")];

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await loadAppFonts();
  });

  CompositeItemDraft item(String name, double amount, {String category = "food", String note = "", String? budget}) =>
      CompositeItemDraft(
          name: name,
          amount: amount,
          kind: amount > 0 ? CompositeItemKind.income : CompositeItemKind.expense,
          categoryPk: category,
          note: note,
          manualBudgetFk: budget);

  // Saves a bill with the items, opens the edit page on it, and returns its key.
  Future<String> open(WidgetTester tester, List<CompositeItemDraft> items,
      {double? total,
      String note = "",
      CompositeSchedule schedule = const CompositeSchedule(),
      bool paid = true,
      String? itemNamed,
      Future<void> Function()? before}) async {
    db = FinanceDatabase(NativeDatabase.memory(setup: registerSearchFunctions));
    global.database = db;
    await loadTestSettings({"selectedWalletPk": "card", "canShowTransactionActionButtonTip": false, "exchangeRatesByDate": false});
    late String pk;
    String? itemPk;
    await tester.runAsync(() async {
      for (TransactionWallet w in accounts) {
        await db.into(db.wallets).insert(WalletsCompanion.insert(walletPk: Value(w.walletPk), name: w.name, order: 0, currency: const Value("usd")));
      }
      int order = 0;
      for ((String, String) c in [("0", "Balance Correction"), ("food", "Food"), ("home", "Home")]) {
        await db.into(db.categories).insert(CategoriesCompanion.insert(categoryPk: Value(c.$1), name: c.$2, order: order++));
      }
      await db.into(db.budgets).insert(BudgetsCompanion.insert(
          budgetPk: const Value("ski"), name: "Ski trip", amount: 500, startDate: DateTime(2026), endDate: DateTime(2027), periodLength: 1, order: 0, addedTransactionsOnly: const Value(true)));
      await before?.call();
      pk = (await saveComposite(
          db,
          CompositeDraft(
              name: "FreshMart", note: note, walletPk: "card", date: when, total: total, categoryPk: "food", items: items, schedule: schedule, paid: paid)))!;
      if (itemNamed != null) {
        itemPk = (await itemsOf(db, pk)).firstWhere((t) => t.name == itemNamed).transactionPk;
      }
    });
    tester.view.physicalSize = const Size(360, 2600);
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
            Provider<AllWallets>.value(value: AllWallets(list: accounts, indexedByPk: {for (TransactionWallet w in accounts) w.walletPk: w})),
            Provider<AllTags>.value(value: AllTags(list: [], byTransactionPk: {})),
            Provider<AllPeople>.value(value: AllPeople(list: [], byTransactionPk: {})),
          ],
          child: MaterialApp(
            navigatorKey: navigatorKey,
            localizationsDelegates: context.localizationDelegates,
            supportedLocales: context.supportedLocales,
            locale: context.locale,
            builder: (context, child) => Stack(children: [child!, GlobalSnackbar(key: snackbarKey)]),
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                    onPressed: () => openCompositeEditor(context, pk, itemPk: itemPk), child: const Text("open")),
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
    return pk;
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pump();
    await tester.tap(finder);
    await settle(tester);
  }

  Future<void> choose(WidgetTester tester, String entry) async {
    await tap(tester, find.byIcon(Icons.more_vert_rounded));
    await tap(tester, find.text(entry));
  }

  Future<void> save(WidgetTester tester) async {
    await tap(tester, saveButton);
    await settleIo(tester, until: disappears(find.byType(AddTransactionPage)));
  }

  Future<List<Transaction>> rows(WidgetTester tester) async => (await tester.runAsync(() =>
      (db.select(db.transactions)..orderBy([(t) => OrderingTerm.asc(t.compositeOrder), (t) => OrderingTerm.asc(t.name)])).get()))!;

  Finder key(String name) => find.byKey(ValueKey(name));

  testWidgets('opens with its items, and leaving it untouched asks nothing and changes nothing', (tester) async {
    await open(tester, [item("Milk", -6.4), item("Soap", -6.9, category: "home")], total: -84.2);
    List<Transaction> before = await rows(tester);
    expect(find.text("Edit Transaction"), findsWidgets);
    expect(find.byType(TransactionItemRow), findsNWidgets(2));
    expect(find.text("2 items · 2 categories"), findsOneWidget);
    expect(find.descendant(of: key("not-itemized"), matching: find.textContaining("70.90")), findsOneWidget);
    expect(find.text("rest"), findsNothing);
    expect(find.descendant(of: key("transaction-amount"), matching: find.textContaining("84.20")), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.text("Discard Changes?"), findsNothing);
    expect(find.byType(AddTransactionPage), findsNothing);
    expect(await rows(tester), before);
  });

  testWidgets('a tapped item opens its sheet over the page', (tester) async {
    await open(tester, [item("Milk", -6.4), item("Soap", -6.9)], itemNamed: "Soap");
    expect(find.byType(CompositeItemSheet), findsOneWidget);
    expect(find.descendant(of: find.byType(CompositeItemSheet), matching: find.text("Soap")), findsWidgets);
  });

  testWidgets('a budget of the page goes on every saved item, and a change asks before it is lost', (tester) async {
    String pk = await open(tester, [item("Milk", -6.4), item("Soap", -6.9)], total: -84.2);
    await tap(tester, find.text("Ski trip"));
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.text("Discard Changes?"), findsOneWidget);
    await tap(tester, find.text("Cancel"));
    await save(tester);
    List<Transaction> after = (await tester.runAsync(() => itemsOf(db, pk)))!;
    expect(after, hasLength(3));
    expect({for (Transaction t in after) t.sharedReferenceBudgetPk}, {"ski"});
  });

  testWidgets('merging lists the items in the note, saves nothing by itself, and can be undone', (tester) async {
    String pk = await open(
        tester, [item("Milk", -6.4, note: "2 l"), item("Soap", -6.9, category: "home", budget: "ski")],
        total: -84.2, note: "Card 4");
    List<Transaction> before = await rows(tester);
    await choose(tester, "Merge Items");
    expect(find.text("Merge 2 Items Into One Transaction?"), findsOneWidget);
    expect(find.text("3 lines"), findsOneWidget);
    expect(find.text("Items have different budgets. None is kept."), findsOneWidget);
    await tap(tester, key("merge-confirm"));
    expect(find.byType(TransactionItemsBox), findsNothing);
    expect(find.textContaining("Soap · Home · "), findsOneWidget);
    expect(await rows(tester), before);

    // The same items come back, and the note is the one from before.
    await choose(tester, "Split into Items");
    expect(find.byType(TransactionItemRow), findsNWidgets(2));
    expect(find.textContaining("Soap · Home · "), findsNothing);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.text("Discard Changes?"), findsNothing);
    expect(find.byType(AddTransactionPage), findsNothing);

    await tester.tap(find.text("open"));
    await settle(tester);
    String restPk = before.firstWhere((t) => t.name == "").transactionPk;
    await choose(tester, "Merge Items");
    await tap(tester, key("merge-confirm"));
    await save(tester);
    Transaction merged = (await rows(tester)).single;
    expect((merged.transactionPk, merged.name, merged.amount, merged.compositeFk, merged.categoryFk, merged.dateCreated),
        (restPk, "FreshMart", -84.2, null, "food", when));
    expect(merged.note, startsWith("Card 4\nMilk · Food · "));
    expect(merged.note, contains("\n2 l\nSoap · Home · "));
    expect(await tester.runAsync(() => loadCompositeDraft(db, pk)), isNull);
  });

  testWidgets('a saved transfer stays a transfer after the merge', (tester) async {
    await open(tester, [
      item("My share", -45),
      CompositeItemDraft(amount: -135, kind: CompositeItemKind.transfer, transferWalletPk: "pending"),
    ], total: -180);
    await choose(tester, "Merge Items");
    expect(find.textContaining("The transfer to Pending"), findsOneWidget);
    await tap(tester, key("merge-list-items"));
    await tap(tester, key("merge-confirm"));
    expect(find.descendant(of: key("transaction-amount"), matching: find.textContaining("45")), findsOneWidget);
    await save(tester);
    List<Transaction> after = await rows(tester);
    expect({for (Transaction t in after) (t.amount, t.categoryFk)}, {(-45.0, "food"), (-135.0, "0"), (135.0, "0")});
    expect([for (Transaction t in after) t.compositeFk], everyElement(isNull));
    expect(after.firstWhere((t) => t.amount == -45).note, "");
  });

  testWidgets('without its last item it becomes a plain transaction', (tester) async {
    await open(tester, [item("Milk", -6.4), item("Soap", -6.9)], total: -84.2);
    for (String name in ["Milk", "Soap"]) {
      await tap(tester, find.text(name));
      await tap(tester, find.text("Delete Item"));
    }
    expect(find.text("0 items"), findsOneWidget);
    await save(tester);
    Transaction left = (await rows(tester)).single;
    expect((left.amount, left.compositeFk, left.name), (-84.2, null, "FreshMart"));
  });

  testWidgets('the bin deletes the transaction with all of its items', (tester) async {
    await open(tester, [item("Milk", -6.4), item("Soap", -6.9)]);
    await tap(tester, find.byIcon(Icons.delete_rounded));
    expect(find.textContaining("with 2 items?"), findsOneWidget);
    await tap(tester, find.text("Delete"));
    await settleIo(tester, until: disappears(find.byType(AddTransactionPage)));
    expect(await rows(tester), isEmpty);
  });

  testWidgets('Duplicate and Edit opens a copy with items of its own', (tester) async {
    String pk = await open(tester, [item("Milk", -6.4), item("Soap", -6.9)], total: -84.2);
    await choose(tester, "Duplicate and Edit");
    await settleIo(tester, until: () async => (await rows(tester)).length == 6);
    await settle(tester);
    expect(find.byType(TransactionItemRow), findsNWidgets(2));
    AddTransactionPage page = tester.widget(find.byType(AddTransactionPage));
    expect(page.transaction!.transactionPk, isNot(wholeCompositeKey(pk)));
    expect(draftOnPage(tester).notItemized, closeTo(-70.9, 1e-9));
    await dismissSnackbars(tester);
  });

  testWidgets('a due bill is paid from the page, with all of its items', (tester) async {
    String pk = await open(tester, [item("Plan", -45), item("TV", -20)],
        paid: false, schedule: const CompositeSchedule(type: TransactionSpecialType.upcoming));
    expect(key("transaction-action"), findsOneWidget);
    await tap(tester, key("transaction-action"));
    await tap(tester, find.text("Pay").last);
    await settle(tester);
    List<Transaction> after = (await tester.runAsync(() => itemsOf(db, pk)))!;
    expect({for (Transaction t in after) (t.name, t.paid)}, {("Plan", true), ("TV", true)});
    await dismissSnackbars(tester);
  });

  // Milk pays back the coffee. The soap pays back `soapFor`, or nothing when that is null.
  Future<String> openMoneyBack(WidgetTester tester, String? soapFor) => open(
        tester,
        [
          item("Milk", 6.4)
            ..linkedTransactionFk = "coffee"
            ..linkType = TransactionLinkType.refund,
          item("Soap", 6.9)
            ..linkedTransactionFk = soapFor
            ..linkType = soapFor == null ? null : TransactionLinkType.refund,
        ],
        total: 20,
        before: () async {
          for (String pk in ["coffee", "tea"]) {
            await db.into(db.transactions).insert(TransactionsCompanion.insert(
                transactionPk: Value(pk), name: pk, amount: -50, note: "", categoryFk: "food",
                walletFk: const Value("card"), dateCreated: Value(DateTime(2026, 3, 1)), income: const Value(false), paid: const Value(true)));
          }
        },
      );

  for (String? soapFor in ["tea", null]) {
    testWidgets(
        'items ${soapFor == null ? "with and without a link" : "that pay back different purchases"} keep their links, '
        'and the page has none', (tester) async {
      String pk = await openMoneyBack(tester, soapFor);
      expect(key("item-link-chip"), findsNWidgets(soapFor == null ? 1 : 2));
      expect(key("main-transaction").hitTestable(), findsNothing);
      await tester.enterText(find.widgetWithText(TextField, "FreshMart"), "Fresh");
      await settle(tester);
      await save(tester);
      List<Transaction> after = (await tester.runAsync(() => itemsOf(db, pk)))!;
      expect({for (Transaction t in after) t.name: t.linkedTransactionFk},
          {"Milk": "coffee", "Soap": soapFor, "": null});
      await dismissSnackbars(tester);
    });
  }

  testWidgets('money back for several items opens the add page with a linked item each', (tester) async {
    await open(tester, [item("Milk", -6.4), item("Soap", -6.9)]);
    await choose(tester, "Refund Items");
    expect(find.text("Milk"), findsWidgets);
    await tap(tester, find.text("Milk").last);
    await tap(tester, find.text("Soap").last);
    await tap(tester, key("refund-items-confirm"));
    AddTransactionPage page = tester.widget(find.byType(AddTransactionPage).last);
    expect(page.transaction, isNull);
    CompositeDraft draft = page.startWithItems!.draft!;
    expect([for (CompositeItemDraft i in draft.items) (i.name, i.amount, i.linkType)],
        [("Milk", 6.4, TransactionLinkType.refund), ("Soap", 6.9, TransactionLinkType.refund)]);
  });
}
