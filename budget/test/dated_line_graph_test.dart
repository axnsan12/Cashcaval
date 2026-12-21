import 'package:budget/database/tables.dart';
import 'package:budget/pages/homePage/homePageLineGraph.dart';
import 'package:budget/struct/datedRates.dart';
import 'package:budget/widgets/lineGraph.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/widget_harness.dart';

TransactionWallet wallet(String pk, String currency) => TransactionWallet(
      walletPk: pk,
      name: currency,
      dateCreated: DateTime(2025),
      order: int.parse(pk),
      currency: currency,
      decimals: 2,
      archived: false,
    );

Transaction row(String pk, String walletFk, double amount, DateTime date) => Transaction(
      transactionPk: pk,
      name: pk,
      amount: amount,
      note: "",
      categoryFk: "food",
      walletFk: walletFk,
      dateCreated: date,
      income: amount > 0,
      paid: true,
      skipPaid: false,
    );

void main() {
  AllWallets allWallets = AllWallets(
    list: [wallet("0", "ron"), wallet("1", "eur")],
    indexedByPk: {"0": wallet("0", "ron"), "1": wallet("1", "eur")},
  );
  DatedRates rates = DatedRates.fromRows(
    snapshotRows: const [
      ("eur", "2025-06-10", 0.90),
      ("ron", "2025-06-10", 4.545),
      ("eur", "2025-12-31", 0.90),
      ("ron", "2025-12-31", 4.572),
      ("eur", "2026-12-14", 0.90),
      ("ron", "2026-12-14", 4.59),
    ],
    customRows: const [],
  );

  late Map<String, dynamic> settings;
  setUp(() async {
    await loadTestSettings({"selectedWalletPk": "0", "exchangeRatesByDate": true});
    settings = {"selectedWalletPk": "0", "exchangeRatesByDate": true};
  });

  test('example 5: the net worth graph values balances at each point\'s date', () {
    List<Pair> points = calculatePoints(CalculatePointsParams(
      // Newest first, as the graph loads them.
      transactions: [
        row("eur-in", "1", 200, DateTime(2026, 6, 1, 12)),
        row("ron-in", "0", 3000, DateTime(2026, 6, 1, 12)),
      ],
      customStartDate: DateTime(2025, 12, 31),
      customEndDate: DateTime(2026, 12, 14),
      totalSpentBefore: 0,
      isIncome: null,
      allWallets: allWallets,
      showCumulativeSpending: true,
      appStateSettingsPassed: settings,
      rates: rates,
      balancesBeforeStart: {"ron": 9000, "eur": 800},
    ));
    expect(points.first.y, closeTo(13064, 1e-6));
    expect(points.last.y, closeTo(17100, 1e-6));
  });

  test('flows accumulate at the rates of their days', () {
    List<Pair> points = calculatePoints(CalculatePointsParams(
      transactions: [
        row("dec", "1", -10, DateTime(2025, 12, 31, 12)),
        row("jun", "1", -10, DateTime(2025, 6, 10, 12)),
      ],
      customStartDate: DateTime(2025, 6, 10),
      customEndDate: DateTime(2025, 12, 31),
      totalSpentBefore: 0,
      isIncome: false,
      allWallets: allWallets,
      showCumulativeSpending: true,
      appStateSettingsPassed: settings,
      rates: rates,
    ));
    expect(points.first.y, closeTo(-50.5, 1e-6));
    expect(points.last.y, closeTo(-50.5 - 50.8, 1e-6));
  });

  test('a budget graph sums in the budget\'s currency', () {
    List<Pair> points = calculatePoints(CalculatePointsParams(
      transactions: [
        row("ron", "0", -101, DateTime(2025, 6, 10, 12)),
        row("eur", "1", -20, DateTime(2025, 6, 10, 12)),
      ],
      customStartDate: DateTime(2025, 6, 10),
      customEndDate: DateTime(2025, 6, 10),
      totalSpentBefore: 0,
      isIncome: null,
      allWallets: allWallets,
      showCumulativeSpending: true,
      appStateSettingsPassed: settings,
      rates: rates,
      toCurrency: "eur",
    ));
    expect(points.last.y, closeTo(-20 - 101 / 5.05, 1e-6));
  });
}
