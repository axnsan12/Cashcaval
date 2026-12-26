import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/transactionLinks.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

// Links to a whole itemized transaction and to its items, and what happens to links when a transaction is
// split into items, merged again, or left with one item. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;
  final DateTime bought = DateTime(2026, 3, 3, 10);

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  setUp(() async {
    await loadTestSettings({"selectedWalletPk": "card"});
    db = FinanceDatabase(NativeDatabase.memory());
    global.database = db;
    int order = 0;
    for (String w in ["card", "savings"]) {
      await db.into(db.wallets).insert(
          WalletsCompanion.insert(walletPk: Value(w), name: w, order: order++, currency: Value("usd")));
    }
    for (String c in ["0", "groceries", "games", "fees"]) {
      await db.into(db.categories).insert(
          CategoriesCompanion.insert(categoryPk: Value(c), name: c, order: order++));
    }
  });
  tearDown(() => db.close());

  Future<Transaction> row(String pk) async => (await db.tryGetTransactionFromPk(pk))!;

  Future<void> add(String pk, double amount, String category,
      {DateTime? date, String wallet = "card", String? to, TransactionLinkType? type}) async {
    Transaction? main = await mainTransaction(db, to);
    await db.into(db.transactions).insert(
        withLink(
            Transaction(
              transactionPk: pk,
              name: pk,
              amount: amount,
              note: "",
              categoryFk: category,
              walletFk: wallet,
              dateCreated: date ?? bought,
              income: amount > 0,
              paid: true,
              skipPaid: false,
            ),
            main,
            type));
  }

  // A purchase of 165 with a card fee, a cashback and a refund of a later day.
  Future<void> purchase() async {
    await add("mart", -165, "groceries");
    await add("fee", -1.2, "fees", to: "mart", type: TransactionLinkType.fee);
    await add("cash", 1.65, "groceries", to: "mart", type: TransactionLinkType.cashback);
    await add("late", 30, "groceries",
        date: DateTime(2026, 4, 2), to: "mart", type: TransactionLinkType.refund);
  }

  CompositeItemDraft item(String name, double amount, String category) => CompositeItemDraft(
      name: name,
      amount: amount,
      kind: amount > 0 ? CompositeItemKind.income : CompositeItemKind.expense,
      categoryPk: category);

  // Splits a transaction into the given items. The first new one takes over its row.
  Future<String?> split(String pk, List<CompositeItemDraft> items) async =>
      saveComposite(db, draftFromTransaction(await row(pk))..items = items);

  Future<Map<String, String?>> mains() async => {
        for (Transaction t in await db.select(db.transactions).get())
          if (isLinked(t) || t.linkType != null) t.transactionPk: mainKeyOf(t)
      };

  Future<double> spent(String category, DateTime month) async {
    List<TransactionWallet> wallets = await db.select(db.wallets).get();
    List<CategoryWithTotal> totals = await db
        .watchTotalSpentInEachCategoryInTimeRangeFromCategories(
          allWallets: AllWallets(
              list: wallets, indexedByPk: {for (var w in wallets) w.walletPk: w}),
          start: month,
          end: DateTime(month.year, month.month + 1, 0),
          categoryFks: null,
          categoryFksExclude: null,
          budgetTransactionFilters: null,
          memberTransactionFilters: null,
          isIncome: false,
        )
        .first;
    return totals
        .where((t) => t.category.categoryPk == category)
        .fold<double>(0, (sum, t) => sum + t.total);
  }

  group('splitting a purchase that has linked transactions', () {
    test('links them to the whole one, and merging links them to the purchase again', () async {
      await purchase();
      expect(await mains(), {"fee": "mart", "cash": "mart", "late": "mart"});

      String pk = (await split("mart", [item("Food", -120, "groceries"), item("Game", -45, "games")]))!;
      String whole = wholeCompositeKey(pk);
      expect(await mains(), {"fee": whole, "cash": whole, "late": whole});
      expect(await amountBack(db, whole), closeTo(31.65, 0.001));
      expect(await amountBack(db, "mart"), 0, reason: "nothing came back for the item in the purchase's row");
      expect(await repairLinks(db), isFalse);
      for (String linked in ["fee", "cash", "late"]) {
        expect((await row(linked)).compositeFk, isNull, reason: "$linked is no item");
      }

      String survivor = (await mergeComposite(db, pk, "groceries"))!;
      expect(await mains(), {"fee": survivor, "cash": survivor, "late": survivor});
      expect((await row(survivor)).amount, -165);
      expect(await amountBack(db, survivor), closeTo(31.65, 0.001));
      expect(await repairLinks(db), isFalse);
    });

    test('counts the same in total before and after, on the day of the purchase', () async {
      await purchase();
      DateTime march = DateTime(2026, 3), april = DateTime(2026, 4);
      expect(await spent("groceries", march), closeTo(-165 + 31.65, 0.001));
      expect(await spent("fees", march), closeTo(-1.2, 0.001));
      expect(await spent("groceries", april), 0);

      await split("mart", [item("Food", -120, "groceries"), item("Game", -45, "games")]);
      expect(await spent("groceries", march), closeTo(-120 + 31.65, 0.001));
      expect(await spent("games", march), closeTo(-45, 0.001));
      expect(await spent("fees", march), closeTo(-1.2, 0.001), reason: "a fee is spending of its own");
      expect(await spent("groceries", april), 0);
    });

    test('keeps them when deletions leave one item', () async {
      await purchase();
      String pk = (await split("mart",
          [item("Food", -100, "groceries"), item("Game", -45, "games"), item("Card", -20, "games")]))!;
      List<Transaction> items = await itemsOf(db, pk);
      await deleteItems(db, [items[1].transactionPk], lowerTotal: true);
      expect(await mains(), {for (String t in ["fee", "cash", "late"]) t: wholeCompositeKey(pk)});
      await deleteItems(db, [items[2].transactionPk], lowerTotal: true);
      String last = items.first.transactionPk;
      expect((await row(last)).compositeFk, isNull);
      expect(await mains(), {for (String t in ["fee", "cash", "late"]) t: last});
      expect(await db.select(db.compositeTransactions).get(), isEmpty);
      expect(await repairLinks(db), isFalse);
    });

    test('keeps the fee and lets go of money back when only a transfer is left', () async {
      await purchase();
      String pk = (await split("mart", [
        item("Food", -65, "groceries"),
        CompositeItemDraft(
            amount: -100, kind: CompositeItemKind.transfer, transferWalletPk: "savings"),
      ]))!;
      Transaction food = (await itemsOf(db, pk)).firstWhere((t) => t.categoryFk != "0");
      await deleteItems(db, [food.transactionPk], lowerTotal: true);
      Transaction side = (await db.select(db.transactions).get())
          .singleWhere((t) => t.categoryFk == "0" && !t.income);
      expect(await mains(), {"fee": side.transactionPk});
      expect((await row("late")).amount, 30, reason: "the refund stays as plain income");
      expect(await repairLinks(db), isFalse);
    });
  });

  group('splitting a linked transaction', () {
    test('keeps every item linked, and merging gives the link back', () async {
      await purchase();
      String pk =
          (await split("late", [item("Delivery", 10, "groceries"), item("Voucher", 20, "games")]))!;
      List<Transaction> items = await itemsOf(db, pk);
      expect([for (Transaction t in items) (mainKeyOf(t), t.linkType)],
          List.filled(2, ("mart", TransactionLinkType.refund)));
      expect(await amountBack(db, "mart"), closeTo(31.65, 0.001));
      expect(isLinked((await mainTransaction(db, wholeCompositeKey(pk)))!), isTrue);

      String survivor = (await mergeComposite(db, pk, "groceries"))!;
      expect(mainKeyOf(await row(survivor)), "mart");
      expect(await amountBack(db, "mart"), closeTo(31.65, 0.001));
    });

    test('keeps a fee a fee, also when its main transaction is split too', () async {
      await purchase();
      String bill = (await split("mart", [item("Food", -120, "groceries"), item("Game", -45, "games")]))!;
      String fee = (await split("fee", [item("Charge", -1, "fees"), item("Tax", -0.2, "fees")]))!;
      expect([for (Transaction t in await itemsOf(db, fee)) (mainKeyOf(t), t.linkType)],
          List.filled(2, (wholeCompositeKey(bill), TransactionLinkType.fee)));
      expect(await repairLinks(db), isFalse);
      await mergeComposite(db, bill, "groceries");
      await mergeComposite(db, fee, "fees");
      expect((await mains()).values.toSet(), hasLength(1));
      expect((await mains()).keys, hasLength(3));
    });
  });

  test('every kind of link names a whole bill or an item, and both add up', () async {
    String pk = (await saveComposite(
        db,
        CompositeDraft(name: "Mart", walletPk: "card", date: bought, items: [
          item("Food", -120, "groceries"),
          item("Game", -45, "games"),
        ])))!;
    String whole = wholeCompositeKey(pk);
    String game = (await itemsOf(db, pk)).last.transactionPk;
    for (String to in [whole, game]) {
      for (TransactionLinkType type in TransactionLinkType.values) {
        bool fee = type == TransactionLinkType.fee;
        await add("${type.name} $to", fee ? -1 : 2, fee ? "fees" : "groceries");
        expect(await linkTransaction(db, await row("${type.name} $to"), (await mainTransaction(db, to))!, type),
            isTrue, reason: "${type.name} of $to");
      }
    }
    expect(await repairLinks(db), isFalse);
    expect(await amountBack(db, game), 6);
    expect(await amountBack(db, whole), 12);
    expect(await linkedRowsOf(db, whole), hasLength(8));
    expect(await linkedRowsOf(db, whole, ofItems: false), hasLength(4));
    expect(await linkedRowsOf(db, game), hasLength(4));
    AllLinks links = await loadAllLinks(db);
    expect((links.backByTarget[whole]!.amount, links.backByTarget[game]!.amount), (12, 6));
    expect(links.targets[whole]?.name, "Mart");
    expect((await row("fee $whole")).categoryFk, "fees", reason: "a fee keeps its category");
    expect((await row("refund $game")).categoryFk, "games", reason: "money back takes the item's");

    // Deleting an item clears its links, and deleting the bill the others.
    await deleteItems(db, [game], lowerTotal: true);
    expect((await mains()).values.toSet(), {(await itemsOrRow(db, "Food"))});
    await db.deleteTransaction(await itemsOrRow(db, "Food"));
    expect(await mains(), isEmpty);
    expect(await db.select(db.transactions).get(), hasLength(8), reason: "the linked ones stay");
  });

  test('deleting a whole bill leaves what was linked to it without a link', () async {
    await purchase();
    String pk = (await split("mart", [item("Food", -120, "groceries"), item("Game", -45, "games")]))!;
    await deleteComposite(db, pk);
    expect(await mains(), isEmpty);
    expect((await db.select(db.transactions).get()).map((t) => t.transactionPk).toSet(),
        {"fee", "cash", "late"});
  });

  test('a row never links to its own bill, and a repair clears what the rules refuse', () async {
    await purchase();
    String pk = (await split("mart", [item("Food", -120, "groceries"), item("Discount", 5, "groceries")]))!;
    Transaction whole = (await mainTransaction(db, wholeCompositeKey(pk)))!;
    Transaction discount = (await itemsOf(db, pk)).last;
    expect(canLink(discount, whole), isFalse);
    // An income can't be a fee, and a missing bill can't have one.
    await db.customStatement("UPDATE transactions SET link_type = 3 WHERE transaction_pk = 'cash'");
    await db.customStatement("UPDATE transactions SET linked_composite_fk = 'gone' WHERE transaction_pk = 'late'");
    expect(await repairLinks(db), isTrue);
    expect(await mains(), {"fee": wholeCompositeKey(pk)});
    expect(await repairLinks(db), isFalse);
  });

  test('a repeating purchase stays one when it is split and merged', () async {
    await add("rent", -165, "groceries");
    CompositeSchedule monthly = CompositeSchedule(
      type: TransactionSpecialType.repetitive,
      reoccurrence: BudgetReoccurence.monthly,
      periodLength: 1,
      repeatDay: 3,
      createdAnotherFutureTransaction: false,
    );
    await db.createOrUpdateTransaction(monthly.on((await row("rent")).copyWith(paid: false)));
    expect(canSplit(await row("rent")), isTrue);
    String pk = (await split("rent", [
      item("Food", -65, "groceries"),
      CompositeItemDraft(amount: -100, kind: CompositeItemKind.transfer, transferWalletPk: "savings"),
    ]))!;
    List<Transaction> rows = await db.select(db.transactions).get();
    expect(rows, hasLength(3));
    for (Transaction t in rows) {
      expect((t.type, t.reoccurrence, t.periodLength, t.repeatDay, t.paid, t.createdAnotherFutureTransaction),
          (TransactionSpecialType.repetitive, BudgetReoccurence.monthly, 1, 3, false, false),
          reason: t.transactionPk);
    }
    expect(await repairComposites(db), isFalse);
    String survivor = (await mergeComposite(db, pk, "groceries"))!;
    expect((await row(survivor)).type, TransactionSpecialType.repetitive);
  });
}

// The key of the row named `name`.
Future<String> itemsOrRow(FinanceDatabase db, String name) async =>
    (await (db.select(db.transactions)..where((t) => t.name.equals(name))).getSingle()).transactionPk;
