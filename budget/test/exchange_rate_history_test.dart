import 'dart:convert';
import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/cashewExport.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/exchangeRateHistory.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';

import 'helpers/throwaway_database.dart';

// Builds a database with a RON account (the primary one) and a EUR card.
Future<FinanceDatabase> walletsDatabase({QueryExecutor? executor}) async {
  FinanceDatabase db = FinanceDatabase(executor ?? NativeDatabase.memory());
  for ((String, String) wallet in [("0", "ron"), ("1", "eur")]) {
    await db.into(db.wallets).insert(WalletsCompanion.insert(
          walletPk: Value(wallet.$1),
          name: wallet.$2.toUpperCase(),
          order: int.parse(wallet.$1),
          currency: Value(wallet.$2),
          decimals: Value(2),
        ));
  }
  return db;
}

Future<void> addTransaction(
  FinanceDatabase db,
  String pk, {
  String walletFk = "1",
  double amount = -100,
  String note = "",
  DateTime? date,
  double? exchangeRate,
  String? exchangeRateCurrency,
  FixedRateOrigin? origin,
  double? originalAmount,
  String? originalCurrency,
  AccountAmountSource? amountSource,
}) =>
    db.into(db.transactions).insert(TransactionsCompanion.insert(
          transactionPk: Value(pk),
          name: "Row " + pk,
          amount: amount,
          note: note,
          categoryFk: "0",
          walletFk: Value(walletFk),
          dateCreated: Value(date ?? DateTime(2025, 3, 3, 12)),
          exchangeRate: Value(exchangeRate),
          exchangeRateCurrency: Value(exchangeRateCurrency),
          exchangeRateOrigin: Value(origin),
          originalAmount: Value(originalAmount),
          originalCurrency: Value(originalCurrency),
          amountSource: Value(amountSource),
        ));

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('currencies and the seeded row', () {
    test('currencies in use cover accounts and fixed-rate currencies', () async {
      FinanceDatabase db = await walletsDatabase();
      await addTransaction(db, "t1",
          exchangeRate: 1.08, exchangeRateCurrency: "usd");
      expect(await currenciesInUse(db), {"ron", "eur", "usd"});
      await db.close();
    });

    test('the cached rates become the row of their day, for currencies in use only',
        () async {
      FinanceDatabase db = await walletsDatabase();
      await seedCachedRates(db, {"ron": 4.59, "eur": 0.9, "jpy": 150.0},
          retrieved: DateTime(2026, 12, 14, 9), now: DateTime(2026, 12, 16, 9));
      List<DatedExchangeRate> rows = await (db.select(db.exchangeRates)
            ..orderBy([(r) => OrderingTerm.asc(r.currency)]))
          .get();
      expect(rows.map((r) => [r.currency, r.day, r.unitsPerUsd, r.source]), [
        ["eur", "2026-12-14", 0.9, ExchangeRateSource.snapshot],
        ["ron", "2026-12-14", 4.59, ExchangeRateSource.snapshot],
      ]);
      await db.close();
    });

    test('rates of an unknown day, a day to come or before the snapshots are not stored',
        () async {
      FinanceDatabase db = await walletsDatabase();
      for (DateTime? retrieved in [
        null,
        DateTime(2026, 12, 17),
        DateTime(2024, 1, 15),
      ]) {
        await seedCachedRates(db, {"ron": 4.59, "eur": 0.9},
            retrieved: retrieved, now: DateTime(2026, 12, 16, 9));
      }
      expect(await db.select(db.exchangeRates).get(), isEmpty);
      await db.close();
    });

    test('seeding keeps a row already cached for that day', () async {
      FinanceDatabase db = await walletsDatabase();
      await storeSnapshot(db, "2026-12-14", {"eur": 0.91}, {"eur"});
      await seedCachedRates(db, {"ron": 4.59, "eur": 0.9},
          retrieved: DateTime(2026, 12, 14, 9), now: DateTime(2026, 12, 14, 9));
      DatedExchangeRate eur = await (db.select(db.exchangeRates)
            ..where((r) => r.currency.equals("eur")))
          .getSingle();
      expect(eur.unitsPerUsd, 0.91);
      await db.close();
    });
  });

  group('rate labels', () {
    test('a rate on a foreign transaction reads per unit of its currency', () {
      expect(
        fixedRateLabel(
                accountCurrency: "eur",
                rate: 4.973,
                rateCurrency: "ron",
                primaryCurrency: "ron")
            .toString(),
        "1 EUR = 4.9730 RON",
      );
    });

    test('a rate on a primary-currency transaction reads per unit of the other',
        () {
      expect(
        fixedRateLabel(
                accountCurrency: "ron",
                rate: 20 / 101.8,
                rateCurrency: "eur",
                primaryCurrency: "ron")
            .toString(),
        "1 EUR = 5.0900 RON",
      );
    });

    test('a rate between two foreign currencies reads as stored', () {
      expect(
        fixedRateLabel(
                accountCurrency: "eur",
                rate: 1.08,
                rateCurrency: "usd",
                primaryCurrency: "ron")
            .toString(),
        "1 EUR = 1.0800 USD",
      );
    });
  });

  group('Export to Cashew', () {
    late Directory folder;
    setUp(() => folder = Directory.systemTemp.createTempSync('cashcaval-fx-export'));
    tearDown(() => folder.deleteSync(recursive: true));

    String line(FixedRateOrigin origin, RateLabel label) =>
        (origin == FixedRateOrigin.statement ? "Statement rate: " : "Fixed rate: ") +
        label.toString();
    String originalLine(double amount, String currency, RateLabel label, bool estimate) =>
        "$amount $currency at $label" + (estimate ? " (estimate)" : "");

    test('fixed rates go into notes, and the rate table and columns go', () async {
      File file = File('${folder.path}/cashcaval.sqlite');
      FinanceDatabase db =
          await walletsDatabase(executor: throwawayDatabase(file));
      await db.into(db.appSettings).insert(AppSettingsCompanion.insert(
            settingsJSON: json.encode({"selectedWalletPk": "0"}),
            dateUpdated: Value(DateTime(2026)),
          ));
      await addTransaction(db, "user",
          note: "museum", exchangeRate: 4.973, exchangeRateCurrency: "ron",
          origin: FixedRateOrigin.user);
      await addTransaction(db, "statement",
          walletFk: "0",
          amount: -101.8,
          exchangeRate: 20 / 101.8,
          exchangeRateCurrency: "eur",
          origin: FixedRateOrigin.statement);
      // The same payment with the original amount that the rate stands for reads the same.
      await addTransaction(db, "statement with its amount",
          walletFk: "0",
          amount: -101.8,
          exchangeRate: 20 / 101.8,
          exchangeRateCurrency: "eur",
          origin: FixedRateOrigin.statement,
          originalAmount: -20,
          originalCurrency: "eur",
          amountSource: AccountAmountSource.bankBooked);
      await addTransaction(db, "day-rate", origin: FixedRateOrigin.user);
      for ((String, double, AccountAmountSource) dinner in [
        ("settled", -61.18, AccountAmountSource.bankBooked),
        ("estimate", -59.64, AccountAmountSource.dayRate),
      ]) {
        await addTransaction(db, dinner.$1,
            walletFk: "0",
            amount: dinner.$2,
            note: "dinner",
            exchangeRate: -12 / dinner.$2,
            exchangeRateCurrency: "eur",
            origin: FixedRateOrigin.user,
            originalAmount: -12,
            originalCurrency: "eur",
            amountSource: dinner.$3);
      }
      await addTransaction(db, "long",
          note: "x" * (NOTE_LIMIT - 5), exchangeRate: 4.95, exchangeRateCurrency: "ron");
      await storeSnapshot(db, "2025-03-03", {"eur": 0.92}, {"eur"});
      await db.close();

      Database snapshot = sqlite3.open(file.path);
      prepareCashewExport(snapshot, steps: [
        fixedRatesExportStep(line: line, originalLine: originalLine),
      ]);
      Map<String, String> notes = {
        for (Row row in snapshot.select(
            "SELECT transaction_pk, note FROM transactions"))
          row["transaction_pk"] as String: row["note"] as String,
      };
      expect(notes["user"], "museum\nFixed rate: 1 EUR = 4.9730 RON");
      expect(notes["statement"], "Statement rate: 1 EUR = 5.0900 RON");
      expect(notes["statement with its amount"], notes["statement"]);
      expect(notes["day-rate"], "");
      expect(notes["settled"], "dinner\n-12.0 eur at 1 EUR = 5.0983 RON");
      expect(notes["estimate"], "dinner\n-12.0 eur at 1 EUR = 4.9700 RON (estimate)");
      expect(
          snapshot.select("SELECT transaction_pk, amount FROM transactions WHERE transaction_pk "
              "IN ('settled', 'estimate') ORDER BY amount").map((row) => row["amount"]),
          [-61.18, -59.64]);
      expect(notes["long"]!.length, NOTE_LIMIT);
      expect(notes["long"], startsWith("x" * (NOTE_LIMIT - 5) + "\nFixe"));
      expect(
          snapshot.select("SELECT name FROM sqlite_master WHERE name = 'exchange_rates'"),
          isEmpty);
      expect(
          snapshot
              .select('PRAGMA table_info("transactions")')
              .map((row) => row["name"])
              .where((name) => (name as String).startsWith("exchange_rate")),
          isEmpty);
      snapshot.dispose();
    });

    test('the export steps include the fixed-rate step', () {
      expect(
          cashewExportSteps.map((step) => step.lostKey),
          contains("export-to-cashew-lost-dated-rates"));
    });
  });

  group('fetching', () {
    String body(Map<String, double> rates) =>
        json.encode({"date": "x", "usd": rates});

    test('a day comes from the primary address', () async {
      List<Uri> asked = [];
      MockClient client = MockClient((request) async {
        asked.add(request.url);
        return http.Response(body({"eur": 0.92, "ron": 4.554}), 200);
      });
      expect((await fetchSnapshot("2025-03-03", client: client)).rates,
          {"eur": 0.92, "ron": 4.554});
      expect(asked.single.host, "cdn.jsdelivr.net");
      expect(asked.single.path, contains("@2025-03-03/"));
    });

    test('the fallback address serves a day the first one fails', () async {
      List<String> hosts = [];
      MockClient client = MockClient((request) async {
        hosts.add(request.url.host);
        return request.url.host == "cdn.jsdelivr.net"
            ? http.Response("busy", 503)
            : http.Response(body({"eur": 0.92}), 200);
      });
      expect((await fetchSnapshot("2025-03-03", client: client)).rates,
          {"eur": 0.92});
      expect(hosts, ["cdn.jsdelivr.net", "2025-03-03.currency-api.pages.dev"]);
    });

    test('a day without a snapshot differs from a failed request', () async {
      Future<SnapshotAnswer> answer(MockClientHandler handler) =>
          fetchSnapshot("2025-12-10", client: MockClient(handler));
      expect(await answer((request) async => http.Response("", 404)),
          (rates: null, published: false));
      expect(await answer((request) async => http.Response("busy", 503)),
          (rates: null, published: true));
      expect(await answer((request) async => throw http.ClientException("offline")),
          (rates: null, published: true));
    });

    test('an answer without rates counts as a failure', () async {
      for (String broken in ["{}", '{"usd": {}}', '{"usd": null}', "<html>", '{"usd": {"eur": 0}}']) {
        MockClient client = MockClient((request) async => http.Response(broken, 200));
        expect(await fetchSnapshot("latest", client: client),
            (rates: null, published: true), reason: broken);
      }
    });

    test('needed days: foreign days, a EUR budget\'s RON days and month ends',
        () async {
      FinanceDatabase db = await walletsDatabase();
      await addTransaction(db, "eur-march", date: DateTime(2025, 3, 3, 12));
      await addTransaction(db, "ron-before-budget",
          walletFk: "0", date: DateTime(2025, 4, 1, 12));
      await addTransaction(db, "ron-in-budget",
          walletFk: "0", date: DateTime(2025, 6, 10, 12));
      await addTransaction(db, "old", date: DateTime(2024, 1, 15, 12));
      await addTransaction(db, "future", date: DateTime(2027, 1, 1, 12));
      Set<String> withoutBudget = await daysNeeded(db, "ron",
          now: DateTime(2025, 8, 14, 9));
      expect(withoutBudget, containsAll(["2025-03-03", firstSnapshotDay, "2025-07-31", "2025-08-14"]));
      expect(withoutBudget, isNot(contains("2025-06-10")));
      expect(withoutBudget, isNot(contains("2027-01-01")));
      expect(withoutBudget, contains("2024-03-31"));
      await db.into(db.budgets).insert(BudgetsCompanion.insert(
            name: "Holiday",
            amount: 300,
            startDate: DateTime(2025, 5, 1),
            endDate: DateTime(2025, 12, 31),
            periodLength: 1,
            order: 0,
            walletFk: Value("1"),
          ));
      Set<String> withBudget = await daysNeeded(db, "ron",
          now: DateTime(2025, 8, 14, 9));
      expect(withBudget, contains("2025-06-10"));
      expect(withBudget, isNot(contains("2025-04-01")));
      await db.close();
    });

    test('needed days: the RON days of periods in which a budget was in EUR', () async {
      FinanceDatabase db = await walletsDatabase();
      await addTransaction(db, "before", walletFk: "0", date: DateTime(2025, 4, 1, 12));
      await addTransaction(db, "in-eur", walletFk: "0", date: DateTime(2025, 6, 10, 12));
      await addTransaction(db, "in-ron", walletFk: "0", date: DateTime(2025, 7, 4, 12));
      await db.into(db.budgets).insert(BudgetsCompanion.insert(
            budgetPk: Value("trips"),
            name: "Trips",
            amount: 1500,
            startDate: DateTime(2025, 5, 1),
            endDate: DateTime(2025, 5, 1),
            periodLength: 1,
            reoccurrence: Value(BudgetReoccurence.monthly),
            order: 0,
            walletFk: Value("0"),
          ));
      expect(await daysNeeded(db, "ron", now: DateTime(2025, 8, 14, 9)), isEmpty);
      await db.into(db.budgetSpans).insert(BudgetSpansCompanion.insert(
            budgetSpanPk: "trips:2025-07-01",
            budgetFk: "trips",
            untilDay: "2025-07-01",
            amount: 300,
            walletFk: "1",
            income: false,
            startDate: DateTime(2025, 5, 1),
            periodLength: 1,
            reoccurrence: Value(BudgetReoccurence.monthly),
            isAbsoluteSpendingLimit: false,
            categoryLimits: [],
          ));
      Set<String> days = await daysNeeded(db, "ron", now: DateTime(2025, 8, 14, 9));
      // The last days of the months are the last days of the periods.
      expect(days, containsAll(["2025-06-10", "2025-06-30"]));
      expect(days, isNot(contains("2025-04-01")));
      expect(days, isNot(contains("2025-07-04")));
      await db.close();
    });

    String dayIn(http.Request request) =>
        RegExp(r"\d{4}-\d{2}-\d{2}").firstMatch(request.url.toString())!.group(0)!;

    test('a backfill stores every missing day of the currencies in use, newest first',
        () async {
      FinanceDatabase db = await walletsDatabase();
      for (int day = 1; day <= 5; day++) {
        await addTransaction(db, "t$day", date: DateTime(2025, 3, day, 12));
      }
      List<String> asked = [];
      MockClient client = MockClient((request) async {
        asked.add(dayIn(request));
        return http.Response(body({"eur": 0.92, "ron": 4.554, "jpy": 150}), 200);
      });
      List<(int, int)> progress = [];
      Future<BackfillResult> backfill() => backfillExchangeRates(db,
          primary: "ron",
          cachedCurrencyExchange: {"eur": 0.9, "ron": 4.59, "jpy": 151},
          client: client,
          onProgress: (done, total) => progress.add((done, total)),
          now: DateTime(2025, 3, 6, 9));
      BackfillResult result = await backfill();
      expect((result.stored, result.failed), (5, false));
      expect(asked, ["2025-03-05", "2025-03-04", "2025-03-03", "2025-03-02", "2025-03-01"]);
      expect(progress, [(0, 5), (4, 5), (5, 5)]);
      List<DatedExchangeRate> rows = await db.select(db.exchangeRates).get();
      expect(rows.map((r) => r.currency).toSet(), {"eur", "ron"});
      expect(rows.length, 10);
      expect((await backfill()).stored, 0);
      expect(asked, hasLength(5));
      await db.close();
    });

    test('a long backfill writes its days without refreshing the screen', () async {
      FinanceDatabase db = await walletsDatabase();
      for (int day = 0; day < 20; day++) {
        await addTransaction(db, "t$day", date: DateTime(2025, 3, 1 + day, 12));
      }
      int updates = 0;
      var watched = db
          .tableUpdates(TableUpdateQuery.onTable(db.exchangeRates))
          .listen((_) => updates++);
      BackfillResult result = await backfillExchangeRates(db,
          primary: "ron",
          daysPerWrite: 8,
          client: MockClient(
              (request) async => http.Response(body({"eur": 0.92, "ron": 4.554}), 200)),
          now: DateTime(2025, 3, 21, 9));
      await pumpEventQueue();
      expect(result.stored, 20);
      expect(updates, 0);
      expect(await db.select(db.exchangeRates).get(), hasLength(40));
      notifyRatesChanged(db);
      await pumpEventQueue();
      expect(updates, 1);
      await watched.cancel();
      await db.close();
    });

    test('a cancelled backfill keeps the days it downloaded', () async {
      FinanceDatabase db = await walletsDatabase();
      for (int day = 1; day <= 9; day++) {
        await addTransaction(db, "t$day", date: DateTime(2025, 3, day, 12));
      }
      int requests = 0;
      MockClient client = MockClient((request) async {
        requests++;
        return http.Response(body({"eur": 0.92, "ron": 4.554}), 200);
      });
      BackfillResult result = await backfillExchangeRates(db,
          primary: "ron",
          client: client,
          shouldCancel: () => requests >= 4,
          now: DateTime(2025, 3, 10, 9));
      expect(result.stored, 4);
      expect(requests, 4);
      expect(await db.select(db.exchangeRates).get(), hasLength(8));
      await db.close();
    });

    test('an abandoned backfill writes nothing more', () async {
      FinanceDatabase db = await walletsDatabase();
      await addTransaction(db, "t", date: DateTime(2025, 3, 1, 12));
      bool abandoned = false;
      BackfillResult result = await backfillExchangeRates(db,
          primary: "ron",
          client: MockClient((request) async {
            abandoned = true;
            return http.Response(body({"eur": 0.92, "ron": 4.554}), 200);
          }),
          shouldAbandon: () => abandoned,
          now: DateTime(2025, 3, 10, 9));
      expect(result.stored, 0);
      expect(await db.select(db.exchangeRates).get(), isEmpty);
      await db.close();
    });

    test('an offline backfill stops at the first requests that all fail', () async {
      FinanceDatabase db = await walletsDatabase();
      for (int day = 1; day <= 20; day++) {
        await addTransaction(db, "t$day", date: DateTime(2025, 3, day, 12));
      }
      Set<String> asked = {};
      BackfillResult result = await backfillExchangeRates(db,
          primary: "ron",
          client: MockClient((request) async {
            asked.add(dayIn(request));
            throw http.ClientException("offline");
          }),
          now: DateTime(2025, 3, 21, 9));
      expect((result.stored, result.failed), (0, true));
      expect(asked, hasLength(4));
      await db.close();
    });

    test('days and currencies the API never published are asked for once', () async {
      FinanceDatabase db = await walletsDatabase();
      await db.into(db.wallets).insert(WalletsCompanion.insert(
          walletPk: Value("2"), name: "ZWG", order: 2, currency: Value("zwg")));
      for (int day = 1; day <= 6; day++) {
        await addTransaction(db, "t$day", date: DateTime(2025, 12, day + 4, 12));
      }
      List<String> asked = [];
      MockClient client = MockClient((request) async {
        String day = dayIn(request);
        asked.add(day);
        // No snapshot of December 8 and 10, and ZWG only from December 7 on.
        if (day == "2025-12-08" || day == "2025-12-10") return http.Response("", 404);
        return http.Response(
            body({
              "eur": 0.92,
              "ron": 4.554,
              if (day.compareTo("2025-12-07") >= 0) "zwg": 26,
            }),
            200);
      });
      DateTime now = DateTime(2025, 12, 11, 9);
      const Map<String, dynamic> latest = {"eur": 0.9, "ron": 4.59, "zwg": 26};
      RateGaps gaps = RateGaps();
      Future<BackfillResult> backfill() => backfillExchangeRates(db,
          primary: "ron",
          cachedCurrencyExchange: latest,
          gaps: gaps,
          client: client,
          now: now);
      BackfillResult first = await backfill();
      expect((first.stored, first.failed), (4, false));
      // The snapshot of a recent day can still come, so only the older days are gaps.
      expect(gaps.days, {
        "2025-12-05": {"zwg"},
        "2025-12-06": {"zwg"},
      });
      now = DateTime(2025, 12, 14, 9);
      await backfill();
      expect(gaps.days["2025-12-08"], {RateGaps.wholeDay});
      expect(gaps.days["2025-12-10"], {RateGaps.wholeDay});
      asked.clear();
      await backfill();
      expect(asked, isEmpty);
      RatesByDateStatus status = await ratesByDateStatus(db,
          primary: "ron", cachedCurrencyExchange: latest, gaps: gaps, now: now);
      expect(status.missingDays, 0);
      expect(status.unpublishedDays, status.neededDays - status.cachedDays);
      expect(status.unpublishedDays, greaterThanOrEqualTo(4));
      await db.close();
    });

    test('gaps are remembered for a month', () async {
      SharedPreferences.setMockInitialValues({});
      global.sharedPreferences = await SharedPreferences.getInstance();
      RateGaps gaps = loadRateGaps(now: DateTime(2026, 1, 1));
      expect(gaps.days, isEmpty);
      gaps.add("2025-12-10", {RateGaps.wholeDay});
      await saveRateGaps(gaps, now: DateTime(2026, 1, 1));
      gaps = loadRateGaps(now: DateTime(2026, 1, 20));
      expect(gaps.covers("2025-12-10", "eur"), isTrue);
      gaps.add("2025-12-05", {"zwg"});
      await saveRateGaps(gaps, now: DateTime(2026, 1, 20));
      gaps = loadRateGaps(now: DateTime(2026, 1, 30));
      expect(gaps.covers("2025-12-05", "zwg"), isTrue);
      expect(gaps.covers("2025-12-05", "eur"), isFalse);
      expect(loadRateGaps(now: DateTime(2026, 2, 1)).days, isEmpty);
    });
  });

  group('CSV columns', () {
    Transaction t({double? rate, String? currency, FixedRateOrigin? origin}) =>
        Transaction(
          transactionPk: "t",
          name: "Museum",
          amount: -100,
          note: "",
          categoryFk: "0",
          walletFk: "1",
          dateCreated: DateTime(2025, 3, 3),
          income: false,
          paid: true,
          skipPaid: false,
          exchangeRate: rate,
          exchangeRateCurrency: currency,
          exchangeRateOrigin: origin,
        );

    // Writes a transaction's columns after Cashew's, then reads them back.
    ({double? rate, String? currency, FixedRateOrigin? origin}) roundTrip(
        Transaction transaction) {
      Map<String, String> values = fixedRateCsvValues(transaction);
      List<String> headers = ["title", "amount", ...values.keys];
      List<String> row = ["Museum", "-100", ...values.values];
      return fixedRateFromCsv(headers, row);
    }

    test('a user rate and a statement rate survive a round trip', () {
      var user = roundTrip(t(rate: 4.973, currency: "ron", origin: FixedRateOrigin.user));
      expect([user.rate, user.currency, user.origin], [4.973, "ron", FixedRateOrigin.user]);
      var statement = roundTrip(
          t(rate: 20 / 101.8, currency: "eur", origin: FixedRateOrigin.statement));
      expect([statement.rate, statement.currency, statement.origin],
          [20 / 101.8, "eur", FixedRateOrigin.statement]);
    });

    test('the user\'s choice of the rate of the day survives without a rate', () {
      var choice = roundTrip(t(origin: FixedRateOrigin.user));
      expect([choice.rate, choice.currency, choice.origin], [null, null, FixedRateOrigin.user]);
    });

    test('a Cashew CSV without the columns imports with no fixed rate', () {
      var none = fixedRateFromCsv(["title", "amount"], ["Lunch", "-10"]);
      expect([none.rate, none.currency, none.origin], [null, null, null]);
    });
  });
}
