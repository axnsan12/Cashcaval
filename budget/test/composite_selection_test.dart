import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeSelection.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;
  final DateTime march3 = DateTime(2026, 3, 3, 18, 20);

  CompositeItemDraft item(String name, double amount, String category) =>
      CompositeItemDraft(
        name: name,
        amount: amount,
        kind: amount > 0 ? CompositeItemKind.income : CompositeItemKind.expense,
        categoryPk: category,
      );

  // A supermarket receipt of 30 that keeps its total: bread, soap and an unnamed rest.
  Future<String> market() async => (await saveComposite(
      db,
      CompositeDraft(
        name: "Market",
        walletPk: "card",
        date: march3,
        total: -30,
        items: [
          item("Bread", -4, "food"),
          item("Soap", -5, "home"),
          item("", -21, "food"),
        ],
      )))!;

  // A dinner of 180: my share and 135 moved to the pending account.
  Future<String> bistro() async => (await saveComposite(
      db,
      CompositeDraft(
        name: "Bistro",
        walletPk: "card",
        date: march3,
        items: [
          item("My share", -45, "food"),
          CompositeItemDraft(
            name: "Friends' share",
            amount: -135,
            kind: CompositeItemKind.transfer,
            transferWalletPk: "pending",
          ),
        ],
      )))!;

  // The rows with these names. A transfer item and its leg share a name; the item is the one
  // returned.
  Future<List<Transaction>> rows(List<String> names) async => [
        for (String name in names)
          (await (db.select(db.transactions)..where((t) => t.name.equals(name)))
                  .get())
              .reduce((a, b) => a.compositeFk != null ? a : b)
      ];

  Future<Transaction> legOf(String itemName) async {
    Transaction item = (await rows([itemName])).single;
    return (await db.tryGetTransactionFromPk(item.pairedTransactionFk!))!;
  }

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  setUp(() async {
    await loadTestSettings({"selectedWalletPk": "card"});
    db = FinanceDatabase(NativeDatabase.memory());
    global.database = db;
    for (String w in ["card", "pending", "cash"]) {
      await db.into(db.wallets).insert(WalletsCompanion.insert(
          walletPk: Value(w), name: w, order: 0, currency: Value("ron")));
    }
    int order = 0;
    for (String c in ["0", "food", "home"]) {
      await db.into(db.categories).insert(CategoriesCompanion.insert(
          categoryPk: Value(c), name: c, order: order++));
    }
    await db.into(db.transactions).insert(TransactionsCompanion.insert(
          transactionPk: Value("coffee"),
          name: "Coffee",
          amount: -3,
          note: "",
          categoryFk: "food",
          walletFk: Value("card"),
          dateCreated: Value(march3),
        ));
  });
  tearDown(() => db.close());

  test('a selection sorts rows into plain rows, items and legs', () async {
    await market();
    await bistro();
    Transaction leg = await legOf("Friends' share");
    CompositeSelection selection = await readSelection(
        db, [...await rows(["Coffee", "Bread", "Soap"]), leg]);
    expect(selection.plain.map((t) => t.name), ["Coffee"]);
    expect(selection.itemsByComposite.values.single.map((t) => t.name),
        ["Bread", "Soap"]);
    expect(selection.legs.keys, [leg.transactionPk]);
    expect(selection.composites.length, 2);
    expect(selection.partialComposites.length, 1);
    expect(selection.loneLegs.single.transactionPk, leg.transactionPk);
    expect(selection.isTransferPart(leg), isTrue);
    expect(selection.isTransferPart((await rows(["Bread"])).single), isFalse);
  });

  test('a date change on one item moves its whole composite and the legs', () async {
    await bistro();
    CompositeSelection selection = await readSelection(db, await rows(["My share"]));
    List<Transaction> affected = await rowsForSharedChange(db, selection);
    expect(affected.length, 2);
    await db.updateDateTimeCreatedOfTransactions(affected, DateTime(2026, 3, 9, 12));
    await repairComposites(db);
    for (Transaction t in await rows(["My share", "Friends' share"])) {
      expect(t.dateCreated.day, 9);
    }
    expect((await legOf("Friends' share")).dateCreated.day, 9);
  });

  test('a selected leg brings its composite to a date change', () async {
    await bistro();
    CompositeSelection selection = await readSelection(db, [await legOf("Friends' share")]);
    List<Transaction> affected = await rowsForSharedChange(db, selection);
    expect(affected.map((t) => t.name).toSet(), {"My share", "Friends' share"});
  });

  test('an account change refuses to send a transfer item to its own account', () async {
    await bistro();
    CompositeSelection selection = await readSelection(db, await rows(["My share"]));
    var (moved, refusal) = await rowsForAccountChange(db, selection, "pending");
    expect(refusal, "transfer-item-own-account");
    expect(moved, isEmpty);
    (moved, refusal) = await rowsForAccountChange(db, selection, "cash");
    expect(refusal, isNull);
    expect(moved.length, 2);
    // A leg may move anywhere but to its composite's account.
    CompositeSelection legOnly =
        await readSelection(db, [await legOf("Friends' share")]);
    expect((await rowsForAccountChange(db, legOnly, "card")).$2,
        "transfer-item-own-account");
    expect((await rowsForAccountChange(db, legOnly, "cash")).$1.length, 1);
  });

  test('an amount change on an item lets the rest keep the total', () async {
    String pk = await market();
    await changeAmountOfSelection(db, await readSelection(db, await rows(["Bread"])), 6);
    List<Transaction> items = await itemsOf(db, pk);
    expect(items.firstWhere((t) => t.name == "Bread").amount, -6);
    expect(items.firstWhere((t) => t.name == "").amount, -19);
    CompositeTransaction header = await (db.select(db.compositeTransactions)).getSingle();
    expect(header.total, -30);
  });

  test('an amount change on the rest changes the total', () async {
    String pk = await market();
    Transaction rest = (await itemsOf(db, pk)).firstWhere((t) => t.name == "");
    await changeAmountOfSelection(db, await readSelection(db, [rest]), 25);
    CompositeTransaction header = await (db.select(db.compositeTransactions)).getSingle();
    expect(header.total, -34);
  });

  test('an amount change on a transfer item or its leg moves both', () async {
    await bistro();
    await changeAmountOfSelection(
        db, await readSelection(db, await rows(["Friends' share"])), 120);
    expect((await rows(["Friends' share"])).single.amount, -120);
    expect((await legOf("Friends' share")).amount, 120);
    await changeAmountOfSelection(
        db, await readSelection(db, [await legOf("Friends' share")]), 100);
    expect((await rows(["Friends' share"])).single.amount, -100);
    expect((await legOf("Friends' share")).amount, 100);
  });

  test('duplicate copies a whole composite with a new leg', () async {
    await bistro();
    var (:List<String> rest, copies: _) = await duplicateCompositesOfSelection(
        db, await readSelection(db, await rows(["My share", "Friends' share"])));
    expect(rest, isEmpty);
    expect(await db.select(db.compositeTransactions).get(), hasLength(2));
    List<Transaction> shares = await (db.select(db.transactions)
          ..where((t) => t.name.equals("Friends' share") & t.compositeFk.isNotNull()))
        .get();
    expect(shares, hasLength(2));
    expect(shares.map((t) => t.pairedTransactionFk).toSet(), hasLength(2));
    for (Transaction share in shares) {
      Transaction leg = (await db.tryGetTransactionFromPk(share.pairedTransactionFk!))!;
      expect(leg.walletFk, "pending");
      expect(leg.amount, 135);
    }
  });

  test('duplicate copies two items into a new composite and one item as a plain row', () async {
    String pk = await market();
    await duplicateCompositesOfSelection(
        db, await readSelection(db, await rows(["Bread", "Soap"])));
    List<CompositeTransaction> headers = await db.select(db.compositeTransactions).get();
    expect(headers, hasLength(2));
    CompositeTransaction copy = headers.firstWhere((h) => h.compositePk != pk);
    expect(copy.name, "Market");
    expect(copy.total, isNull);
    expect((await itemsOf(db, copy.compositePk)).map((t) => t.name).toSet(),
        {"Bread", "Soap"});

    Transaction rest = (await itemsOf(db, pk)).firstWhere((t) => t.name == "");
    await duplicateCompositesOfSelection(db, await readSelection(db, [rest]));
    List<Transaction> plain = await (db.select(db.transactions)
          ..where((t) => t.name.equals("Market") & t.compositeFk.isNull()))
        .get();
    expect(plain, hasLength(1));
    expect(plain.single.amount, -21);
  });

  test('a partial delete says that the total stays and moves the amount to the rest', () async {
    String pk = await market();
    CompositeSelection selection = await readSelection(db, await rows(["Soap"]));
    PartialDelete line = (await partialDeletesOf(db, selection)).single;
    expect([line.count, line.amount, line.keptTotal, line.loweredTotal], [1, -5, -30, -25]);
    await deleteSelection(db, selection);
    List<Transaction> items = await itemsOf(db, pk);
    expect(items.map((t) => t.name).toSet(), {"Bread", ""});
    expect(items.firstWhere((t) => t.name == "").amount, -26);
  });

  test('deleting a leg deletes its item, and one item left dissolves the composite', () async {
    await bistro();
    Transaction leg = await legOf("Friends' share");
    await deleteSelection(db, await readSelection(db, [leg]));
    expect(await db.tryGetTransactionFromPk(leg.transactionPk), isNull);
    expect(await rows(["My share"]), hasLength(1));
    Transaction last = (await rows(["My share"])).single;
    expect(last.compositeFk, isNull);
    expect(await db.select(db.compositeTransactions).get(), isEmpty);
  });

  test('deleting a category\'s items leaves the rest of each receipt with a new total', () async {
    String pk = await market();
    await deleteItems(db, await itemPksInCategory(db, "food"),
        lowerTotal: true, alsoNotItemized: true);
    expect(await itemsOf(db, pk), isEmpty);
    // The soap alone remains, as a plain transaction named after the receipt's item.
    Transaction soap = (await rows(["Soap"])).single;
    expect(soap.compositeFk, isNull);
    expect(await db.select(db.compositeTransactions).get(), isEmpty);
  });

  test('a category counts the items of receipts in it', () async {
    await market();
    expect(await itemCountInCategory(db, "food"), 2);
    expect(await itemCountInCategory(db, "home"), 1);
  });
}
