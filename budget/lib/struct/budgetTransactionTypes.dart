import 'package:budget/database/tables.dart';
import 'package:flutter/foundation.dart';

/// The filters that Default turns on: transactions added to manual budgets,
/// shared to other budgets and added to goals.
final List<BudgetTransactionFilters> defaultOnBudgetTransactionFilters = [
  for (BudgetTransactionFilters filter in BudgetTransactionFilters.values)
    if (filter != BudgetTransactionFilters.defaultBudgetTransactionFilters &&
        isFilterSelectedWithDefaults(
            [BudgetTransactionFilters.defaultBudgetTransactionFilters], filter))
      filter
];

/// Returns the filters that [filters] stand for, without Default. Null
/// applies no filter, so it stands for every filter. Default stands for
/// [defaultOnBudgetTransactionFilters].
Set<BudgetTransactionFilters> explicitBudgetTransactionFilters(
    List<BudgetTransactionFilters>? filters) {
  if (filters == null) {
    return BudgetTransactionFilters.values
        .where((filter) =>
            filter != BudgetTransactionFilters.defaultBudgetTransactionFilters)
        .toSet();
  }
  if (filters
      .contains(BudgetTransactionFilters.defaultBudgetTransactionFilters)) {
    return defaultOnBudgetTransactionFilters.toSet();
  }
  return filters.toSet();
}

/// Returns the filters after a tap on [tapped] in the Included Transaction
/// Types chips or sheet.
///
/// A tap on Default selects Default. A tap on any other filter starts from
/// what [filters] stand for, so leaving Default keeps the types Default
/// included, and flips [tapped]. A result equal to Default's set becomes
/// Default again. The list follows the enum order.
List<BudgetTransactionFilters> toggleBudgetTransactionFilter(
    List<BudgetTransactionFilters>? filters,
    BudgetTransactionFilters tapped) {
  if (tapped == BudgetTransactionFilters.defaultBudgetTransactionFilters) {
    return [BudgetTransactionFilters.defaultBudgetTransactionFilters];
  }
  Set<BudgetTransactionFilters> explicit =
      explicitBudgetTransactionFilters(filters);
  if (explicit.remove(tapped) == false) explicit.add(tapped);
  if (setEquals(explicit, defaultOnBudgetTransactionFilters.toSet())) {
    return [BudgetTransactionFilters.defaultBudgetTransactionFilters];
  }
  return BudgetTransactionFilters.values.where(explicit.contains).toList();
}

/// Returns true when [filter] shows as selected for [filters]: Default only
/// when the list holds it, and the other filters as the budget applies them.
bool isBudgetTransactionFilterShownSelected(
    List<BudgetTransactionFilters>? filters, BudgetTransactionFilters filter) {
  if (filter == BudgetTransactionFilters.defaultBudgetTransactionFilters) {
    return filters?.contains(
            BudgetTransactionFilters.defaultBudgetTransactionFilters) ==
        true;
  }
  return isFilterSelectedWithDefaults(filters, filter);
}

/// Returns the filters to store for a budget.
///
/// Shared budgets and new manual budgets store null: they count every
/// transaction added to them, as Cashew stores them. An existing manual
/// budget, given as [existing], keeps its stored value. Automatic budgets
/// store [selected].
List<BudgetTransactionFilters>? budgetTransactionFiltersToSave({
  required bool addedTransactionsOnly,
  required bool shared,
  required List<BudgetTransactionFilters>? selected,
  Budget? existing,
}) {
  if (shared) return null;
  if (addedTransactionsOnly) {
    return existing?.addedTransactionsOnly == true
        ? existing!.budgetTransactionFilters
        : null;
  }
  return selected;
}
