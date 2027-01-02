import 'dart:convert';
import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/addTransactionPage.dart' show openCompositeDeletePopup;
import 'package:budget/pages/correctBalancePage.dart';
import 'package:budget/pages/external/reviewSelectionBar.dart';
import 'package:budget/pages/walletDetailsPage.dart' show AmountSpentEntryRow;
import 'package:budget/struct/compositeSelection.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/widgets/compositeItemSheet.dart';
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
import 'package:budget/widgets/selectedTransactionsAppBar.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionEntry/compositeRows.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart' show globalSelectedID;
import 'package:budget/widgets/transactionEntry/transactionEntryAmount.dart';
import 'package:budget/widgets/transactionItems/deleteItemized.dart';
import 'package:budget/widgets/transactionItems/itemRows.dart';
import 'package:budget/widgets/transactionsAmountBox.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// Amounts of an account while the account selected on Home has fewer decimals: every amount shows the decimals of its
// own account. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    currenciesJSON = jsonDecode(File("assets/static/generated/currencies.json").readAsStringSync());
    await loadAppFonts();
  });
  tearDownAll(() => currenciesJSON = {});

  setUp(() => loadTestSettings({
        "selectedWalletPk": "home",
        "customNumberFormat": true,
        "cachedCurrencyExchange": {"jpy": 150.0, "eur": 0.9, "btc": 0.00001},
      }));

  // Home is in yen, without decimals. "Card" has euros with two decimals, and "Cash" bitcoins with eight.
  TransactionWallet card = testWallets.first.copyWith(currency: const Value("eur"));
  TransactionWallet cash = testWallets.last.copyWith(currency: const Value("btc"), decimals: 8);
  List<TransactionWallet> accounts = [
    testWallet("home", "Main", 2).copyWith(currency: const Value("jpy"), decimals: 0),
    card,
    cash,
  ];
  AllWallets wallets =
      AllWallets(list: accounts, indexedByPk: {for (TransactionWallet w in accounts) w.walletPk: w});

  Transaction row(String wallet, double amount, {double? quantity, double? unitPrice}) => Transaction(
        transactionPk: "$wallet $amount",
        name: "Apples",
        amount: amount,
        note: "",
        categoryFk: "food",
        walletFk: wallet,
        dateCreated: DateTime(2026, 3, 4, 9),
        income: false,
        paid: true,
        skipPaid: false,
        quantity: quantity,
        unitPrice: unitPrice,
      );
  TransactionCategory food = TransactionCategory(
      categoryPk: "food", name: "Food", dateCreated: DateTime(2026), order: 0, income: false, archived: false);

  Finder amount(String text) => find.byWidgetPredicate((w) => w is TextFont && w.text == text);

  // Shows `children` below each other, after their amounts have counted up.
  Future<void> show(WidgetTester tester, List<Widget> children) async {
    phoneScreen(tester);
    await openTestDatabase(tester);
    await pumpExternalApp(tester, allWallets: wallets,
        Scaffold(body: SingleChildScrollView(child: Column(children: children))));
    await tester.pump(const Duration(seconds: 3));
    expect(tester.takeException(), isNull);
  }

  testWidgets("rows of transactions", (tester) async {
    await show(tester, [
      for (Transaction t in [row("card", -12.55), row("cash", -0.00123456), row("home", -1500)])
        TransactionEntryAmount(transaction: t, showOtherCurrency: false, unsetCustomCurrency: false),
    ]);
    for (String text in ["€12.55", "₿0.00123456", "¥1,500"]) {
      expect(amount(text), findsOneWidget);
    }
  });

  testWidgets("rows of itemized transactions, and their unit prices", (tester) async {
    List<TransactionWithCategory> items = [
      TransactionWithCategory(
          category: food, transaction: row("card", -2.5, quantity: 2, unitPrice: 1.25), objectiveLoan: null),
    ];
    await show(tester, [
      CompositeHeaderRow(
        compositePk: "market",
        name: "Market",
        category: food,
        listedItems: items,
        shownItems: items,
        itemCount: 2,
        composites: const AllComposites(
          byPk: {},
          totals: {"market": -12.55},
          itemCounts: {},
          categoryByComposite: {},
          itemByLegPk: {},
        ),
        expanded: true,
        onToggle: () {},
      ),
      CompositeItemRow(
          item: items.single.transaction, category: food, mainCategoryPk: "food", lastItem: true),
    ]);
    expect(amount("€2.50"), findsNWidgets(2));
    expect(find.textContaining("-€12.55", findRichText: true), findsOneWidget);
    expect(find.textContaining("× €1.25", findRichText: true), findsOneWidget);
  });

  CompositeItemDraft apples() => CompositeItemDraft(
      name: "Apples",
      amount: -2.5,
      quantity: 2,
      unitPrice: 1.25,
      kind: CompositeItemKind.expense,
      categoryPk: "food");

  testWidgets("the unit price of an item on the edit page", (tester) async {
    await show(tester, [
      TransactionItemRow(
        index: 0,
        item: apples(),
        category: food,
        mainCategoryPk: "food",
        account: card,
        currency: "eur",
        decimals: 2,
        onTap: () {},
      ),
    ]);
    expect(find.textContaining("× €1.25", findRichText: true), findsOneWidget);
  });

  testWidgets("the unit price on the item sheet", (tester) async {
    phoneScreen(tester);
    await openTestDatabase(tester);
    await pumpAndOpen(
        tester,
        allWallets: wallets,
        (context) => openCompositeItemSheet(context,
            item: apples(),
            draft: CompositeDraft(walletPk: "card", date: DateTime(2026, 3, 4), items: []),
            isNew: false));
    expect(
        tester
            .widget<TextFont>(find.descendant(
                of: find.byKey(const ValueKey("item-unit-price")), matching: find.byType(TextFont)))
            .text,
        "€1.25");
    expect(tester.takeException(), isNull);
  });

  testWidgets("the totals of an account", (tester) async {
    Stream<TotalWithCount?> total(double total) => Stream.value(TotalWithCount(total: total, count: 3));
    await show(tester, [
      AmountSpentEntryRow(
        openPage: Container(),
        textColor: Colors.black,
        label: "Expense",
        totalWithCountStream: total(-12.55),
        account: card,
      ),
      TransactionsAmountBox(
        label: "Account Total",
        totalWithCountStream: total(0.05123456),
        textColor: Colors.black,
        currencyKey: "btc",
        decimals: 8,
        addCurrencyName: false,
      ),
    ]);
    expect(amount("€12.55"), findsOneWidget);
    expect(amount("₿0.05123456"), findsOneWidget);
  });

  testWidgets("the difference on the Correct Balance page", (tester) async {
    phoneScreen(tester);
    await openTestDatabase(tester);
    await pumpAndOpen(tester, allWallets: wallets,
        (context) => pushRoute(context, CorrectBalancePage(wallet: card, initialNewTotal: 12.55)));
    await tester.pump(const Duration(seconds: 1));
    // The difference from an empty account, and the new total.
    expect(amount("€12.55"), findsNWidgets(2));
  });

  for (double textScale in [1, 1.5]) {
    testWidgets("both totals of the Correct Balance page end in line at text scale $textScale", (tester) async {
      phoneScreen(tester, width: 360);
      await openTestDatabase(tester);
      await pumpAndOpen(
          tester,
          textScale: textScale,
          allWallets: wallets,
          (context) => pushRoute(context, CorrectBalancePage(wallet: card, initialNewTotal: 1250.55)));
      await tester.pump(const Duration(seconds: 1));
      double end(String text) =>
          tester.getRect(find.byWidgetPredicate((w) => w is TextFont && w.text == text && w.fontSize == 24)).right;
      expect(end("€0"), end("€1,250.55"));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets("the total of selected bank rows", (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    late (ExternalTransaction, ExternalAccount) bankRow;
    await dbRun(tester, () async {
      ExternalAccount account = await db.externalAccountsDao.createAccount(
        walletPk: "card",
        currency: "eur",
        name: "Meridian Card",
        kind: ExternalAccountKind.card,
        matchFrom: DateTime(2026, 1, 1),
      );
      ExternalSource source = await db.externalAccountsDao
          .sourceOfKind(account.externalAccountPk, ExternalSourceKind.statement, label: "Statements");
      await seedRow(db, source, "source row", "bank row", -12.55);
      bankRow = ((await db.externalAccountsDao.getTransaction("bank row"))!, account);
    });
    await pumpExternalApp(tester, allWallets: wallets,
        Stack(children: [ReviewSelectionBar(rows: [bankRow], busy: false, onClear: () {}, actions: const [])]));
    await tester.pump(const Duration(seconds: 1));
    expect(amount("−€12.55"), findsOneWidget);
  });

  // Saves a receipt with two items, and a transfer to the account in bitcoins.
  Future<List<Transaction>> receipt(WidgetTester tester, FinanceDatabase db) => dbRun(tester, () async {
        for (TransactionWallet w in [card, cash]) {
          await db.update(db.wallets).replace(w);
        }
        await db.into(db.categories).insert(
            CategoriesCompanion.insert(categoryPk: const Value("0"), name: "Transfer", order: 1));
        String? pk = await saveComposite(
            db,
            CompositeDraft(name: "Market", walletPk: "card", date: DateTime(2026, 3, 4), items: [
              apples(),
              CompositeItemDraft(
                  name: "Bread", amount: -4.05, kind: CompositeItemKind.expense, categoryPk: "food"),
              CompositeItemDraft(
                  amount: -6,
                  kind: CompositeItemKind.transfer,
                  transferWalletPk: "cash",
                  legAmount: 0.00006543),
            ]));
        return itemsOf(db, pk!);
      });

  testWidgets("the question before a part of a receipt goes", (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    List<Transaction> items = await receipt(tester, db);
    CompositeSelection selection = await dbRun(
        tester, () => readSelection(db, items.where((t) => t.name == "Bread").toList()));
    await pumpAndOpen(tester, allWallets: wallets,
        (context) async => openCompositeDeletePopup(context, selection, title: "Delete?"));
    expect(find.textContaining("€8.50", findRichText: true), findsOneWidget);
  });

  testWidgets("the question before a whole receipt goes", (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    List<Transaction> items = await receipt(tester, db);
    await pumpAndOpen(
        tester,
        allWallets: wallets,
        (context) => deleteItemizedPopup(context, items.first,
            linked: [], routesToPopAfterDelete: RoutesToPopAfterDelete.None));
    expect(find.textContaining("₿0.00006543", findRichText: true), findsOneWidget);
  });

  testWidgets("the total of selected transactions", (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    List<Transaction> items = await receipt(tester, db);
    globalSelectedID.value["account"] = [items.first.transactionPk];
    addTearDown(() => globalSelectedID.value.remove("account"));
    await pumpExternalApp(tester, allWallets: wallets,
        Stack(children: [SelectedTransactionsAppBar(pageID: "account", account: card)]));
    await tester.pump(const Duration(seconds: 1));
    expect(amount("-€2.50"), findsOneWidget);
  });
}
