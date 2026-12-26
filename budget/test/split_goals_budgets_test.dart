import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/receiptScan.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

// What a transaction counts toward besides its category stays the same when it is split: its goal, the
// manual budget it was added to and the budgets that leave it out.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;

  CompositeItemDraft item(String name, double amount) => CompositeItemDraft(
        name: name,
        amount: amount,
        kind: amount > 0 ? CompositeItemKind.income : CompositeItemKind.expense,
        categoryPk: "food",
      );

  // A hotel of −100.00 for the goal "trip", in the manual budget "holiday" and left out of "home".
  Future<Transaction> hotel({String pk = "hotel", double amount = -100}) async {
    await db.into(db.transactions).insert(TransactionsCompanion.insert(
          transactionPk: Value(pk),
          name: "Hotel",
          amount: amount,
          note: "",
          categoryFk: "travel",
          walletFk: const Value("card"),
          dateCreated: Value(DateTime(2026, 6, 1, 12)),
          income: Value(amount > 0),
          paid: const Value(true),
          objectiveFk: const Value("trip"),
          sharedReferenceBudgetPk: const Value("holiday"),
          budgetFksExclude: const Value(["home"]),
        ));
    return db.getTransactionFromPk(pk);
  }

  List<Object?> place(Transaction t) =>
      [t.objectiveFk, t.sharedReferenceBudgetPk, t.budgetFksExclude];
  const List<Object?> hotelPlace = [
    "trip",
    "holiday",
    ["home"]
  ];

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    // Deleting a transaction keeps a copy in the app's shared preferences.
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  setUp(() async {
    await loadTestSettings({"selectedWalletPk": "card", "exchangeRatesByDate": false});
    db = FinanceDatabase(NativeDatabase.memory());
    global.database = db;
    for (String wallet in ["card", "pending"]) {
      await db.into(db.wallets).insert(WalletsCompanion.insert(
          walletPk: Value(wallet), name: wallet, order: 0, currency: const Value("ron")));
    }
    for (String category in ["0", "travel", "food"]) {
      await db.into(db.categories).insert(
          CategoriesCompanion.insert(categoryPk: Value(category), name: category, order: 0));
    }
  });
  tearDown(() => db.close());

  test('the part that is not itemized keeps them', () async {
    CompositeDraft draft = draftFromTransaction(await hotel());
    draft.items.add(item("Breakfast", -30));
    String pk = (await saveComposite(db, draft))!;
    List<Transaction> items = await itemsOf(db, pk);
    Transaction rest = items.firstWhere((t) => t.transactionPk == "hotel");
    expect([rest.amount, place(rest)], [-70, hotelPlace]);
  });

  test('a new item starts with them, and the user can take them off', () async {
    CompositeDraft draft = draftFromTransaction(await hotel());
    draft.items.add(item("Room", -60)..takeGoalAndBudgets(goalAndBudgetsOfNewItem(draft)));
    draft.items.add(item("Breakfast", -40));
    String pk = (await saveComposite(db, draft))!;
    List<Transaction> items = await itemsOf(db, pk);
    expect(place(items.first), hotelPlace);
    expect(place(items.last), [null, null, null]);
  });

  test('a new item of a saved receipt gets what every item has', () async {
    CompositeDraft draft = draftFromTransaction(await hotel());
    draft.items.add(item("Breakfast", -30)..takeGoalAndBudgets(goalAndBudgetsOfNewItem(draft)));
    String pk = (await saveComposite(db, draft))!;
    CompositeDraft saved = (await loadCompositeDraft(db, pk))!;
    CompositeItemDraft parking = item("Parking", -10)
      ..takeGoalAndBudgets(goalAndBudgetsOfNewItem(saved));
    expect([parking.objectiveFk, parking.manualBudgetFk, parking.budgetFksExclude], hotelPlace);

    saved.items.first
      ..objectiveFk = null
      ..budgetFksExclude = ["home", "food"];
    GoalAndBudgets shared = goalAndBudgetsOfNewItem(saved);
    expect([shared.objectiveFk, shared.manualBudgetFk, shared.budgetFksExclude],
        [null, "holiday", ["home"]]);
  });

  test('an edit of a receipt leaves the manual budget of its items', () async {
    CompositeDraft draft = draftFromTransaction(await hotel());
    draft.items.add(item("Breakfast", -30));
    String pk = (await saveComposite(db, draft))!;
    await saveComposite(db, (await loadCompositeDraft(db, pk))!..name = "Seaside hotel");
    List<Transaction> items = await itemsOf(db, pk);
    expect(items.firstWhere((t) => t.transactionPk == "hotel").sharedReferenceBudgetPk, "holiday");
  });

  test('the rest goes when nothing is left in it, with a goal that every item has', () async {
    CompositeDraft draft = draftFromTransaction(await hotel());
    draft.items.add(item("Room", -60)..takeGoalAndBudgets(goalAndBudgetsOfNewItem(draft)));
    draft.items.add(item("Breakfast", -10)..takeGoalAndBudgets(goalAndBudgetsOfNewItem(draft)));
    String pk = (await saveComposite(db, draft))!;
    CompositeDraft saved = (await loadCompositeDraft(db, pk))!;
    int breakfast = saved.items.indexWhere((item) => item.name == "Breakfast");
    saved.items[breakfast].amount = -40;
    applyKeepTotal(saved, breakfast);
    await saveComposite(db, saved);
    expect([for (Transaction t in await itemsOf(db, pk)) (t.name, t.amount)],
        [("Room", -60.0), ("Breakfast", -40.0)]);
  });

  test('a deleted item leaves its amount to a rest that has what every item had', () async {
    CompositeDraft draft = draftFromTransaction(await hotel());
    for ((String, double) line in [("Room", -60), ("Breakfast", -40)]) {
      draft.items.add(item(line.$1, line.$2)..takeGoalAndBudgets(goalAndBudgetsOfNewItem(draft)));
    }
    String pk = (await saveComposite(db, draft))!;
    CompositeDraft saved = (await loadCompositeDraft(db, pk))!;
    takeItemsOff(saved, {saved.items.last.transactionPk!});
    await saveComposite(db, saved);
    List<Transaction> items = await itemsOf(db, pk);
    expect([for (Transaction t in items) t.amount], [-60, -40]);
    expect(items.map(place), everyElement(hotelPlace));
  });

  test('the items of a receipt scan have them', () async {
    CompositeDraft draft = draftFromTransaction(await hotel());
    applyReceiptToDraft(draft, [item("Room", -60), item("Breakfast", -30)],
        result: const ReceiptScanResult(lines: []));
    String pk = (await saveComposite(db, draft))!;
    List<Transaction> items = await itemsOf(db, pk);
    expect([for (Transaction t in items) t.amount], [-60, -30, -10]);
    expect(items.map(place), everyElement(hotelPlace));
  });

  test('a refund that is split over a purchase keeps them', () async {
    await db.into(db.transactions).insert(TransactionsCompanion.insert(
          transactionPk: const Value("purchase"),
          name: "Tent",
          amount: -50,
          note: "",
          categoryFk: "travel",
          walletFk: const Value("card"),
          paid: const Value(true),
          budgetFksExclude: const Value(["food"]),
        ));
    CompositeDraft draft = await refundItemsDraft(
        db, [await db.getTransactionFromPk("purchase")],
        refund: await hotel(pk: "refund", amount: 60));
    String pk = (await saveComposite(db, draft))!;
    List<Transaction> items = await itemsOf(db, pk);
    expect([for (Transaction t in items) t.amount], [50, 10]);
    expect(place(items.first), ["trip", "holiday", ["food", "home"]]);
    expect(place(items.last), hotelPlace);
  });

  test('a transfer item has none', () async {
    CompositeDraft draft = draftFromTransaction(await hotel());
    draft.items.add(CompositeItemDraft(
      amount: -50,
      kind: CompositeItemKind.transfer,
      transferWalletPk: "pending",
    ));
    GoalAndBudgets shared = goalAndBudgetsOfNewItem(draft);
    expect(shared.objectiveFk, "trip");
    String pk = (await saveComposite(db, draft))!;
    List<Transaction> items = await itemsOf(db, pk);
    expect(place(items.first), [null, null, null]);
    expect(place(items.last), hotelPlace);
  });
}
