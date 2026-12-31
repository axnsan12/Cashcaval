import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/balanceTransfer.dart' show roundToDecimals;
import 'package:budget/struct/budgetHistory.dart';
import 'package:budget/struct/budgetHistoryStorage.dart';
import 'package:budget/struct/currencyFunctions.dart' show amountRatioFromToCurrency;
import 'package:budget/struct/purchaseParts.dart' show mendPurchases;
import 'package:budget/struct/settings.dart';
import 'package:drift/drift.dart';

// Merging an account into another, with everything that names it.

// Moves the transactions of `from` to `to`, and all that names `from`, then deletes it. Of two linked external
// accounts, the one of `from` stays with `keepMoved`. When `from` is the main account, `to` takes its place and its
// key "0".
Future<void> mergeAccounts(
  FinanceDatabase db, {
  required TransactionWallet from,
  required TransactionWallet to,
  bool keepMoved = false,
}) async {
  List<TransactionWallet> wallets = await db.select(db.wallets).get();
  await db.moveWalletTransactions(
    AllWallets(list: wallets, indexedByPk: {for (TransactionWallet w in wallets) w.walletPk: w}),
    from.walletPk,
    to.walletPk,
  );
  await db.externalAccountsDao
      .moveAccountsToWallet(from.walletPk, to.walletPk, keepMoved: keepMoved);
  await moveAccountReferences(db, from.walletPk, to.walletPk);
  // Both can have paid a part of the same purchase.
  await mendPurchases(db, join: true);
  if (from.walletPk == "0") {
    // Read again, because the references changed it.
    await db.convertToPrimaryWallet(await db.getWalletInstance(to.walletPk));
  } else {
    await db.deleteWallet(from.walletPk, from.order);
  }
}

// The places on the home page that count the money of the accounts picked for them.
const Set<HomePageWidgetDisplay> _countsMoney = {
  HomePageWidgetDisplay.NetWorth,
  HomePageWidgetDisplay.AllSpendingSummary,
  HomePageWidgetDisplay.PieChart,
  HomePageWidgetDisplay.StackedBarGraph,
  HomePageWidgetDisplay.LineGraph,
};

// Moves what names the account `from`, besides its transactions and its external account, to `to`. Both still
// exist. Whatever counted the money of `from` counts the money of `to` afterwards, so nothing drops out of a total.
Future<void> moveAccountReferences(FinanceDatabase db, String from, String to) =>
    db.transaction(() async {
      List<TransactionWallet> wallets = await (db.select(db.wallets)
            ..orderBy([(w) => OrderingTerm.asc(w.order)]))
          .get();
      TransactionWallet source = wallets.firstWhere((w) => w.walletPk == from);
      TransactionWallet target = wallets.firstWhere((w) => w.walletPk == to);
      AmountMove move = AmountMove.of(wallets, source, target);

      List<HomePageWidgetDisplay> shown = target.homePageWidgetDisplay ?? [];
      List<HomePageWidgetDisplay> added = [
        for (HomePageWidgetDisplay place in source.homePageWidgetDisplay ?? [])
          if (_countsMoney.contains(place) && !shown.contains(place)) place
      ];
      if (added.isNotEmpty) {
        await db.createOrUpdateWallet(
            target.copyWith(homePageWidgetDisplay: Value([...shown, ...added])));
      }

      // Changes the values that each budget has now and the ones of its past and planned periods, each by its own
      // currency. A merge is no edit of the budget, so it begins no new span.
      for (Budget budget in await db.select(db.budgets).get()) {
        BudgetEdit edit = BudgetEdit(await loadBudgetHistory(db, budget.budgetPk))
          ..changeEveryPeriod((values, limits) => (
                budgetWithMergedAccount(values, from, to, move),
                limitsWithMergedAccount(limits, from, move,
                    absolute: values.isAbsoluteSpendingLimit),
              ));
        await storeBudgetEdit(db, edit);
      }
      for (Objective objective in await (db.select(db.objectives)
            ..where((o) => o.walletFk.equals(from)))
          .get()) {
        await db.createOrUpdateObjective(objective.copyWith(
            walletFk: move.walletPk, amount: move.convert(objective.amount)));
      }
      await _moveTemplates(db, from, to);
      if (appStateSettings["pendingReimbursementsWalletPk"] == from) {
        await updateSettings("pendingReimbursementsWalletPk", to, updateGlobalState: false);
      }
    });

// Where an amount goes that is in the currency of a merged account: to an account in the same currency, or else to
// the target of the merge, converted at today's rate as the transactions are.
class AmountMove {
  const AmountMove(this.walletPk, this.convert);

  factory AmountMove.of(
      List<TransactionWallet> wallets, TransactionWallet from, TransactionWallet to) {
    if (from.currency == to.currency) return AmountMove(to.walletPk, _unchanged);
    Iterable<TransactionWallet> sameCurrency =
        wallets.where((w) => w.walletPk != from.walletPk && w.currency == from.currency);
    TransactionWallet? other =
        sameCurrency.where((w) => !w.archived).firstOrNull ?? sameCurrency.firstOrNull;
    if (other != null) return AmountMove(other.walletPk, _unchanged);
    double ratio = amountRatioFromToCurrency(from.currency ?? "usd", to.currency ?? "usd") ?? 1;
    return AmountMove(to.walletPk, (amount) => roundToDecimals(amount * ratio, to.decimals));
  }

  static double _unchanged(double amount) => amount;

  final String walletPk;
  final double Function(double amount) convert;
}

// Returns `budget` after the account `from` was merged into `to`: it counts `to` in place of `from`, and its amount
// is where `move` says when it was in the currency of `from`.
Budget budgetWithMergedAccount(Budget budget, String from, String to, AmountMove move) {
  List<String>? counted = budget.walletFks;
  if (counted != null && counted.contains(from)) {
    counted = {for (String pk in counted) pk == from ? to : pk}.toList();
  }
  bool ownCurrency = budget.walletFk == from;
  return budget.copyWith(
    walletFks: Value(counted),
    walletFk: ownCurrency ? move.walletPk : null,
    amount: ownCurrency ? move.convert(budget.amount) : null,
  );
}

// Returns the category limits of a period after the account `from` was merged. A limit in percent has no currency, so
// only its account changes.
List<SpanCategoryLimit> limitsWithMergedAccount(
  List<SpanCategoryLimit> limits,
  String from,
  AmountMove move, {
  required bool absolute,
}) =>
    [
      for (SpanCategoryLimit limit in limits)
        limit.walletFk == from
            ? SpanCategoryLimit(
                categoryFk: limit.categoryFk,
                amount: absolute ? move.convert(limit.amount) : limit.amount,
                walletFk: move.walletPk,
              )
            : limit,
    ];

// Moves the account of the notification templates that come from Cashew's configurations, and of these.
Future<void> _moveTemplates(FinanceDatabase db, String from, String to) async {
  Value<DateTime> now = Value(DateTime.now());
  for (ExternalParseTemplate template in await db.externalAccountsDao.notificationTemplates()) {
    Object? definition = jsonDecode(template.definition);
    if (definition is! Map || definition["walletFk"] != from) continue;
    await (db.update(db.externalParseTemplates)
          ..where((t) => t.externalParseTemplatePk.equals(template.externalParseTemplatePk)))
        .write(ExternalParseTemplatesCompanion(
      definition: Value(jsonEncode({...definition, "walletFk": to})),
      dateTimeModified: now,
    ));
  }
  await (db.update(db.scannerTemplates)..where((t) => t.walletFk.equals(from)))
      .write(ScannerTemplatesCompanion(walletFk: Value(to), dateTimeModified: now));
}
