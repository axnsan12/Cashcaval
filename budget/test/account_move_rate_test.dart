import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/widget_harness.dart';

// A fixed rate is per unit of the account's currency, so moving a transaction to an account in another
// currency drops it, as changing the account on the edit page does.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;

  Future<Transaction> museum({FixedRateOrigin origin = FixedRateOrigin.user}) async {
    await db.into(db.transactions).insert(TransactionsCompanion.insert(
          transactionPk: const Value("museum"),
          name: "Museum",
          amount: -80,
          note: "",
          categoryFk: "travel",
          walletFk: const Value("eur"),
          dateCreated: Value(DateTime(2026, 6, 1, 12)),
          paid: const Value(true),
          exchangeRate: const Value(5.2),
          exchangeRateCurrency: const Value("ron"),
          exchangeRateOrigin: Value(origin),
        ));
    return db.getTransactionFromPk("museum");
  }

  Future<List<Object?>> stored() async {
    Transaction t = await db.getTransactionFromPk("museum");
    return [t.walletFk, t.amount, t.exchangeRate, t.exchangeRateCurrency, t.exchangeRateOrigin];
  }

  setUp(() async {
    // One dollar is 0.80 euro and 4.00 lei.
    await loadTestSettings({
      "selectedWalletPk": "0",
      "exchangeRatesByDate": true,
      "cachedCurrencyExchange": {"eur": 0.8, "ron": 4.0},
    });
    db = FinanceDatabase(NativeDatabase.memory());
    global.database = db;
    for ((String, String) wallet in [
      ("0", "ron"),
      ("eur", "eur"),
      ("eur2", "eur"),
      ("usd", "usd"),
    ]) {
      await db.into(db.wallets).insert(WalletsCompanion.insert(
          walletPk: Value(wallet.$1), name: wallet.$1, order: 0, currency: Value(wallet.$2)));
    }
    await db.into(db.categories).insert(
        CategoriesCompanion.insert(categoryPk: const Value("travel"), name: "travel", order: 0));
  });
  tearDown(() => db.close());

  for (FixedRateOrigin origin in FixedRateOrigin.values) {
    test('a move to an account in dollars drops the euro rate of the ${origin.name}', () async {
      Transaction t = await museum(origin: origin);
      AllWallets wallets = await allWalletsOf(db);
      await db.moveWalletTransactions(wallets, null, "usd", transactionsToMove: [t]);
      expect(await stored(), ["usd", closeTo(-100, 1e-9), null, null, null]);
      double? total = await db
          .watchTotalOfBudget(
            allWallets: wallets,
            start: DateTime(2026, 6),
            end: DateTime(2026, 7),
            categoryFks: null,
            categoryFksExclude: null,
            budgetTransactionFilters: null,
            memberTransactionFilters: null,
          )
          .first;
      expect(total!.abs(), closeTo(400, 1e-9));
    });
  }

  test('a move to an account in the same currency keeps the rate', () async {
    Transaction t = await museum();
    await db.moveWalletTransactions(await allWalletsOf(db), null, "eur2", transactionsToMove: [t]);
    expect(await stored(), ["eur2", -80, 5.2, "ron", FixedRateOrigin.user]);
  });

  // A receipt of 80 euros with a kept total: a ticket of 60 and a rest of 20.
  Future<String> receipt() async => (await saveComposite(
      db,
      CompositeDraft(name: "Museum", walletPk: "eur", date: DateTime(2026, 6, 1, 12), total: -80, items: [
        for ((String, double) item in [("Ticket", -60), ("", -20)])
          CompositeItemDraft(
              name: item.$1, amount: item.$2, kind: CompositeItemKind.expense, categoryPk: "travel"),
      ])))!;

  Future<(List<double>, double?)> amountsOf(String pk) async {
    CompositeDraft draft = (await loadCompositeDraft(db, pk))!;
    expect(draft.notItemized, 0);
    return ([for (CompositeItemDraft item in draft.items) item.amount], draft.total);
  }

  test('a move to another currency converts the kept total of a receipt with its items', () async {
    String pk = await receipt();
    await db.moveWalletTransactions(await allWalletsOf(db), null, "usd", transactionsToMove: await itemsOf(db, pk));
    expect(await repairComposites(db), isFalse);
    var (List<double> amounts, double? total) = await amountsOf(pk);
    expect([...amounts, total], [closeTo(-75, 1e-9), closeTo(-25, 1e-9), closeTo(-100, 1e-9)]);
  });

  test('a receipt whose items do not add up to its total keeps the amounts of the items', () async {
    String pk = await receipt();
    await db.customStatement("UPDATE composite_transactions SET total = -400");
    expect(await repairComposites(db), isTrue);
    var (List<double> amounts, double? total) = await amountsOf(pk);
    expect([...amounts, total], [-60, -20, -80]);
    expect(await repairComposites(db), isFalse);
  });

  test('merging an account into one in another currency drops the rate', () async {
    await museum();
    await db.moveWalletTransactions(await allWalletsOf(db), "eur", "usd");
    expect(await stored(), ["usd", closeTo(-100, 1e-9), null, null, null]);
  });
}

Future<AllWallets> allWalletsOf(FinanceDatabase db) async {
  List<TransactionWallet> wallets = await db.select(db.wallets).get();
  return AllWallets(
      list: wallets, indexedByPk: {for (TransactionWallet w in wallets) w.walletPk: w});
}
