import 'package:budget/database/tables.dart';
import 'package:budget/struct/balanceTransfer.dart' show roundToDecimals;
import 'package:drift/drift.dart';

// The category of a composite transaction as a whole
// (docs/features/composite-transactions.md, "The category of the whole receipt"). It sets how the
// receipt looks and what new items start with. No total, budget or filter reads it: those count the
// items, each in its own category.

// A main category and, optionally, one of its subcategories.
typedef CategoryChoice = ({String categoryPk, String? subCategoryPk});

// Returns the category that holds most of the value of `parts`, the signed amounts of a receipt with
// their categories, or null without any.
//
// Amounts of one category add up with their signs, so a discount or a voucher lowers its category.
// Categories compare in the direction of the total: on a bill, a category that only gives money back
// never wins. When two hold the same value, the one that comes first in the receipt wins. The
// subcategory comes along only when every part of the category has the same one.
CategoryChoice? largestCategory(Iterable<(CategoryChoice, double)> parts) {
  Map<String, double> sums = {};
  Map<String, Set<String?>> subCategories = {};
  double total = 0;
  for ((CategoryChoice, double) part in parts) {
    String pk = part.$1.categoryPk;
    sums[pk] = (sums[pk] ?? 0) + part.$2;
    subCategories.putIfAbsent(pk, () => {}).add(part.$1.subCategoryPk);
    total += part.$2;
  }
  total = roundToDecimals(total, 9);
  String? largest;
  double largestValue = 0;
  for (MapEntry<String, double> entry in sums.entries) {
    double sum = roundToDecimals(entry.value, 9);
    double value = total == 0 ? sum.abs() : sum * total.sign;
    if (largest == null || value > largestValue) {
      largest = entry.key;
      largestValue = value;
    }
  }
  if (largest == null) return null;
  Set<String?> subs = subCategories[largest]!;
  return (
    categoryPk: largest,
    subCategoryPk: subs.length == 1 ? subs.single : null,
  );
}

// Returns a category that still exists and its subcategory, or null. A subcategory in `categoryPk`,
// which an associated title or a rename rule can hold, comes back under its main category. A
// subcategory of another category is left out.
Future<(String, String?)?> existingCategory(
    FinanceDatabase db, String? categoryPk, String? subCategoryPk) async {
  Future<TransactionCategory?> find(String? pk) async =>
      pk == null ? null : await db.getCategoryInstanceOrNull(pk);
  TransactionCategory? category = await find(categoryPk);
  if (category == null) return null;
  if (category.mainCategoryPk != null) {
    TransactionCategory? main = await find(category.mainCategoryPk);
    return main == null ? null : (main.categoryPk, category.categoryPk);
  }
  TransactionCategory? sub = await find(subCategoryPk);
  return (
    category.categoryPk,
    sub?.mainCategoryPk == category.categoryPk ? sub!.categoryPk : null,
  );
}

// Takes a category that is about to be deleted off the composites that chose it, as their category
// or as their subcategory. Without a category they follow their items again.
Future<void> clearCompositeCategory(FinanceDatabase db, String categoryPk) async {
  await _updateWhere(
    db,
    (c) => c.categoryFk.equals(categoryPk),
    const CompositeTransactionsCompanion(
      categoryFk: Value(null),
      subCategoryFk: Value(null),
    ),
  );
  await moveCompositeSubCategory(db, categoryPk, subCategoryPk: null);
}

// Moves the composites that chose the main category `from` to `categoryPk`. Their subcategory stays
// unless `subCategoryPk` is given.
Future<void> moveCompositeCategory(
  FinanceDatabase db,
  String from, {
  required String categoryPk,
  Value<String?> subCategoryPk = const Value.absent(),
}) => _updateWhere(
  db,
  (c) => c.categoryFk.equals(from),
  CompositeTransactionsCompanion(
    categoryFk: Value(categoryPk),
    subCategoryFk: subCategoryPk,
  ),
);

// Moves the composites that chose the subcategory `from` to `subCategoryPk`, and to the main category
// `categoryPk` when it is given.
Future<void> moveCompositeSubCategory(
  FinanceDatabase db,
  String from, {
  String? categoryPk,
  required String? subCategoryPk,
}) => _updateWhere(
  db,
  (c) => c.subCategoryFk.equals(from),
  CompositeTransactionsCompanion(
    categoryFk: categoryPk == null ? const Value.absent() : Value(categoryPk),
    subCategoryFk: Value(subCategoryPk),
  ),
);

Future<void> _updateWhere(
  FinanceDatabase db,
  Expression<bool> Function($CompositeTransactionsTable c) filter,
  CompositeTransactionsCompanion change,
) async {
  await (db.update(db.compositeTransactions)..where(filter)).write(
    change.copyWith(dateTimeModified: Value(DateTime.now())),
  );
}

// Returns `header` with a category that exists, or null when its category is fine as it is. A sync or
// an import can leave a composite with a category that another device deleted or made a subcategory.
CompositeTransaction? repairedCompositeCategory(
  CompositeTransaction header,
  Map<String, TransactionCategory> categories,
) {
  if (header.categoryFk == null && header.subCategoryFk == null) return null;
  TransactionCategory? main = categories[header.categoryFk];
  TransactionCategory? sub = categories[header.subCategoryFk];
  // The chosen category became a subcategory: it keeps its place under its new main category.
  if (main?.mainCategoryPk != null) {
    sub = main;
    main = categories[main!.mainCategoryPk];
  }
  if (main == null || sub?.mainCategoryPk != main.categoryPk) sub = null;
  if (main?.categoryPk == header.categoryFk &&
      sub?.categoryPk == header.subCategoryFk) {
    return null;
  }
  return header.copyWith(
    categoryFk: Value(main?.categoryPk),
    subCategoryFk: Value(sub?.categoryPk),
  );
}
