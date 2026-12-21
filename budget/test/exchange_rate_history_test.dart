import 'dart:convert';
import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/cashewExport.dart';
import 'package:budget/struct/exchangeRateHistory.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqlite3/sqlite3.dart';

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

    test('today\'s row comes from the cached rates, for currencies in use only',
        () async {
      FinanceDatabase db = await walletsDatabase();
      await seedTodaysRates(db, {"ron": 4.59, "eur": 0.9, "jpy": 150.0},
          now: DateTime(2026, 12, 14, 9));
      List<DatedExchangeRate> rows = await (db.select(db.exchangeRates)
            ..orderBy([(r) => OrderingTerm.asc(r.currency)]))
          .get();
      expect(rows.map((r) => [r.currency, r.day, r.unitsPerUsd, r.source]), [
        ["eur", "2026-12-14", 0.9, ExchangeRateSource.snapshot],
        ["ron", "2026-12-14", 4.59, ExchangeRateSource.snapshot],
      ]);
      await db.close();
    });

    test('seeding keeps a row already cached for today', () async {
      FinanceDatabase db = await walletsDatabase();
      await storeSnapshot(db, "2026-12-14", {"eur": 0.91}, {"eur"});
      await seedTodaysRates(db, {"ron": 4.59, "eur": 0.9},
          now: DateTime(2026, 12, 14, 9));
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

    test('fixed rates go into notes, and the rate table and columns go', () async {
      File file = File('${folder.path}/cashcaval.sqlite');
      FinanceDatabase db =
          await walletsDatabase(executor: NativeDatabase(file));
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
      await addTransaction(db, "day-rate", origin: FixedRateOrigin.user);
      await addTransaction(db, "long",
          note: "x" * 495, exchangeRate: 4.95, exchangeRateCurrency: "ron");
      await storeSnapshot(db, "2025-03-03", {"eur": 0.92}, {"eur"});
      await db.close();

      Database snapshot = sqlite3.open(file.path);
      prepareCashewExport(snapshot, steps: [fixedRatesExportStep(line: line)]);
      Map<String, String> notes = {
        for (Row row in snapshot.select(
            "SELECT transaction_pk, note FROM transactions"))
          row["transaction_pk"] as String: row["note"] as String,
      };
      expect(notes["user"], "museum\nFixed rate: 1 EUR = 4.9730 RON");
      expect(notes["statement"], "Statement rate: 1 EUR = 5.0900 RON");
      expect(notes["day-rate"], "");
      expect(notes["long"]!.length, NOTE_LIMIT);
      expect(notes["long"], startsWith("x" * 495 + "\nFixe"));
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
      expect(await fetchSnapshot("2025-03-03", client: client),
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
      expect(await fetchSnapshot("2025-03-03", client: client), {"eur": 0.92});
      expect(hosts, ["cdn.jsdelivr.net", "2025-03-03.currency-api.pages.dev"]);
    });

    test('a day neither address serves gives nothing', () async {
      MockClient client = MockClient((request) async => http.Response("", 404));
      expect(await fetchSnapshot("2024-01-15", client: client), isNull);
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

    test('a backfill stores currencies in use, newest first, up to its cap',
        () async {
      FinanceDatabase db = await walletsDatabase();
      for (int day = 1; day <= 5; day++) {
        await addTransaction(db, "t$day", date: DateTime(2025, 3, day, 12));
      }
      List<String> asked = [];
      MockClient client = MockClient((request) async {
        String day = RegExp(r"\d{4}-\d{2}-\d{2}").firstMatch(request.url.toString())!.group(0)!;
        asked.add(day);
        return http.Response(body({"eur": 0.92, "ron": 4.554, "jpy": 150}), 200);
      });
      int stored = await backfillExchangeRates(db,
          primary: "ron",
          cachedCurrencyExchange: {"eur": 0.9, "ron": 4.59, "jpy": 151},
          maxDays: 3,
          client: client,
          now: DateTime(2025, 3, 6, 9));
      expect(stored, 3);
      expect(asked, ["2025-03-05", "2025-03-04", "2025-03-03"]);
      List<DatedExchangeRate> rows = await db.select(db.exchangeRates).get();
      expect(rows.map((r) => r.currency).toSet(), {"eur", "ron"});
      expect(rows.length, 6);
      int second = await backfillExchangeRates(db,
          primary: "ron",
          cachedCurrencyExchange: {"eur": 0.9, "ron": 4.59},
          maxDays: 10,
          client: client,
          now: DateTime(2025, 3, 6, 9));
      expect(second, 2);
      expect(asked.sublist(3), ["2025-03-02", "2025-03-01"]);
      await db.close();
    });

    test('a cancelled backfill stops between batches', () async {
      FinanceDatabase db = await walletsDatabase();
      for (int day = 1; day <= 9; day++) {
        await addTransaction(db, "t$day", date: DateTime(2025, 3, day, 12));
      }
      int requests = 0;
      MockClient client = MockClient((request) async {
        requests++;
        return http.Response(body({"eur": 0.92, "ron": 4.554}), 200);
      });
      int stored = await backfillExchangeRates(db,
          primary: "ron",
          maxDays: null,
          client: client,
          shouldCancel: () => requests >= 4,
          now: DateTime(2025, 3, 10, 9));
      expect(stored, 4);
      expect(requests, 4);
      await db.close();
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
