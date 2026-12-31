import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeCurrency.dart';
import 'package:budget/struct/compositeSelection.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/exchangeRateHistory.dart' show loadDatedRates, storeSnapshot;
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/receiptScan.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/matching_fixture.dart';

// How the items of a receipt in another currency share what the account pays
// (docs/features/transaction-currency.md §5.3 rule 5, and worked example 7): 1 EUR is 4.96 RON on November 11 and 4.97
// RON after it. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group("the split", () {
    List<double> split(List<double> originals, double account, {double? rate, int decimals = 2}) {
      double sum = originals.fold(0, (a, b) => a + b);
      return splitAccountAmount(originals,
          rate: rate ?? account / sum, accountAmount: account, decimals: decimals);
    }

    test("example 7: the estimate and the booked amount", () {
      const List<double> receipt = [-24.5, -14.7, -8];
      expect(split(receipt, -234.58, rate: 4.97), [-121.76, -73.06, -39.76]);
      expect(split(receipt, -240.66), [-124.92, -74.95, -40.79]);
    });

    test("equal remainders go to the first item first", () {
      expect(split([-1, -1, -1], -10), [-3.34, -3.33, -3.33]);
      expect(split([1, 1, 1], 20), [6.67, 6.67, 6.66]);
    });

    test("a discount keeps its sign, and the items still add up", () {
      List<double> shares = split([-20, -10, 3], -134.99);
      expect(shares.fold<double>(0, (a, b) => a + b), closeTo(-134.99, 1e-9));
      expect(shares.last, greaterThan(0));
      for (int i = 0; i < 3; i++) {
        expect(shares[i], closeTo([-20, -10, 3][i] * 134.99 / 27, 0.01));
      }
    });

    test("an account without decimals, and items that come to nothing", () {
      expect(split([-10, -5], -5963, decimals: 0), [-3975, -1988]);
      expect(split([-10, 10], 0, rate: 4.97), [-49.7, 49.7]);
      expect(split([], 0, rate: 4.97), isEmpty);
    });
  });

  group("a receipt", () {
    MatchingFixture f = MatchingFixture();
    final DateTime nov12 = DateTime(2026, 11, 12, 20);

    setUpAll(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues({});
      global.sharedPreferences = await SharedPreferences.getInstance();
    });
    setUp(() async {
      await f.setUp();
      appStateSettings["cachedCurrencyExchange"] = {"eur": 4.5 / 4.97, "ron": 4.5, "usd": 1.0};
      for ((String, double) day in [("2026-11-11", 4.96), ("2026-11-12", 4.97)]) {
        await storeSnapshot(
            f.db, day.$1, {"ron": 4.5, "eur": 4.5 / day.$2, "usd": 1.0}, {"ron", "eur", "usd"});
      }
      currentDatedRates = await loadDatedRates(f.db);
    });
    tearDown(() async {
      currentDatedRates = DatedRates.empty();
      await f.tearDown();
    });

    CompositeItemDraft item(String name, double amount, {double? quantity}) => CompositeItemDraft(
          name: name,
          amount: amount,
          kind: amount > 0 ? CompositeItemKind.income : CompositeItemKind.expense,
          categoryPk: "food",
          quantity: quantity,
          unitPrice: quantity == null ? null : amount.abs() / quantity,
        );
    CompositeItemDraft share(double amount, String wallet) => CompositeItemDraft(
        name: "Tudor's dessert",
        amount: amount,
        kind: CompositeItemKind.transfer,
        transferWalletPk: wallet);

    // Saves example 7: mains, drinks and a friend's dessert, 47.20 EUR.
    Future<String> dinner({String friend = "pending", bool keepTotal = true}) async =>
        (await saveComposite(
          f.db,
          CompositeDraft(
            name: "Casa do Rio",
            walletPk: "card",
            date: nov12,
            total: keepTotal ? -47.2 : null,
            currency: TransactionCurrency.atRate(originalAmount: -47.2, originalCurrency: "eur", rate: 4.97),
            items: [item("Mains", -24.5, quantity: 2), item("Drinks", -14.7), share(-8, friend)],
          ),
        ))!;

    Future<List<Transaction>> items(String pk) => itemsOf(f.db, pk);
    Future<List<double>> amounts(String pk) async => [for (Transaction t in await items(pk)) t.amount];
    Future<List<double?>> originals(String pk) async =>
        [for (Transaction t in await items(pk)) t.originalAmount];
    Future<double?> total(String pk) async => (await (f.db.select(f.db.compositeTransactions)
              ..where((c) => c.compositePk.equals(pk)))
            .getSingle())
        .total;
    Future<Transaction> legOf(String pk) async =>
        f.db.getTransactionFromPk((await items(pk)).last.pairedTransactionFk!);
    Future<Set<AccountAmountSource?>> sources(String pk) async =>
        {for (Transaction t in await items(pk)) t.amountSource};

    Future<void> book(double amount, {double? euros, String name = "CASA DO RIO"}) async {
      await f.statement([
        ParsedRow(
          eventDate: DateTime(2026, 11, 12),
          bookingDate: DateTime(2026, 11, 14),
          amount: amount,
          counterparty: name,
          originalAmount: euros,
          originalCurrency: euros == null ? null : "EUR",
          lineText: "$name $amount",
          sourceId: "$name:$amount",
        ),
      ], DateTime(2026, 11, 1), DateTime(2026, 11, 30));
      await f.run();
    }

    test("example 7: is saved with its euros and the estimate, and opens in euros", () async {
      String pk = await dinner();
      expect(await originals(pk), [-24.5, -14.7, -8]);
      expect(await amounts(pk), [-121.76, -73.06, -39.76]);
      expect(await total(pk), -234.58);
      expect((await legOf(pk)).amount, 39.76);
      expect((await legOf(pk)).originalAmount, isNull);
      Transaction mains = (await items(pk)).first;
      expect(mains.unitPrice, 12.25);
      expect(mains.exchangeRate, closeTo(1 / 4.97, 1e-12));
      expect((await items(pk)).map((t) => t.exchangeRate).toSet(), hasLength(1));

      CompositeDraft draft = (await loadCompositeDraft(f.db, pk))!;
      expect(draft.total, -47.2);
      expect(draft.items.map((i) => i.amount), [-24.5, -14.7, -8]);
      expect(draft.payment!.accountAmount, -234.58);
      expect(draft.notItemized, 0);
      // Saving it again changes nothing.
      await saveComposite(f.db, draft);
      expect(await amounts(pk), [-121.76, -73.06, -39.76]);
      expect(await repairComposites(f.db), isFalse);
      expect(await repairTransactionCurrencies(f.db), isFalse);
    });

    test("example 7: the bank's amount is split over the items, and Unlink brings the estimate back", () async {
      String pk = await dinner();
      await book(-240.66, euros: -47.2);
      expect(await amounts(pk), [-124.92, -74.95, -40.79]);
      expect(await originals(pk), [-24.5, -14.7, -8]);
      expect(await total(pk), -240.66);
      expect((await legOf(pk)).amount, 40.79);
      expect(await sources(pk), {AccountAmountSource.bankBooked});
      expect((await f.run()).writes, 0);

      await unlinkExternal(f.db, (await f.external("CASA")).externalTransactionPk);
      expect(await amounts(pk), [-121.76, -73.06, -39.76]);
      expect((await legOf(pk)).amount, 39.76);
    });

    test("a friend's share in a euro account holds the euros throughout", () async {
      String pk = await dinner(friend: "euro", keepTotal: false);
      expect((await legOf(pk)).amount, 8);
      await book(-240.66, euros: -47.2);
      expect((await legOf(pk)).amount, 8);
      expect(await total(pk), isNull);
      expect(await amounts(pk), [-124.92, -74.95, -40.79]);
    });

    test("Use Bank Amount asks for the same euros", () async {
      String pk = await dinner();
      await book(-300, euros: -47.2);
      String row = (await f.external("CASA")).externalTransactionPk;
      expect(await sources(pk), {AccountAmountSource.dayRate});
      expect(await useBankAmount(f.db, [row]), isTrue);
      expect(await total(pk), -300);
      expect((await amounts(pk)).fold<double>(0, (a, b) => a + b), closeTo(-300, 1e-9));
    });

    test("an exchange fee beside it is exact", () async {
      for ((String, double) t in [("payment", -59.64), ("fee", -5.0)]) {
        await f.cashcaval(t.$1, t.$1, t.$2, nov12);
      }
      await setTransactionCurrency(f.db, await f.db.getTransactionFromPk("payment"),
          TransactionCurrency.atRate(originalAmount: -12, originalCurrency: "eur", rate: 4.97));
      String pk = (await combineIntoComposite(f.db, ["payment", "fee"], name: "Cash machine")).compositePk!;
      expect(await originals(pk), [-12, null]);
      expect(await amounts(pk), [-59.64, -5]);
      await book(-66.18, name: "CASH MACHINE");
      expect(await amounts(pk), [-61.18, -5]);
      // The editor shows such a composite in the account's currency.
      CompositeDraft draft = (await loadCompositeDraft(f.db, pk))!;
      expect(draft.currency, isNull);
      expect(draft.items.map((i) => i.amount), [-61.18, -5]);
      draft.items.last.amount = -6;
      await saveComposite(f.db, draft);
      expect(await originals(pk), [-12, null]);
      expect(await amounts(pk), [-61.18, -6]);
      expect(await sources(pk), {AccountAmountSource.bankBooked, null});
    });

    test("another date moves an estimate beside a fee, and leaves a typed amount alone", () async {
      for ((String, double) t in [("payment", -59.64), ("fee", -5.0)]) {
        await f.cashcaval(t.$1, t.$1, t.$2, nov12);
      }
      await setTransactionCurrency(f.db, await f.db.getTransactionFromPk("payment"),
          TransactionCurrency.atRate(originalAmount: -12, originalCurrency: "eur", rate: 4.97));
      String pk = (await combineIntoComposite(f.db, ["payment", "fee"], name: "Cash machine")).compositePk!;
      TransactionWallet card = await f.db.getWalletInstance("card");
      // Opens it on the day before, where 12 EUR is 59.52 RON, after `edit` changed the payment.
      Future<CompositeDraft> dayBefore([void Function(CompositeItemDraft item)? edit]) async {
        CompositeDraft draft = (await loadCompositeDraft(f.db, pk))!;
        edit?.call(draft.items.first);
        draft
          ..total = draft.itemsSum
          ..date = DateTime(2026, 11, 11, 20);
        toRateOfItsDay(draft, card, copied: false);
        return draft;
      }

      CompositeDraft estimate = await dayBefore();
      expect(estimate.items.map((i) => i.amount), [-59.52, -5]);
      expect(estimate.total, -64.52);
      CompositeDraft income = await dayBefore((item) => item
        ..kind = CompositeItemKind.income
        ..amount = 59.64);
      expect(income.items.map((i) => i.amount), [59.52, -5]);
      expect(income.total, 54.52);

      CompositeDraft typed = await dayBefore((item) => item.amount = -62);
      expect(typed.items.map((i) => i.amount), [-62, -5]);
      expect(typed.total, -67);
      await saveComposite(f.db, typed);
      expect(await amounts(pk), [-62, -5]);
      expect(await originals(pk), [-12, null]);
      expect(await sources(pk), {AccountAmountSource.userAmount, null});
    });

    test("another date and another account follow the rules of a single payment", () async {
      String pk = await dinner();
      await f.db.updateDateTimeCreatedOfTransactions(await items(pk), DateTime(2026, 11, 11), keepTime: true);
      await repairComposites(f.db);
      // 47.20 at 4.9600 is 234.11.
      expect((await amounts(pk)).fold<double>(0, (a, b) => a + b), closeTo(-234.11, 1e-9));
      expect(await total(pk), -234.11);
      expect(await sources(pk), {AccountAmountSource.dayRate});
      expect((await legOf(pk)).amount, -(await amounts(pk)).last);

      List<TransactionWallet> wallets = await f.db.getAllWallets();
      await f.db.moveWalletTransactions(
        AllWallets(list: wallets, indexedByPk: {for (TransactionWallet w in wallets) w.walletPk: w}),
        null,
        "euro",
        transactionsToMove: await items(pk),
      );
      await repairComposites(f.db);
      expect(await amounts(pk), [-24.5, -14.7, -8]);
      expect(await originals(pk), [null, null, null]);
      expect(await total(pk), -47.2);
    });

    test("merging it keeps the euros, and so does splitting a payment", () async {
      String pk = await dinner();
      String merged = (await mergeComposite(f.db, pk, "food"))!;
      Transaction t = await f.db.getTransactionFromPk(merged);
      expect((t.originalAmount, t.amount, t.amountSource), (-39.2, -194.82, AccountAmountSource.dayRate));
      expect(await repairTransactionCurrencies(f.db), isFalse);

      CompositeDraft split = draftFromTransaction(t);
      expect(split.total, -39.2);
      split.items.add(item("Drinks", -14.7));
      String again = (await saveComposite(f.db, split))!;
      expect(await originals(again), [-14.7, -24.5]);
      expect(await total(again), closeTo(-194.82, 0.011));
    });

    test("deleting an item lowers an estimate, and a copy starts at the rate of its day", () async {
      String pk = await dinner(keepTotal: false);
      await book(-240.66, euros: -47.2);
      CompositeSelection selection = await readSelection(f.db, await items(pk));
      await duplicateCompositesOfSelection(f.db, selection, date: DateTime(2026, 11, 11, 9));
      String copy = (await f.db.select(f.db.compositeTransactions).get())
          .firstWhere((c) => c.compositePk != pk)
          .compositePk;
      expect(await originals(copy), [-24.5, -14.7, -8]);
      expect(await sources(copy), {AccountAmountSource.dayRate});
      expect((await amounts(copy)).fold<double>(0, (a, b) => a + b), closeTo(-234.11, 1e-9));

      await deleteItems(f.db, [(await items(copy))[1].transactionPk]);
      expect(await originals(copy), [-24.5, -8]);
      expect((await amounts(copy)).fold<double>(0, (a, b) => a + b), closeTo(-161.2, 1e-9));
    });

    test("an amount for selected items is what the account pays, and the delete popup counts in euros", () async {
      String pk = await dinner();
      CompositeSelection drinks = await readSelection(f.db, [(await items(pk))[1]]);
      PartialDelete partial = (await partialDeletesOf(f.db, drinks)).single;
      expect((partial.currency, partial.amount, partial.loweredTotal), ("eur", -14.7, -32.5));
      await changeAmountOfSelection(f.db, drinks, 99.4);
      // 99.40 RON are 20.00 EUR at 4.9700.
      expect(await originals(pk), [-24.5, -20, -8]);
      expect((await amounts(pk))[1], -99.4);
      expect(await total(pk), closeTo(-260.93, 1e-9));
    });

    test("an amount that a device changed alone counts as typed, and the items agree again", () async {
      String pk = await dinner();
      Transaction drinks = (await items(pk))[1];
      await f.db.into(f.db.transactions).insertOnConflictUpdate(
          drinks.copyWith(amount: -80, dateTimeModified: Value(DateTime.now().add(const Duration(minutes: 1)))));
      expect(await repairComposites(f.db), isTrue);
      expect(await sources(pk), {AccountAmountSource.userAmount});
      expect(await originals(pk), [-24.5, -14.7, -8]);
      expect(await total(pk), closeTo(-241.52, 1e-9));
      expect(await repairComposites(f.db), isFalse);
      expect(await repairTransactionCurrencies(f.db), isFalse);
    });

    group("scan", () {
      ReceiptScanResult receipt(String? currency, {double? total = 47.2}) =>
          ReceiptScanResult(lines: const [], currency: currency, total: total, merchant: "Casa do Rio");
      List<CompositeItemDraft> lines() => [item("Mains", -24.5), item("Drinks", -14.7), item("Dessert", -8)];
      Future<TransactionWallet> card() async => f.db.getWalletInstance("card");

      test("a receipt in euros makes a composite in euros at the rate of its day", () async {
        CompositeDraft draft = CompositeDraft(walletPk: "card", date: DateTime(2026, 11, 20));
        applyReceiptToDraft(draft, lines(),
            result: receipt("EUR"), date: DateTime(2026, 11, 11, 21), account: await card());
        expect((draft.total, draft.payment!.accountAmount), (-47.2, -234.11));
        expect(draft.payment!.source, AccountAmountSource.dayRate);
      });

      test("the amount of a saved transaction is what the account was charged", () async {
        await f.cashcaval("dinner", "Dinner", -240.66, nov12);
        CompositeDraft draft = draftFromTransaction(await f.db.getTransactionFromPk("dinner"));
        applyReceiptToDraft(draft, lines(), result: receipt("EUR"), account: await card());
        String pk = (await saveComposite(f.db, draft))!;
        expect(await originals(pk), [-24.5, -14.7, -8]);
        expect(await amounts(pk), [-124.92, -74.95, -40.79]);
        expect(await sources(pk), {AccountAmountSource.userAmount});
      });

      test("a payment in euros takes a receipt in euros, and one in lei ends its currency", () async {
        await f.cashcaval("dinner", "Dinner", -234.58, nov12);
        await setTransactionCurrency(f.db, await f.db.getTransactionFromPk("dinner"),
            TransactionCurrency.atRate(originalAmount: -47.2, originalCurrency: "eur", rate: 4.97));
        Transaction stored = await f.db.getTransactionFromPk("dinner");
        CompositeDraft same = draftFromTransaction(stored);
        applyReceiptToDraft(same, lines(), result: receipt("EUR"), account: await card());
        expect((same.total, same.payment!.accountAmount, same.notItemized), (-47.2, -234.58, 0));
        CompositeDraft lei = draftFromTransaction(stored);
        applyReceiptToDraft(lei, [item("Mains", -240.66)],
            result: receipt("RON", total: 240.66), account: await card());
        expect((lei.currency, lei.total), (null, -240.66));
      });
    });
  });
}
