import 'dart:convert';
import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/accountMerge.dart';
import 'package:budget/struct/budgetHistory.dart';
import 'package:budget/struct/budgetHistoryStorage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/sharedSync.dart' show SharedSyncResult;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/passing_time.dart';
import 'helpers/sync_harness.dart';
import 'helpers/widget_harness.dart';

// Merging an account into another keeps what named it: the accounts that a budget, the net worth and the home
// graphs count, and the currency of budgets, category limits and goals.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;

  // "0" is the main account, which always exists.
  const List<(String, String)> accounts = [
    ("0", "ron"),
    ("old", "ron"),
    ("card", "eur"),
    ("bank", "usd"),
  ];

  Future<void> addAccount(FinanceDatabase db, String pk, String currency,
          {List<HomePageWidgetDisplay>? shownOn}) async =>
      db.into(db.wallets).insert(
            WalletsCompanion.insert(
              walletPk: Value(pk),
              name: pk,
              order: (await db.select(db.wallets).get()).length,
              currency: Value(currency),
              decimals: const Value(2),
              homePageWidgetDisplay: Value(shownOn),
            ),
            mode: InsertMode.insertOrReplace,
          );

  Future<void> addBudget(FinanceDatabase db, String pk,
          {List<String>? counted, String currencyOf = "0", double amount = 1000, bool absolute = true}) =>
      db.into(db.budgets).insert(BudgetsCompanion.insert(
            budgetPk: Value(pk),
            name: pk,
            amount: amount,
            startDate: DateTime(2026, 6),
            endDate: DateTime(2026, 7),
            periodLength: 1,
            order: 0,
            walletFks: Value(counted),
            walletFk: Value(currencyOf),
            isAbsoluteSpendingLimit: Value(absolute),
          ));

  Future<void> addLimit(String budget, double amount, String account) =>
      db.into(db.categoryBudgetLimits).insert(CategoryBudgetLimitsCompanion.insert(
            categoryLimitPk: Value(budget),
            budgetFk: budget,
            categoryFk: "food",
            amount: amount,
            walletFk: Value(account),
          ));

  Future<void> addGoal(String pk, double amount, String account) =>
      db.into(db.objectives).insert(ObjectivesCompanion.insert(
          objectivePk: Value(pk), name: pk, amount: amount, order: 0, walletFk: Value(account)));

  Future<void> spend(String account, double amount) =>
      db.into(db.transactions).insert(TransactionsCompanion.insert(
            transactionPk: Value("$account$amount"),
            name: "",
            amount: -amount,
            note: "",
            categoryFk: "food",
            walletFk: Value(account),
            dateCreated: Value(DateTime(2026, 6, 10)),
            paid: const Value(true),
          ));

  Future<AllWallets> allWallets() async {
    List<TransactionWallet> wallets = await db.select(db.wallets).get();
    return AllWallets(
        list: wallets, indexedByPk: {for (TransactionWallet w in wallets) w.walletPk: w});
  }

  Future<double> spent(String budgetPk) async {
    double? total = await db
        .watchTotalOfBudget(
          allWallets: await allWallets(),
          start: DateTime(2026, 6),
          end: DateTime(2026, 7),
          categoryFks: null,
          categoryFksExclude: null,
          budgetTransactionFilters: null,
          memberTransactionFilters: null,
          budget: await db.getBudgetInstance(budgetPk),
        )
        .first;
    return (total ?? 0).abs();
  }

  // The amount and the currency of a budget, a limit or a goal.
  Future<(double, String?)> money(double amount, String account) async =>
      (amount, (await allWallets()).indexedByPk[account]?.currency);
  Future<(double, String?)> budget(String pk) async {
    Budget b = await db.getBudgetInstance(pk);
    return money(b.amount, b.walletFk);
  }

  Future<(double, String?)> limit(String pk) async {
    CategoryBudgetLimit l = (await db.getAllCategorySpendingLimitsInBudget(pk)).single;
    return money(l.amount, l.walletFk);
  }

  Future<(double, String?)> goal(String pk) async {
    Objective o = await db.getObjectiveInstance(pk);
    return money(o.amount, o.walletFk);
  }

  Future<void> merge(String from, String to, {FinanceDatabase? of}) async {
    FinanceDatabase database = of ?? db;
    await mergeAccounts(database,
        from: await database.getWalletInstance(from), to: await database.getWalletInstance(to));
  }

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  setUp(() async {
    // One dollar is 0.80 euros and 4.00 lei.
    await loadTestSettings({
      "selectedWalletPk": "0",
      "exchangeRatesByDate": false,
      "cachedCurrencyExchange": {"eur": 0.8, "ron": 4.0},
    });
    db = FinanceDatabase(NativeDatabase.memory());
    global.database = db;
    for ((String, String) account in accounts) {
      await addAccount(db, account.$1, account.$2);
    }
    await db.into(db.categories).insert(
        CategoriesCompanion.insert(categoryPk: const Value("food"), name: "food", order: 0));
  });
  tearDown(() => db.close());

  group('a budget', () {
    test('for the merged account goes on counting it', () async {
      await spend("old", 40);
      await spend("bank", 5);
      await addBudget(db, "one", counted: ["old"]);
      await addBudget(db, "two", counted: ["bank", "old", "0"]);
      expect(await spent("one"), 40);
      await merge("old", "0");
      expect(await spent("one"), 40);
      expect((await db.getBudgetInstance("one")).walletFks, ["0"]);
      expect((await db.getBudgetInstance("two")).walletFks, ["bank", "0"]);
    });

    test('goes on counting an account that takes the place of the main one', () async {
      await spend("0", 40);
      await spend("old", 7);
      await addBudget(db, "main", counted: ["0"]);
      await addBudget(db, "target", counted: ["old"]);
      // The target of the merge becomes the main account, with the key "0".
      await merge("0", "old");
      expect((await allWallets()).indexedByPk.keys, isNot(contains("old")));
      expect(await spent("main"), 47);
      expect(await spent("target"), 47);
      expect((await db.getBudgetInstance("target")).walletFks, ["0"]);
    });

    test('for the account that replaces a deleted main one goes on counting it', () async {
      await spend("old", 7);
      await addBudget(db, "b", counted: ["old"]);
      TransactionWallet main = await db.getWalletInstance("0");
      await db.deleteWallet("0", main.order);
      expect(await spent("b"), 7);
    });

    test('of all accounts, or of others, is not written', () async {
      await addBudget(db, "all");
      await addBudget(db, "bank", counted: ["bank"], currencyOf: "bank");
      await letTimePass([db]);
      Future<List<DateTime?>> written() async =>
          [for (Budget b in await db.select(db.budgets).get()) b.dateTimeModified];
      List<DateTime?> before = await written();
      await merge("old", "0");
      expect(await written(), before);
    });
  });

  group('an amount in the currency of the merged account', () {
    Future<void> addAll(String account) async {
      await addBudget(db, "b", currencyOf: account);
      await addLimit("b", 300, account);
      await addGoal("trip", 500, account);
    }

    test('stays when the other account has the same currency', () async {
      await addAll("old");
      await merge("old", "0");
      expect([await budget("b"), await limit("b"), await goal("trip")],
          [(1000, "ron"), (300, "ron"), (500, "ron")]);
      expect((await db.getBudgetInstance("b")).walletFk, "0");
    });

    test('stays when a third account has its currency', () async {
      await addAccount(db, "travel", "eur");
      await addAll("card");
      await merge("card", "bank");
      expect([await budget("b"), await limit("b"), await goal("trip")],
          [(1000, "eur"), (300, "eur"), (500, "eur")]);
      expect((await db.getBudgetInstance("b")).walletFk, "travel");
    });

    test('converts when no account is left in its currency', () async {
      await addAll("card");
      await merge("card", "bank");
      expect([await budget("b"), await limit("b"), await goal("trip")],
          [(1250, "usd"), (375, "usd"), (625, "usd")]);
    });

    test('converts before the target becomes the main account', () async {
      await db.deleteWallet("old", 1);
      await addAll("0");
      await merge("0", "bank");
      expect([await budget("b"), await limit("b"), await goal("trip")],
          [(250, "usd"), (75, "usd"), (125, "usd")]);
      expect((await db.getBudgetInstance("b")).walletFk, "0");
    });

    test('leaves a limit in percent as it is', () async {
      await addBudget(db, "b", currencyOf: "card", absolute: false);
      await addLimit("b", 30, "card");
      await merge("card", "bank");
      expect([await budget("b"), await limit("b")], [(1250, "usd"), (30, "usd")]);
    });
  });

  group('the past periods of a budget', () {
    final DateTime before = DateTime(2026, 9);

    Future<void> addRepeatingBudget({List<String>? counted, FinanceDatabase? of}) async {
      await addBudget(of ?? db, "b", counted: counted);
      await (of ?? db).update((of ?? db).budgets).write(
          const BudgetsCompanion(reoccurrence: Value(BudgetReoccurence.monthly)));
    }

    Future<void> addSpan(String untilDay,
            {List<String>? counted,
            String currencyOf = "0",
            double amount = 1000,
            bool absolute = true,
            (double, String)? limit,
            FinanceDatabase? of}) =>
        (of ?? db).into((of ?? db).budgetSpans).insert(BudgetSpansCompanion.insert(
              budgetSpanPk: "b:$untilDay",
              budgetFk: "b",
              untilDay: untilDay,
              amount: amount,
              walletFk: currencyOf,
              income: false,
              startDate: DateTime(2026, 6),
              periodLength: 1,
              reoccurrence: const Value(BudgetReoccurence.monthly),
              walletFks: Value(counted),
              isAbsoluteSpendingLimit: absolute,
              categoryLimits: [
                if (limit != null)
                  SpanCategoryLimit(categoryFk: "food", amount: limit.$1, walletFk: limit.$2),
              ],
              dateTimeModified: Value(before),
            ));

    Future<Map<String, BudgetSpan>> spans() async => {
          for (BudgetSpan span in await db.select(db.budgetSpans).get()) span.untilDay: span,
        };

    Future<double> spentInJune() async {
      BudgetPeriod june = (await loadBudgetHistory(db, "b")).periodAt(DateTime(2026, 6, 10));
      double? total = await db
          .watchTotalOfBudget(
            allWallets: await allWallets(),
            start: june.range.start,
            end: june.range.end,
            categoryFks: null,
            categoryFksExclude: null,
            budgetTransactionFilters: null,
            memberTransactionFilters: null,
            budget: june.values,
          )
          .first;
      return (total ?? 0).abs();
    }

    test('go on counting the merged account, and no span begins', () async {
      await spend("old", 40);
      // The budget counts only the bank account now, and counted another one as well until July.
      await addRepeatingBudget(counted: ["bank"]);
      await addSpan("2026-07-01", counted: ["old", "bank"]);
      await addSpan("2026-08-01", counted: ["bank"]);
      expect(await spentInJune(), 40);
      await merge("old", "0");
      expect(await spentInJune(), 40);
      Map<String, BudgetSpan> after = await spans();
      expect(after.keys.toSet(), {"2026-07-01", "2026-08-01"});
      expect(after["2026-07-01"]!.walletFks, ["0", "bank"]);
      expect(after["2026-07-01"]!.dateTimeModified!.isAfter(before), true);
      // A span that doesn't name the account is not written.
      expect(after["2026-08-01"]!.dateTimeModified, before);
    });

    test('move their amounts by their own currency and limit type', () async {
      await addRepeatingBudget();
      await addSpan("2026-07-01", currencyOf: "card", amount: 200, limit: (80, "card"));
      await addSpan("2026-08-01",
          currencyOf: "card", amount: 400, absolute: false, limit: (30, "card"));
      await addSpan("2026-09-01", amount: 900, limit: (40, "card"));
      await merge("card", "bank");
      expect({
        for (MapEntry<String, BudgetSpan> span in (await spans()).entries)
          span.key: (
            span.value.amount,
            span.value.walletFk,
            span.value.categoryLimits.single.amount,
            span.value.categoryLimits.single.walletFk
          ),
      }, {
        "2026-07-01": (250, "bank", 100, "bank"),
        "2026-08-01": (500, "bank", 30, "bank"),
        "2026-09-01": (900, "0", 50, "bank"),
      });
      expect(await budget("b"), (1000, "ron"));
    });

    test('follow an account that takes the place of the main one', () async {
      await spend("old", 7);
      await addRepeatingBudget(counted: ["bank"]);
      await addSpan("2026-07-01", counted: ["old"], currencyOf: "old", limit: (30, "old"));
      TransactionWallet main = await db.getWalletInstance("0");
      await db.deleteWallet("0", main.order);
      expect(await spentInJune(), 7);
      BudgetSpan span = (await spans()).values.single;
      expect((span.walletFks!.single, span.walletFk, span.categoryLimits.single.walletFk),
          ("0", "0", "0"));
    });

    test('reach another device, in another currency than the budget has now', () async {
      Directory folder = Directory.systemTemp.createTempSync('cashcaval-merge-past');
      DateTime now = DateTime(2026, 12, 14, 10);
      FakeRemote remote = FakeRemote(() => now);
      Device a = Device("a", folder);
      Device b = Device("b", folder);
      for ((String, String) account in accounts) {
        await addAccount(a.db, account.$1, account.$2);
      }
      await addRepeatingBudget(of: a.db);
      await addSpan("2026-07-01",
          counted: ["card"], currencyOf: "card", amount: 200, limit: (80, "card"), of: a.db);
      await a.sync(remote, clock: () => now);
      await b.sync(remote, clock: () => now);
      expect((await b.db.select(b.db.budgetSpans).getSingle()).walletFk, "card");

      global.database = a.db;
      await merge("card", "bank", of: a.db);
      await a.sync(remote, clock: () => now);
      await b.sync(remote, clock: () => now);
      for (Device device in [a, b]) {
        BudgetSpan span = await device.db.select(device.db.budgetSpans).getSingle();
        expect((span.untilDay, span.walletFks!.single, span.walletFk, span.amount),
            ("2026-07-01", "bank", "bank", 250), reason: device.name);
        expect(span.categoryLimits,
            [const SpanCategoryLimit(categoryFk: "food", amount: 100, walletFk: "bank")]);
        Budget budget = await device.db.getBudgetInstance("b");
        expect((budget.amount, budget.walletFk), (1000, "0"));
        // Nothing is left to exchange.
        SharedSyncResult again = await device.sync(remote, clock: () => now);
        expect((again.merge!.appliedChanges, again.uploaded), (0, false), reason: device.name);
        await device.db.close();
      }
      folder.deleteSync(recursive: true);
    });
  });

  test('the net worth and the graphs go on counting the money', () async {
    await addAccount(db, "old", "ron", shownOn: [
      HomePageWidgetDisplay.WalletSwitcher,
      HomePageWidgetDisplay.NetWorth,
      HomePageWidgetDisplay.LineGraph,
    ]);
    await addAccount(db, "0", "ron", shownOn: [HomePageWidgetDisplay.WalletList]);
    await merge("old", "0");
    expect((await db.getWalletInstance("0")).homePageWidgetDisplay, [
      HomePageWidgetDisplay.WalletList,
      HomePageWidgetDisplay.NetWorth,
      HomePageWidgetDisplay.LineGraph,
    ]);
  });

  test('the net worth counts a target that becomes the main account', () async {
    await addAccount(db, "0", "ron", shownOn: [HomePageWidgetDisplay.NetWorth]);
    await merge("0", "old");
    TransactionWallet main = await db.getWalletInstance("0");
    expect(main.name, "old");
    expect(main.homePageWidgetDisplay, [HomePageWidgetDisplay.NetWorth]);
  });

  test('pending reimbursements and notification templates go to the other account', () async {
    await updateSettings("pendingReimbursementsWalletPk", "old", updateGlobalState: false);
    await db.externalAccountsDao.saveNotificationTemplate(
      templatePk: "t",
      name: "t",
      appPackage: "com.example.bank",
      definition: {"type": "delimiters", "contains": "x", "walletFk": "old"},
    );
    await db.into(db.scannerTemplates).insert(ScannerTemplatesCompanion.insert(
          scannerTemplatePk: const Value("s"),
          templateName: "s",
          contains: "",
          titleTransactionBefore: "",
          titleTransactionAfter: "",
          amountTransactionBefore: "",
          amountTransactionAfter: "",
          defaultCategoryFk: "food",
          walletFk: const Value("old"),
        ));
    await merge("old", "bank");
    expect(appStateSettings["pendingReimbursementsWalletPk"], "bank");
    ExternalParseTemplate template = (await db.externalAccountsDao.notificationTemplates()).single;
    expect((jsonDecode(template.definition) as Map)["walletFk"], "bank");
    expect((await db.select(db.scannerTemplates).get()).single.walletFk, "bank");
  });

  test('a merge moves the transactions and deletes the account', () async {
    await spend("card", 80);
    await merge("card", "bank");
    expect((await allWallets()).indexedByPk.keys, ["0", "old", "bank"]);
    Transaction moved = (await db.select(db.transactions).get()).single;
    expect([moved.walletFk, moved.amount], ["bank", closeTo(-100, 1e-9)]);
  });

  test('a merge on one device reaches the budgets and goals of another', () async {
    Directory folder = Directory.systemTemp.createTempSync('cashcaval-merge');
    DateTime now = DateTime(2026, 12, 14, 10);
    FakeRemote remote = FakeRemote(() => now);
    Device a = Device("a", folder);
    Device b = Device("b", folder);
    for ((String, String) account in accounts) {
      await addAccount(a.db, account.$1, account.$2);
    }
    await addBudget(a.db, "b", counted: ["card"], currencyOf: "card");
    await a.sync(remote, clock: () => now);
    await b.sync(remote, clock: () => now);

    global.database = a.db;
    await merge("card", "bank", of: a.db);
    for (Device device in [a, b, a]) {
      await device.sync(remote, clock: () => now);
    }
    for (Device device in [a, b]) {
      Budget budget = await device.db.getBudgetInstance("b");
      expect([budget.walletFks, budget.walletFk, budget.amount], [
        ["bank"],
        "bank",
        1250
      ]);
      await device.db.close();
    }
    folder.deleteSync(recursive: true);
  });
}
