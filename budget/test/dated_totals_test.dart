import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/exchangeRateHistory.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionCurrency.dart' show convertStatementRates;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/widget_harness.dart';

// The plan's worked examples, through the real total queries. Primary currency RON, a EUR card.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;
  late AllWallets allWallets;

  Future<void> addRow(String pk, String walletFk, double amount, DateTime date) =>
      db.into(db.transactions).insert(TransactionsCompanion.insert(
            transactionPk: Value(pk),
            name: pk,
            amount: amount,
            note: "",
            categoryFk: "food",
            walletFk: Value(walletFk),
            dateCreated: Value(date),
            paid: Value(true),
          ));

  setUp(() async {
    await loadTestSettings({
      "selectedWalletPk": "0",
      "exchangeRatesByDate": true,
      "cachedCurrencyExchange": {"eur": 0.9, "ron": 4.59},
    });
    db = FinanceDatabase(NativeDatabase.memory());
    global.database = db;
    List<TransactionWallet> wallets = [];
    for ((String, String) wallet in [("0", "ron"), ("1", "eur")]) {
      await db.into(db.wallets).insert(WalletsCompanion.insert(
            walletPk: Value(wallet.$1),
            name: wallet.$2,
            order: int.parse(wallet.$1),
            currency: Value(wallet.$2),
          ));
    }
    wallets = await db.select(db.wallets).get();
    allWallets = AllWallets(
        list: wallets, indexedByPk: {for (var w in wallets) w.walletPk: w});
    for ((String, String, double) row in [
      ("eur", "2024-03-02", 0.92),
      ("ron", "2024-03-02", 4.5724),
      ("eur", "2025-03-03", 0.92),
      ("ron", "2025-03-03", 4.554),
      ("eur", "2025-06-10", 0.90),
      ("ron", "2025-06-10", 4.545),
      ("eur", "2026-12-14", 0.90),
      ("ron", "2026-12-14", 4.59),
    ]) {
      await storeSnapshot(db, row.$2, {row.$1: row.$3}, {row.$1});
    }
    await addRow("museum", "1", -100, DateTime(2025, 3, 3, 12));
    await addRow("dinner", "1", -50, DateTime(2025, 6, 10, 12));
    await addRow("ron-spending", "0", -1200, DateTime(2025, 8, 1, 12));
  });
  tearDown(() => db.close());

  Future<double> spending2025({String? toCurrency}) async =>
      (await db
          .watchTotalOfBudget(
            allWallets: allWallets,
            start: DateTime(2025, 1, 1),
            end: DateTime(2025, 12, 31),
            categoryFks: null,
            categoryFksExclude: null,
            budgetTransactionFilters: null,
            memberTransactionFilters: null,
            toCurrency: toCurrency,
          )
          .first)!;

  test('example 1: 2025 spending converts each row at its day\'s rate', () async {
    expect(await spending2025(), closeTo(-1947.5, 1e-6));
  });

  test('example 1 with the setting off: today\'s rate', () async {
    appStateSettings["exchangeRatesByDate"] = false;
    expect(await spending2025(), closeTo(-1965, 1e-6));
  });

  test('example 2: a fixed rate counts the price in RON', () async {
    await setFixedRate(db, "museum",
        rate: 4.973, currency: "ron", origin: FixedRateOrigin.user);
    expect(await spending2025(), closeTo(-1949.8, 1e-6));
  });

  test('example 3: a EUR budget sums in euros, with a statement rate', () async {
    await db.delete(db.transactions).go();
    await addRow("museum", "1", -100, DateTime(2025, 3, 3, 12));
    await addRow("train", "0", -148.5, DateTime(2025, 3, 3, 12));
    await addRow("dinner", "1", -50, DateTime(2025, 6, 10, 12));
    await addRow("boat", "0", -101.8, DateTime(2025, 6, 10, 12));
    await setFixedRate(db, "museum",
        rate: 4.973, currency: "ron", origin: FixedRateOrigin.user);
    await setFixedRate(db, "boat",
        rate: 20 / 101.8, currency: "eur", origin: FixedRateOrigin.statement);
    // The original amount that the rate stands for changes no total.
    for (bool converted in [false, true]) {
      if (converted) expect(await convertStatementRates(db), isTrue);
      appStateSettings["exchangeRatesByDate"] = true;
      expect(await spending2025(toCurrency: "eur"), closeTo(-200, 1e-6));
      // With the setting off, the RON rows convert at today's rate: 250.30 / 5.10 = 49.08.
      appStateSettings["exchangeRatesByDate"] = false;
      expect(await spending2025(toCurrency: "eur"), closeTo(-150 - 250.3 / 5.1, 1e-6));
    }
  });

  test('a RON account sums as it is', () async {
    expect(
        (await db
            .watchTotalSpentInTimeRangeFromCategories(
              allWallets: AllWallets(
                  list: [allWallets.indexedByPk["0"]!],
                  indexedByPk: {"0": allWallets.indexedByPk["0"]!}),
              start: DateTime(2025, 1, 1),
              end: DateTime(2025, 12, 31),
              categoryFks: null,
              categoryFksExclude: null,
              budgetTransactionFilters: null,
              memberTransactionFilters: null,
            )
            .first),
        closeTo(-1200, 1e-6));
  });

  test('the total stream re-runs when a day\'s rate arrives', () async {
    await db.delete(db.exchangeRates).go();
    await storeSnapshot(db, "2024-03-02", {"eur": 0.92, "ron": 4.5724}, {"eur", "ron"});
    List<double?> totals = [];
    var subscription = db
        .watchTotalOfBudget(
          allWallets: allWallets,
          start: DateTime(2025, 1, 1),
          end: DateTime(2025, 12, 31),
          categoryFks: null,
          categoryFksExclude: null,
          budgetTransactionFilters: null,
          memberTransactionFilters: null,
        )
        .listen(totals.add);
    await pumpEventQueue();
    expect(totals.last, closeTo(-1200 - 150 * 4.97, 1e-6));
    await storeSnapshot(db, "2025-03-03", {"eur": 0.92, "ron": 4.554}, {"eur", "ron"});
    await pumpEventQueue();
    expect(totals.last, closeTo(-1200 - 150 * 4.95, 1e-6));
    await subscription.cancel();
  });
}
