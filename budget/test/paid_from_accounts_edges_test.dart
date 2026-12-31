import 'package:budget/database/tables.dart';
import 'package:budget/pages/activityPage.dart';
import 'package:budget/struct/accountMerge.dart';
import 'package:budget/struct/compositeSelection.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/deletion.dart';
import 'package:budget/struct/external/entryCallbacks.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/statementRates.dart' show linkOf;
import 'package:budget/struct/external/matchRunner.dart';
import 'package:budget/struct/purchaseParts.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/struct/transactionItems.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/matching_fixture.dart';

// What happens to a purchase that several accounts paid when something outside its own page changes one of the rows: the
// deletion of a part or of an account, undoing it, a merge of accounts, and a bank row with another amount. The price
// changes only when a part goes, each account keeps its balance, and no path leaves half a transfer. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late MatchingFixture f;
  late FinanceDatabase db;
  final DateTime day = DateTime(2026, 11, 10, 10, 12), now = DateTime(2026, 11, 20, 12);

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    registerExternalEntryCallbacks(() => global.database);
  });
  setUp(() async {
    f = MatchingFixture();
    await f.setUp();
    db = f.db;
    recentlyDeletedTransactions = [];
    deletedParts = {};
    deletedTitles = {};
    hiddenDeletions = {};
  });
  tearDown(() => f.tearDown());

  Transaction entered(double price) => Transaction(
      transactionPk: "-1", name: "Garden Depot", amount: -price, note: "", categoryFk: "food", walletFk: "card",
      dateCreated: day, income: false, paid: true, skipPaid: false);
  CompositeItemDraft thing(String name, double amount) =>
      CompositeItemDraft(name: name, amount: -amount, kind: CompositeItemKind.expense, categoryPk: "food");

  // Garden Depot for `price`, paid by the card and `parts`. With a `rate`, the price is in euro. Returns the composite's key.
  Future<String> buy(double price, Map<String, double> parts,
      {List<CompositeItemDraft> things = const [], double? rate, Map<String, double> left = const {}}) async {
    Transaction paid = entered(price);
    TransactionCurrency? euro = rate == null
        ? null
        : TransactionCurrency.atRate(originalAmount: price, originalCurrency: "eur", rate: rate, decimals: 2);
    if (euro != null) paid = withTransactionCurrency(paid, euro.negated);
    TransactionItems items = TransactionItems.split(paid)
      ..takePage(paid, category: (categoryPk: "food", subCategoryPk: null), currency: euro)
      ..setPayers(parts.keys);
    for (CompositeItemDraft part in items.payments) {
      items.setPayment(part, parts[part.transferWalletPk]!, legAmount: left[part.transferWalletPk]);
    }
    if (things.isNotEmpty) items.boxOpened = true;
    for (CompositeItemDraft item in things) items.add(item);
    return (await items.save(db)).compositeFk!;
  }

  // Every row by account: its title, category and amount, without what the fixture has.
  Future<Map<String, Set<(String, String, double)>>> rows() async {
    Map<String, Set<(String, String, double)>> rows = {};
    for (Transaction t in await db.select(db.transactions).get()) {
      rows.putIfAbsent(t.walletFk, () => {}).add((t.name, t.categoryFk, t.amount));
    }
    return rows;
  }

  Future<Map<String, double>> balances() async => {
        for (MapEntry<String, Set<(String, String, double)>> e in (await rows()).entries)
          e.key: sumOf(e.value.map((row) => row.$3)),
      };
  Future<double?> price(String pk) async => purchasePrice(await itemsOf(db, pk));
  Future<Transaction> part(String wallet, {String category = "0"}) => (db.select(db.transactions)
        ..where((t) => t.walletFk.equals(wallet) & t.categoryFk.equals(category) & t.compositeFk.isNull()))
      .getSingle();
  Future<TransactionWallet> wallet(String pk) async => (await db.getWalletInstanceOrNull(pk))!;

  Future<ExternalAccount> bankOf(String wallet) async =>
      await db.externalAccountsDao.accountOfWallet(wallet) ??
      await db.externalAccountsDao.createAccount(
          walletPk: wallet,
          currency: wallet == "euro" ? "eur" : "ron",
          name: "Bank of $wallet",
          kind: ExternalAccountKind.card,
          matchFrom: DateTime(2026, 10));
  Future<void> bankRow(String wallet, double amount) async {
    ExternalAccount bank = await bankOf(wallet);
    ExternalSource source = await db.externalAccountsDao
        .sourceOfKind(bank.externalAccountPk, ExternalSourceKind.notification, label: "Notifications");
    await ExternalImporter(db).apply(ExternalImportRequest(
        accountPk: bank.externalAccountPk,
        sourcePk: source.externalSourcePk,
        rows: [MatchingFixture.row(day, amount, "Garden Depot")]));
    await runMatchingForAccount(db, bank.externalAccountPk, now: now);
  }

  // What each bank row is linked to, by its amount.
  Future<Map<double, CashcavalEntryRef?>> links() async => {
        for (ExternalTransaction x in await db.select(db.externalTransactions).get())
          x.amount!: (await linkOf(db, x.externalTransactionPk))?.ref,
      };

  group("deleting what an account paid", () {
    test("with its bank row takes it off the price, and no half is left", () async {
      String pk = await buy(120, {"savings": 50, "cash": 10});
      await bankRow("savings", -50);
      String row = (await db.select(db.externalTransactions).getSingle()).externalTransactionPk;
      await deleteExternals(db, await planExternalDelete(db, [row]), entries: true);
      expect(await rows(), {
        "card": {("", "0", 10.0), ("", "food", -70.0)},
        "cash": {("", "0", -10.0)},
      });
      expect(await price(pk), -70);
      expect(saveBlocker((await loadCompositeDraft(db, pk))!), isNull);
    });

    test("with its bank row, for a friend's share, leaves the total", () async {
      String pk = (await saveComposite(db, CompositeDraft(name: "Dinner", walletPk: "card", date: day, items: [
        thing("My share", 45),
        CompositeItemDraft(amount: -135, kind: CompositeItemKind.transfer, transferWalletPk: "savings"),
      ])))!;
      await bankRow("savings", 135);
      String row = (await db.select(db.externalTransactions).getSingle()).externalTransactionPk;
      await linkExternal(db, row, CashcavalEntryRef(transactionPk: (await part("savings")).transactionPk));
      await deleteExternals(db, await planExternalDelete(db, [row]), entries: true);
      expect(await rows(), {
        "card": {("My share", "food", -45.0), ("", "food", -135.0)},
      });
      expect((await loadCompositeDraft(db, pk))?.total ?? -180, -180);
    });

    for (bool kept in [true, false]) {
      test("of a purchase with all its items ${kept ? "keeps the total" : "follows the items"}: the card pays what it did",
          () async {
        String pk = await buy(340, {"cash": 140}, things: [thing("Shovel", 150), thing("Pots", 190)]);
        if (!kept) await db.update(db.compositeTransactions).write(const CompositeTransactionsCompanion(total: Value(null)));
        Transaction gone = await part("cash");
        await deleteRow(db, gone.transactionPk);
        expect(await rows(), {
          "card": {("Shovel", "food", -150.0), ("Pots", "food", -190.0), ("Cash", "food", 140.0)},
        });
        expect(saveBlocker((await loadCompositeDraft(db, pk))!), isNull);
        // Undoing it makes the row for it the part of the account again.
        await restoreDeletedTransaction(db, gone);
        expect(await rows(), {
          "card": {("Shovel", "food", -150.0), ("Pots", "food", -190.0), ("", "0", 140.0)},
          "cash": {("", "0", -140.0)},
        });
        expect(await price(pk), -340);
      });
    }

    test("makes the card pay it as well when the price stays", () async {
      String pk = await buy(340, {"cash": 40, "savings": 60});
      Transaction gone = await part("cash");
      await deleteSelection(db, await readSelection(db, [gone]), lowerTotal: true);
      expect(await balances(), {"card": -280, "savings": -60});
      expect(await price(pk), -340);
      await restoreDeletedTransaction(db, gone);
      expect(await balances(), {"card": -240, "savings": -60, "cash": -40});
      expect(await price(pk), -340);
    });
  });

  group("undoing the deletion of the only other part", () {
    for (bool offPrice in [true, false]) {
      test("${offPrice ? "that came off the price" : "that the card paid as well"} makes it a purchase from two accounts again, "
          "with its bank rows", () async {
        String pk = await buy(340, {"cash": 40});
        await bankRow("card", -300);
        await bankRow("cash", -40);
        Transaction gone = await part("cash");
        await deleteSelection(db, await readSelection(db, [gone]), lowerTotal: !offPrice);
        expect(await rows(), {
          "card": {("Garden Depot", "food", offPrice ? -300.0 : -340.0)},
        });
        expect(deletedTitles[gone.transactionPk], "Garden Depot");
        expect(hiddenDeletions, hasLength(1));

        await saveRecentlyDeletedTransactions();
        await loadRecentlyDeletedTransactions();
        await restoreDeletedTransaction(db, gone);
        CompositeTransaction again = await db.select(db.compositeTransactions).getSingle();
        expect(again.compositePk, isNot(pk));
        expect((again.name, await price(again.compositePk)), ("Garden Depot", -340));
        expect(await rows(), {
          "card": {("", "0", 40.0), ("", "food", -340.0)},
          "cash": {("", "0", -40.0)},
        });
        expect(await links(), {
          -300: CashcavalEntryRef(compositePk: again.compositePk),
          -40: CashcavalEntryRef(transactionPk: gone.transactionPk),
        });
      });
    }

    test("of a price in another currency brings both amounts back", () async {
      await buy(68, {"cash": 8}, rate: 5);
      Transaction gone = await part("cash");
      Map<String, Set<(String, String, double)>> before = await rows();
      await deleteRow(db, gone.transactionPk);
      expect(await balances(), {"card": -300});
      await restoreDeletedTransaction(db, gone);
      expect(await rows(), before);
      CompositeTransaction again = await db.select(db.compositeTransactions).getSingle();
      expect({for (Transaction t in await itemsOf(db, again.compositePk)) t.originalAmount}, {8.0, -68.0});
    });
  });

  group("accounts that both paid and are merged", () {
    for (var (String from, String to) in [("cash", "card"), ("card", "cash")]) {
      test("become one: $from into $to", () async {
        await buy(340, {"cash": 40});
        await bankRow(to, to == "card" ? -300 : -40);
        await mergeAccounts(db, from: await wallet(from), to: await wallet(to));
        expect(await rows(), {
          to: {("Garden Depot", "food", -340.0)},
        });
        String entry = (await db.select(db.transactions).getSingle()).transactionPk;
        expect((await links()).values, [CashcavalEntryRef(transactionPk: entry)]);
        expect(await repairComposites(db), isFalse);
      });
    }

    test("have one part of the purchase, which holds the bank rows of both", () async {
      String pk = await buy(340, {"savings": 60, "cash": 40});
      await bankRow("savings", -60);
      await mergeAccounts(db, from: await wallet("cash"), to: await wallet("savings"));
      expect(await rows(), {
        "card": {("", "0", 100.0), ("", "food", -340.0)},
        "savings": {("", "0", -100.0)},
      });
      expect(await price(pk), -340);
      expect(await links(), {-60: CashcavalEntryRef(transactionPk: (await part("savings")).transactionPk)});
    });

    test("keep the balance when more left the account than its part", () async {
      await buy(340, {"cash": 40}, left: {"cash": 42});
      expect(await balances(), {"card": -300, "cash": -42});
      await mergeAccounts(db, from: await wallet("cash"), to: await wallet("card"));
      expect(await balances(), {"card": -342});
    });

    test("keep the balance of a price in another currency", () async {
      await buy(68, {"cash": 8, "savings": 10}, rate: 5);
      await mergeAccounts(db, from: await wallet("cash"), to: await wallet("card"));
      expect(await balances(), {"card": -290, "savings": -50});
      CompositeTransaction kept = await db.select(db.compositeTransactions).getSingle();
      CompositeDraft draft = (await loadCompositeDraft(db, kept.compositePk))!;
      expect((draft.total, draft.payment!.accountAmount), (-58, -290));
    });
  });

  group("deleting an account", () {
    test("that paid a part takes it off the price", () async {
      String pk = await buy(340, {"cash": 40, "savings": 60}, things: [thing("Shovel", 100)]);
      await db.deleteWallet("cash", (await wallet("cash")).order);
      expect(await balances(), {"card": -240, "savings": -60});
      expect(await price(pk), -300);
      expect(await repairComposites(db), isFalse);
    });

    test("that has the purchase leaves the others with an ordinary payment each", () async {
      await buy(340, {"cash": 40, "savings": 60});
      await db.deleteWallet("card", (await wallet("card")).order);
      expect(await rows(), {
        "cash": {("Garden Depot", "food", -40.0)},
        "savings": {("Garden Depot", "food", -60.0)},
      });
    });
  });

  group("a purchase that lost the row of an account", () {
    for (bool itemized in [false, true]) {
      test("can be saved again${itemized ? ", with all its items" : ""}", () async {
        String pk = await buy(340, {"cash": 140, "savings": 10},
            things: itemized ? [thing("Shovel", 150), thing("Pots", 190)] : const []);
        await db.deleteTransaction((await part("cash")).transactionPk);
        expect(await mendPurchases(db), isTrue);
        expect(await balances(), {"card": -190, "savings": -10});
        expect(saveBlocker((await loadCompositeDraft(db, pk))!), isNull);
        // Another device comes to the same rows, so a second run finds nothing.
        expect(await mendPurchases(db), isFalse);
      });
    }

    test("whose card pays to itself is one payment", () async {
      await buy(340, {"cash": 40});
      await db.update(db.transactions).write(const TransactionsCompanion(walletFk: Value("card")));
      expect(await repairComposites(db), isTrue);
      expect(await rows(), {
        "card": {("Garden Depot", "food", -340.0)},
      });
    });
  });

  group("a price in another currency", () {
    test("leaves what the others paid alone when the card's bank has another rate", () async {
      String pk = await buy(68, {"euro": 20, "cash": 8}, rate: 5);
      await bankRow("cash", -40);
      await bankRow("euro", -20);
      await bankRow("card", -198.5);
      expect(await balances(), {"card": -198.5, "cash": -40, "euro": -20});
      expect((await links()).values.nonNulls, hasLength(3));
      CompositeDraft draft = (await loadCompositeDraft(db, pk))!;
      expect((draft.total, draft.payment!.accountAmount, await price(pk)), (-40, -198.5, -338.5));

      // Neither a save without a change nor the repair moves an amount.
      Map<String, Set<(String, String, double)>> before = await rows();
      await TransactionItems.opened(draft).save(db);
      expect(await repairComposites(db), isFalse);
      expect(await rows(), before);
    });

    test("takes the bank's amount for a part, and leaves the card alone", () async {
      String pk = await buy(68, {"cash": 8}, rate: 5);
      await bankRow("cash", -40.5);
      String row = (await db.select(db.externalTransactions).getSingle()).externalTransactionPk;
      await linkExternal(db, row, CashcavalEntryRef(transactionPk: (await part("cash")).transactionPk));
      expect(await useBankAmount(db, [row]), isTrue);
      expect(await balances(), {"card": -300, "cash": -40.5});
      CompositeDraft draft = (await loadCompositeDraft(db, pk))!;
      expect(draft.total, -60);
      expect({for (CompositeItemDraft item in draft.items) item.amount}, {-68, 8});
      expect(draft.moneyFromAccounts.single.unevenSides, isFalse);
    });
  });

  group("without its main account", () {
    Future<TransactionItems> without(String pk) async {
      TransactionItems items = TransactionItems.opened((await loadCompositeDraft(db, pk))!)..chargeIsFixed = true;
      items.passOnMain(items.payments.first, {for (TransactionWallet w in await db.getAllWallets()) w.walletPk: w});
      return items;
    }

    test("a purchase keeps its price, and the next account pays the rest", () async {
      TransactionItems items = await without(await buy(340, {"cash": 40, "savings": 60}));
      expect((items.total, items.paidByMain, items.draft.walletPk), (-340, -280, "cash"));
      await items.save(db);
      expect(await balances(), {"cash": -280, "savings": -60});
    });

    test("an account in another currency pays at the rate of its part", () async {
      TransactionItems items = await without(await buy(200, {"euro": 40, "savings": 50}, left: {"euro": 8}));
      expect(items.total, -200);
      Transaction saved = await items.save(db);
      expect(await balances(), {"euro": -30, "savings": -50});
      expect((saved.originalCurrency, saved.originalAmount), ("ron", -150));
      expect(await price(saved.compositeFk!), -40);
    });

    test("an account in the currency of the price pays it as it is", () async {
      TransactionItems items = await without(await buy(68, {"euro": 20, "cash": 8}, rate: 5));
      expect((items.total, items.draft.currency), (-68, null));
      await items.save(db);
      expect(await balances(), {"euro": -60, "cash": -40});
    });
  });
}
