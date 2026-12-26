import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/balanceTransfer.dart' show roundToDecimals;
import 'package:budget/struct/currencyFunctions.dart' show amountRatioFromToCurrency;
import 'package:drift/drift.dart';

// What names a category besides transactions, associated titles and composites: budgets with their category
// limits, rename rules and notification templates.

// Moves all of these from the category or subcategory `from`, which a merge is about to delete, to `to`.
// The subcategories of both still have to be where they were before the merge.
Future<void> moveCategoryReferences(FinanceDatabase db, String from, String to) =>
    db.transaction(() async {
      for (Budget budget in await db.select(db.budgets).get()) {
        await _moveLimits(db, budget, from, to);
        Budget moved = budgetWithMergedCategory(budget, from, to);
        if (moved != budget) await db.createOrUpdateBudget(moved, updateSharedEntry: false);
      }
      await _moveRenameRules(db, from, to);
      await _moveTemplates(db, from, to);
    });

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

// Gives `to` the limit that `from` has in `budget`, on top of its own. A limit in percent of a subcategory
// is a share of its main category's limit, or of the budget when that has none, so it is worked out again to
// stand for the same amount.
Future<void> _moveLimits(FinanceDatabase db, Budget budget, String from, String to) async {
  List<CategoryBudgetLimit> limits = await (db.select(db.categoryBudgetLimits)
        ..where((l) => l.budgetFk.equals(budget.budgetPk)))
      .get();
  CategoryBudgetLimit? limitOf(String pk) =>
      limits.where((l) => l.categoryFk == pk).firstOrNull;
  CategoryBudgetLimit? source = limitOf(from);
  CategoryBudgetLimit? target = limitOf(to);

  if (!budget.isAbsoluteSpendingLimit) {
    double merged = source == null && target == null
        ? 100
        : (source?.amount ?? 0) + (target?.amount ?? 0);
    for ((String, CategoryBudgetLimit?) main in [(from, source), (to, target)]) {
      double share = main.$2?.amount ?? 100;
      if (merged == 0 || share == merged) continue;
      for (TransactionCategory sub in await db.getAllSubCategoriesOfMainCategory(main.$1)) {
        CategoryBudgetLimit? limit = limitOf(sub.categoryPk);
        if (limit == null) continue;
        await db.createOrUpdateCategoryLimit(
            limit.copyWith(amount: roundToDecimals(limit.amount * share / merged, 9)));
      }
    }
  }

  if (source == null) return;
  if (target == null) {
    await db.createOrUpdateCategoryLimit(source.copyWith(categoryFk: to));
    return;
  }
  double added = source.amount;
  if (budget.isAbsoluteSpendingLimit && source.walletFk != target.walletFk) {
    String? sourceCurrency = (await db.getWalletInstanceOrNull(source.walletFk))?.currency;
    String? targetCurrency = (await db.getWalletInstanceOrNull(target.walletFk))?.currency;
    if (sourceCurrency != null && targetCurrency != null && sourceCurrency != targetCurrency) {
      added *= amountRatioFromToCurrency(sourceCurrency, targetCurrency) ?? 1;
    }
  }
  await db.createOrUpdateCategoryLimit(
      target.copyWith(amount: roundToDecimals(target.amount + added, 9)));
  await db.deleteCategoryBudgetLimit(source.categoryLimitPk);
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
