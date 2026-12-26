import 'package:budget/database/datedRatesSql.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/exchangeRateHistory.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/widget_harness.dart';

// The SQL conversion and DatedRates must give the same numbers for the same cache, custom history
// and rows.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;

  setUp(() async {
    await loadTestSettings({
      "exchangeRatesByDate": true,
      "cachedCurrencyExchange": {"eur": 0.9, "ron": 4.59, "usd": 1.0},
    });
    db = FinanceDatabase(NativeDatabase.memory());
    for ((String, String) wallet in [("0", "ron"), ("1", "eur"), ("2", "xks")]) {
      await db.into(db.wallets).insert(WalletsCompanion.insert(
            walletPk: Value(wallet.$1),
            name: wallet.$2,
            order: int.parse(wallet.$1),
            currency: Value(wallet.$2),
          ));
    }
    for ((String, String, double) row in [
      ("eur", "2024-03-02", 0.92),
      ("ron", "2024-03-02", 4.5724),
      ("eur", "2025-03-03", 0.92),
      ("ron", "2025-03-03", 4.554),
      ("eur", "2025-06-10", 0.90),
      ("ron", "2025-06-10", 4.545),
      ("usd", "2025-06-10", 1.0),
      ("eur", "2026-12-14", 0.90),
      ("ron", "2026-12-14", 4.59),
    ]) {
      await storeSnapshot(db, row.$2, {row.$1: row.$3}, {row.$1});
    }
    for ((String, String, double?) row in [
      ("eur", "2026-11-02", 0.85),
      ("eur", "2026-12-01", null),
      ("xks", "2026-06-01", 2.0),
      ("xks", "2026-09-01", 2.2),
    ]) {
      await db.into(db.customRates).insert(CustomRatesCompanion.insert(
          customRatePk: "${row.$1}:${row.$2}",
          currencyCode: row.$1,
          day: row.$2,
          unitsPerUsd: Value(row.$3)));
    }
    int n = 0;
    for (DateTime date in [
      DateTime(2024, 1, 15, 12),
      DateTime(2025, 3, 3, 12),
      DateTime(2025, 4, 1, 12),
      DateTime(2025, 6, 10, 12),
      DateTime(2026, 11, 10, 12),
      DateTime(2026, 12, 14, 12),
    ]) {
      for (String walletFk in ["0", "1", "2"]) {
        n++;
        await db.into(db.transactions).insert(TransactionsCompanion.insert(
              transactionPk: Value("t$n"),
              name: "Row $n",
              amount: -10.0 * n,
              note: "",
              categoryFk: "0",
              walletFk: Value(walletFk),
              dateCreated: Value(date),
            ));
      }
    }
    // Fixed rates: one straight to RON, one onward from USD.
    await setFixedRate(db, "t5", rate: 4.973, currency: "ron", origin: FixedRateOrigin.user);
    await setFixedRate(db, "t10", rate: 1.1, currency: "usd", origin: FixedRateOrigin.statement);
    // Payments in another currency: euros from the RON account, one of them at an amount that the user typed, and
    // dollars from the EUR account.
    for ((String, String, double) payment in [("t4", "eur", 5.0), ("t13", "eur", 4.9), ("t11", "usd", 0.93)]) {
      Transaction t = await db.getTransactionFromPk(payment.$1);
      await setTransactionCurrency(
          db,
          t,
          TransactionCurrency.withAmounts(
            originalAmount: t.amount / 3,
            originalCurrency: payment.$2,
            accountAmount: t.amount / 3 * payment.$3,
            source: AccountAmountSource.userAmount,
          ));
    }
  });
  tearDown(() => db.close());

  for (String to in ["ron", "eur", "usd"]) {
    test('each row converts to $to as DatedRates converts it', () async {
      DatedRates rates = await loadDatedRates(db);
      Map<String, String> currencyOf = {"0": "ron", "1": "eur", "2": "xks"};
      for (Transaction t in await db.select(db.transactions).get()) {
        String accountCurrency = currencyOf[t.walletFk]!;
        Expression<double> converted =
            flowAmount(db, db.transactions, accountCurrency: accountCurrency, to: to)
                .amount;
        double sql = (await (db.selectOnly(db.transactions)
                  ..addColumns([converted])
                  ..where(db.transactions.transactionPk.equals(t.transactionPk)))
                .map((row) => row.read(converted)!)
                .getSingle());
        double memory = transactionAmountIn(t,
            accountCurrency: accountCurrency, to: to, rates: rates);
        expect(sql, closeTo(memory, 1e-6),
            reason: "${t.transactionPk} on ${t.dateCreated} from $accountCurrency");
      }
    });
  }

  test('a summing stream re-runs when rates arrive', () async {
    // t8 is the EUR row of April 1, 2025, which has no snapshot of its own yet.
    Expression<double> converted =
        flowAmount(db, db.transactions, accountCurrency: "eur", to: "ron").amount;
    Expression<double> total = converted.sum();
    List<double> totals = [];
    var subscription = (db.selectOnly(db.transactions)
          ..addColumns([total])
          ..where(db.transactions.transactionPk.equals("t8")))
        .map((row) => row.read(total)!)
        .watchSingle()
        .listen(totals.add);
    await pumpEventQueue();
    expect(totals.last, closeTo(-80 * 4.554 / 0.92, 1e-9));
    await storeSnapshot(db, "2025-04-01", {"eur": 0.8, "ron": 4.0}, {"eur", "ron"});
    await pumpEventQueue();
    expect(totals.last, closeTo(-80 * 4.0 / 0.8, 1e-9));
    await db.into(db.customRates).insert(CustomRatesCompanion.insert(
        customRatePk: "eur:2025-01-01", currencyCode: "eur", day: "2025-01-01",
        unitsPerUsd: Value(0.5)));
    await pumpEventQueue();
    expect(totals.last, closeTo(-80 * 4.0 / 0.5, 1e-9));
    await subscription.cancel();
  });
}
