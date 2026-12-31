import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/struct/transactionItems.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

// A purchase that several accounts paid, as the page edits it: the price is what the user typed, and the main account pays
// what the others leave of it.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  setUp(() async {
    await loadTestSettings({"selectedWalletPk": "card"});
    db = FinanceDatabase(NativeDatabase.memory());
    global.database = db;
    for (var (String pk, String currency) in [("card", "ron"), ("wallet", "ron"), ("euro", "eur"), ("savings", "ron")]) {
      await db.into(db.wallets).insert(
          WalletsCompanion.insert(walletPk: Value(pk), name: pk, order: 0, currency: Value(currency)));
    }
    for (var (int order, String pk) in ["0", "home", "food"].indexed) {
      await db.into(db.categories).insert(CategoriesCompanion.insert(categoryPk: Value(pk), name: pk, order: order));
    }
  });
  tearDown(() => db.close());

  Transaction entered({double amount = -340, bool income = false}) => Transaction(
        transactionPk: "-1",
        name: "Garden Depot",
        amount: amount,
        note: "",
        categoryFk: "home",
        walletFk: "card",
        dateCreated: DateTime(2026, 12, 29, 10, 12),
        income: income,
        paid: true,
        skipPaid: false,
      );

  // Garden Depot for 340, with 40 from the wallet.
  TransactionItems paid({List<(String, double)> parts = const [("wallet", 40)]}) {
    TransactionItems items = TransactionItems.split(entered())
      ..takePage(entered(), category: (categoryPk: "home", subCategoryPk: null))
      ..setPayers([for (var (String pk, _) in parts) pk]);
    for (var (int i, (_, double amount)) in parts.indexed) {
      items.setPayment(items.payments[i], amount);
    }
    return items;
  }

  // Money for `amount` that came back on the day after.
  Transaction refundOf(double amount) =>
      entered(amount: -amount, income: true).copyWith(transactionPk: "money", dateCreated: DateTime(2026, 12, 30));

  CompositeItemDraft item(String name, double amount, {String category = "home"}) => CompositeItemDraft(
      name: name, amount: amount, kind: amount < 0 ? CompositeItemKind.expense : CompositeItemKind.income,
      categoryPk: category);

  // What the page shows: the price, what the main account pays, what the others pay, and what is not itemized.
  List<Object> shown(TransactionItems items) => [
        items.total,
        items.paidByMain,
        [for (CompositeItemDraft p in items.payments) p.amount],
        items.draft.notItemized,
      ];

  Future<TransactionItems> reopened(String pk) async =>
      TransactionItems.opened((await loadCompositeDraft(db, pk))!);

  // The rows by account: the category and the amount.
  Future<Map<String, List<(String, double)>>> rows() async {
    Map<String, List<(String, double)>> rows = {};
    for (Transaction t in await (db.select(db.transactions)..orderBy([(t) => OrderingTerm.asc(t.compositeOrder)])).get()) {
      rows.putIfAbsent(t.walletFk, () => []).add((t.categoryFk, t.amount));
    }
    return rows;
  }

  test("the main account pays what the others leave of the price", () {
    TransactionItems items = TransactionItems.split(entered());
    items.setPayers(["wallet"]);
    expect(shown(items), [-340, -340, [0], -340]);
    expect((items.blocker, items.showsBox), ("enter-amount", false));
    items.setPayment(items.payments.single, 40);
    expect(shown(items), [-340, -300, [40], -340]);
    items.setTotal(500);
    expect(shown(items), [-500, -460, [40], -500]);
    items.setPayers([]);
    expect(shown(items), [-500, -500, [], -500]);
  });

  test("three accounts pay a purchase, and one of them can leave", () async {
    TransactionItems items = paid(parts: [("wallet", 40), ("euro", 100), ("savings", 50)]);
    items.setPayment(items.payments[1], 100, legAmount: 20);
    expect(shown(items), [-340, -150, [40, 100, 50], -340]);
    String pk = (await items.save(db)).compositeFk!;
    expect(await rows(), {
      "card": [("0", 40), ("0", 100), ("0", 50), ("home", -340)],
      "wallet": [("0", -40)],
      "euro": [("0", -20)],
      "savings": [("0", -50)],
    });
    TransactionItems opened = await reopened(pk);
    expect(shown(opened), [-340, -150, [40, 100, 50], -340]);
    expect(opened.showsBox, isFalse);
    opened.setPayers(["wallet", "savings"]);
    expect(shown(opened), [-340, -250, [40, 50], -340]);
    await opened.save(db);
    expect((await rows())["euro"], isNull);
    expect((await rows())["card"], [("0", 40), ("0", 50), ("home", -340)]);
  });

  test("the others can pay everything, and not more", () async {
    TransactionItems items = paid(parts: [("wallet", 340)]);
    expect(shown(items), [-340, 0, [340], -340]);
    expect(items.blocker, isNull);
    String pk = (await items.save(db)).compositeFk!;
    expect(shown(await reopened(pk)), [-340, 0, [340], -340]);
    items = paid(parts: [("wallet", 400)]);
    expect((items.total, items.paidByMain, items.payersExceedTotal, items.blocker),
        (-340, 60, true, "payers-exceed-total"));
  });

  test("items say what was bought, whoever paid", () async {
    TransactionItems items = paid()..boxOpened = true;
    items.add(item("Flowers", -90, category: "food"));
    expect(shown(items), [-340, -300, [40], -250]);
    expect([for (CompositeItemDraft i in items.shownItems) i.name], ["Flowers"]);
    // The places in the list are those of the items, without who paid.
    items.replace(0, items.draft.items[0].copy()..amount = -100);
    expect(shown(items), [-340, -300, [40], -240]);
    String pk = (await items.save(db)).compositeFk!;
    TransactionItems opened = await reopened(pk);
    expect(shown(opened), [-340, -300, [40], -240]);
    expect(opened.showsBox, isTrue);
    // Without Keep Total, the price follows the items.
    opened.setKeepTotal(false);
    expect(shown(opened), [-100, -60, [40], 0]);
    opened.setPayment(opened.payments.single, 30);
    expect(shown(opened), [-100, -70, [30], 0]);
    opened.setKeepTotal(true);
    expect(shown(opened), [-340, -310, [30], -240]);
  });

  test("a transfer to an account is a part of what was paid", () {
    TransactionItems items = paid();
    items.add(CompositeItemDraft(amount: -100, kind: CompositeItemKind.transfer, transferWalletPk: "savings"));
    expect(shown(items), [-340, -300, [40], -240]);
    expect(items.shownItems, hasLength(1));
  });

  test("a price in another currency is paid in that currency, and each account pays in its own", () async {
    appStateSettings["cachedCurrencyExchange"] = {"usd": 1.0, "eur": 0.9, "ron": 4.5};
    Transaction page = entered(amount: -100);
    TransactionCurrency usd = TransactionCurrency.atRate(originalAmount: -100, originalCurrency: "usd", rate: 4.5);
    TransactionItems items = TransactionItems.split(page)
      ..takePage(page, category: (categoryPk: "home", subCategoryPk: null), currency: usd)
      ..setPayers(["wallet", "euro"]);
    items.setPayment(items.payments[0], 20);
    items.setPayment(items.payments[1], 10);
    expect(shown(items), [-100, -70, [20, 10], -100]);
    String pk = (await items.save(db)).compositeFk!;
    expect(await rows(), {
      "card": [("0", 90), ("0", 45), ("home", -450)],
      "wallet": [("0", -90)],
      "euro": [("0", -9)],
    });
    expect(shown(await reopened(pk)), [-100, -70, [20, 10], -100]);
  });

  test("what the main account was charged for the whole price gives its part the same rate", () async {
    // 100 dollars cost 520 lei. Two accounts then turn out to have paid half of it.
    TransactionCurrency charged =
        TransactionCurrency.withAmounts(originalAmount: -100, originalCurrency: "usd", accountAmount: 520, source: AccountAmountSource.userAmount);
    Transaction page = entered(amount: -100);
    TransactionItems items = TransactionItems.split(page)
      ..takePage(page, category: (categoryPk: "home", subCategoryPk: null), currency: charged)
      ..setPayers(["wallet"]);
    items.setPayment(items.payments.single, 50);
    TransactionCurrency paid = items.draft.payment!;
    expect((paid.originalAmount, paid.accountAmount, paid.source), (-50, -260, AccountAmountSource.userRate));
    expect((items.priceInCurrency!.originalAmount, items.priceInCurrency!.accountAmount), (-100, -520));
    // Then the user types what the card was charged for its half.
    items.takePage(page, category: (categoryPk: "home", subCategoryPk: null), currency: paid.withAccountAmount(262.37).scaledTo(100));
    String pk = (await items.save(db)).compositeFk!;
    expect((await rows())["wallet"], [("0", -262.37)]);
    CompositeDraft saved = (await loadCompositeDraft(db, pk))!;
    expect((saved.payment!.accountAmount, saved.payment!.source), (-262.37, AccountAmountSource.userAmount));
    TransactionItems opened = await reopened(pk);
    expect(shown(opened), [-100, -50, [50], -100]);
    expect(opened.priceInCurrency!.accountAmount, -524.74);
  });

  test("a charge of the bank stays, and the price grows", () {
    TransactionItems items = TransactionItems.split(entered(amount: -300))..chargeIsFixed = true;
    items.setPayers(["wallet"]);
    items.setPayment(items.payments.single, 40);
    expect(shown(items), [-340, -300, [40], -340]);
    items.setPayers([]);
    expect(shown(items), [-300, -300, [], -300]);
  });

  test("a purchase saved by 7.5.0 opens with its price, and the typed price puts it right", () async {
    // The user typed 340 there, which was what the card paid.
    CompositeDraft old = CompositeDraft(
        name: "Garden Depot",
        walletPk: "card",
        date: DateTime(2026, 12, 29),
        total: -340,
        categoryPk: "home",
        items: [
          CompositeItemDraft(amount: 40, kind: CompositeItemKind.transfer, transferWalletPk: "wallet"),
          item("", -380),
        ]);
    String pk = (await saveComposite(db, old))!;
    TransactionItems opened = await reopened(pk);
    expect(shown(opened), [-380, -340, [40], -380]);
    opened.setTotal(340);
    expect(shown(opened), [-340, -300, [40], -340]);
  });

  test("an income has no price, so a transfer into it is an item", () async {
    TransactionItems items = TransactionItems.split(entered(amount: 340, income: true));
    items.add(CompositeItemDraft(amount: 40, kind: CompositeItemKind.transfer, transferWalletPk: "wallet"));
    expect(shown(items), [340, 340, [], 300]);
    // Neither is a purchase that left its account with more money.
    String pk = (await saveComposite(
        db,
        CompositeDraft(name: "Till", walletPk: "card", date: DateTime(2026, 12, 29), categoryPk: "home", items: [
          item("Bread", -10),
          CompositeItemDraft(amount: 50, kind: CompositeItemKind.transfer, transferWalletPk: "wallet"),
        ])))!;
    expect((await reopened(pk)).payments, isEmpty);
    expect((await loadAllComposites(db)).prices, isEmpty);
  });

  test("turning a purchase into an income and back keeps who paid", () {
    TransactionItems items = paid()..turnAround();
    // The other way around it is an income of 340, of which 40 went on to the wallet.
    expect(shown(items), [300, 300, [], 340]);
    expect(items.showsBox, isTrue);
    items.turnAround();
    expect(shown(items), [-340, -300, [40], -340]);
  });

  test("merging the items leaves who paid", () async {
    TransactionItems items = paid()
      ..add(item("Flowers", -90, category: "food"))
      ..add(CompositeItemDraft(name: "Ana", amount: -50, kind: CompositeItemKind.transfer, transferWalletPk: "savings"));
    String pk = (await items.save(db)).compositeFk!;
    TransactionItems opened = await reopened(pk);
    String rest = opened.draft.openItem!.$1.transactionPk!;
    TransactionItems folded = opened.folded();
    expect(shown(folded), [-340, -300, [40], -290]);
    expect([for (CompositeItemDraft i in folded.shownItems) i.name], ["Ana"]);
    await folded.save(db);
    expect((await rows())["card"], unorderedEquals([("0", -50), ("0", 40), ("home", -290)]));
    expect((await db.getTransactionFromPk(rest)).amount, -290);
  });

  group("a refund", () {
    late String pk;
    late Transaction purchase;
    late Transaction part;
    setUp(() async {
      pk = (await paid().save(db)).compositeFk!;
      purchase = (await mainTransaction(db, wholeCompositeKey(pk)))!;
      part = await (db.select(db.transactions)..where((t) => t.walletFk.equals("wallet"))).getSingle();
    });

    Future<Transaction> added(String targetPk, {double? amount, String? wallet}) async =>
        db.getTransactionFromPk((await addAsRefund(db, targetPk, amount: amount, walletPk: wallet))!);

    test("belongs to the price, while the bank and a payment have what the main account paid", () async {
      expect((purchase.amount, purchase.income), (-340, false));
      expect((await storedTransaction(db, wholeCompositeKey(pk)))!.amount, -300);
      expect((await mainTransactions(db, [part.transactionPk]))[part.transactionPk], part);
    });

    test("starts with what is left of the price", () async {
      expect((await refundDraft(db, purchase)).amount, 340);
      await added(purchase.transactionPk, amount: 40, wallet: "wallet");
      expect((await refundDraft(db, purchase)).amount, 300);
      await added(purchase.transactionPk);
      expect((await refundDraft(db, purchase)).amount, 0);
    });

    test("of what another account paid is one of the purchase, in that account", () async {
      Transaction refund = await added(part.transactionPk, amount: 40, wallet: "wallet");
      expect((refund.linkedCompositeFk, refund.linkedTransactionFk), (pk, null));
      expect((refund.walletFk, refund.categoryFk, refund.amount), ("wallet", "home", 40));
      expect(await purchaseOfPart(db, part), purchase);
      expect(await purchaseOfPart(db, refund), isNull);
    });

    test("can be for the purchase, and not for what one of the accounts paid", () async {
      Transaction money = refundOf(-340);
      List<LinkCandidate> found = await linkCandidates(db, money);
      expect([for (LinkCandidate c in found) (c.transaction.walletFk, c.transaction.amount)], [("card", -340)]);
      LinkCandidate whole = (await wholeCandidates(db, money, found, TransactionLinkType.refund))[pk]!;
      expect((whole.transaction.amount, whole.bestMatch, whole.sameAmount), (-340, true, true));
    });

    test("for a friend's share is still one of that transfer", () async {
      CompositeDraft dinner = CompositeDraft(
        name: "Dinner",
        walletPk: "card",
        date: DateTime(2026, 12, 28, 20),
        items: [item("My share", -45), CompositeItemDraft(amount: -135, kind: CompositeItemKind.transfer, transferWalletPk: "savings")],
      );
      String dinnerPk = (await saveComposite(db, dinner))!;
      Transaction share = await (db.select(db.transactions)..where((t) => t.walletFk.equals("savings"))).getSingle();
      expect(await purchaseOfPart(db, share), isNull);
      expect((await mainTransaction(db, wholeCompositeKey(dinnerPk)))!.amount, -180);
    });
  });

  test("the price of a purchase in another currency is in both currencies", () async {
    TransactionCurrency euro = TransactionCurrency.atRate(
        originalAmount: -100, originalCurrency: "eur", rate: 5, decimals: 2);
    String pk = (await saveComposite(
      db,
      CompositeDraft(
        name: "Lamp Studio",
        walletPk: "card",
        date: DateTime(2026, 12, 28, 17),
        currency: euro,
        items: [item("", -100), CompositeItemDraft(amount: 40, kind: CompositeItemKind.transfer, transferWalletPk: "euro")],
      ),
    ))!;
    Transaction whole = (await mainTransaction(db, wholeCompositeKey(pk)))!;
    expect((whole.amount, whole.originalAmount, whole.originalCurrency), (-500, -100, "eur"));
    Transaction stored = (await storedTransaction(db, wholeCompositeKey(pk)))!;
    expect((stored.amount, stored.originalAmount), (-300, -60));
  });
}
