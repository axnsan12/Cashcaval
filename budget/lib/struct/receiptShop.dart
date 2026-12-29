import 'package:budget/database/tables.dart';
import 'package:budget/struct/external/externalImporter.dart' show renameRuleOf;
import 'package:budget/struct/merchantNames.dart';
import 'package:budget/struct/receiptScan.dart' show ReceiptCategoryChoice;
import 'package:budget/struct/renameRules.dart';
import 'package:budget/struct/textSearch.dart';
import 'package:drift/drift.dart';

// The user's own name for the shop of a scanned receipt, which becomes the title of a new transaction
// (docs/features/composite-transactions.md, "The shop's name").
class ReceiptShop {
  const ReceiptShop(this.name, {this.category});

  final String name;
  // The category of the rename rule that gave the name, or null.
  final ReceiptCategoryChoice? category;
}

// Returns the shop that a receipt names as `merchant`, for a scan into the account `walletPk`. The merchant rename rules
// that apply to receipts come first, then a title that the user's transactions have and that differs only in capitals
// and diacritics, then the name as the receipt has it.
Future<ReceiptShop> receiptShopOf(FinanceDatabase db, String merchant, {String? walletPk}) async {
  RenameRule? rule = winningRule(
    normalizeMerchant(merchant),
    walletPk == null ? null : (await db.externalAccountsDao.accountOfWallet(walletPk))?.externalAccountPk,
    renameRuleAppliesToReceipts,
    [for (MerchantRenameRule row in await db.externalAccountsDao.getRules()) renameRuleOf(row)],
  );
  if (rule != null) {
    return ReceiptShop(
      rule.displayName,
      category: rule.categoryFk == null ? null : ReceiptCategoryChoice(rule.categoryFk!, rule.subCategoryFk),
    );
  }
  return ReceiptShop(await _usedTitle(db, merchant) ?? merchant);
}

// Returns the spelling of `title` that most transactions have, the one used last among equals, or null when no
// transaction has the title. The items of a transaction are left out.
Future<String?> _usedTitle(FinanceDatabase db, String title) async {
  QueryRow? row = await db.customSelect(
    "SELECT title FROM ("
    "SELECT TRIM(name) AS title, date_created FROM transactions WHERE composite_fk IS NULL AND search_fold(TRIM(name)) = ?1 "
    "UNION ALL "
    "SELECT TRIM(name), date_created FROM composite_transactions WHERE search_fold(TRIM(name)) = ?1"
    ") GROUP BY title ORDER BY COUNT(*) DESC, MAX(date_created) DESC LIMIT 1",
    variables: [Variable.withString(foldForSearch(title.trim()))],
    readsFrom: {db.transactions, db.compositeTransactions},
  ).getSingleOrNull();
  return row?.read<String>("title");
}
