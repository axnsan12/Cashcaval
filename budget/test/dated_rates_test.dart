import 'package:budget/database/tables.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/exchangeRateHistory.dart';
import 'package:budget/struct/settings.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/widget_harness.dart';

// The worked examples' snapshot values: units per US dollar.
const List<(String, String, double)> exampleSnapshots = [
  ("eur", "2024-03-02", 0.92),
  ("ron", "2024-03-02", 4.5724),
  ("eur", "2025-03-03", 0.92),
  ("ron", "2025-03-03", 4.554),
  ("eur", "2025-06-10", 0.90),
  ("ron", "2025-06-10", 4.545),
  ("eur", "2025-12-31", 0.90),
  ("ron", "2025-12-31", 4.572),
  ("eur", "2026-12-14", 0.90),
  ("ron", "2026-12-14", 4.59),
];

DatedRates exampleRates({List<(String, String, double?)> custom = const []}) =>
    DatedRates.fromRows(
      snapshotRows: exampleSnapshots,
      customRows: custom,
      todaysRates: {"eur": 0.9, "ron": 4.59, "xks": 2.5},
    );

Transaction transaction({
  double amount = -100,
  DateTime? date,
  double? exchangeRate,
  String? exchangeRateCurrency,
  FixedRateOrigin? origin,
  String walletFk = "1",
}) =>
    Transaction(
      transactionPk: "t",
      name: "Row",
      amount: amount,
      note: "",
      categoryFk: "0",
      walletFk: walletFk,
      dateCreated: date ?? DateTime(2025, 3, 3, 12),
      income: amount > 0,
      paid: true,
      skipPaid: false,
      exchangeRate: exchangeRate,
      exchangeRateCurrency: exchangeRateCurrency,
      exchangeRateOrigin: origin,
    );

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('the rate of a day', () {
    DatedRates rates = exampleRates();

    test('the exact day', () {
      expect(rates.rateOn("2025-03-03", "eur", "ron"), closeTo(4.95, 1e-9));
      expect(rates.isApproximate("2025-03-03", "eur", "ron"), isFalse);
    });

    test('the nearest earlier day', () {
      expect(rates.rateOn("2025-04-01", "eur", "ron"), closeTo(4.95, 1e-9));
      expect(rates.isApproximate("2025-04-01", "eur", "ron"), isTrue);
    });

    test('the nearest later day before the first snapshot', () {
      expect(rates.rateOn("2024-01-15", "eur", "ron"), closeTo(4.97, 1e-9));
      expect(rates.isApproximate("2024-01-15", "eur", "ron"), isTrue);
    });

    test('today\'s rate when a currency has no snapshots', () {
      expect(rates.rateOn("2025-03-03", "xks", "ron"), closeTo(4.554 / 2.5, 1e-9));
      expect(rates.rateOn("2025-03-03", "abc", "ron"), closeTo(4.554, 1e-9));
    });

    test('the same currency is 1', () {
      expect(rates.rateOn("2025-03-03", "ron", "ron"), 1);
      expect(rates.isApproximate("2024-01-15", "ron", "ron"), isFalse);
    });
  });

  group('custom rates', () {
    DatedRates rates = exampleRates(custom: [
      ("eur", "2026-11-02", 0.85),
      ("eur", "2026-12-01", null),
      ("xks", "2026-06-01", 2.0),
      ("xks", "2026-09-01", 2.2),
    ]);

    test('apply from their day on', () {
      expect(rates.rateOn("2026-11-10", "eur", "ron"),
          closeTo(rates.unitsPerUsdOn("ron", "2026-11-10") / 0.85, 1e-9));
      expect(rates.unitsPerUsdOn("eur", "2026-11-10"), 0.85);
      expect(rates.rateOn("2025-03-03", "eur", "ron"), closeTo(4.95, 1e-9));
    });

    test('a removal returns later days to dated rates', () {
      expect(rates.rateOn("2026-12-14", "eur", "ron"), closeTo(5.1, 1e-9));
      expect(rates.unitsPerUsdOn("eur", "2026-11-30"), 0.85);
    });

    test('a currency the API does not know uses its earliest value before it', () {
      expect(rates.unitsPerUsdOn("xks", "2025-01-01"), 2.0);
      expect(rates.unitsPerUsdOn("xks", "2026-07-01"), 2.0);
      expect(rates.unitsPerUsdOn("xks", "2026-10-01"), 2.2);
      expect(rates.isExact("xks", "2025-01-01"), isTrue);
    });
  });

  group('converting a transaction', () {
    DatedRates rates = exampleRates();
    setUp(() => loadTestSettings({"exchangeRatesByDate": true}));

    test('at the rate of its day', () {
      expect(
          transactionAmountIn(transaction(),
              accountCurrency: "eur", to: "ron", rates: rates),
          closeTo(-495, 1e-9));
    });

    test('a fixed rate to the total\'s currency wins', () {
      expect(
          transactionAmountIn(
              transaction(exchangeRate: 4.973, exchangeRateCurrency: "ron"),
              accountCurrency: "eur",
              to: "ron",
              rates: rates),
          closeTo(-497.3, 1e-9));
    });

    test('a fixed rate to another currency converts onward at the day\'s rate', () {
      // A RON row with a statement rate to EUR, in a USD total.
      expect(
          transactionAmountIn(
              transaction(
                  amount: -101.8,
                  date: DateTime(2025, 6, 10, 12),
                  exchangeRate: 20 / 101.8,
                  exchangeRateCurrency: "eur"),
              accountCurrency: "ron",
              to: "usd",
              rates: exampleRates()),
          closeTo(-20 / 0.9 * 1, 1e-6));
    });

    test('an amount in the total\'s currency ignores its fixed rate', () {
      expect(
          transactionAmountIn(
              transaction(exchangeRate: 4.973, exchangeRateCurrency: "ron"),
              accountCurrency: "eur",
              to: "eur",
              rates: rates),
          -100);
    });

    test('with the setting off, today\'s rate and no fixed rates', () async {
      await loadTestSettings({
        "exchangeRatesByDate": false,
        "cachedCurrencyExchange": {"eur": 0.9, "ron": 4.59},
      });
      expect(
          transactionAmountIn(
              transaction(exchangeRate: 4.973, exchangeRateCurrency: "ron"),
              accountCurrency: "eur",
              to: "ron",
              rates: rates),
          closeTo(-510, 1e-9));
    });
  });

  group('statement rates', () {
    late FinanceDatabase db;
    DatedRates rates = exampleRates();

    setUp(() async {
      await loadTestSettings();
      db = FinanceDatabase(NativeDatabase.memory());
      for ((String, String) wallet in [("0", "ron"), ("1", "eur")]) {
        await db.into(db.wallets).insert(WalletsCompanion.insert(
              walletPk: Value(wallet.$1),
              name: wallet.$2,
              order: int.parse(wallet.$1),
              currency: Value(wallet.$2),
            ));
      }
    });
    tearDown(() => db.close());

    Future<Transaction> boatTrip(
        {double? rate, String? currency, FixedRateOrigin? origin}) async {
      await db.into(db.transactions).insert(
          transaction(
            amount: -101.8,
            walletFk: "0",
            date: DateTime(2025, 6, 10, 12),
            exchangeRate: rate,
            exchangeRateCurrency: currency,
            origin: origin,
          ),
          mode: InsertMode.insertOrReplace);
      return (db.select(db.transactions)).getSingle();
    }

    StatementAmounts amounts = const StatementAmounts(
        bookedAmount: -101.8, originalAmount: -20, originalCurrency: "eur");

    test('written, then unchanged, then replaced by a newer statement rate',
        () async {
      await boatTrip();
      expect(await applyStatementRate(db, "t", amounts, rates: rates),
          StatementRateResult.written);
      Transaction t = await db.select(db.transactions).getSingle();
      expect([t.exchangeRate, t.exchangeRateCurrency, t.exchangeRateOrigin],
          [20 / 101.8, "eur", FixedRateOrigin.statement]);
      expect(await applyStatementRate(db, "t", amounts, rates: rates),
          StatementRateResult.unchanged);
      expect(
          await applyStatementRate(
              db,
              "t",
              const StatementAmounts(
                  bookedAmount: -101.8, originalAmount: -20.1, originalCurrency: "eur"),
              rates: rates),
          StatementRateResult.written);
    });

    test('a user rate is kept', () async {
      await boatTrip(rate: 0.2, currency: "eur", origin: FixedRateOrigin.user);
      expect(await applyStatementRate(db, "t", amounts, rates: rates),
          StatementRateResult.keptUserRate);
    });

    test('a rate without an origin counts as the user\'s', () async {
      await boatTrip(rate: 0.2, currency: "eur");
      expect(await applyStatementRate(db, "t", amounts, rates: rates),
          StatementRateResult.keptUserRate);
    });

    test('the user\'s choice of the rate of the day is kept', () async {
      await boatTrip(origin: FixedRateOrigin.user);
      expect(await applyStatementRate(db, "t", amounts, rates: rates),
          StatementRateResult.keptUserRate);
    });

    test('not applicable: same currency, zero, or signs that differ', () async {
      await boatTrip();
      for (StatementAmounts bad in const [
        StatementAmounts(bookedAmount: -101.8, originalAmount: -101.8, originalCurrency: "ron"),
        StatementAmounts(bookedAmount: 0, originalAmount: -20, originalCurrency: "eur"),
        StatementAmounts(bookedAmount: -101.8, originalAmount: 20, originalCurrency: "eur"),
      ]) {
        expect(await applyStatementRate(db, "t", bad, rates: rates),
            StatementRateResult.notApplicable);
      }
    });

    test('implausible: more than 10 % from the rate of the day', () async {
      await boatTrip();
      expect(
          await applyStatementRate(
              db,
              "t",
              const StatementAmounts(
                  bookedAmount: -101.8, originalAmount: -25, originalCurrency: "eur"),
              rates: rates),
          StatementRateResult.implausible);
      expect((await db.select(db.transactions).getSingle()).exchangeRate, isNull);
    });

    test('clearing removes a statement rate and leaves a user rate', () async {
      await boatTrip(rate: 20 / 101.8, currency: "eur", origin: FixedRateOrigin.statement);
      expect(await clearStatementRate(db, "t"), isTrue);
      expect((await db.select(db.transactions).getSingle()).exchangeRate, isNull);
      await boatTrip(rate: 0.2, currency: "eur", origin: FixedRateOrigin.user);
      expect(await clearStatementRate(db, "t"), isFalse);
      expect((await db.select(db.transactions).getSingle()).exchangeRate, 0.2);
    });
  });

  test('the rates stream follows the cache and the custom history', () async {
    await loadTestSettings();
    FinanceDatabase db = FinanceDatabase(NativeDatabase.memory());
    List<DatedRates> seen = [];
    var subscription = watchDatedRates(db).listen(seen.add);
    await pumpEventQueue();
    await storeSnapshot(db, "2025-03-03", {"eur": 0.92}, {"eur"});
    await pumpEventQueue();
    expect(seen.last.unitsPerUsdOn("eur", "2025-03-03"), 0.92);
    expect(currentDatedRates.unitsPerUsdOn("eur", "2025-03-03"), 0.92);
    await db.into(db.customRates).insert(CustomRatesCompanion.insert(
        customRatePk: "eur:2025-01-01", currencyCode: "eur", day: "2025-01-01",
        unitsPerUsd: Value(0.8)));
    await pumpEventQueue();
    expect(seen.last.unitsPerUsdOn("eur", "2025-03-03"), 0.8);
    await subscription.cancel();
    await db.close();
  });
}
