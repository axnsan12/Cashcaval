import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/exchangeRateHistory.dart' show loadDatedRates, storeSnapshot;
import 'package:budget/struct/linkedFollow.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/struct/upcomingTransactionsFunctions.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/scheduled_rows.dart';
import 'helpers/widget_harness.dart';

// Bills in another currency than their account: the euros repeat, and the lei follow the rate of each payment's day.
// One euro is 5.00 lei on January 28, 5.10 on January 30 and 5.20 on February 28. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
  });
  setUp(() => loadTestSettings({
        "selectedWalletPk": "card",
        "notificationsUpcomingTransactions": false,
        "markAsPaidOnOriginalDay": true,
      }));
  tearDown(() => currentDatedRates = DatedRates.empty());

  final DateTime paidDay = DateTime(2027, 1, 30, 9);

  // Runs `body` on a database that has the rates and an account in euros.
  void inEuros(String name, Future<void> Function(FinanceDatabase db) body) => testWidgets(name, (tester) async {
        FinanceDatabase db = await openScheduled(tester);
        await dbRun(tester, () async {
          appStateSettings["cachedCurrencyExchange"] = {"eur": 0.9, "ron": 4.5, "usd": 1.0};
          for ((String, double) day in [("2027-01-28", 5.0), ("2027-01-30", 5.1), ("2027-02-28", 5.2)]) {
            await storeSnapshot(db, day.$1, {"ron": 4.5, "eur": 4.5 / day.$2, "usd": 1.0}, {"ron", "eur", "usd"});
          }
          currentDatedRates = await loadDatedRates(db);
          await db.into(db.wallets).insert(WalletsCompanion.insert(
              walletPk: const Value("euro"), name: "Euro", order: 9, currency: const Value("eur")));
          await body(db);
        });
        await dismissSnackbars(tester);
      });

  // Adds a bill in euros that is due on January 28.
  Future<String> euroBill(FinanceDatabase db, List<CompositeItemDraft> items, {double? total}) async =>
      (await saveComposite(
          db,
          CompositeDraft(
            name: "Hosting",
            walletPk: "card",
            date: dueDay,
            paid: false,
            total: total,
            schedule: monthly(dueDay),
            currency: TransactionCurrency.atRate(
                originalAmount: sumOf(items.map((i) => i.amount)), originalCurrency: "eur", rate: 5),
            items: items,
          )))!;

  Future<List<double?>> euros(FinanceDatabase db, String pk) async =>
      [for (Transaction t in await itemsOf(db, pk)) t.originalAmount];
  Future<List<double>> lei(FinanceDatabase db, String pk) async =>
      [for (Transaction t in await itemsOf(db, pk)) t.amount];
  Future<Transaction> whole(FinanceDatabase db, String pk) async =>
      (await mainTransaction(db, wholeCompositeKey(pk)))!;
  // Every row and the total, without the modification times.
  Future<List<Object?>> content(FinanceDatabase db) async => [
        for (Transaction t in await (db.select(db.transactions)
              ..orderBy([(t) => OrderingTerm.asc(t.transactionPk)]))
            .get())
          t.copyWith(dateTimeModified: const Value(null)),
        for (CompositeTransaction c in await (db.select(db.compositeTransactions)
              ..orderBy([(c) => OrderingTerm.asc(c.compositePk)]))
            .get())
          c.copyWith(dateTimeModified: const Value(null)),
      ];
  Future<void> expectNothingToRepair(FinanceDatabase db) async {
    expect(await repairComposites(db), isFalse);
    expect(await repairTransactionCurrencies(db), isFalse);
    expect(await repairLinks(db), isFalse);
  }

  inEuros('the euros repeat, and the lei follow the rate of the day', (db) async {
    String pk = await euroBill(db, [billItem("Server", -10, "phone"), billItem("Domain", -4, "tv")]);
    expect(await lei(db, pk), [-50, -20]);
    List<Object?> before = await content(db);
    OccurrencePayment payment = await markAsPaid(transaction: (await itemsOf(db, pk)).first, paidDate: paidDay);
    expect((await euros(db, pk), await lei(db, pk)).toString(), "([-10.0, -4.0], [-51.0, -20.4])");
    String next = updatePredictableKey(pk);
    expect((await euros(db, next), await lei(db, next)).toString(), "([-10.0, -4.0], [-52.0, -20.8])");
    await expectNothingToRepair(db);
    await undoPayment(payment);
    expect(await content(db), before);
  });

  inEuros('what was paid is typed in euros, for this payment only', (db) async {
    String pk = await euroBill(db, [billItem("Server", -10, "phone"), billItem("Domain", -4, "tv")]);
    List<Transaction> items = await itemsOf(db, pk);
    OccurrencePayment payment =
        await markAsPaid(transaction: items.first, itemAmounts: {items.last.transactionPk: -5});
    expect((await euros(db, pk), await lei(db, pk)).toString(), "([-10.0, -5.0], [-50.0, -25.0])");
    expect(await euros(db, updatePredictableKey(pk)), [-10, -4]);
    await undoPayment(payment);
    expect(await euros(db, pk), [-10, -4]);
    // More than the items is left for a rest, in euros too.
    await markAsPaid(transaction: items.first, paidAmount: -16.5);
    expect((await euros(db, pk), await lei(db, pk)).toString(), "([-10.0, -4.0, -2.5], [-50.0, -20.0, -12.5])");
    await expectNothingToRepair(db);
  });

  inEuros('a rest that becomes 0 stays, and Undo brings it back', (db) async {
    String pk = await euroBill(db, [billItem("Rent", -340, "phone"), billItem("", -30, "phone")], total: -370);
    await addRow(db, "back", 1, to: (await itemsOf(db, pk)).last.transactionPk, type: TransactionLinkType.refund, date: DateTime(2027, 2, 1), repeats: false);
    expect((await loadCompositeDraft(db, pk))!.total, -370);
    List<Object?> before = await content(db);
    OccurrencePayment payment = await markAsPaid(transaction: (await itemsOf(db, pk)).first, paidAmount: -340);
    expect((await euros(db, pk), await lei(db, pk)).toString(), "([-340.0, 0.0], [-1700.0, 0.0])");
    CompositeDraft paid = (await loadCompositeDraft(db, pk))!;
    expect((paid.currency?.originalCurrency, paid.total, paid.notItemized), ("eur", -340, 0));
    await expectNothingToRepair(db);
    expect(await euros(db, updatePredictableKey(pk)), [-340, -30]);
    // Saving the paid bill again keeps the rest.
    await saveComposite(db, paid);
    expect(await euros(db, pk), [-340, 0]);
    await undoPayment(payment);
    expect(await content(db), before);
  });

  for (double sign in [-1, 1]) {
    inEuros('a bill of 0 ${sign < 0 ? "stays an expense" : "stays an income"} in both currencies', (db) async {
      String pk = await euroBill(db, [billItem("One", sign * 10, "phone"), billItem("Two", sign * 4, "tv")]);
      await addRow(db, "back", -sign, to: wholeCompositeKey(pk), type: TransactionLinkType.refund, date: DateTime(2027, 2, 1), repeats: false);
      List<Object?> before = await content(db);
      OccurrencePayment payment = await markAsPaid(transaction: (await itemsOf(db, pk)).first, paidAmount: 0);
      expect((await euros(db, pk), await lei(db, pk)).toString(), "([0.0, 0.0], [0.0, 0.0])");
      Transaction paid = await whole(db, pk);
      expect((paid.income, paid.amount, paid.originalAmount, paid.originalCurrency), (sign > 0, 0, 0, "eur"));
      expect((await loadCompositeDraft(db, pk))!.income, sign > 0);
      await expectNothingToRepair(db);
      expect(await euros(db, updatePredictableKey(pk)), [sign * 10, sign * 4]);
      await undoPayment(payment);
      expect(await content(db), before);
    });
  }

  inEuros('what the account was charged once is not what the next one costs', (db) async {
    String pk = await euroBill(db, [billItem("Server", -10, "phone"), billItem("Domain", -4, "tv")]);
    TransactionCurrency payment = (await loadCompositeDraft(db, pk))!.payment!;
    await setCompositeCurrency(db, pk, payment.withAccountAmount(-75, source: AccountAmountSource.bankBooked));
    await markAsPaid(transaction: (await itemsOf(db, pk)).first, paidDate: paidDay);
    expect((await whole(db, pk)).amount, -75);
    String next = updatePredictableKey(pk);
    Transaction due = await whole(db, next);
    expect((due.amount, due.originalAmount, due.amountSource), (-72.8, -14, AccountAmountSource.dayRate));
    await expectNothingToRepair(db);
  });

  inEuros('an exchange fee among the items stays in lei', (db) async {
    TransactionCurrency payment = TransactionCurrency.atRate(originalAmount: -10, originalCurrency: "eur", rate: 5);
    String pk = await addBill(db, total: -55, items: [
      billItem("Server", -50, "phone")..payment = payment,
      billItem("Exchange fee", -5, "fees"),
    ]);
    expect(await euros(db, pk), [-10, null]);
    List<Object?> before = await content(db);
    OccurrencePayment paid = await markAsPaid(transaction: (await itemsOf(db, pk)).first, paidDate: paidDay);
    expect((await lei(db, pk), (await loadCompositeDraft(db, pk))!.total).toString(), "([-51.0, -5.0], -56.0)");
    String next = updatePredictableKey(pk);
    expect((await euros(db, next), await lei(db, next)).toString(), "([-10.0, null], [-52.0, -5.0])");
    expect((await loadCompositeDraft(db, next))!.total, -57);
    // As a whole it counts in lei, because not every item has euros.
    expect((await whole(db, pk)).originalAmount, isNull);
    await expectNothingToRepair(db);
    await undoPayment(paid);
    expect(await content(db), before);
  });

  inEuros('money back for a whole bill counts in euros, and its fee in lei', (db) async {
    String pk = await euroBill(db, [billItem("Server", -10, "phone"), billItem("Domain", -4, "tv")]);
    Transaction bill = await whole(db, pk);
    expect((bill.originalAmount, bill.originalCurrency, bill.amount), (-14, "eur", -70));
    Transaction refund = await refundDraft(db, bill, date: paidDay);
    expect((refund.originalAmount, refund.amount, mainKeyOf(refund)), (14, 71.4, wholeCompositeKey(pk)));

    Transaction back = await refundDraft(db, (await itemsOf(db, pk)).last, date: paidDay);
    await db.createOrUpdateTransaction(back);
    Transaction fee = await feeDraft(db, bill, amount: 1.5);
    expect((fee.amount, fee.originalAmount, fee.walletFk), (-1.5, null, "card"));
    await db.createOrUpdateTransaction(fee.copyWith(categoryFk: "fees"));
    MoneyBack? sum = (await loadAllLinks(db)).backByTarget[wholeCompositeKey(pk)];
    expect((sum?.amount, sum?.currency, sum?.account), (4, "eur", 20.4));
    expect((await refundDraft(db, bill, date: paidDay)).originalAmount, 10);
    // Money that came back in lei makes the bill count in lei.
    await addRow(db, "lei", 5, to: wholeCompositeKey(pk), type: TransactionLinkType.cashback);
    sum = (await loadAllLinks(db)).backByTarget[wholeCompositeKey(pk)];
    expect((sum?.amount, sum?.currency), (25.4, null));
    await expectNothingToRepair(db);
  });

  for (String account in ["euro", "dollar"]) {
    inEuros('linked ones that follow into an account in ${account}s go by their euros', (db) async {
      await db.into(db.wallets).insert(WalletsCompanion.insert(
          walletPk: const Value("dollar"), name: "Dollar", order: 10, currency: const Value("usd")));
      await addRow(db, "game", -500, repeats: false);
      Transaction game = await db.getTransactionFromPk("game");
      await db.createOrUpdateTransaction((await refundDraft(db, game, amount: 1, date: dueDay)).copyWith(transactionPk: "back"));
      await setTransactionCurrency(db, await db.getTransactionFromPk("back"),
          TransactionCurrency.atRate(originalAmount: 20, originalCurrency: "eur", rate: 5));
      String bill = await euroBill(db, [
        for (String name in ["Card", "Voucher"])
          billItem(name, 10, "games")
            ..linkedTransactionFk = "game"
            ..linkType = TransactionLinkType.refund,
      ]);
      MainChange change = MainChange.between(game, game.copyWith(walletFk: account, amount: -100));
      await change.applyTo(db, await db.getTransactionFromPk("back"));
      await change.applyTo(db, (await itemsOf(db, bill)).first);
      Transaction back = await db.getTransactionFromPk("back");
      bool inEuro = account == "euro";
      // One euro is 5.00 lei, and one dollar 4.50.
      expect((back.walletFk, back.amount, back.originalAmount),
          (account, inEuro ? 20 : 22.22, inEuro ? null : 20));
      expect(await euros(db, bill), inEuro ? [null, null] : [10, 10]);
      expect(sumOf(await lei(db, bill)), inEuro ? 20 : 22.22);
      await expectNothingToRepair(db);
    });
  }
}
