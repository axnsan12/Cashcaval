import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:drift/drift.dart';

// A category limit of a budget in a span of its periods. `amount` is in the currency of the account
// `walletFk`, or in percent when the span's limits are percentages.
class SpanCategoryLimit {
  const SpanCategoryLimit({required this.categoryFk, required this.amount, required this.walletFk});

  factory SpanCategoryLimit.of(CategoryBudgetLimit limit) => SpanCategoryLimit(
    categoryFk: limit.categoryFk,
    amount: limit.amount,
    walletFk: limit.walletFk,
  );

  factory SpanCategoryLimit.fromJson(Map<String, dynamic> json) => SpanCategoryLimit(
    categoryFk: json["category"] as String,
    amount: (json["amount"] as num).toDouble(),
    walletFk: json["wallet"] as String,
  );

  final String categoryFk;
  final double amount;
  final String walletFk;

  Map<String, dynamic> toJson() => {"category": categoryFk, "amount": amount, "wallet": walletFk};

  @override
  bool operator ==(Object other) =>
      other is SpanCategoryLimit &&
      other.categoryFk == categoryFk &&
      other.amount == amount &&
      other.walletFk == walletFk;

  @override
  int get hashCode => Object.hash(categoryFk, amount, walletFk);

  @override
  String toString() => "$categoryFk: $amount ($walletFk)";
}

// Stores the limits as a JSON list ordered by category, so that equal limits have equal text.
class SpanCategoryLimitsConverter extends TypeConverter<List<SpanCategoryLimit>, String> {
  const SpanCategoryLimitsConverter();

  @override
  List<SpanCategoryLimit> fromSql(String fromDb) => [
    for (dynamic limit in json.decode(fromDb) as List<dynamic>)
      SpanCategoryLimit.fromJson(limit as Map<String, dynamic>),
  ];

  @override
  String toSql(List<SpanCategoryLimit> value) => json.encode([
    for (SpanCategoryLimit limit in [
      ...value,
    ]..sort((a, b) => a.categoryFk.compareTo(b.categoryFk)))
      limit.toJson(),
  ]);
}

// The values of a budget for its periods before `untilDay`, back to the `untilDay` of the span before
// it (docs/features/budget-history.md §7). The periods after the last span have the values of the
// budget's row and its category_budget_limits.
@DataClassName('BudgetSpan')
class BudgetSpans extends Table {
  // "<budget_pk>:<until_day>", so that two devices that change a budget in the same period write the
  // same row.
  TextColumn get budgetSpanPk => text()();
  TextColumn get budgetFk => text().references(Budgets, #budgetPk)();
  // The first day that doesn't belong to the span, as yyyy-MM-dd.
  TextColumn get untilDay => text().withLength(min: 10, max: 10)();

  // The columns of a budget that belong to a period, with the same meaning.
  RealColumn get amount => real()();
  TextColumn get walletFk => text()();
  BoolColumn get income => boolean()();
  DateTimeColumn get startDate => dateTime()();
  IntColumn get periodLength => integer()();
  IntColumn get reoccurrence => intEnum<BudgetReoccurence>().nullable()();
  TextColumn get walletFks => text().map(const StringListInColumnConverter()).nullable()();
  TextColumn get categoryFks => text().map(const StringListInColumnConverter()).nullable()();
  TextColumn get categoryFksExclude => text().map(const StringListInColumnConverter()).nullable()();
  TextColumn get budgetTransactionFilters =>
      text().map(const BudgetTransactionFiltersListInColumnConverter()).nullable()();
  BoolColumn get isAbsoluteSpendingLimit => boolean()();
  // [{"category": "food", "amount": 400.0, "wallet": "card"}]
  TextColumn get categoryLimits => text().map(const SpanCategoryLimitsConverter())();

  DateTimeColumn get dateTimeModified => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {budgetSpanPk};
}
