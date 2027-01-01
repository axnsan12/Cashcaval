import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/links.dart' show entryKey;
import 'package:budget/struct/external/matching.dart';
import 'package:budget/struct/external/matchRunner.dart';
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/struct/external/reviewStore.dart' show loadReviewQueues;
import 'package:budget/struct/purchaseParts.dart' show deleteRow;
import 'package:budget/struct/transactionLinks.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';

import 'helpers/matching_fixture.dart';
import 'helpers/slate_fixture.dart';
import 'helpers/statement_harness.dart' show setUpStatementTests;

// Income suggested as the refund of an older purchase of exactly its amount (docs/features/external-accounts.md
// §7.4.2, pass 13). Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  MatchingFixture f = MatchingFixture();
  DateTime oct(int day) => DateTime(2026, 10, day, 12);
  DateTime nov(int day) => DateTime(2026, 11, day, 12);

  setUpAll(setUpStatementTests);
  setUp(() => f.setUp());
  tearDown(() => f.tearDown());

  // Saves a receipt and returns the transactions of its items by name.
  Future<Map<String, Transaction>> receipt(String name, DateTime date, Map<String, double> items,
      {String wallet = "card"}) async {
    String? pk = await saveComposite(
        f.db,
        CompositeDraft(name: name, walletPk: wallet, date: date, items: [
          for (MapEntry<String, double> i in items.entries)
            CompositeItemDraft(
                name: i.key,
                amount: i.value,
                kind: i.value > 0 ? CompositeItemKind.income : CompositeItemKind.expense,
                categoryPk: "food"),
        ]));
    return {for (Transaction t in await itemsOf(f.db, pk!)) t.name: t};
  }

  Future<Map<String, Transaction>> homeStore({String wallet = "card"}) =>
      receipt("Home store", oct(4), {"Desk": -810.4, "Kettle": -87.35, "Curtains": -164.2}, wallet: wallet);

  Future<void> income(double amount, {String from = "PAYHUB SETTLEMENT", DateTime? day, String? kindHint}) =>
      f.notify([MatchingFixture.row(day ?? nov(12), amount, from, kindHint: kindHint)]);

  // Runs the engine and returns the key of the purchase that it suggests for a row by its amount.
  Future<String?> suggested([String text = "PAYHUB"]) async {
    await f.run();
    ExternalMatch? m = await f.matchOf(text);
    return m?.pass != refundByAmountPass || m?.kind != ExternalMatchKind.refundSuggested ? null : entryKey(m!.entryRef!);
  }

  Future<MatchReason> reason([String text = "PAYHUB"]) async => MatchReason.decode((await f.matchOf(text))!.reason);

  test("income of exactly one item's amount is suggested as the refund of that item", () async {
    Map<String, Transaction> items = await homeStore();
    await income(87.35);
    expect(await suggested(), "t:" + items["Kettle"]!.transactionPk);
    expect((await reason()).encode(), "gap=39;sim=0.00");
    // Nothing is written on a second run, and nothing is linked.
    expect((await f.run()).writes, 0);
    expect(await f.decisionOf("PAYHUB"), isNull);
  });

  test("a plain transaction and a whole itemized one count as well", () async {
    await f.cashcaval("shoes", "Shoe shop", -249.9, oct(20));
    Map<String, Transaction> items = await homeStore();
    await income(249.9);
    await income(1061.95, from: "BIG RETURN");
    expect(await suggested(), "t:shoes");
    expect(await suggested("BIG RETURN"), "c:" + items["Desk"]!.compositeFk!);
  });

  test("an item goes before a receipt that comes to as much", () async {
    Map<String, Transaction> items = await homeStore();
    await addAsRefund(f.db, items["Desk"]!.transactionPk, date: oct(20));
    await addAsRefund(f.db, items["Curtains"]!.transactionPk, date: oct(20));
    await income(87.35);
    expect(await suggested(), "t:" + items["Kettle"]!.transactionPk);
  });

  group("the net amount counts", () {
    test("a purchase that came back in part is found by the rest", () async {
      await f.cashcaval("shoes", "Shoe shop", -249.9, oct(20));
      await addAsRefund(f.db, "shoes", amount: 50, date: oct(25));
      await income(199.9);
      await income(249.9, from: "FULL PRICE");
      expect(await suggested(), "t:shoes");
      expect((await reason()).net, -199.9);
      expect(await suggested("FULL PRICE"), isNull);
    });

    test("one that came back in full isn't found", () async {
      Map<String, Transaction> items = await homeStore();
      await addAsRefund(f.db, items["Kettle"]!.transactionPk, date: oct(20));
      await income(87.35);
      expect(await suggested(), isNull);
    });

    test("nor is an item whose receipt came back as a whole", () async {
      Map<String, Transaction> items = await homeStore();
      await addAsRefund(f.db, wholeCompositeKey(items["Kettle"]!.compositeFk!), date: oct(20));
      await income(87.35);
      expect(await suggested(), isNull);
    });

    test("a fee is part of it", () async {
      await f.cashcaval("shoes", "Shoe shop", -249.9, oct(20));
      await f.cashcaval("fee", "Delivery", -12.05, oct(20), category: "fees");
      await (f.db.update(f.db.transactions)..where((t) => t.transactionPk.equals("fee"))).write(
          const TransactionsCompanion(linkedTransactionFk: Value("shoes"), linkType: Value(TransactionLinkType.fee)));
      await income(261.95);
      expect(await suggested(), "t:shoes");
      expect((await reason()).net, -261.95);
    });
  });

  test("looks back 60 days, and never ahead", () async {
    await f.cashcaval("edge", "Edge", -31.45, nov(12).subtract(const Duration(days: 60)));
    await f.cashcaval("old", "Old", -32.45, nov(12).subtract(const Duration(days: 61)));
    await f.cashcaval("later", "Later", -33.45, nov(13));
    for (double amount in [31.45, 32.45, 33.45]) {
      await income(amount, from: "PAYHUB $amount");
    }
    expect(await suggested("PAYHUB 31.45"), "t:edge");
    expect(await suggested("PAYHUB 32.45"), isNull);
    expect(await suggested("PAYHUB 33.45"), isNull);
  });

  test("a whole amount needs a name that agrees", () async {
    await f.cashcaval("dinner", "Dinner", -50, oct(20));
    await f.cashcaval("lamp", "Lamp corner", -120, oct(20));
    await income(50);
    await income(120, from: "LAMP CORNER REFUNDS");
    expect(await suggested(), isNull);
    expect(await suggested("LAMP"), "t:lamp");
  });

  test("of an account without decimals, multiples of 100 need one", () {
    MatchAccount account(int decimals) =>
        MatchAccount(pk: "a", walletPk: "w", currency: "ron", autoLink: true, decimals: decimals);
    expect([for (double a in [20, 20.5, 1980]) isCommonAmount(account(2), a)], [true, false, true]);
    expect([for (double a in [20, 1980, 2000]) isCommonAmount(account(0), a)], [false, false, true]);
  });

  group("of several purchases", () {
    test("one whose name agrees comes first, then one of the same account, then the newest", () async {
      await f.cashcaval("older", "Bakery", -45.6, oct(10));
      await f.cashcaval("newer", "Grocer", -45.6, oct(12));
      await f.cashcaval("cash", "Kiosk", -45.6, nov(1), wallet: "cash");
      await f.cashcaval("named", "Blue Bikes", -45.6, oct(1), wallet: "cash");
      await income(45.6, from: "BLUE BIKES LTD");
      expect(await suggested("BLUE"), "t:named");
      await deleteRow(f.db, "named");
      expect(await suggested("BLUE"), "t:newer");
      await deleteRow(f.db, "newer");
      expect(await suggested("BLUE"), "t:older");
      await deleteRow(f.db, "older");
      expect(await suggested("BLUE"), "t:cash");
    });

    test("each goes to one row", () async {
      await f.cashcaval("first", "Bakery", -45.6, oct(10));
      await f.cashcaval("second", "Grocer", -45.6, oct(12));
      for (int i in [1, 2, 3]) {
        await income(45.6, from: "PAYHUB $i", day: nov(10 + i));
      }
      expect([for (int i in [1, 2, 3]) await suggested("PAYHUB $i")], ["t:second", "t:first", null]);
    });

    test("a receipt and its item don't go to two rows", () async {
      Map<String, Transaction> items = await receipt("Toy shop", oct(4), {"Blocks": -45.6, "Voucher": 5.1, "Bag": -5.1});
      await income(45.6, from: "PAYHUB 1");
      await income(45.6, from: "PAYHUB 2", day: nov(13));
      expect(await suggested("PAYHUB 1"), "t:" + items["Blocks"]!.transactionPk);
      expect(await suggested("PAYHUB 2"), isNull);
    });
  });

  test("leaves out what is no purchase, and what isn't paid yet", () async {
    await f.cashcaval("out", "Savings", -45.6, oct(20), category: "0", paired: "in");
    await f.cashcaval("in", "Savings", 45.6, oct(20), category: "0", wallet: "savings");
    await f.cashcaval("lent", "Lent", -46.6, oct(20), type: TransactionSpecialType.credit);
    await f.cashcaval("due", "Rent", -47.6, oct(20), paid: false, type: TransactionSpecialType.upcoming);
    await f.cashcaval("pay", "Wages", 48.6, oct(20));
    for (double amount in [45.6, 46.6, 47.6, 48.6]) {
      await income(amount, from: "PAYHUB $amount");
      expect(await suggested("PAYHUB $amount"), isNull, reason: "$amount");
    }
  });

  test("leaves out money from a person, interest, cashback and the like", () async {
    await f.cashcaval("shoes", "Shoe shop", -249.9, oct(20));
    await income(249.9, from: "TUDOR SAVA", kindHint: "transfer");
    expect(await suggested("TUDOR"), isNull);
    for (String hint in ["atm", "exchange", "topup", "interest", "tax", "cashback", "settleUp"]) {
      await income(249.9, from: "ROW $hint", kindHint: hint);
      expect(await suggested("ROW $hint"), isNull, reason: hint);
    }
    // A shop can send the money back by a transfer.
    await income(249.9, from: "PAYHUB 24 SRL", kindHint: "transfer");
    expect(await suggested(), "t:shoes");
  });

  test("leaves the rows alone that another pass has something for", () async {
    await f.cashcaval("shoes", "Shoe shop", -249.9, oct(20));
    await f.cashcaval("boots", "Boot barn", -80.25, oct(21));
    // Cashcaval has the income already, dated ten days before.
    await f.cashcaval("got", "Sold bike", 249.9, nov(2));
    await income(249.9);
    // The same merchant, with a debit that the bank has too.
    await f.notify([MatchingFixture.row(oct(21), -80.25, "BOOT BARN")]);
    await f.cashcaval("other", "Cafe", -80.25, nov(1));
    await income(80.25, from: "BOOT BARN", day: nov(3));
    // The second run knows which debits the first one linked.
    await f.run();
    await f.run();
    ExternalMatch own = (await f.matchOf("PAYHUB"))!;
    expect((own.kind, own.pass, entryKey(own.entryRef!)), (ExternalMatchKind.suggested, 2, "t:got"));
    List<ExternalMatch> refunds = [
      for (ExternalMatch m in await f.db.select(f.db.externalMatches).get())
        if (m.kind == ExternalMatchKind.refundSuggested) m,
    ];
    expect([for (ExternalMatch m in refunds) (m.pass, entryKey(m.entryRef!))], [(7, "t:boots")]);
  });

  test("a purchase before the clean slate still counts", () async {
    await f.cashcaval("shoes", "Shoe shop", -249.9, oct(20));
    await startAccountOn(f.db, f.accountPk, oct(28));
    await income(249.9);
    expect(await suggested(), "t:shoes");
  });

  group("in another currency", () {
    Future<void> paidInEuro(String pk, double amount, double original, {AccountAmountSource? source}) async {
      await f.cashcaval(pk, "Hotel", amount, oct(20));
      await (f.db.update(f.db.transactions)..where((t) => t.transactionPk.equals(pk))).write(TransactionsCompanion(
          originalAmount: Value(original), originalCurrency: const Value("eur"), amountSource: Value(source)));
    }

    test("the amounts in the currency of both sides have to be the same", () async {
      await paidInEuro("hotel", -251.15, -50.4, source: AccountAmountSource.bankBooked);
      await f.notify([
        MatchingFixture.row(nov(12), 249.3, "PAYHUB SAME", originalAmount: 50.4, originalCurrency: "eur"),
        MatchingFixture.row(nov(13), 251.15, "PAYHUB OTHER", originalAmount: 50.9, originalCurrency: "eur"),
      ]);
      expect(await suggested("PAYHUB SAME"), "t:hotel");
      expect(await suggested("PAYHUB OTHER"), isNull);
    });

    test("an estimate says nothing", () async {
      await paidInEuro("hotel", -251.15, -50.4, source: AccountAmountSource.dayRate);
      await income(251.15);
      expect(await suggested(), isNull);
    });

    test("nor does the same number in an account of another currency", () async {
      await f.cashcaval("hotel", "Hotel", -251.15, oct(20), wallet: "euro");
      await income(251.15);
      expect(await suggested(), isNull);
    });
  });

  test("Not a Refund keeps every purchase of the amount away", () async {
    await f.cashcaval("shoes", "Shoe shop", -249.9, oct(20));
    await f.cashcaval("coat", "Coat shop", -249.9, oct(21));
    await income(249.9);
    expect(await suggested(), "t:coat");
    await rejectRefundByAmount(f.db, (await f.external("PAYHUB")).externalTransactionPk);
    expect(await suggested(), isNull);
    ReviewQueue queue = await loadReviewQueue(f.db, f.account);
    expect((queue.suggested.length, queue.unmatched.length), (0, 1));
  });

  test("an ignored row gets no suggestion", () async {
    await f.cashcaval("shoes", "Shoe shop", -249.9, oct(20));
    await income(249.9);
    await ignoreExternal(f.db, (await f.external("PAYHUB")).externalTransactionPk);
    expect(await suggested(), isNull);
  });

  test("the whole receipt gets the refund, and isn't suggested again", () async {
    Map<String, Transaction> items = await homeStore();
    String compositePk = items["Desk"]!.compositeFk!;
    await income(1061.95);
    expect(await suggested(), "c:" + compositePk);
    String? added = await addRefundAndLink(
        f.db, (await f.external("PAYHUB")).externalTransactionPk, wholeCompositeKey(compositePk));
    expect(linkedCompositeOf((await f.db.tryGetTransactionFromPk(added!))!), compositePk);
    await income(1061.95, from: "AGAIN", day: nov(14));
    expect(await suggested("AGAIN"), isNull);
  });

  test("the cards come after all other suggestions", () async {
    await f.cashcaval("shoes", "Shoe shop", -249.9, oct(20));
    await f.cashcaval("cinema", "Cinema", -31.5, nov(2));
    await income(249.9);
    await f.notify([MatchingFixture.row(nov(8), -31.5, "FILM HALL")]);
    await f.run();
    List<int?> passes(Iterable<SuggestionCard> cards) => [for (SuggestionCard c in cards) c.row.match?.pass];
    expect(passes((await loadReviewQueue(f.db, f.account)).suggested), [2, 13]);
    expect(passes((await loadReviewQueues(f.db)).suggested.map((c) => c.$2)), [2, 13]);
  });

  test("a transfer that the other account proposes comes first", () async {
    await f.cashcaval("shoes", "Shoe shop", -249.9, oct(20));
    await income(249.9);
    expect(await suggested(), "t:shoes");
    String pk = (await f.external("PAYHUB")).externalTransactionPk;
    ExternalAccount savings = await f.db.externalAccountsDao.createAccount(
        walletPk: "savings", currency: "ron", name: "Northbank savings", kind: ExternalAccountKind.bankAccount);
    ExternalSource source = await f.db.externalAccountsDao
        .sourceOfKind(savings.externalAccountPk, ExternalSourceKind.notification, label: "Notifications");
    await ExternalImporter(f.db).apply(ExternalImportRequest(
      accountPk: savings.externalAccountPk,
      sourcePk: source.externalSourcePk,
      rows: [MatchingFixture.row(nov(12), -249.9, "OUT")],
    ));
    // Only the run of the other account knows about the transfer yet.
    await runMatchingForAccount(f.db, savings.externalAccountPk);
    ReviewQueue queue = await loadReviewQueue(f.db, f.account);
    expect([for (SuggestionCard c in queue.suggested) (c.kind, c.row.pk)], [(ExternalMatchKind.transferSuggested, pk)]);
  });

  test("the picker lists the purchases of the amount first for a row without a category", () async {
    await f.cashcaval("shoes", "Shoe shop", -249.9, oct(20));
    await f.cashcaval("coat", "Coat shop", -300.5, oct(21));
    Transaction row = (await f.db.tryGetTransactionFromPk("shoes"))!.copyWith(
        transactionPk: "new", categoryFk: noCategoryPk, amount: 249.9, income: true, dateCreated: nov(12));
    List<LinkCandidate> found = await linkCandidates(f.db, row);
    expect([for (LinkCandidate c in found) (c.transaction.transactionPk, c.bestMatch)], [("shoes", true), ("coat", false)]);
  });
}
