import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/settings.dart';
import 'package:drift/drift.dart' show QueryRow, Variable;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart' show Colors;

// The Deposits category: money paid as a deposit on bottles, cups or rentals, and money that comes
// back for it. Deposits do not pair up with their refunds; the category's total is the deposit money
// still out. Its keys are fixed, so devices that each create it merge into one category.
const String depositsCategoryPk = "cashcaval-deposits";
const String depositsBottlesPk = "cashcaval-deposits-bottles";
const String depositsCupsPk = "cashcaval-deposits-cups";
const String depositsRentalsPk = "cashcaval-deposits-rentals";

// Returns the Deposits category and its subcategories as createDepositsCategory writes them, the
// category at position `order` among the main categories.
List<TransactionCategory> depositsCategories({required int order}) {
  DateTime now = DateTime.now();
  TransactionCategory category(String pk, String name, String icon, int order,
          {String? main}) =>
      TransactionCategory(
        categoryPk: pk,
        name: name,
        colour: toHexString(Colors.teal),
        iconName: icon,
        dateCreated: now,
        dateTimeModified: null,
        order: order,
        income: false,
        mainCategoryPk: main,
        archived: false,
      );
  return [
    category(depositsCategoryPk, "deposits-category".tr(), "recycling.png", order),
    category(depositsBottlesPk, "deposits-bottles".tr(), "bottles.png", 0,
        main: depositsCategoryPk),
    category(depositsCupsPk, "deposits-cups".tr(), "coffee-cup.png", 1,
        main: depositsCategoryPk),
    category(depositsRentalsPk, "deposits-rentals".tr(), "key.png", 2,
        main: depositsCategoryPk),
  ];
}

// Creates the Deposits category and its subcategories, each one only when its key is missing, and
// returns the category. Writes them with the oldest modification time, as createDefaultCategories
// does, so a rename or recolour on any device wins over the creation on another.
Future<TransactionCategory> createDepositsCategory(FinanceDatabase db) async {
  int order = await db.getAmountOfCategories();
  for (TransactionCategory category in depositsCategories(order: order)) {
    if (await db.getCategoryInstanceOrNull(category.categoryPk) != null) continue;
    await db.createOrUpdateCategory(category, customDateTimeModified: DateTime(0));
  }
  return (await db.getCategoryInstanceOrNull(depositsCategoryPk))!;
}

// Whether `category` is the Deposits category: the one Cashcaval creates, or a main category the user
// named Deposits.
bool isDepositsCategory(TransactionCategory category) {
  if (category.categoryPk == depositsCategoryPk) return true;
  if (category.mainCategoryPk != null || category.archived) return false;
  String name = category.name.trim().toLowerCase();
  return name == "deposits" || name == "deposits-category".tr().toLowerCase();
}

// Set once this device created the Deposits category, so a user who deletes it does not get it back.
const String depositsCategoryCreatedSetting = "depositsCategoryCreated";

// Creates the Deposits category once on this device: on a new install, with the default categories,
// or on the first start after an update. Leaves it out when the user has a main category named
// Deposits already; the receipt scan uses that one.
Future<void> createDepositsCategoryOnce(FinanceDatabase db) async {
  if (appStateSettings[depositsCategoryCreatedSetting] == true) return;
  List<TransactionCategory> categories = await db.getAllCategories();
  bool hasOwn = categories
      .any((c) => c.categoryPk != depositsCategoryPk && isDepositsCategory(c));
  if (!hasOwn) await createDepositsCategory(db);
  await updateSettings(depositsCategoryCreatedSetting, true,
      updateGlobalState: false);
}

// Returns the subcategory of the newest deposit item on a receipt from `merchant`, for the receipt
// scan's deposit lines. Returns null when there is none.
Future<String?> lastDepositSubcategoryOf(FinanceDatabase db, String merchant) async {
  String name = merchant.trim();
  if (name == "") return null;
  QueryRow? row = await db.customSelect(
    "SELECT t.sub_category_fk AS sub FROM transactions t "
    "JOIN composite_transactions c ON c.composite_pk = t.composite_fk "
    "WHERE t.category_fk = ? AND LOWER(TRIM(c.name)) = LOWER(?) "
    "ORDER BY t.date_created DESC LIMIT 1",
    variables: [Variable.withString(depositsCategoryPk), Variable.withString(name)],
    readsFrom: {db.transactions, db.compositeTransactions},
  ).getSingleOrNull();
  return row?.readNullable<String>("sub");
}
