import 'dart:async';
import 'dart:io';

import 'package:budget/database/searchFunctions.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show DateUtils, localizedMonthNames;
import 'package:budget/pages/homePage/homePageLineGraph.dart';
import 'package:budget/pages/transactionFilters.dart';
import 'package:budget/pages/walletDetailsPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/external/backgroundReads.dart';
import 'package:budget/struct/external/recordedReads.dart';
import 'package:budget/struct/logging.dart' show logService;
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/globalLoadingProgress.dart' show IndeterminateProgressBar;
import 'package:budget/widgets/lineGraph.dart';
import 'package:budget/widgets/periodCyclePicker.dart' show CycleType;
import 'package:budget/widgets/totalConversionSheet.dart';
import 'package:drift/drift.dart' hide Column, isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart' show Column, Container, DateTimeRange, Icons, RangeValues, Text;
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart' show Database;

import 'helpers/external_pages_harness.dart' show phoneScreen, pumpExternalApp;
import 'helpers/settle_io.dart' show appears, settle, settleIo, waitUntil;
import 'helpers/widget_harness.dart';

// What the graphs and totals compute from many rows, in an isolate of its own as on Android, and in place.

// The queries that ran.
class _Queries extends QueryInterceptor {
  final List<String> texts = [];

  @override
  Future<List<Map<String, Object?>>> runSelect(QueryExecutor executor, String statement, List<Object?> args) {
    texts.add(statement);
    return executor.runSelect(statement, args);
  }
}

void _setUp(Database db) {
  db.execute("PRAGMA journal_mode = MEMORY; PRAGMA synchronous = OFF;");
  registerSearchFunctions(db);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory folder;
  late AllWallets allWallets;
  final DatedRates rates = DatedRates.fromRows(
    snapshotRows: const [("eur", "2026-01-01", 0.9), ("ron", "2026-01-01", 4.5), ("eur", "2026-03-01", 0.8), ("ron", "2026-03-01", 4.8)],
    customRows: const [],
  );

  setUp(() async {
    folder = Directory.systemTemp.createTempSync("graph-points");
    await loadTestSettings({
      "selectedWalletPk": "lei",
      "exchangeRatesByDate": true,
      "cachedCurrencyExchange": {"eur": 0.8, "ron": 4.8, "usd": 1.0},
    });
    currentDatedRates = rates;
  });
  tearDown(() {
    currentDatedRates = DatedRates.empty();
    folder.deleteSync(recursive: true);
  });

  Future<void> add(FinanceDatabase db, String pk, double amount, DateTime date,
          {String walletPk = "lei", String categoryPk = "food"}) =>
      db.into(db.transactions).insert(TransactionsCompanion.insert(
            transactionPk: Value(pk),
            name: pk,
            amount: amount,
            note: "",
            categoryFk: categoryPk,
            walletFk: Value(walletPk),
            income: Value(amount > 0),
            paid: const Value(true),
            dateCreated: Value(date),
          ));

  // Selects the period of the accounts' pages, as its picker does.
  void selectPeriod(CycleType type, DateTime from) => appStateSettings.addAll({
        "selectedPeriodCycleType": type.index,
        "cycleReoccurrence": BudgetReoccurence.monthly.index,
        "cyclePeriodLength": 1,
        "cycleStartDate": from.toString(),
        "customPeriodStartDate": from.toString(),
        "customPeriodPastDays": DateTime.now().difference(from).inDays,
      });

  Future<FinanceDatabase> open({required bool isolates, _Queries? queries, WidgetTester? tester}) async {
    FinanceDatabase db = FinanceDatabase(isolates
        ? NativeDatabase.createInBackground(File("${folder.path}/db.sqlite"), setup: _setUp, readPool: 1)
        : NativeDatabase.memory(setup: registerSearchFunctions).interceptWith(queries ?? _Queries()));
    global.database = db;
    addTearDown(() async {
      if (tester == null) return db.close();
      await tester.pumpWidget(Container());
      // The timers of the streams and the animations run out.
      await settle(tester, rounds: 5, step: const Duration(seconds: 5));
      await tester.runAsync(db.close);
    });
    for ((int, String, String) w in [(0, "lei", "ron"), (1, "euros", "eur")]) {
      await db.into(db.wallets).insert(WalletsCompanion.insert(
          walletPk: Value(w.$2), name: w.$2, order: w.$1, currency: Value(w.$3)));
    }
    for (String pk in ["0", "food"]) {
      await db.into(db.categories).insert(CategoriesCompanion.insert(
          categoryPk: Value(pk), name: pk, order: 0, iconName: const Value("groceries.png")));
    }
    List<TransactionWallet> wallets = await db.select(db.wallets).get();
    allWallets = AllWallets(list: wallets, indexedByPk: {for (TransactionWallet w in wallets) w.walletPk: w});
    await add(db, "salary", 5000, DateTime(2026, 1, 2, 9));
    await add(db, "savings", 200, DateTime(2026, 1, 20, 9), walletPk: "euros");
    await add(db, "rent", -1500, DateTime(2026, 2, 1, 9));
    await add(db, "hotel", -80, DateTime(2026, 3, 5, 20), walletPk: "euros");
    await add(db, "correction", 10, DateTime(2026, 3, 6), categoryPk: "0");
    await add(db, "lunch", -40, DateTime(2026, 3, 6, 12));
    expect(await canReadInBackground(db), isolates);
    return db;
  }

  GraphPointsRequest request({bool netWorth = false, SearchFilters? filters, bool? isIncome, bool ofPeriod = false}) =>
      GraphPointsRequest(
        startDate: DateTime(2026, 2, 1),
        endDate: DateTime(2026, 3, 10),
        isIncome: isIncome,
        walletPks: const ["lei", "euros"],
        allWallets: allWallets,
        followCustomPeriodCycle: ofPeriod,
        cycleSettingsExtension: "",
        searchFilters: filters,
        forcedDateTimeRange: null,
        toCurrency: null,
        netWorth: netWorth,
        rates: rates,
      );
  List<String> told(GraphPoints? graph) => [
        "before ${graph!.amountBefore.toStringAsFixed(4)}",
        for (Pair p in graph.points) "${p.dateTime} ${p.y.toStringAsFixed(4)}",
      ];

  // The points as a page computed them from the rows of the streams.
  Future<List<String>> fromRows(FinanceDatabase db, GraphPointsRequest r) async {
    double before = (await db
        .getTotalBeforeStartDateInTimeRangeFromCategories(r.startDate, [], true, true, r.isIncome, null, null,
            walletPks: r.walletPks,
            allWallets: allWallets,
            searchFilters: r.searchFilters,
            followCustomPeriodCycle: r.followCustomPeriodCycle)
        .first)!;
    return told(GraphPoints(
      amountBefore: before,
      points: calculatePoints(CalculatePointsParams(
        transactions: await db
            .getTransactionsInTimeRangeFromCategories(
                r.startDate, r.endDate, null, null, true, r.isIncome, null, null,
                walletPks: r.walletPks,
                searchFilters: r.searchFilters,
                followCustomPeriodCycle: r.followCustomPeriodCycle)
            .first,
        customStartDate: r.startDate,
        customEndDate: r.endDate,
        totalSpentBefore: before,
        isIncome: r.isIncome,
        allWallets: allWallets,
        showCumulativeSpending: appStateSettings["showCumulativeSpending"],
        appStateSettingsPassed: appStateSettings,
        rates: rates,
        balancesBeforeStart: !r.netWorth
            ? null
            : await db
                .watchBalancesBeforeDateByCurrency(r.startDate, [], true, true, r.isIncome, null, null,
                    walletPks: r.walletPks,
                    allWallets: allWallets,
                    searchFilters: r.searchFilters,
                    followCustomPeriodCycle: r.followCustomPeriodCycle)
                .first,
      )),
    ));
  }

  for (bool isolates in [false, true]) {
    String place = isolates ? "another isolate" : "place";
    test("a graph has the points of its rows, in $place", () async {
      FinanceDatabase db = await open(isolates: isolates);
      // Everything that a request can carry has to reach the isolate.
      SearchFilters filters = SearchFilters(
        categoryPks: ["food"],
        amountRange: const RangeValues(-2000, 9000),
        dateTimeRange: DateTimeRange(start: DateTime(2025), end: DateTime(2027)),
      );
      localizedMonthNames = ["january", "february", "march"];
      addTearDown(() => localizedMonthNames = []);
      for (GraphPointsRequest r in [
        request(),
        request(netWorth: true),
        request(isIncome: false),
        request(filters: filters),
        // The rent of February, and an amount.
        request(filters: SearchFilters(searchQuery: "february 2026")),
        request(filters: SearchFilters(searchQuery: "80")),
      ]) {
        List<String> points = told(await watchGraphPoints(db, r).first);
        expect(points.length, greaterThan(1));
        expect(points, await fromRows(db, r));
      }
      // The period that the settings select, as on the pages of the accounts.
      Set<String> different = {};
      for (CycleType type in CycleType.values) {
        selectPeriod(type, DateTime(2026, 2, 1));
        for (bool netWorth in [false, true]) {
          GraphPointsRequest r = request(ofPeriod: true, netWorth: netWorth);
          List<String> points = told(await watchGraphPoints(db, r).first);
          expect(points, await fromRows(db, r), reason: "$type");
          different.add(points.last);
        }
      }
      // The current month has none of the rows.
      expect(different.length, greaterThan(1));
    });

    test("a graph follows the changes, in $place", () async {
      FinanceDatabase db = await open(isolates: isolates);
      List<GraphPoints?> seen = [];
      StreamSubscription<GraphPoints?> subscription = watchGraphPoints(db, request()).listen(seen.add);
      addTearDown(subscription.cancel);
      await waitUntil(() => seen.length == 1);
      double last = seen.single!.points.last.y;
      await add(db, "dinner", -60, DateTime(2026, 3, 7, 20));
      await waitUntil(() => seen.last!.points.last.y != last);
      expect(seen.last!.points.last.y, closeTo(last - 60, 1e-6));

      // Nothing runs while the page is hidden, and the newest points come when it shows again.
      subscription.pause();
      int before = seen.length;
      await add(db, "taxi", -5, DateTime(2026, 3, 8));
      await add(db, "tea", -5, DateTime(2026, 3, 8));
      await pumpEventQueue();
      expect(seen.length, before);
      subscription.resume();
      await waitUntil(() => (seen.last!.points.last.y - (last - 70)).abs() < 1e-6);
    });

    test("a graph with a search text follows the name of a receipt, in $place", () async {
      FinanceDatabase db = await open(isolates: isolates);
      await db.into(db.compositeTransactions).insert(
          CompositeTransactionsCompanion.insert(compositePk: const Value("receipt"), name: "Corner shop"));
      await (db.update(db.transactions)..where((t) => t.transactionPk.equals("lunch")))
          .write(const TransactionsCompanion(compositeFk: Value("receipt")));
      List<GraphPoints?> seen = [];
      StreamSubscription<GraphPoints?> subscription =
          watchGraphPoints(db, request(filters: SearchFilters(searchQuery: "Garden"))).listen(seen.add);
      addTearDown(subscription.cancel);
      await waitUntil(() => seen.isNotEmpty);
      expect(seen.last!.points.last.y, 0);
      await db.update(db.compositeTransactions).write(const CompositeTransactionsCompanion(name: Value("Garden shop")));
      await waitUntil(() => seen.last!.points.last.y != 0);
      expect(seen.last!.points.last.y, closeTo(-40, 1e-6));
    });

    test("a total tells its conversions, in $place", () async {
      FinanceDatabase db = await open(isolates: isolates);
      TotalRows rows = TotalRows(
        start: DateTime(1900),
        end: DateTime(3000),
        walletPks: const ["lei", "euros"],
        searchFilters: SearchFilters(),
        withoutCorrections: true,
      );
      TotalBreakdown inBackground = await watchReads(
          db, [db.transactions], totalBreakdownJob(rows, allWallets, "ron", rates)).first;
      TotalBreakdown here = totalBreakdown(
          (await db.select(db.transactions).get()).where((t) => t.categoryFk != "0"),
          allWallets: allWallets, to: "ron", rates: rates);
      expect(inBackground.currencies.keys.toSet(), {"ron", "eur"});
      expect(inBackground.total, closeTo(here.total, 1e-6));
      expect(inBackground.atTodaysRates, closeTo(here.atTodaysRates, 1e-6));
      expect(inBackground.currencies["eur"]!.count, 2);

      // The rows of the period that the settings select.
      Map<CycleType, double> totals = {};
      for (CycleType type in CycleType.values) {
        selectPeriod(type, DateTime(2026, 2, 1));
        TotalRows ofPeriod = TotalRows(
          start: DateTime(1900),
          end: DateTime(3000),
          followCustomPeriodCycle: true,
          searchFilters: SearchFilters(),
        );
        totals[type] = (await watchReads(
                db, tablesOfTransactionQueries(db), totalBreakdownJob(ofPeriod, allWallets, "ron", rates)).first)
            .total;
        double here = totalBreakdown(await ofPeriod.read(db), allWallets: allWallets, to: "ron", rates: rates).total;
        expect(totals[type], closeTo(here, 1e-6), reason: "$type");
      }
      // The rows of January are older than the selected days, and the current month has none.
      expect(totals[CycleType.pastDays], isNot(closeTo(totals[CycleType.allTime]!, 1e-6)));
      expect(totals[CycleType.cycle], 0);
    });
  }

  for (String? walletPk in ["lei", null]) {
    testWidgets("the page of ${walletPk ?? "all accounts"} shows its graph and conversions, from another isolate",
        (tester) async {
      phoneScreen(tester, height: 900);
      DateTime start = DateTime.now().justDay(dayOffset: -10);
      selectPeriod(CycleType.cycle, start);
      await tester.runAsync(() async {
        FinanceDatabase db = await open(isolates: true, tester: tester);
        await add(db, "bread", -5, start);
        await add(db, "hostel", -20, start, walletPk: "euros");
      });
      await pumpExternalApp(
          tester, WalletDetailsPage(wallet: walletPk == null ? null : allWallets.indexedByPk[walletPk]),
          allWallets: allWallets);
      await settleIo(tester, until: appears(find.byType(LineChartWrapper)));
      if (walletPk == null) await settleIo(tester, until: appears(find.byIcon(Icons.info_outline_rounded)));
      expect(find.byType(IndeterminateProgressBar), findsNothing);
    });
  }

  testWidgets("a graph whose read fails shows nothing, and the log has the error", (tester) async {
    await tester.runAsync(() => open(isolates: false, tester: tester));
    // Without the tables, every query fails.
    await tester.runAsync(() => global.database.customStatement("ALTER TABLE transactions RENAME TO gone"));
    await pumpExternalApp(
      tester,
      PastSpendingGraph(
        isIncome: null,
        walletPks: null,
        customStartDate: DateTime(2026, 2, 1),
        customEndDate: DateTime(2026, 3, 1),
        builder: (graph) => Column(children: [const Text("around the graph"), graph]),
      ),
      allWallets: allWallets,
    );
    await settle(tester);
    expect(find.byType(IndeterminateProgressBar), findsNothing);
    expect(find.text("around the graph"), findsNothing);
    expect(logService.getLogs().join(), contains("no such table: transactions"));
  });

  test("what a graph and a total read is watched, with every filter", () async {
    _Queries queries = _Queries();
    FinanceDatabase db = await open(isolates: false, queries: queries);
    Set<String> watched = {for (var table in tablesOfTransactionQueries(db)) table.actualTableName};
    queries.texts.clear();
    for (SearchFilters filters in [
      SearchFilters(),
      SearchFilters(searchQuery: "shop"),
      SearchFilters(titleContains: "shop", noteContains: "shop"),
      SearchFilters(tagPks: ["tag"], personPks: ["person"]),
      SearchFilters(categoryPks: ["food"], subcategoryPks: ["bread"], walletPks: ["lei"]),
      SearchFilters(budgetPks: ["budget", null], excludedBudgetPks: ["other"]),
      SearchFilters(objectivePks: ["goal", null], objectiveLoanPks: ["loan", null]),
      SearchFilters(
        expenseIncome: ExpenseIncome.values,
        paidStatus: PaidStatus.values,
        transactionTypes: [null, ...TransactionSpecialType.values],
        budgetTransactionFilters: BudgetTransactionFilters.values,
        methodAdded: MethodAdded.values,
        positiveCashFlow: true,
      ),
      for (PaidStatus status in PaidStatus.values) SearchFilters(paidStatus: [status]),
    ]) {
      await watchGraphPoints(db, request(filters: filters)).first;
      await watchGraphPoints(db, request(filters: filters, netWorth: true)).first;
      await TotalRows(start: DateTime(1900), end: DateTime(3000), searchFilters: filters).read(db);
    }
    Set<String> read = {
      for (var table in db.allTables)
        if (queries.texts.any(RegExp("\\b${table.actualTableName}\\b").hasMatch)) table.actualTableName,
    };
    expect(read, contains("composite_transactions"));
    // New rates come with a new request.
    expect(read.difference(watched), {"exchange_rates", "custom_rates"});
  });

  test("a page gets a first result while writes keep coming, and later only the newest", () async {
    FinanceDatabase db = await open(isolates: false);
    int runs = 0;
    List<int> seen = [];
    StreamSubscription<int> subscription = watchReads(db, [db.transactions], (ReadSession session) async {
      int run = ++runs;
      // The next write comes before this run ends, up to the last one.
      if (run < 5) await add(db, "write$run", -1, DateTime(2026, 3, 1));
      await pumpEventQueue();
      return run;
    }).listen(seen.add);
    addTearDown(subscription.cancel);
    await waitUntil(() => runs == 5 && seen.last == 5);
    expect(seen, [1, 5]);
  });

  test("writes that come while the work runs lead to one more run, and errors arrive", () async {
    FinanceDatabase db = await open(isolates: false);
    int runs = 0;
    Completer<void> gate = Completer();
    List<Object> seen = [];
    StreamSubscription<int> subscription = watchReads(db, [db.transactions], (ReadSession session) async {
      int run = ++runs;
      if (run == 1) await gate.future;
      if (run == 3) throw StateError("invented");
      return run;
    }).listen(seen.add, onError: seen.add);
    await pumpEventQueue();
    for (int i = 0; i < 5; i++) await add(db, "coffee$i", -1, DateTime(2026, 3, 1));
    await pumpEventQueue();
    expect(runs, 1);
    expect(seen, isEmpty);
    gate.complete();
    await pumpEventQueue();
    // The first result comes, although it is out of date.
    expect(seen, [1, 2]);
    await add(db, "tea", -1, DateTime(2026, 3, 1));
    await pumpEventQueue();
    expect(seen.last, isStateError);
    await add(db, "water", -1, DateTime(2026, 3, 1));
    await pumpEventQueue();
    expect(seen.last, 4);
    await subscription.cancel();
    await add(db, "late", -1, DateTime(2026, 3, 1));
    await pumpEventQueue();
    expect(runs, 4);
  });
}
