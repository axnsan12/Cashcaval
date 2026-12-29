import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/exchangeRateHistory.dart';
import 'package:budget/struct/settings.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart' show DateTimeRange;
import 'package:flutter_test/flutter_test.dart';

import 'helpers/widget_harness.dart';

// The linked transactions plan's worked examples 1, 2, 4 and 5, through the real total queries, with
// "Count with the Purchase" on and off. Primary currency RON; a RON card "0" and a EUR card "1".
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;
  late AllWallets allWallets;

  Future<void> addRow(String pk, double amount, DateTime date,
          {String category = "clothing",
          String wallet = "0",
          String? linkedTo,
          TransactionLinkType? type}) =>
      db.into(db.transactions).insert(TransactionsCompanion.insert(
            transactionPk: Value(pk),
            name: pk,
            amount: amount,
            note: "",
            categoryFk: category,
            walletFk: Value(wallet),
            dateCreated: Value(date),
            income: Value(amount > 0),
            paid: Value(true),
            linkedTransactionFk: Value(linkedTo),
            linkType: Value(type),
          ));

  setUp(() async {
    await loadTestSettings({
      "selectedWalletPk": "0",
      "exchangeRatesByDate": true,
      "cachedCurrencyExchange": {"eur": 0.9, "ron": 4.5},
    });
    db = FinanceDatabase(NativeDatabase.memory());
    global.database = db;
    for ((String, String) wallet in [("0", "ron"), ("1", "eur")]) {
      await db.into(db.wallets).insert(WalletsCompanion.insert(
            walletPk: Value(wallet.$1),
            name: wallet.$2,
            order: int.parse(wallet.$1),
            currency: Value(wallet.$2),
          ));
    }
    List<TransactionWallet> wallets = await db.select(db.wallets).get();
    allWallets = AllWallets(
        list: wallets, indexedByPk: {for (var w in wallets) w.walletPk: w});
    int order = 0;
    for (String c in ["clothing", "travel", "restaurants", "groceries", "taxes", "salary"]) {
      await db.into(db.categories).insert(CategoriesCompanion.insert(
          categoryPk: Value(c), name: c, order: order++, income: Value(c == "salary")));
    }
  });
  tearDown(() => db.close());

  DateTime monthStart(int month) => DateTime(2026, month, 1);
  DateTime monthEnd(int month) => DateTime(2026, month + 1, 0);

  // The Summary's spending or income in a category for a month, as a positive or signed total.
  Future<double> summary(String category, int month, {required bool income}) async {
    List<CategoryWithTotal> totals = await db
        .watchTotalSpentInEachCategoryInTimeRangeFromCategories(
          allWallets: allWallets,
          start: monthStart(month),
          end: monthEnd(month),
          categoryFks: null,
          categoryFksExclude: null,
          budgetTransactionFilters: null,
          memberTransactionFilters: null,
          isIncome: income,
        )
        .first;
    return totals
        .where((t) => t.category.categoryPk == category)
        .fold<double>(0, (sum, t) => sum + t.total);
  }

  // A monthly budget on one category with the default filters, which leave income out.
  Future<double> budget(String category, int month) async => (await db
          .watchTotalOfBudget(
            allWallets: allWallets,
            start: monthStart(month),
            end: monthEnd(month),
            categoryFks: [category],
            categoryFksExclude: null,
            budgetTransactionFilters: [
              BudgetTransactionFilters.defaultBudgetTransactionFilters
            ],
            memberTransactionFilters: null,
          )
          .first)!;

  // The Summary's income total for a month, all categories.
  Future<double> incomeTotal(int month) async => (await db
          .watchTotalWithCountOfWallet(
            isIncome: true,
            allWallets: allWallets,
            forcedDateTimeRange: DateTimeRange(start: monthStart(month), end: monthEnd(month)),
            followCustomPeriodCycle: true,
            onlyIncomeAndExpense: true,
            attributeLinked: linkedCountsWithOriginal(),
            itemsOnCategorySide: true,
          )
          .first)!
      .total;

  // The Transactions page header's income for a month: each row on its own date and side.
  Future<double> headerIncome(int month) async => (await db
          .watchTotalWithCountOfWallet(
            isIncome: true,
            allWallets: allWallets,
            forcedDateTimeRange: DateTimeRange(start: monthStart(month), end: monthEnd(month)),
            followCustomPeriodCycle: true,
            onlyIncomeAndExpense: true,
          )
          .first)!
      .total;

  Future<double> balance(String wallet) async =>
      (await db.watchTotalOfWalletNoConversion(wallet).first)!;

  group('example 1: a refund in the next month', () {
    setUp(() async {
      await addRow("shoes", -120, DateTime(2026, 3, 28, 12));
      await addRow("refund", 40, DateTime(2026, 4, 3, 12),
          linkedTo: "shoes", type: TransactionLinkType.refund);
    });

    test('on: it lowers March\'s spending and leaves April\'s income alone', () async {
      expect(await summary("clothing", 3, income: false), closeTo(-80, 1e-9));
      expect(await summary("clothing", 4, income: false), 0);
      expect(await summary("clothing", 4, income: true), 0);
      expect(await incomeTotal(4), 0);
      expect(await budget("clothing", 3), closeTo(-80, 1e-9));
      expect(await budget("clothing", 4), 0);
      expect(await balance("0"), closeTo(-80, 1e-9));
    });

    test('off: Cashew\'s counting, the refund is April income', () async {
      appStateSettings["linkedCountWithOriginal"] = false;
      expect(await summary("clothing", 3, income: false), closeTo(-120, 1e-9));
      expect(await summary("clothing", 4, income: true), closeTo(40, 1e-9));
      expect(await incomeTotal(4), closeTo(40, 1e-9));
      expect(await budget("clothing", 3), closeTo(-120, 1e-9));
      expect(await budget("clothing", 4), 0);
      expect(await balance("0"), closeTo(-80, 1e-9));
    });

    test('a refund on the first day of the next month still counts in the purchase\'s month',
        () async {
      await addRow("cashback", 6, DateTime(2026, 4, 1, 0, 5),
          linkedTo: "shoes", type: TransactionLinkType.cashback);
      expect(await budget("clothing", 3), closeTo(-74, 1e-9));
      expect(await budget("clothing", 4), 0);
    });
  });

  // A transfer of 500 on March 28 with a fee of 2 on that day and 3 back in April.
  for (bool on in [true, false]) {
    for (bool itemized in [false, true]) {
      test('${itemized ? "an itemized cashback" : "money back"} for a transfer is income in its own category on its own '
          'day, setting ${on ? "on" : "off"}', () async {
        appStateSettings["linkedCountWithOriginal"] = on;
        await db.into(db.categories).insert(
            CategoriesCompanion.insert(categoryPk: const Value("0"), name: "Transfers", order: 9));
        await addRow("out", -500, DateTime(2026, 3, 28, 12), category: "0");
        await addRow("fee", -2, DateTime(2026, 3, 28, 12),
            category: "taxes", linkedTo: "out", type: TransactionLinkType.fee);
        if (itemized) {
          CompositeItemDraft item(double amount) => CompositeItemDraft(
              name: "Points",
              amount: amount,
              kind: CompositeItemKind.income,
              categoryPk: "taxes",
              linkedTransactionFk: "out",
              linkType: TransactionLinkType.cashback);
          await saveComposite(db,
              CompositeDraft(name: "Points", walletPk: "0", date: DateTime(2026, 4, 3, 12), items: [item(1), item(2)]));
        } else {
          await addRow("cashback", 3, DateTime(2026, 4, 3, 12),
              category: "taxes", linkedTo: "out", type: TransactionLinkType.cashback);
        }
        expect(await summary("taxes", 3, income: false), closeTo(-2, 1e-9));
        expect(await summary("taxes", 3, income: true), 0);
        expect(await summary("taxes", 4, income: false), 0);
        expect(await summary("taxes", 4, income: true), closeTo(3, 1e-9));
        expect(await incomeTotal(3), 0);
        expect(await incomeTotal(4), closeTo(3, 1e-9));
        expect(await budget("taxes", 3), closeTo(-2, 1e-9));
        expect(await budget("taxes", 4), 0);
        expect(await balance("0"), closeTo(-499, 1e-9));
      });
    }
  }

  test('money back for a transfer converts at the rate of its own day', () async {
    await storeSnapshot(db, "2026-03-28", {"eur": 0.92, "ron": 4.554}, {"eur", "ron"});
    await storeSnapshot(db, "2026-04-03", {"eur": 0.9, "ron": 4.5}, {"eur", "ron"});
    await db.into(db.categories).insert(
        CategoriesCompanion.insert(categoryPk: const Value("0"), name: "Transfers", order: 9));
    await addRow("out", -500, DateTime(2026, 3, 28, 12), category: "0", wallet: "1");
    await addRow("cashback", 3, DateTime(2026, 4, 3, 12),
        category: "taxes", wallet: "1", linkedTo: "out", type: TransactionLinkType.cashback);
    expect(await summary("taxes", 4, income: true), closeTo(15, 1e-6));
  });

  test('example 4: an employer\'s reimbursement takes the ticket out of travel', () async {
    await addRow("ticket", -240, DateTime(2026, 3, 5, 8), category: "travel");
    await addRow("expenses", 240, DateTime(2026, 3, 20, 8),
        category: "travel", linkedTo: "ticket", type: TransactionLinkType.reimbursement);
    expect(await summary("travel", 3, income: false), 0);
    expect(await incomeTotal(3), 0);
    appStateSettings["linkedCountWithOriginal"] = false;
    expect(await summary("travel", 3, income: false), closeTo(-240, 1e-9));
    expect(await incomeTotal(3), closeTo(240, 1e-9));
  });

  test('example 5: a EUR refund converts at the purchase\'s day\'s rate', () async {
    // EUR to RON: 4.95 on March 28, 5.00 on April 3.
    await storeSnapshot(db, "2026-03-28", {"eur": 0.92, "ron": 4.554}, {"eur", "ron"});
    await storeSnapshot(db, "2026-04-03", {"eur": 0.9, "ron": 4.5}, {"eur", "ron"});
    await addRow("coat", -100, DateTime(2026, 3, 28, 12), wallet: "1");
    await addRow("coat-refund", 100, DateTime(2026, 4, 3, 12),
        wallet: "1", linkedTo: "coat", type: TransactionLinkType.refund);
    expect(await summary("clothing", 3, income: false), closeTo(0, 1e-6));
    appStateSettings["linkedCountWithOriginal"] = false;
    expect(await summary("clothing", 3, income: false), closeTo(-495, 1e-6));
    expect(await summary("clothing", 4, income: true), closeTo(500, 1e-6));
  });

  // Saves a receipt on the RON card with items of (name, signed amount, category).
  Future<String> receipt(String name, DateTime date, List<(String, double, String)> items) async {
    CompositeDraft draft = CompositeDraft(
      name: name,
      walletPk: "0",
      date: date,
      items: [
        for ((String, double, String) item in items)
          CompositeItemDraft(
            name: item.$1,
            amount: item.$2,
            kind: item.$2 > 0 ? CompositeItemKind.income : CompositeItemKind.expense,
            categoryPk: item.$3,
          ),
      ],
    );
    await saveComposite(db, draft);
    return draft.compositePk!;
  }

  for (bool on in [true, false]) {
    test('example 2: a discount on the receipt is less spending, setting ${on ? "on" : "off"}',
        () async {
      appStateSettings["linkedCountWithOriginal"] = on;
      await receipt("Supermarket", DateTime(2026, 3, 10, 12), [
        ("Groceries", -45.6, "groceries"),
        ("Loyalty discount", 3, "groceries"),
      ]);
      expect(await summary("groceries", 3, income: false), closeTo(-42.6, 1e-9));
      expect(await summary("groceries", 3, income: true), 0);
      expect(await incomeTotal(3), 0);
      expect(await budget("groceries", 3), closeTo(-42.6, 1e-9));
      expect(await balance("0"), closeTo(-42.6, 1e-9));
      // The Transactions header keeps the discount's own sign, like the list under it.
      expect(await headerIncome(3), closeTo(3, 1e-9));
    });
  }

  test('a payslip keeps its taxes as spending and its pay as income', () async {
    await receipt("Payslip", DateTime(2026, 3, 25, 9), [
      ("Gross pay", 5000, "salary"),
      ("Income tax", -500, "taxes"),
    ]);
    expect(await summary("taxes", 3, income: false), closeTo(-500, 1e-9));
    expect(await summary("salary", 3, income: true), closeTo(5000, 1e-9));
    expect(await incomeTotal(3), closeTo(5000, 1e-9));
    // A deduction filed under the pay's category lowers income instead.
    await receipt("Bonus slip", DateTime(2026, 3, 26, 9), [
      ("Bonus", 300, "salary"),
      ("Bonus tax", -30, "salary"),
    ]);
    expect(await summary("salary", 3, income: true), closeTo(5270, 1e-9));
    expect(await incomeTotal(3), closeTo(5270, 1e-9));
  });

  test('a linked item of a returns receipt follows the link and the setting', () async {
    await addRow("shoes", -120, DateTime(2026, 3, 28, 12));
    String returns = await receipt("Returns", DateTime(2026, 4, 3, 12), [
      ("Shoes back", 40, "clothing"),
      ("Bag", -5, "clothing"),
    ]);
    Transaction back = await (db.select(db.transactions)
          ..where((t) => t.compositeFk.equals(returns) & t.name.equals("Shoes back")))
        .getSingle();
    await (db.update(db.transactions)..where((t) => t.transactionPk.equals(back.transactionPk)))
        .write(const TransactionsCompanion(
            linkedTransactionFk: Value("shoes"), linkType: Value(TransactionLinkType.refund)));
    expect(await summary("clothing", 3, income: false), closeTo(-80, 1e-9));
    expect(await summary("clothing", 4, income: false), closeTo(-5, 1e-9));
    appStateSettings["linkedCountWithOriginal"] = false;
    expect(await summary("clothing", 3, income: false), closeTo(-120, 1e-9));
    expect(await summary("clothing", 4, income: true), closeTo(40, 1e-9));
    expect(await summary("clothing", 4, income: false), closeTo(-5, 1e-9));
  });
}
