import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/cashewExport.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/transactionLinks.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

import 'helpers/schema_helpers.dart';
import 'helpers/throwaway_database.dart';
import 'helpers/widget_harness.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory folder;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  setUp(() async {
    await loadTestSettings({"selectedWalletPk": "card"});
    folder = Directory.systemTemp.createTempSync('cashcaval-links');
  });
  tearDown(() => folder.deleteSync(recursive: true));

  Future<FinanceDatabase> seeded(String path) async {
    FinanceDatabase db = FinanceDatabase(throwawayDatabase(File(path)));
    global.database = db;
    await db.into(db.wallets).insert(WalletsCompanion.insert(
        walletPk: Value("card"), name: "card", order: 0, currency: Value("ron")));
    int order = 0;
    for (String c in ["0", "clothing", "travel", "food"]) {
      await db.into(db.categories).insert(CategoriesCompanion.insert(
          categoryPk: Value(c), name: c, order: order++));
    }
    return db;
  }

  Future<void> insert(FinanceDatabase db, String pk, String name, double amount, DateTime date,
      {String category = "clothing",
      String? linkedTo,
      TransactionLinkType? type,
      bool? income,
      String? compositeFk,
      String? loan}) async {
    await db.into(db.transactions).insert(TransactionsCompanion.insert(
          transactionPk: Value(pk),
          name: name,
          amount: amount,
          note: "",
          categoryFk: category,
          walletFk: Value("card"),
          dateCreated: Value(date),
          income: Value(income ?? amount > 0),
          paid: Value(true),
          linkedTransactionFk: Value(linkedTo),
          linkType: Value(type),
          compositeFk: Value(compositeFk),
          objectiveLoanFk: Value(loan),
        ));
  }

  Future<Transaction> row(FinanceDatabase db, String pk) async =>
      (await db.tryGetTransactionFromPk(pk))!;

  Transaction plain(String pk, double amount,
          {String category = "clothing",
          String? linkedTo,
          String? compositeFk,
          String? loan,
          TransactionSpecialType? type}) =>
      Transaction(
        transactionPk: pk,
        name: pk,
        amount: amount,
        note: "",
        categoryFk: category,
        walletFk: "card",
        dateCreated: DateTime(2026, 3, 28),
        income: amount > 0,
        paid: true,
        skipPaid: false,
        linkedTransactionFk: linkedTo,
        linkType: linkedTo == null ? null : TransactionLinkType.refund,
        compositeFk: compositeFk,
        objectiveLoanFk: loan,
        type: type,
      );

  group('rules', () {
    test('a refund may name a purchase of the opposite sign', () {
      expect(canLink(plain("back", 40), plain("shoes", -120)), isTrue);
      expect(canLink(plain("salary-fix", -50), plain("salary", 3000, category: "travel")), isTrue);
    });

    test('refuses a same-sign pair, itself, a linked target and a row that is a target', () {
      expect(canLink(plain("more", -40), plain("shoes", -120)), isFalse);
      expect(canLink(plain("back", 40), plain("back", 40)), isFalse);
      expect(canLink(plain("back", 40), plain("refund", -10, linkedTo: "x")), isFalse);
      expect(canLink(plain("back", 40), plain("shoes", -120), rowIsTarget: true), isFalse);
    });

    test('money comes back for an income too, or is given back for it', () {
      expect(canLink(plain("back", 40), plain("receipt", 15)), isTrue);
      expect(canLink(plain("given back", -40), plain("bonus", 15)), isTrue);
      expect(canLink(plain("fee", 2), plain("bonus", 15), type: TransactionLinkType.fee), isFalse);
    });

    test('refuses loans and credit or debt on either side, and a linked transfer', () {
      Transaction shoes = plain("shoes", -120);
      Transaction back = plain("back", 40);
      expect(canLink(plain("t", 40, category: "0"), shoes), isFalse);
      expect(canLink(plain("l", 40, loan: "loan"), shoes), isFalse);
      expect(canLink(back, plain("l", -40, loan: "loan")), isFalse);
      expect(canLink(back, plain("lent", -40, type: TransactionSpecialType.credit)), isFalse);
      expect(canLink(plain("owe", 40, type: TransactionSpecialType.debt), shoes), isFalse);
    });

    test('money comes back for either side of a transfer as income, and a fee is an expense', () {
      for (double side in [-500, 500]) {
        for (String? loan in [null, "loan"]) {
          Transaction leg = plain("t", side, category: "0", loan: loan);
          expect(canLink(plain("back", 3), leg), isTrue);
          expect(canLink(plain("back", -3), leg), isFalse);
          expect(canLink(plain("fee", -2), leg, type: TransactionLinkType.fee), isTrue);
          expect(canLink(plain("fee", 2), leg, type: TransactionLinkType.fee), isFalse);
        }
      }
    });

    test('refuses an item of the row\'s own composite', () {
      expect(
          canLink(plain("discount", 3, compositeFk: "r"), plain("milk", -6, compositeFk: "r")),
          isFalse);
      expect(
          canLink(plain("discount", 3, compositeFk: "r"), plain("milk", -6, compositeFk: "s")),
          isTrue);
    });
  });

  test('linking copies the purchase\'s category; a refused pair changes nothing', () async {
    FinanceDatabase db = await seeded('${folder.path}/link.sqlite');
    await insert(db, "shoes", "Running shoes", -120, DateTime(2026, 3, 28));
    await insert(db, "back", "Shoe shop", 40, DateTime(2026, 4, 3), category: "food");
    await insert(db, "bonus", "Bonus", 50, DateTime(2026, 4, 3), category: "food");
    expect(await linkTransaction(db, await row(db, "back"), await row(db, "shoes"),
        TransactionLinkType.refund), isTrue);
    Transaction back = await row(db, "back");
    expect([back.linkedTransactionFk, back.linkType, back.categoryFk],
        ["shoes", TransactionLinkType.refund, "clothing"]);
    expect(await linkTransaction(db, await row(db, "bonus"), await row(db, "back"),
        TransactionLinkType.refund), isFalse);
    expect((await row(db, "bonus")).linkedTransactionFk, isNull);
    await unlinkTransaction(db, back);
    expect([(await row(db, "back")).linkedTransactionFk, (await row(db, "back")).linkType],
        [null, null]);
    await db.close();
  });

  test('Add Refund fills in what is still open and links it', () async {
    FinanceDatabase db = await seeded('${folder.path}/refund.sqlite');
    await insert(db, "shoes", "Running shoes", -120, DateTime(2026, 3, 28));
    String? first = await addAsRefund(db, "shoes", amount: 40, date: DateTime(2026, 4, 3));
    Transaction refund = await row(db, first!);
    expect([refund.amount, refund.income, refund.categoryFk, refund.name, refund.linkType],
        [40, true, "clothing", "Running shoes", TransactionLinkType.refund]);
    String? second = await addAsRefund(db, "shoes", type: TransactionLinkType.cashback);
    expect((await row(db, second!)).amount, 80);
    expect(await amountBack(db, "shoes"), 120);
    expect((await refundDraft(db, await row(db, "shoes"))).amount, 0);
    await insert(db, "move", "To savings", -50, DateTime(2026, 3, 1), category: "0");
    expect(await addAsRefund(db, "move"), isNull, reason: "a transfer has no category to take over");
    String? cashback = await addAsRefund(db, "move", amount: 3, category: ("travel", null));
    expect((await row(db, cashback!)).categoryFk, "travel");
    expect((await refundDraft(db, await row(db, "move"))).categoryFk, "travel",
        reason: "the category of the newest one");
    expect(await addAsRefund(db, first), isNull, reason: "a refund is not a target");
    await db.close();
  });

  test('candidates: best matches first, an exact amount at the top, then newest first', () async {
    FinanceDatabase db = await seeded('${folder.path}/candidates.sqlite');
    await insert(db, "shoes", "Running shoes", -120, DateTime(2026, 3, 28));
    await insert(db, "socks", "Socks", -40, DateTime(2026, 3, 1));
    await insert(db, "jacket", "Jacket", -200, DateTime(2026, 1, 10));
    await insert(db, "market", "Market", -50, DateTime(2026, 3, 30), category: "food");
    await insert(db, "old", "Old coat", -500, DateTime(2025, 10, 1));
    await insert(db, "salary", "Salary", 3000, DateTime(2026, 3, 25), category: "travel");
    await insert(db, "move", "To savings", -40, DateTime(2026, 3, 20), category: "0");
    await insert(db, "lent", "Lent to Sam", -40, DateTime(2026, 3, 21), loan: "loan");
    await insert(db, "earlier", "Shoe shop", 10, DateTime(2026, 3, 30),
        linkedTo: "shoes", type: TransactionLinkType.refund);
    await insert(db, "back", "Shoe shop", 40, DateTime(2026, 4, 3));
    List<LinkCandidate> found = await linkCandidates(db, await row(db, "back"));
    expect(found.map((c) => c.transaction.transactionPk).toList(),
        ["socks", "shoes", "market", "salary", "move", "jacket"]);
    expect(found.map((c) => c.bestMatch).toList(), [true, true, false, false, false, false]);
    expect(found.first.sameAmount, isTrue);
    expect(found[1].amountBack, 10);
    expect(found[1].net?.amount, 110);
    List<LinkCandidate> searched =
        await linkCandidates(db, await row(db, "back"), search: "shoe");
    expect(searched.map((c) => c.transaction.transactionPk), ["shoes"]);
    expect((await linkCandidates(db, await row(db, "back"), days: 400))
        .map((c) => c.transaction.transactionPk), contains("old"));
    await db.close();
  });

  test('the best match compares what a purchase comes to with its refunds and fees', () async {
    FinanceDatabase db = await seeded('${folder.path}/net.sqlite');
    await insert(db, "shoes", "Running shoes", -120, DateTime(2026, 3, 28));
    await insert(db, "shoes-back", "", 40, DateTime(2026, 3, 29), linkedTo: "shoes", type: TransactionLinkType.refund);
    await insert(db, "coat", "Coat", -80, DateTime(2026, 3, 30));
    await insert(db, "coat-back", "", 80, DateTime(2026, 3, 30), linkedTo: "coat", type: TransactionLinkType.refund);
    await insert(db, "bag", "Bag", -78, DateTime(2026, 3, 20));
    await insert(db, "bag-fee", "", -2, DateTime(2026, 3, 20),
        category: "food", linkedTo: "bag", type: TransactionLinkType.fee);
    await insert(db, "back", "Shop", 80, DateTime(2026, 4, 3));
    List<LinkCandidate> found = await linkCandidates(db, await row(db, "back"));
    expect([for (LinkCandidate c in found) (c.transaction.transactionPk, c.rank, c.net?.amount)],
        [("shoes", 0, 80), ("bag", 0, 80), ("coat", 2, 0)]);

    // What the row itself gives back doesn't count against the purchase that it is linked to.
    await linkTransaction(db, await row(db, "back"), await row(db, "shoes"), TransactionLinkType.refund);
    LinkCandidate shoes = (await linkCandidates(db, await row(db, "back"))).first;
    expect((shoes.transaction.transactionPk, shoes.sameAmount, shoes.back?.amount), ("shoes", true, 40));
    await db.close();
  });

  test('a receipt that is refunded in part fits a refund of the rest', () async {
    FinanceDatabase db = await seeded('${folder.path}/net-whole.sqlite');
    CompositeItemDraft item(String name, double amount) => CompositeItemDraft(
        name: name, amount: amount, kind: CompositeItemKind.expense, categoryPk: "clothing");
    String mall = (await saveComposite(
        db,
        CompositeDraft(
            name: "Mall",
            walletPk: "card",
            date: DateTime(2026, 3, 20),
            items: [item("Jacket", -80), item("Hat", -25), item("Scarf", -15)])))!;
    Transaction jacket = (await itemsOf(db, mall)).first;
    await addAsRefund(db, jacket.transactionPk, amount: 80, date: DateTime(2026, 3, 22));
    await insert(db, "back", "Shop", 40, DateTime(2026, 4, 3));
    Transaction back = await row(db, "back");
    List<LinkCandidate> items = await linkCandidates(db, back);
    LinkCandidate whole = (await wholeCandidates(db, back, items, TransactionLinkType.refund))[mall]!;
    expect((whole.rank, whole.amountBack, whole.net?.amount), (0, 80, 40));
    expect([for (LinkCandidate c in items) c.rank], everyElement(2));
    await db.close();
  });

  test('money back for a transfer stays linked, and has its best matches on its day', () async {
    FinanceDatabase db = await seeded('${folder.path}/transfer.sqlite');
    await insert(db, "out", "To savings", -500, DateTime(2026, 3, 28), category: "0");
    await insert(db, "older", "To savings", -500, DateTime(2026, 3, 1), category: "0");
    await insert(db, "back", "Points", 3, DateTime(2026, 3, 28), category: "food");
    List<LinkCandidate> found = await linkCandidates(db, await row(db, "back"));
    expect([for (LinkCandidate c in found) (c.transaction.transactionPk, c.bestMatch)],
        [("out", true), ("older", false)]);
    expect(await suggestedLinkTarget(db, await row(db, "back")), isNull, reason: "nothing suggests a transfer");
    expect(await linkTransaction(db, await row(db, "back"), await row(db, "out"), TransactionLinkType.cashback), isTrue);
    expect((await row(db, "back")).categoryFk, "food", reason: "a transfer has no category to take over");
    expect(await repairLinks(db), isFalse);
    expect((await row(db, "back")).linkedTransactionFk, "out");
    await db.close();
  });

  test('repair clears a missing target, a chain, a same-sign pair and a half link', () async {
    FinanceDatabase db = await seeded('${folder.path}/repair.sqlite');
    DateTime day = DateTime(2026, 3, 28);
    await insert(db, "shoes", "Running shoes", -120, day);
    await insert(db, "back", "Refund", 40, day, linkedTo: "shoes", type: TransactionLinkType.refund);
    await insert(db, "lost", "Refund", 15, day, linkedTo: "gone", type: TransactionLinkType.refund);
    await insert(db, "c", "Purchase", -30, day);
    await insert(db, "b", "Refund", 30, day, linkedTo: "c", type: TransactionLinkType.refund);
    await insert(db, "a", "Undo", -5, day, linkedTo: "b", type: TransactionLinkType.refund);
    await insert(db, "same", "Bonus", 20, day, linkedTo: "shoes", type: TransactionLinkType.cashback,
        income: false);
    await insert(db, "half", "Refund", 5, day, linkedTo: "shoes");
    expect(await repairLinks(db), isTrue);
    Map<String, String?> links = {
      for (Transaction t in await db.select(db.transactions).get())
        t.transactionPk: t.linkedTransactionFk,
    };
    expect(links, {
      "shoes": null,
      "back": "shoes",
      "lost": null,
      "c": null,
      "b": null,
      "a": "b",
      "same": null,
      "half": null,
    });
    expect((await row(db, "lost")).linkType, isNull);
    expect(await repairLinks(db), isFalse);
    await db.close();
  });

  test('deleting a purchase keeps its refunds as plain rows, on every delete path', () async {
    FinanceDatabase db = await seeded('${folder.path}/delete.sqlite');
    await db.into(db.wallets).insert(WalletsCompanion.insert(
        walletPk: Value("old"), name: "old", order: 1, currency: Value("ron")));
    DateTime day = DateTime(2026, 3, 28);
    await insert(db, "shoes", "Running shoes", -120, day);
    await insert(db, "back", "Refund", 40, day, linkedTo: "shoes", type: TransactionLinkType.refund);
    await insert(db, "coat", "Coat", -90, day);
    await insert(db, "coat-back", "Refund", 90, day, linkedTo: "coat", type: TransactionLinkType.refund);
    await insert(db, "lunch", "Lunch", -30, day, category: "food");
    await insert(db, "split", "Share", 10, day, linkedTo: "lunch", type: TransactionLinkType.reimbursement);
    await insert(db, "ticket", "Ticket", -50, day, category: "travel");
    await insert(db, "ticket-back", "Refund", 50, day,
        linkedTo: "ticket", type: TransactionLinkType.refund);
    await (db.update(db.transactions)..where((t) => t.transactionPk.equals("ticket")))
        .write(TransactionsCompanion(walletFk: Value("old")));

    Future<(String?, TransactionLinkType?)> link(String pk) async =>
        ((await row(db, pk)).linkedTransactionFk, (await row(db, pk)).linkType);
    await db.deleteTransaction("shoes");
    expect(await link("back"), (null, null));
    expect((await row(db, "back")).amount, 40);
    // Deleting both in one go leaves nothing behind.
    await db.deleteTransactions(["coat", "coat-back"]);
    expect(await db.tryGetTransactionFromPk("coat-back"), isNull);
    // Deleting a category or an account with the purchase clears the link too.
    await db.deleteCategoryTransactions("food");
    expect(await link("split"), (null, null));
    await db.deleteWalletsTransactions("old");
    expect(await link("ticket-back"), (null, null));
    await db.close();
  });

  test('a bulk sign change skips linked rows and their purchases', () async {
    FinanceDatabase db = await seeded('${folder.path}/sign.sqlite');
    DateTime day = DateTime(2026, 3, 28);
    await insert(db, "shoes", "Running shoes", -120, day);
    await insert(db, "back", "Refund", 40, day, linkedTo: "shoes", type: TransactionLinkType.refund);
    await insert(db, "socks", "Socks", -10, day);
    expect(await db.linkTargetsAmong(["shoes", "back", "socks"]), {"shoes"});
    List<Transaction> all = [for (String pk in ["shoes", "back", "socks"]) await row(db, pk)];
    expect(await db.setTransactionsIncome(all, true), 1);
    expect((await row(db, "shoes")).amount, -120);
    expect((await row(db, "back")).amount, 40);
    expect((await row(db, "socks")).amount, 10);
    expect(await db.setTransactionsIncome(all, false), 0);
    await db.close();
  });

  test('refunds left in another category follow their purchases on request', () async {
    FinanceDatabase db = await seeded('${folder.path}/move.sqlite');
    DateTime day = DateTime(2026, 3, 28);
    await insert(db, "shoes", "Running shoes", -120, day);
    await insert(db, "back", "Refund", 40, day, linkedTo: "shoes", type: TransactionLinkType.refund);
    await insert(db, "cash", "Cashback", 2, day, linkedTo: "shoes", type: TransactionLinkType.cashback);
    await insert(db, "ticket", "Ticket", -50, day, category: "travel");
    await insert(db, "ticket-back", "Refund", 50, day,
        category: "travel", linkedTo: "ticket", type: TransactionLinkType.refund);
    expect(await linkedRowsOutOfStep(db, ["shoes", "ticket"]), isEmpty);
    await db.moveTransactionsToCategory(
        [await row(db, "shoes"), await row(db, "ticket"), await row(db, "cash")],
        "food", null, true);
    // The cashback moved with the selection already.
    List<Transaction> behind =
        await linkedRowsOutOfStep(db, ["shoes", "ticket"], except: {"cash"});
    expect(behind.map((t) => t.transactionPk), ["back", "ticket-back"]);
    await moveToTargetsCategory(db, behind);
    expect((await row(db, "back")).categoryFk, "food");
    expect((await row(db, "ticket-back")).categoryFk, "food");
    expect((await row(db, "back")).amount, 40);
    expect(await linkedRowsOutOfStep(db, ["shoes", "ticket"]), isEmpty);
    await db.close();
  });

  test('a side of a transfer that becomes an income or an expense keeps its fee and its money back', () async {
    FinanceDatabase db = await seeded('${folder.path}/leaves-transfer.sqlite');
    DateTime day = DateTime(2026, 3, 28);
    for ((String, double) side in [("out", -100), ("in", 100)]) {
      await insert(db, side.$1, "Savings", side.$2, day, category: "0");
      await insert(db, side.$1 + " fee", "Fee", -1, day, linkedTo: side.$1, type: TransactionLinkType.fee);
      await insert(db, side.$1 + " back", "Points", 2, day, linkedTo: side.$1, type: TransactionLinkType.cashback);
      await db.moveTransactionsToCategory([await row(db, side.$1)], "food", null, true);
    }
    expect({
      for (Transaction t in await db.select(db.transactions).get())
        if (t.categoryFk != "food") t.transactionPk: mainKeyOf(t)
    }, {"out fee": "out", "out back": "out", "in fee": "in", "in back": "in"});
    // The next sync has nothing to repair.
    expect(await repairLinks(db), isFalse);
    await db.close();
  });

  test('a new income in an expense category suggests its purchase, and stays quiet otherwise',
      () async {
    FinanceDatabase db = await seeded('${folder.path}/suggest.sqlite');
    for ((String, bool) c in [("salary", true), ("cashcaval-deposits", false)]) {
      await db.into(db.categories).insert(CategoriesCompanion.insert(
          categoryPk: Value(c.$1), name: c.$1, order: 9, income: Value(c.$2)));
    }
    DateTime day = DateTime(2026, 4, 3, 12);
    await insert(db, "shoes", "Running shoes", -120, DateTime(2026, 3, 28));
    await insert(db, "socks", "Socks", -10, DateTime(2026, 3, 30));
    await insert(db, "cups", "Cup deposit", -10, DateTime(2026, 4, 2), category: "cashcaval-deposits");
    await insert(db, "back", "", 40, day);
    expect((await suggestedLinkTarget(db, await row(db, "back")))?.transactionPk, "shoes");
    // Nothing in Food to give money back for.
    await insert(db, "food-back", "", 5, day, category: "food");
    expect(await suggestedLinkTarget(db, await row(db, "food-back")), isNull);
    // Income in an income category, deposit money coming back, and a row linked already.
    await insert(db, "pay", "Pay", 3000, day, category: "salary");
    await insert(db, "cup-back", "", 5, day, category: "cashcaval-deposits");
    await insert(db, "linked", "", 2, day, linkedTo: "socks", type: TransactionLinkType.cashback);
    for (String pk in ["pay", "cup-back", "linked"]) {
      expect(await suggestedLinkTarget(db, await row(db, pk)), isNull, reason: pk);
    }
    await db.close();
  });

  test('Export to Cashew names each linked row\'s purchase in its note', () async {
    FinanceDatabase db = await seeded('${folder.path}/cashcaval.sqlite');
    await insert(db, "shoes", "Running shoes", -120, DateTime(2026, 3, 28, 12));
    await insert(db, "back", "Shoe shop", 40, DateTime(2026, 4, 3, 9),
        linkedTo: "shoes", type: TransactionLinkType.refund);
    await insert(db, "ticket", "Train ticket", -240, DateTime(2026, 3, 5, 8), category: "travel");
    await insert(db, "employer", "Travel expenses", 240, DateTime(2026, 3, 20, 8),
        category: "travel", linkedTo: "ticket", type: TransactionLinkType.reimbursement);
    await (db.update(db.transactions)..where((t) => t.transactionPk.equals("employer")))
        .write(TransactionsCompanion(note: Value("March trip")));
    File snapshotFile = File('${folder.path}/snapshot.sqlite');
    await db.customStatement('VACUUM INTO ?', [snapshotFile.path]);
    await db.close();

    sqlite.Database snapshot = sqlite.sqlite3.open(snapshotFile.path);
    prepareCashewExport(snapshot, steps: [
      linksExportStep(
          line: (type, target, date) => "${type.name} for $target, ${date.month}/${date.day}"),
    ]);
    Map<String, String> notes = {
      for (sqlite.Row row in snapshot.select("SELECT transaction_pk, note FROM transactions"))
        row["transaction_pk"] as String: row["note"] as String,
    };
    expect(notes, {
      "shoes": "",
      "back": "refund for Running shoes, 3/28",
      "ticket": "",
      "employer": "March trip\nreimbursement for Train ticket, 3/5",
    });
    expect(
        await describeSchema(rawQuery(snapshot)),
        await describeSchema(rawQuery(
            cashewSchema('cashew_schema_v49.sql', 49, frozenTimestamp: '1767225600'))));
    snapshot.dispose();
  });
}
