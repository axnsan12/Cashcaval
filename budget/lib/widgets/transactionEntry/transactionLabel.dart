import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/watchAllWallets.dart';
import 'package:flutter/material.dart';

// Returns `transaction` with the title that a row shows: its own name, or for what is not itemized and for the sides of a
// transfer item the name of the purchase. A row without either shows its category.
Transaction withShownName(BuildContext context, Transaction transaction) {
  if (transaction.name.trim() != "" ||
      transaction.compositeFk == null && transaction.categoryFk != balanceCorrectionCategoryPk) return transaction;
  String? name = allCompositesOf(context).nameFor(transaction);
  return name == null ? transaction : transaction.copyWith(name: name);
}

class TransactionLabel extends StatelessWidget {
  const TransactionLabel({
    required this.transaction,
    this.category,
    required this.fontSize,
    super.key,
  });
  final Transaction transaction;
  final TransactionCategory? category;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    return transaction.name != ""
        ? TransactionTitleNameLabel(
            transaction: transaction, fontSize: fontSize)
        : TransactionCategoryNameLabel(
            transaction: transaction, fontSize: fontSize);
  }
}

class TransactionTitleNameLabel extends StatelessWidget {
  const TransactionTitleNameLabel(
      {required this.transaction, required this.fontSize, super.key});
  final Transaction transaction;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    return TextFont(
      text: transaction.name,
      fontSize: fontSize,
      maxLines:
          appStateSettings["fadeTransactionNameOverflows"] == false ? null : 1,
      overflow: appStateSettings["fadeTransactionNameOverflows"] == false
          ? null
          : TextOverflow.fade,
      softWrap: appStateSettings["fadeTransactionNameOverflows"] == false
          ? null
          : false,
    );
  }
}

class TransactionCategoryNameLabel extends StatelessWidget {
  const TransactionCategoryNameLabel({
    required this.transaction,
    this.category,
    required this.fontSize,
    super.key,
  });
  final Transaction transaction;
  final TransactionCategory? category;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    if (category != null) return _label(category!.name);
    return CategoryBuilder(
      categoryPk: transaction.categoryFk,
      builder: (context, category) =>
          category == null ? SizedBox.shrink() : _label(category.name),
    );
  }

  Widget _label(String name) {
    bool wraps = appStateSettings["fadeTransactionNameOverflows"] == false;
    return TextFont(
      text: name,
      fontSize: fontSize,
      maxLines: wraps ? null : 1,
      overflow: wraps ? null : TextOverflow.fade,
      softWrap: wraps ? null : false,
    );
  }
}

Future<String> getTransactionLabel(Transaction transaction,
    {TransactionCategory? category}) async {
  if (transaction.name.trim() == "") {
    String? purchase = transaction.categoryFk == balanceCorrectionCategoryPk
        ? (await purchaseNamesOfLegs(database, legPks: {transaction.transactionPk})).values.firstOrNull
        : null;
    if (purchase != null) return purchase.capitalizeFirst;
    if (category == null) {
      TransactionCategory categorySearch =
          await database.getCategory(transaction.categoryFk).$2;
      return categorySearch.name.capitalizeFirst;
    } else {
      return category.name.capitalizeFirst;
    }
  } else {
    return transaction.name.capitalizeFirst;
  }
}

String getTransactionLabelSync(
    Transaction transaction, TransactionCategory? category) {
  if (transaction.name.trim() == "") {
    return category?.name.capitalizeFirst ?? transaction.name.capitalizeFirst;
  } else {
    return transaction.name.capitalizeFirst;
  }
}
