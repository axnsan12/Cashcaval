import 'package:budget/database/searchFunctions.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/receiptScan.dart';
import 'package:budget/struct/receiptShop.dart';
import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

// The user's own name for the shop of a scanned receipt.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;

  setUp(() async {
    db = FinanceDatabase(NativeDatabase.memory(setup: registerSearchFunctions));
    for (String wallet in ["card", "cash"]) {
      await db.into(db.wallets).insert(WalletsCompanion.insert(
          walletPk: Value(wallet), name: wallet, order: 0, currency: const Value("usd")));
    }
    await db.into(db.categories).insert(
        CategoriesCompanion.insert(categoryPk: const Value("food"), name: "Groceries", order: 0));
    await db.into(db.externalAccounts).insert(ExternalAccountsCompanion.insert(
        externalAccountPk: const Value("bank"),
        storedName: "Northbank card",
        kind: ExternalAccountKind.values.first,
        currency: "usd",
        walletFk: "card",
        order: 0,
        matchFrom: DateTime(2026)));
  });
  tearDown(() => db.close());

  Future<void> rule(String pattern, String name, {int? targets, String? account, String? category}) =>
      db.externalAccountsDao.saveRule(MerchantRenameRulesCompanion.insert(
        pattern: pattern,
        displayName: name,
        origin: RenameRuleOrigin.manual,
        externalAccountFk: Value(account),
        categoryFk: Value(category),
        appliesTo: targets == null ? const Value.absent() : Value(renameRuleTargets(targets)),
      ));

  int day = 0;
  Future<void> transaction(String name, {String? composite}) =>
      db.into(db.transactions).insert(TransactionsCompanion.insert(
          name: name,
          amount: -1,
          note: "",
          categoryFk: "food",
          walletFk: const Value("card"),
          compositeFk: Value(composite),
          dateCreated: Value(DateTime(2026, 1, ++day))));

  Future<String> named(String merchant, {String? wallet = "card"}) async =>
      (await receiptShopOf(db, merchant, walletPk: wallet)).name;

  test('a rename rule comes first, and brings its category', () async {
    await transaction("Freshmart");
    await rule("FRESHMART*", "FreshMart", category: "food");
    ReceiptShop shop = await receiptShopOf(db, "FRESHMART STORES SRL", walletPk: "card");
    expect(shop.name, "FreshMart");
    expect(shop.category, const ReceiptCategoryChoice("food"));
  });

  test('a rule can be for receipts alone, or leave them out', () async {
    await rule("FRESHMART*", "FreshMart", targets: renameRuleAppliesToReceipts);
    await rule("VELMART*", "Velmart",
        targets: renameRuleAppliesToExternalRows | renameRuleAppliesToCsvImport);
    expect(await named("FRESHMART"), "FreshMart");
    expect(await named("VELMART"), "VELMART");
  });

  test('a rule of one account applies to receipts of its own account', () async {
    await rule("FRESHMART*", "FreshMart", account: "bank");
    expect(await named("FRESHMART", wallet: "card"), "FreshMart");
    expect(await named("FRESHMART", wallet: "cash"), "FRESHMART");
    expect(await named("FRESHMART", wallet: null), "FRESHMART");
  });

  test('without a rule, the spelling that the user has most often wins', () async {
    for (String name in ["Café Luna", "Café Luna ", "cafe luna"]) await transaction(name);
    expect(await named("CAFE LUNA"), "Café Luna");
    expect(await named("CAFE LUNA SRL"), "CAFE LUNA SRL");
  });

  test('the title of an itemized transaction counts, the names of its items do not', () async {
    await db.into(db.compositeTransactions).insert(CompositeTransactionsCompanion.insert(
        compositePk: const Value("trip"), name: "FreshMart", dateCreated: Value(DateTime(2026))));
    await transaction("Velmart", composite: "trip");
    expect(await named("FRESHMART"), "FreshMart");
    expect(await named("VELMART"), "VELMART");
  });

  test('a shop that nothing names stays as the receipt has it', () async {
    ReceiptShop shop = await receiptShopOf(db, "Northgym", walletPk: "card");
    expect(shop.name, "Northgym");
    expect(shop.category, isNull);
  });
}
