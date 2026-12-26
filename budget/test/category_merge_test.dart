import 'dart:convert';
import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/budgetHistory.dart';
import 'package:budget/struct/budgetHistoryStorage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/passing_time.dart';
import 'helpers/sync_harness.dart';
import 'helpers/widget_harness.dart';

// Merging a category into another keeps what named it: budgets, category limits, rename rules and
// notification templates.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;

  Future<void> addCategories(FinanceDatabase db) async {
    for ((String, String?) c in [
      ("food", null),
      ("dining", null),
      ("travel", null),
      ("snacks", "food"),
      ("lunch", "dining"),
      ("dinner", "dining"),
    ]) {
      await db.into(db.categories).insert(CategoriesCompanion.insert(
          categoryPk: Value(c.$1), name: c.$1, order: 0, mainCategoryPk: Value(c.$2)));
    }
  }

  Future<void> addBudget(FinanceDatabase db, String pk,
          {List<String>? counted, List<String>? leftOut, bool absolute = true}) =>
      db.into(db.budgets).insert(BudgetsCompanion.insert(
            budgetPk: Value(pk),
            name: pk,
            amount: 1000,
            startDate: DateTime(2026, 6),
            endDate: DateTime(2026, 7),
            periodLength: 1,
            order: 0,
            categoryFks: Value(counted),
            categoryFksExclude: Value(leftOut),
            isAbsoluteSpendingLimit: Value(absolute),
          ));

  Future<void> addLimit(FinanceDatabase db, String budget, String category, double amount,
          {String wallet = "0"}) =>
      db.into(db.categoryBudgetLimits).insert(CategoryBudgetLimitsCompanion.insert(
            categoryLimitPk: Value("$budget-$category"),
            budgetFk: budget,
            categoryFk: category,
            amount: amount,
            walletFk: Value(wallet),
          ));

  Future<void> spend(String category, double amount, {String? sub}) =>
      db.into(db.transactions).insert(TransactionsCompanion.insert(
            transactionPk: Value("$category$amount"),
            name: "",
            amount: -amount,
            note: "",
            categoryFk: category,
            subCategoryFk: Value(sub),
            dateCreated: Value(DateTime(2026, 6, 10)),
            paid: const Value(true),
          ));

  Future<double> spent(String budgetPk) async {
    Budget budget = await db.getBudgetInstance(budgetPk);
    double? total = await db
        .watchTotalOfBudget(
          allWallets: await allWalletsOf(db),
          start: DateTime(2026, 6),
          end: DateTime(2026, 7),
          categoryFks: budget.categoryFks,
          categoryFksExclude: budget.categoryFksExclude,
          budgetTransactionFilters: null,
          memberTransactionFilters: null,
        )
        .first;
    return (total ?? 0).abs();
  }

  Future<Map<String, double>> limits(FinanceDatabase db, String budget) async => {
        for (CategoryBudgetLimit l in await (db.select(db.categoryBudgetLimits)
              ..where((l) => l.budgetFk.equals(budget)))
            .get())
          l.categoryFk: l.amount
      };

  Future<void> merge(FinanceDatabase db, String from, String to) async =>
      db.mergeAndDeleteCategory(
          await db.getCategoryInstance(from), await db.getCategoryInstance(to));

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  setUp(() async {
    await loadTestSettings({
      "selectedWalletPk": "0",
      "exchangeRatesByDate": false,
      "cachedCurrencyExchange": {"eur": 0.8, "ron": 4.0},
    });
    db = FinanceDatabase(NativeDatabase.memory());
    global.database = db;
    for ((String, String) wallet in [("0", "ron"), ("1", "eur")]) {
      await db.into(db.wallets).insert(WalletsCompanion.insert(
          walletPk: Value(wallet.$1), name: wallet.$1, order: 0, currency: Value(wallet.$2)));
    }
    await addCategories(db);
  });
  tearDown(() => db.close());

  group('a budget', () {
    test('for the merged category goes on counting it', () async {
      await spend("food", 40);
      await spend("travel", 5);
      await addBudget(db, "b", counted: ["food", "travel"]);
      expect(await spent("b"), 45);
      await merge(db, "food", "dining");
      expect(await spent("b"), 45);
      expect((await db.getBudgetInstance("b")).categoryFks, ["dining", "travel"]);
    });

    test('for both categories names the one that is left once', () async {
      await spend("food", 40);
      await spend("dining", 20);
      await addBudget(db, "b", counted: ["food", "travel", "dining"]);
      await merge(db, "food", "dining");
      expect(await spent("b"), 60);
      expect((await db.getBudgetInstance("b")).categoryFks, ["dining", "travel"]);
    });

    test('that leaves out the merged category goes on counting the other one', () async {
      await spend("food", 40);
      await spend("dining", 20);
      await addBudget(db, "one", leftOut: ["food"]);
      await addBudget(db, "both", leftOut: ["food", "dining"]);
      await merge(db, "food", "dining");
      expect(await spent("one"), 60);
      expect((await db.getBudgetInstance("one")).categoryFksExclude, isNull);
      expect(await spent("both"), 0);
      expect((await db.getBudgetInstance("both")).categoryFksExclude, ["dining"]);
    });

    test('of all categories, or of others, is not written', () async {
      await addBudget(db, "all");
      await addBudget(db, "travel", counted: ["travel"]);
      List<Budget> before = await db.select(db.budgets).get();
      await letTimePass([db]);
      List<DateTime?> written = [for (Budget b in await db.select(db.budgets).get()) b.dateTimeModified];
      await merge(db, "food", "dining");
      List<Budget> after = await db.select(db.budgets).get();
      expect([for (Budget b in after) b.dateTimeModified], written);
      expect([for (Budget b in after) b.categoryFks], [for (Budget b in before) b.categoryFks]);
    });
  });

  group('a category limit', () {
    test('moves to the other category, and adds up with the limit it has there', () async {
      await addBudget(db, "one");
      await addLimit(db, "one", "food", 300);
      await addBudget(db, "both");
      await addLimit(db, "both", "food", 300);
      await addLimit(db, "both", "dining", 200);
      await merge(db, "food", "dining");
      expect(await limits(db, "one"), {"dining": 300});
      expect(await limits(db, "both"), {"dining": 500});
    });

    test('in another currency converts into the one of the other limit', () async {
      await addBudget(db, "b");
      await addLimit(db, "b", "food", 10, wallet: "1");
      await addLimit(db, "b", "dining", 200);
      await merge(db, "food", "dining");
      expect(await limits(db, "b"), {"dining": 250});
    });

    test('in percent keeps what the limits of subcategories stand for', () async {
      await addBudget(db, "b", absolute: false);
      // Of 1000: food 300 with snacks 150, and dining 200 with lunch 50.
      await addLimit(db, "b", "food", 30);
      await addLimit(db, "b", "snacks", 50);
      await addLimit(db, "b", "dining", 20);
      await addLimit(db, "b", "lunch", 25);
      await merge(db, "food", "dining");
      expect(await limits(db, "b"), {"dining": 50, "snacks": 30, "lunch": 10});
    });

    test('in percent of a subcategory whose main category had none becomes a share of the new one',
        () async {
      await addBudget(db, "b", absolute: false);
      // Of 1000: snacks 100, dining 400 with lunch 200.
      await addLimit(db, "b", "snacks", 10);
      await addLimit(db, "b", "dining", 40);
      await addLimit(db, "b", "lunch", 50);
      await merge(db, "food", "dining");
      expect(await limits(db, "b"), {"dining": 40, "snacks": 25, "lunch": 50});
    });

    test('of a subcategory adds up too', () async {
      await addBudget(db, "b", absolute: false);
      await addLimit(db, "b", "lunch", 25);
      await addLimit(db, "b", "dinner", 40);
      await db.mergeAndDeleteSubCategory(
          await db.getCategoryInstance("lunch"), await db.getCategoryInstance("dinner"));
      expect(await limits(db, "b"), {"dinner": 65});
    });
  });

  group('the past periods of a budget', () {
    Future<void> addSpan(FinanceDatabase db, String untilDay,
            {List<String>? counted,
            List<String>? leftOut,
            bool absolute = true,
            List<(String, double, String)> limits = const []}) =>
        db.into(db.budgetSpans).insert(BudgetSpansCompanion.insert(
              budgetSpanPk: "b:$untilDay",
              budgetFk: "b",
              untilDay: untilDay,
              amount: 1000,
              walletFk: "0",
              income: false,
              startDate: DateTime(2026, 3),
              periodLength: 1,
              reoccurrence: const Value(BudgetReoccurence.monthly),
              categoryFks: Value(counted),
              categoryFksExclude: Value(leftOut),
              isAbsoluteSpendingLimit: absolute,
              categoryLimits: [
                for ((String, double, String) l in limits)
                  SpanCategoryLimit(categoryFk: l.$1, amount: l.$2, walletFk: l.$3),
              ],
              dateTimeModified: Value(DateTime(2026, 9)),
            ));

    Future<void> addRepeatingBudget(FinanceDatabase db, {List<String>? counted}) async {
      await addBudget(db, "b", counted: counted);
      await (db.update(db.budgets)..where((b) => b.budgetPk.equals("b"))).write(
          const BudgetsCompanion(reoccurrence: Value(BudgetReoccurence.monthly)));
    }

    Future<Map<String, BudgetSpan>> spans(FinanceDatabase db) async => {
          for (BudgetSpan span in await db.select(db.budgetSpans).get()) span.untilDay: span,
        };

    Map<String, double> limitsOf(BudgetSpan span) =>
        {for (SpanCategoryLimit l in span.categoryLimits) l.categoryFk: l.amount};

    test('go on counting the merged category, and no span begins', () async {
      await spend("food", 40);
      await spend("travel", 5);
      // The budget counts only travel now, and counted food as well until August.
      await addRepeatingBudget(db, counted: ["travel"]);
      await addSpan(db, "2026-07-01", counted: ["food", "travel"]);
      await addSpan(db, "2026-08-01", leftOut: ["food"]);
      await addSpan(db, "2026-09-01", counted: ["travel"]);

      Future<double> spentInJune() async {
        BudgetPeriod june = (await loadBudgetHistory(db, "b")).periodAt(DateTime(2026, 6, 10));
        double? total = await db
            .watchTotalOfBudget(
              allWallets: await allWalletsOf(db),
              start: june.range.start,
              end: june.range.end,
              categoryFks: june.values.categoryFks,
              categoryFksExclude: june.values.categoryFksExclude,
              budgetTransactionFilters: null,
              memberTransactionFilters: null,
            )
            .first;
        return (total ?? 0).abs();
      }

      expect(await spentInJune(), 45);
      await merge(db, "food", "dining");
      expect(await spentInJune(), 45);
      Map<String, BudgetSpan> after = await spans(db);
      expect(after.keys.toSet(), {"2026-07-01", "2026-08-01", "2026-09-01"});
      expect(after["2026-07-01"]!.categoryFks, ["dining", "travel"]);
      expect(after["2026-08-01"]!.categoryFksExclude, isNull);
      // A span that doesn't name the category is not written.
      expect(after["2026-09-01"]!.dateTimeModified, DateTime(2026, 9));
      expect(after["2026-07-01"]!.dateTimeModified!.isAfter(DateTime(2026, 9)), true);
    });

    test('move their limits by their own values', () async {
      await addRepeatingBudget(db);
      await addLimit(db, "b", "food", 500);
      await addSpan(db, "2026-07-01", limits: [("food", 300, "0")]);
      await addSpan(db, "2026-08-01", limits: [("food", 10, "1"), ("dining", 200, "0")]);
      await addSpan(db, "2026-09-01", absolute: false, limits: [
        ("food", 30, "0"),
        ("snacks", 50, "0"),
        ("dining", 20, "0"),
        ("lunch", 25, "0"),
      ]);
      await merge(db, "food", "dining");
      Map<String, BudgetSpan> after = await spans(db);
      expect(limitsOf(after["2026-07-01"]!), {"dining": 300});
      expect(limitsOf(after["2026-08-01"]!), {"dining": 250});
      expect(limitsOf(after["2026-09-01"]!), {"dining": 50, "snacks": 30, "lunch": 10});
      expect(await limits(db, "b"), {"dining": 500});
    });

    test('of a budget with a custom period move along too', () async {
      await addBudget(db, "b", counted: ["travel"]);
      await addSpan(db, "2026-07-01", counted: ["food"]);
      await merge(db, "food", "dining");
      expect((await spans(db))["2026-07-01"]!.categoryFks, ["dining"]);
    });
  });

  test('a limit that moves alone keeps its key', () async {
    await addBudget(db, "b");
    await addLimit(db, "b", "food", 300);
    await merge(db, "food", "dining");
    expect((await db.select(db.categoryBudgetLimits).getSingle()).categoryLimitPk, "b-food");
  });

  test('a rename rule gives the other category', () async {
    for ((String, String, String?) rule in [
      ("main", "food", "snacks"),
      ("other", "travel", null),
      ("sub", "dining", "lunch"),
    ]) {
      await db.externalAccountsDao.saveRule(MerchantRenameRulesCompanion.insert(
        merchantRenameRulePk: Value(rule.$1),
        pattern: rule.$1.toUpperCase(),
        displayName: rule.$1,
        categoryFk: Value(rule.$2),
        subCategoryFk: Value(rule.$3),
        origin: RenameRuleOrigin.values.first,
      ));
    }
    await merge(db, "food", "dining");
    await db.mergeAndDeleteSubCategory(
        await db.getCategoryInstance("lunch"), await db.getCategoryInstance("dinner"));
    expect({
      for (MerchantRenameRule r in await db.externalAccountsDao.getRules())
        r.merchantRenameRulePk: (r.categoryFk, r.subCategoryFk)
    }, {
      "main": ("dining", "snacks"),
      "other": ("travel", null),
      "sub": ("dining", "dinner"),
    });
  });

  test('a notification template files payments under the other category', () async {
    for (String category in ["food", "travel"]) {
      await db.externalAccountsDao.saveNotificationTemplate(
        templatePk: category,
        name: category,
        appPackage: "com.example.bank",
        definition: {"type": "marked", "pattern": "x", "defaultCategoryFk": category},
      );
      await db.into(db.scannerTemplates).insert(ScannerTemplatesCompanion.insert(
            scannerTemplatePk: Value(category),
            templateName: category,
            contains: "",
            titleTransactionBefore: "",
            titleTransactionAfter: "",
            amountTransactionBefore: "",
            amountTransactionAfter: "",
            defaultCategoryFk: category,
            walletFk: const Value("0"),
          ));
    }
    await merge(db, "food", "dining");
    expect({
      for (ExternalParseTemplate t in await db.externalAccountsDao.notificationTemplates())
        t.name: (jsonDecode(t.definition) as Map)["defaultCategoryFk"]
    }, {
      "food": "dining",
      "travel": "travel"
    });
    expect({
      for (ScannerTemplate t in await db.select(db.scannerTemplates).get())
        t.templateName: t.defaultCategoryFk
    }, {
      "food": "dining",
      "travel": "travel"
    });
  });

  test('a merge on one device reaches the budgets of another', () async {
    Directory folder = Directory.systemTemp.createTempSync('cashcaval-merge');
    DateTime now = DateTime(2026, 12, 14, 10);
    FakeRemote remote = FakeRemote(() => now);
    Device a = Device("a", folder);
    Device b = Device("b", folder);
    await addCategories(a.db);
    await addBudget(a.db, "both", counted: ["food", "dining"]);
    await addLimit(a.db, "both", "food", 300);
    await addLimit(a.db, "both", "dining", 200);
    await addBudget(a.db, "one", counted: ["food"]);
    await addLimit(a.db, "one", "food", 300);
    await a.sync(remote, clock: () => now);
    await b.sync(remote, clock: () => now);

    global.database = a.db;
    await merge(a.db, "food", "dining");
    for (Device device in [a, b, a]) {
      await device.sync(remote, clock: () => now);
    }
    for (Device device in [a, b]) {
      expect((await device.db.getBudgetInstance("both")).categoryFks, ["dining"]);
      expect((await device.db.getBudgetInstance("one")).categoryFks, ["dining"]);
      expect(await limits(device.db, "both"), {"dining": 500});
      expect(await limits(device.db, "one"), {"dining": 300});
      await device.db.close();
    }
    folder.deleteSync(recursive: true);
  });
}

Future<AllWallets> allWalletsOf(FinanceDatabase db) async {
  List<TransactionWallet> wallets = await db.select(db.wallets).get();
  return AllWallets(
      list: wallets, indexedByPk: {for (TransactionWallet w in wallets) w.walletPk: w});
}
