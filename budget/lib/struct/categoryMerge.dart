import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/balanceTransfer.dart' show roundToDecimals;
import 'package:budget/struct/budgetHistory.dart';
import 'package:budget/struct/budgetHistoryStorage.dart';
import 'package:budget/struct/currencyFunctions.dart' show amountRatioFromToCurrency;
import 'package:drift/drift.dart';

// What names a category besides transactions, associated titles and composites: budgets with their category
// limits, rename rules and notification templates.

// Moves all of these from the category or subcategory `from`, which a merge is about to delete, to `to`.
// The subcategories of both still have to be where they were before the merge.
Future<void> moveCategoryReferences(FinanceDatabase db, String from, String to) =>
    db.transaction(() async {
      await _moveBudgets(db, from, to);
      await _moveRenameRules(db, from, to);
      await _moveTemplates(db, from, to);
    });

// Changes the values that each budget has now and the ones of its past and planned periods, which name the
// category too. A merge is no edit of the budget, so it begins no new span.
Future<void> _moveBudgets(FinanceDatabase db, String from, String to) async {
  Map<String, String?> mainCategoryOf = {
    for (TransactionCategory category in await db.select(db.categories).get())
      category.categoryPk: category.mainCategoryPk,
  };
  Map<String, String?> currencyOf = {
    for (TransactionWallet wallet in await db.select(db.wallets).get())
      wallet.walletPk: wallet.currency,
  };
  double ratio(String fromWallet, String toWallet) {
    String? fromCurrency = currencyOf[fromWallet];
    String? toCurrency = currencyOf[toWallet];
    if (fromCurrency == null || toCurrency == null || fromCurrency == toCurrency) return 1;
    return amountRatioFromToCurrency(fromCurrency, toCurrency) ?? 1;
  }

  for (Budget budget in await db.select(db.budgets).get()) {
    BudgetEdit edit = BudgetEdit(await loadBudgetHistory(db, budget.budgetPk))
      ..changeEveryPeriod((values, limits) => (
            budgetWithMergedCategory(values, from, to),
            limitsWithMergedCategory(
              limits,
              from,
              to,
              absolute: values.isAbsoluteSpendingLimit,
              mainCategoryOf: mainCategoryOf,
              ratio: ratio,
            ),
          ));
    await _renameLimit(db, budget.budgetPk, from, to);
    await storeBudgetEdit(db, edit);
  }
}

// Gives the limit of `from` to `to` when that has none. The limit keeps its key, so two devices that merge the same
// categories end up with one limit.
Future<void> _renameLimit(FinanceDatabase db, String budgetPk, String from, String to) async {
  List<CategoryBudgetLimit> limits = await db.getAllCategorySpendingLimitsInBudget(budgetPk);
  if (limits.any((limit) => limit.categoryFk == to)) return;
  for (CategoryBudgetLimit limit in limits.where((limit) => limit.categoryFk == from).take(1)) {
    await db.createOrUpdateCategoryLimit(limit.copyWith(categoryFk: to));
  }
}

// Returns `budget` after the category `from` was merged into `to`. It goes on counting everything it counted
// before: a budget for `from` counts `to`, and a budget that leaves out only `from` counts all of `to`.
Budget budgetWithMergedCategory(Budget budget, String from, String to) {
  List<String>? included = budget.categoryFks;
  List<String>? excluded = budget.categoryFksExclude;
  if (included != null && included.contains(from)) {
    included = {for (String pk in included) pk == from ? to : pk}.toList();
  }
  if (excluded != null && excluded.contains(from)) {
    excluded = [
      for (String pk in excluded)
        if (pk != from) pk
    ];
    if (excluded.isEmpty) excluded = null;
  }
  return budget.copyWith(
      categoryFks: Value(included), categoryFksExclude: Value(excluded));
}

// Returns the category limits of a period after the category `from` was merged into `to`, which gets the limit of
// `from` on top of its own. A limit in percent of a subcategory is a share of its main category's limit, or of the
// budget when that has none, so it is worked out again to stand for the same amount. `ratio` returns what one unit
// of the first account's currency is worth in the second one's.
List<SpanCategoryLimit> limitsWithMergedCategory(
  List<SpanCategoryLimit> limits,
  String from,
  String to, {
  required bool absolute,
  required Map<String, String?> mainCategoryOf,
  required double Function(String fromWallet, String toWallet) ratio,
}) {
  SpanCategoryLimit? limitOf(String pk) => limits.where((l) => l.categoryFk == pk).firstOrNull;
  SpanCategoryLimit? source = limitOf(from);
  SpanCategoryLimit? target = limitOf(to);
  double mergedPercent = source == null && target == null
      ? 100
      : (source?.amount ?? 0) + (target?.amount ?? 0);

  SpanCategoryLimit withAmount(SpanCategoryLimit limit, double amount) => SpanCategoryLimit(
      categoryFk: limit.categoryFk, amount: roundToDecimals(amount, 9), walletFk: limit.walletFk);

  return [
    for (SpanCategoryLimit limit in limits)
      if (limit.categoryFk == from) ...[
        if (target == null)
          SpanCategoryLimit(categoryFk: to, amount: limit.amount, walletFk: limit.walletFk),
      ] else if (limit.categoryFk == to && source != null)
        withAmount(
            limit,
            limit.amount +
                source.amount * (absolute ? ratio(source.walletFk, limit.walletFk) : 1))
      else
        () {
          String? main = mainCategoryOf[limit.categoryFk];
          if (absolute || mergedPercent == 0 || (main != from && main != to)) return limit;
          double share = limitOf(main!)?.amount ?? 100;
          return share == mergedPercent
              ? limit
              : withAmount(limit, limit.amount * share / mergedPercent);
        }(),
  ];
}

// A rule can name a subcategory in either column.
Future<void> _moveRenameRules(FinanceDatabase db, String from, String to) async {
  for (MerchantRenameRule rule in await (db.select(db.merchantRenameRules)
        ..where((r) => r.categoryFk.equals(from) | r.subCategoryFk.equals(from)))
      .get()) {
    await db.externalAccountsDao.saveRule(rule
        .copyWith(
          categoryFk: Value(rule.categoryFk == from ? to : rule.categoryFk),
          subCategoryFk: Value(rule.subCategoryFk == from ? to : rule.subCategoryFk),
        )
        .toCompanion(true));
  }
}

// Moves the default category of the notification templates, and of the Cashew configurations that some of
// them come from.
Future<void> _moveTemplates(FinanceDatabase db, String from, String to) async {
  Value<DateTime> now = Value(DateTime.now());
  for (ExternalParseTemplate template in await db.externalAccountsDao.notificationTemplates()) {
    Object? definition = jsonDecode(template.definition);
    if (definition is! Map || definition["defaultCategoryFk"] != from) continue;
    await (db.update(db.externalParseTemplates)
          ..where((t) => t.externalParseTemplatePk.equals(template.externalParseTemplatePk)))
        .write(ExternalParseTemplatesCompanion(
      definition: Value(jsonEncode({...definition, "defaultCategoryFk": to})),
      dateTimeModified: now,
    ));
  }
  await (db.update(db.scannerTemplates)..where((t) => t.defaultCategoryFk.equals(from))).write(
      ScannerTemplatesCompanion(defaultCategoryFk: Value(to), dateTimeModified: now));
}
