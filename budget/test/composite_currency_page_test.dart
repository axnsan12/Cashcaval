import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/addTransactionPage.dart' show DateButton;
import 'package:budget/pages/compositeTransactionPage.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/widgets/compositeItemSheet.dart';
import 'package:budget/widgets/selectCurrencySheet.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart' hide Table;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// The editor of a receipt in another currency (TC-11 of docs/features/transaction-currency.md, and worked example 7).
// The currencies have no symbols here, so amounts show their codes. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final DateTime nov12 = DateTime(2026, 11, 12, 20);
  final DatedRates rates = DatedRates.fromRows(
    snapshotRows: [
      for ((String, double) day in [("2026-11-11", 4.96), ("2026-11-12", 4.97)]) ...[
        ("ron", day.$1, 4.5),
        ("eur", day.$1, 4.5 / day.$2),
      ],
    ],
    customRows: const [],
    todaysRates: const {"ron": 4.5, "eur": 4.5 / 4.97, "usd": 1.0},
  );
  final TransactionWallet euroCash =
      testWallet("euro", "Cash EUR", 2).copyWith(currency: const Value("eur"));
  final AllWallets threeWallets = AllWallets(
    list: [...testWallets, euroCash],
    indexedByPk: {...testAllWallets.indexedByPk, "euro": euroCash},
  );

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await loadAppFonts();
  });
  setUp(() async {
    await loadTestSettings({"selectedWalletPk": "card", "customNumberFormat": true});
    currentDatedRates = rates;
  });
  tearDown(() => currentDatedRates = DatedRates.empty());

  // Opens the editor on mains, drinks and a friend's dessert of 47.20, in euros unless `euros` is false. `payment` is
  // what the mains cost in another currency while the rest is in the account's.
  Future<FinanceDatabase> open(WidgetTester tester,
      {double textScale = 1, bool euros = true, TransactionCurrency? payment}) async {
    phoneScreen(tester, width: 360, height: 2400);
    FinanceDatabase db = await openTestDatabase(tester);
    await dbRun(tester, () async {
      await db.into(db.wallets).insert(WalletsCompanion.insert(
          walletPk: const Value("euro"), name: "Cash EUR", order: 2, currency: const Value("eur")));
      await db.into(db.categories).insertOnConflictUpdate(CategoriesCompanion.insert(
          categoryPk: const Value(balanceCorrectionCategoryPk), name: "Balance Correction", order: 9));
    });
    CompositeItemDraft item(String name, double amount) => CompositeItemDraft(
        name: name, amount: amount, kind: CompositeItemKind.expense, categoryPk: "food");
    CompositeDraft draft = CompositeDraft(
      name: "Casa do Rio",
      walletPk: "card",
      date: nov12,
      total: -47.2,
      currency: euros
          ? TransactionCurrency.atRate(originalAmount: -47.2, originalCurrency: "eur", rate: 4.97)
          : null,
      items: [
        item("Mains", -24.5)
          ..quantity = 2
          ..unitPrice = 12.25
          ..payment = payment,
        item("Drinks", -14.7),
        CompositeItemDraft(
            name: "Tudor's dessert",
            amount: -8,
            kind: CompositeItemKind.transfer,
            transferWalletPk: "cash"),
      ],
    );
    await pumpAndOpen(
      tester,
      (context) => pushRoute(context, CompositeTransactionPage(draft: draft)),
      textScale: textScale,
      allWallets: threeWallets,
    );
    return db;
  }

  Future<void> tapAndSettle(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await settle(tester);
  }

  List<String> shown(WidgetTester tester) => [
        for (Element e in find.byType(TextFont).evaluate())
          (e.widget as TextFont).text.replaceAll("\u00a0", " "),
      ];

  Future<List<Transaction>> save(WidgetTester tester, FinanceDatabase db) async {
    await tapAndSettle(tester, find.byKey(const ValueKey("composite-save")));
    await settle(tester);
    expect(find.byType(CompositeTransactionPage), findsNothing);
    List<Transaction> items = await dbRun(
        tester,
        () => (db.select(db.transactions)
              ..where((t) => t.compositeFk.isNotNull())
              ..orderBy([(t) => OrderingTerm.asc(t.compositeOrder)]))
            .get());
    await dismissSnackbars(tester);
    return items;
  }

  for (double textScale in [1.0, 1.5]) {
    testWidgets("the editor works in euros and says what the account pays (text scale $textScale)",
        (tester) async {
      FinanceDatabase db = await open(tester, textScale: textScale);
      List<String> texts = shown(tester);
      expect(texts, containsAll(["−47.20 EUR", "≈ 234.58 RON", "−24.50 EUR", "−14.70 EUR", "−8 EUR"]));
      expect(texts, anyElement(startsWith("1 EUR = 4.9700 RON on")));
      expect(find.byKey(const ValueKey("not-itemized")), findsNothing);
      expect(tester.takeException(), isNull);
      List<Transaction> items = await save(tester, db);
      expect(items.map((t) => t.amount), [-121.76, -73.06, -39.76]);
      expect(items.map((t) => t.originalAmount), [-24.5, -14.7, -8]);
    });
  }

  testWidgets("the sheet of a friend's share is in euros, and the other account gets lei", (tester) async {
    await open(tester);
    await tapAndSettle(tester, find.text("Tudor's dessert"));
    expect(find.descendant(of: find.byType(CompositeItemSheet), matching: find.text("−8 EUR")), findsOneWidget);
    expect(find.textContaining("≈ +39.76 RON", findRichText: true), findsOneWidget);
    expect(find.byKey(const ValueKey("edit-leg-amount")), findsNothing);
  });

  testWidgets("the pad picks the currency, and the numbers stay", (tester) async {
    FinanceDatabase db = await open(tester, euros: false);
    expect(shown(tester), containsAll(["−47.20 RON", "−24.50 RON"]));
    await tapAndSettle(tester, find.byKey(const ValueKey("composite-total")));
    await tapAndSettle(tester, find.byKey(const ValueKey("amount-currency")));
    expect(find.byType(SelectCurrencySheet), findsOneWidget);
    await tapAndSettle(
        tester, find.descendant(of: find.byType(SelectCurrencySheet), matching: find.text("EUR")).first);
    expect(find.text("≈ 234.58 RON"), findsWidgets);
    await tapAndSettle(tester, find.text("Set Amount"));
    expect(shown(tester), containsAll(["−47.20 EUR", "≈ 234.58 RON", "−24.50 EUR"]));
    List<Transaction> items = await save(tester, db);
    expect(items.map((t) => t.originalCurrency).toSet(), {"eur"});
  });

  testWidgets("a currency for the whole receipt replaces the one of an item", (tester) async {
    await open(tester,
        euros: false,
        payment: TransactionCurrency.atRate(originalAmount: -4.93, originalCurrency: "eur", rate: 4.97));
    await tapAndSettle(tester, find.byKey(const ValueKey("composite-total")));
    await tapAndSettle(tester, find.byKey(const ValueKey("amount-currency")));
    await tapAndSettle(
        tester, find.descendant(of: find.byType(SelectCurrencySheet), matching: find.text("EUR")).first);
    await tapAndSettle(tester, find.text("Set Amount"));
    tester.widget<DateButton>(find.byType(DateButton).last).setSelectedDate(DateTime(2026, 11, 11, 20));
    await settle(tester);
    expect(shown(tester), containsAll(["−47.20 EUR", "≈ 234.11 RON", "−24.50 EUR"]));
  });

  testWidgets("another account pays by its currency, and another day at its rate", (tester) async {
    FinanceDatabase db = await open(tester);
    tester.widget<DateButton>(find.byType(DateButton).last).setSelectedDate(DateTime(2026, 11, 11, 20));
    await settle(tester);
    expect(shown(tester), contains("≈ 234.11 RON"));
    await tapAndSettle(tester, find.text("Cash EUR").first);
    expect(find.byKey(const ValueKey("payment-rate-line")), findsNothing);
    expect(shown(tester), containsAll(["−47.20 EUR", "Food"]));
    List<Transaction> items = await save(tester, db);
    expect(items.map((t) => (t.amount, t.originalAmount)), [(-24.5, null), (-14.7, null), (-8, null)]);
  });

  testWidgets("without a rate it asks before it saves", (tester) async {
    currentDatedRates = DatedRates.empty();
    await open(tester, euros: false);
    await tapAndSettle(tester, find.byKey(const ValueKey("composite-total")));
    await tapAndSettle(tester, find.byKey(const ValueKey("amount-currency")));
    await tapAndSettle(
        tester, find.descendant(of: find.byType(SelectCurrencySheet), matching: find.text("EUR")).first);
    await tapAndSettle(tester, find.text("Set Amount"));
    await tapAndSettle(tester, find.byKey(const ValueKey("composite-save")));
    expect(find.byKey(const ValueKey("payment-rate-input")), findsOneWidget);
    expect(find.byType(CompositeTransactionPage), findsOneWidget);
  });
}
