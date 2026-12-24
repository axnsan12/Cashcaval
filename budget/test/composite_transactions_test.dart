import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/exchangeRateHistory.dart';
import 'package:budget/struct/labels.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:budget/struct/datedRates.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

// The plan's worked examples. All accounts in RON unless a test says otherwise; card is primary.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;
  final DateTime march3 = DateTime(2026, 3, 3, 18, 20);

  CompositeItemDraft item(String name, double amount, String category,
          {double? quantity, double? unitPrice}) =>
      CompositeItemDraft(
        name: name,
        amount: amount,
        kind: amount > 0 ? CompositeItemKind.income : CompositeItemKind.expense,
        categoryPk: category,
        quantity: quantity,
        unitPrice: unitPrice,
      );

  CompositeItemDraft transfer(String name, double amount, String walletPk) =>
      CompositeItemDraft(
        name: name,
        amount: amount,
        kind: CompositeItemKind.transfer,
        transferWalletPk: walletPk,
      );

  CompositeDraft supermarket() => CompositeDraft(
        name: "Supermarket",
        walletPk: "card",
        date: march3,
        total: -84.20,
        items: [
          item("Milk", -6.40, "groceries", quantity: 2, unitPrice: 3.20),
          item("Bread", -4.20, "groceries"),
          item("Cheese", -12.90, "groceries"),
          item("Dish soap", -6.90, "household"),
          item("Paper towels", -11.40, "household", quantity: 2, unitPrice: 5.70),
          item("Shampoo", -13.80, "personal"),
          item("", -28.60, "groceries"),
        ],
      );

  CompositeDraft bistro({double friends = -135}) => CompositeDraft(
        name: "Bistro",
        walletPk: "card",
        date: DateTime(2026, 3, 5, 21),
        items: [
          item("My share", -45, "restaurants"),
          transfer("Friends' share", friends, "pending"),
        ],
      );

  Future<double> balance(String walletPk) async {
    List<Transaction> rows = await (db.select(db.transactions)
          ..where((t) => t.walletFk.equals(walletPk)))
        .get();
    return sumOf(rows.map((t) => t.amount));
  }

  Future<Map<String, double>> categoryTotals() async {
    List<CategoryWithTotal> totals = await db
        .watchTotalSpentInEachCategoryInTimeRangeFromCategories(
          allWallets: await allWalletsOf(db),
          start: DateTime(2026, 3, 1),
          end: DateTime(2026, 3, 31),
          categoryFks: null,
          categoryFksExclude: null,
          budgetTransactionFilters: null,
          memberTransactionFilters: null,
        )
        .first;
    return {
      for (CategoryWithTotal c in totals)
        if (c.total != 0) c.category.categoryPk: c.total.abs()
    };
  }

  Future<double> budgetSpent(List<String> categories) async => (await db
          .watchTotalOfBudget(
            allWallets: await allWalletsOf(db),
            start: DateTime(2026, 3, 1),
            end: DateTime(2026, 3, 31),
            categoryFks: categories,
            categoryFksExclude: null,
            budgetTransactionFilters: null,
            memberTransactionFilters: null,
          )
          .first)!
      .abs();

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  setUp(() async {
    await loadTestSettings({
      "selectedWalletPk": "card",
      "exchangeRatesByDate": false,
      "cachedCurrencyExchange": {"ron": 4.97, "eur": 1.0},
    });
    db = FinanceDatabase(NativeDatabase.memory());
    global.database = db;
    for ((String, String) wallet in [
      ("card", "ron"),
      ("pending", "ron"),
      ("eurpending", "eur"),
      ("eurcard", "eur"),
    ]) {
      await db.into(db.wallets).insert(WalletsCompanion.insert(
            walletPk: Value(wallet.$1),
            name: wallet.$1,
            order: 0,
            currency: Value(wallet.$2),
          ));
    }
    int order = 0;
    for (String category in [
      "groceries",
      "household",
      "personal",
      "restaurants",
      "salary",
      "taxes",
    ]) {
      await db.into(db.categories).insert(CategoriesCompanion.insert(
            categoryPk: Value(category),
            name: category,
            order: order++,
            income: Value(category == "salary"),
          ));
    }
  });
  tearDown(() => db.close());

  group('drafts', () {
    test('the rest takes up every change while the total is kept', () {
      CompositeDraft draft = supermarket();
      expect(restAmount(draft), closeTo(-28.60, 1e-9));
      draft.items.add(item("Batteries", -5.00, "household"));
      applyKeepTotal(draft, draft.items.length - 1);
      expect(draft.items[6].amount, closeTo(-23.60, 1e-9));
      draft.items[1].amount = -5.20;
      applyKeepTotal(draft, 1);
      expect(draft.items[6].amount, closeTo(-22.60, 1e-9));
      expect(draft.notItemized, 0);
    });

    test('without a rest the difference shows as Not itemized, and too much blocks saving', () {
      CompositeDraft draft = supermarket()..items.removeLast();
      expect(draft.restIndex, isNull);
      expect(draft.notItemized, closeTo(-28.60, 1e-9));
      expect(draft.itemsExceedTotal, isFalse);
      draft.items.add(item("Wine", -29.10, "groceries"));
      expect(draft.notItemized, closeTo(0.50, 1e-9));
      expect(draft.itemsExceedTotal, isTrue);
      expect(saveBlocker(draft), "items-exceed-total");
    });

    test('with Keep Total off the total follows the items', () {
      CompositeDraft draft = supermarket()..total = null;
      draft.items[1].amount = -5.20;
      applyKeepTotal(draft, 1);
      expect(draft.items[6].amount, -28.60);
      expect(draft.itemsSum, closeTo(-85.20, 1e-9));
    });

    test('quantity, unit price and amount follow each other', () {
      CompositeItemDraft milk =
          item("Milk", -6.40, "groceries", quantity: 2, unitPrice: 3.20);
      applyQuantity(milk, quantity: 3, decimals: 2);
      expect(milk.amount, closeTo(-9.60, 1e-9));
      applyQuantity(milk, amount: 9.00, decimals: 2);
      expect([milk.quantity, milk.unitPrice, milk.amount], [3, 3.0, -9.0]);
      CompositeItemDraft cheese = item("Cheese", 0, "groceries");
      applyQuantity(cheese, quantity: 0.512, unitPrice: 25.90, decimals: 2);
      expect(cheese.amount, -13.26);
      expect(cheese.unitPrice, 25.90);
      applyQuantity(cheese, clearQuantity: true, decimals: 2);
      expect([cheese.quantity, cheese.unitPrice, cheese.amount], [null, null, -13.26]);
    });

    test('a quantity change moves the rest', () {
      CompositeDraft draft = supermarket();
      applyQuantity(draft.items[0], quantity: 3, decimals: 2);
      applyKeepTotal(draft, 0);
      expect(draft.items[6].amount, closeTo(-25.40, 1e-9));
    });

    test('folding by category keeps transfers and sums each category', () {
      List<CompositeItemDraft> folded = foldByCategory([
        ...supermarket().items,
        transfer("Friends", -10, "pending"),
      ]);
      expect(folded.map((i) => i.categoryPk),
          ["groceries", "household", "personal", null]);
      expect(folded[0].amount, closeTo(-52.10, 1e-9));
      expect(folded[1].amount, closeTo(-18.30, 1e-9));
      expect(folded.last.isTransfer, isTrue);
    });

    test('shared tags are the tags of every item', () {
      expect(
          sharedTags([
            item("a", -1, "groceries")..tagPks = ["t1", "t2"],
            item("b", -1, "groceries")..tagPks = ["t2", "t1", "t3"],
          ]),
          ["t1", "t2"]);
    });

    test('legs convert at the transfer rate', () {
      expect(legAmount(-135, 1 / 4.97, 2), 27.16);
      expect(legAmount(135, 1 / 4.97, 2), -27.16);
    });
  });

  group('saving', () {
    test('the supermarket receipt counts each item in its category', () async {
      String? pk = await saveComposite(db, supermarket());
      expect(pk, isNotNull);
      List<Transaction> items = await itemsOf(db, pk!);
      expect(items.map((t) => t.compositeOrder), [0, 1, 2, 3, 4, 5, 6]);
      expect(items.map((t) => t.dateCreated).toSet(), {march3});
      expect(items.map((t) => t.dateTimeModified).toSet(), hasLength(1));
      expect(items[0].quantity, 2);
      expect(items[0].unitPrice, 3.20);
      expect(await balance("card"), closeTo(-84.20, 1e-9));
      Map<String, double> totals = await categoryTotals();
      expect(totals["groceries"], closeTo(52.10, 1e-9));
      expect(totals["household"], closeTo(18.30, 1e-9));
      expect(totals["personal"], closeTo(13.80, 1e-9));
      expect(await budgetSpent(["groceries", "restaurants"]), closeTo(52.10, 1e-9));
      expect(await budgetSpent(["household"]), closeTo(18.30, 1e-9));
      CompositeTransaction header =
          await (db.select(db.compositeTransactions)).getSingle();
      expect([header.name, header.total], ["Supermarket", -84.20]);
    });

    test('a payslip mixes income and expense items', () async {
      String? pk = await saveComposite(
          db,
          CompositeDraft(
            name: "Payslip",
            walletPk: "card",
            date: march3,
            items: [
              item("Gross pay", 5000, "salary"),
              item("Income tax", -500, "taxes"),
              item("Pension", -400, "taxes"),
            ],
          ));
      expect(await balance("card"), closeTo(4100, 1e-9));
      List<Transaction> items = await itemsOf(db, pk!);
      expect(items.map((t) => t.income), [true, false, false]);
    });

    test('splitting keeps the original row as the rest, with its tags', () async {
      await db.into(db.tags).insert(TagsCompanion.insert(
          tagPk: Value("trip"), name: "Trip", order: 0));
      await db.into(db.transactions).insert(TransactionsCompanion.insert(
            transactionPk: Value("orig"),
            name: "Supermarket",
            amount: -84.20,
            note: "weekly shop",
            categoryFk: "groceries",
            walletFk: Value("card"),
            dateCreated: Value(march3),
            paid: Value(true),
          ));
      await db.setTransactionTags("orig", ["trip"]);
      Transaction original = (await db.tryGetTransactionFromPk("orig"))!;
      expect(canSplit(original), isTrue);
      CompositeDraft draft = draftFromTransaction(original, tagPks: ["trip"]);
      expect(draft.notItemized, closeTo(-84.20, 1e-9));
      draft.items.add(item("Dish soap", -6.90, "household")..tagPks = ["trip"]);
      expect(draft.notItemized, closeTo(-77.30, 1e-9));
      String? pk = await saveComposite(db, draft);
      List<Transaction> items = await itemsOf(db, pk!);
      Transaction rest = items.firstWhere((t) => t.transactionPk == "orig");
      expect([rest.amount, rest.categoryFk, rest.name], [-77.30, "groceries", ""]);
      expect(await balance("card"), closeTo(-84.20, 1e-9));
      Map<String, List<String>> tags =
          await db.getTagPksOfTransactions(items.map((t) => t.transactionPk));
      expect(tags.values.every((t) => t.contains("trip")), isTrue);
      CompositeTransaction header =
          await (db.select(db.compositeTransactions)).getSingle();
      expect([header.name, header.note, header.source],
          ["Supermarket", "weekly shop", CompositeSource.split]);
    });

    test('creates the new tags and people that its items have, each of them once', () async {
      CompositeDraft draft = bistro();
      Label picnic = tagStore.draft("picnic");
      Label zoe = personStore.draft("zoe");
      draft.unsavedLabels
        ..put(LabelKind.tag, picnic)
        ..put(LabelKind.tag, tagStore.draft("unused"))
        ..put(LabelKind.person, zoe);
      for (CompositeItemDraft item in draft.items) {
        item.tagPks = [picnic.pk];
      }
      draft.items.first.personPks = [zoe.pk];
      await saveComposite(db, draft);
      expect((await db.select(db.tags).get()).map((t) => t.name), contains("picnic"));
      expect((await db.select(db.tags).get()).map((t) => t.name), isNot(contains("unused")));
      expect((await tagStore.usageCounts())[picnic.pk], 2);
      expect((await personStore.usageCounts())[zoe.pk], 1);
    });

    test('links a stored tag or person that got the name of a new one', () async {
      CompositeDraft draft = bistro();
      Label tag = tagStore.draft("picnic");
      Label person = personStore.draft("zoe");
      draft.unsavedLabels
        ..put(LabelKind.tag, tag)
        ..put(LabelKind.person, person);
      for (CompositeItemDraft item in draft.items) {
        item
          ..tagPks = [tag.pk]
          ..personPks = [person.pk];
      }
      Label storedTag = await tagStore.create("Picnic");
      Label storedPerson = await personStore.create("Zoe");
      await saveComposite(db, draft);
      for (CompositeItemDraft item in draft.items) {
        expect(await db.getTagPksOfTransaction(item.transactionPk!), [storedTag.pk]);
        expect(await db.getPersonPksOfTransaction(item.transactionPk!), [storedPerson.pk]);
      }
      expect((await tagStore.getAll()).where((l) => l.pk == tag.pk), isEmpty);
      expect((await personStore.getAll()).where((l) => l.pk == person.pk), isEmpty);
    });

    test('items, transfers and composites cannot be split', () async {
      await saveComposite(db, bistro());
      List<Transaction> rows = await db.select(db.transactions).get();
      expect(rows.where(canSplit), isEmpty);
    });

    test('an item needs a category and a transfer another account', () async {
      CompositeDraft draft = bistro();
      draft.items[1].transferWalletPk = "card";
      expect(() => saveComposite(db, draft),
          throwsA(isA<CompositeError>().having((e) => e.reason, 'reason',
              'transfer-item-own-account')));
      draft.items[1].transferWalletPk = null;
      expect(saveBlocker(draft), "transfer-item-needs-account");
      draft.items[1].transferWalletPk = "pending";
      draft.items[0].categoryPk = null;
      expect(saveBlocker(draft), "item-needs-category");
    });
  });

  group('transfer items', () {
    test('the dinner splits into my share and a transfer to pending', () async {
      CompositeDraft draft = bistro();
      String? pk = await saveComposite(db, draft);
      List<Transaction> items = await itemsOf(db, pk!);
      Transaction friends = items[1];
      Transaction leg = (await db.tryGetTransactionFromPk(friends.pairedTransactionFk!))!;
      expect([leg.walletFk, leg.amount, leg.categoryFk, leg.dateCreated],
          ["pending", 135, "0", DateTime(2026, 3, 5, 21)]);
      expect(leg.compositeFk, isNull);
      expect(await balance("card"), -180);
      expect(await balance("pending"), 135);
      expect((await categoryTotals()), {"restaurants": 45});
      expect(await budgetSpent(["restaurants"]), 45);
    });

    test('editing the item moves its leg, its date and its amount', () async {
      CompositeDraft draft = bistro();
      String pk = (await saveComposite(db, draft))!;
      CompositeDraft edited = (await loadCompositeDraft(db, pk))!;
      edited.items[1].amount = -150;
      edited.date = DateTime(2026, 3, 6, 20);
      await saveComposite(db, edited);
      Transaction leg = (await db.tryGetTransactionFromPk(edited.items[1].legPk!))!;
      expect([leg.amount, leg.dateCreated], [150, DateTime(2026, 3, 6, 20)]);
      expect(await db.select(db.transactions).get(), hasLength(3));
    });

    test('a leg in another currency converts, then scales with its item', () async {
      CompositeDraft draft = bistro()..items[1].transferWalletPk = "eurpending";
      String pk = (await saveComposite(db, draft))!;
      Transaction leg = (await db.tryGetTransactionFromPk(draft.items[1].legPk!))!;
      expect(leg.amount, 27.16);
      CompositeDraft edited = (await loadCompositeDraft(db, pk))!;
      edited.items[1].amount = -150;
      await saveComposite(db, edited);
      leg = (await db.tryGetTransactionFromPk(draft.items[1].legPk!))!;
      expect(leg.amount, 30.18);
    });

    test('a leg amount the user sets fixes the rate', () async {
      CompositeDraft draft = bistro()
        ..items[1].transferWalletPk = "eurpending"
        ..items[1].legAmount = 27.00;
      await saveComposite(db, draft);
      Transaction leg = (await db.tryGetTransactionFromPk(draft.items[1].legPk!))!;
      expect(leg.amount, 27.00);
    });

    test('turning a transfer item into an expense deletes its leg', () async {
      String pk = (await saveComposite(db, bistro()))!;
      CompositeDraft edited = (await loadCompositeDraft(db, pk))!;
      String legPk = edited.items[1].legPk!;
      edited.items[1]
        ..kind = CompositeItemKind.expense
        ..categoryPk = "restaurants"
        ..transferWalletPk = null;
      await saveComposite(db, edited);
      expect(await db.tryGetTransactionFromPk(legPk), isNull);
      expect(await balance("pending"), 0);
    });
  });

  group('merge and delete', () {
    test('merging keeps the rest, its key and every tag', () async {
      await db.into(db.tags).insert(
          TagsCompanion.insert(tagPk: Value("a"), name: "A", order: 0));
      CompositeDraft draft = supermarket()..items[2].tagPks = ["a"];
      String pk = (await saveComposite(db, draft))!;
      String restPk = draft.items[6].transactionPk!;
      String? survivor = await mergeComposite(db, pk, "groceries");
      expect(survivor, restPk);
      List<Transaction> rows = await db.select(db.transactions).get();
      expect(rows, hasLength(1));
      expect([rows.single.amount, rows.single.name, rows.single.compositeFk],
          [closeTo(-84.20, 1e-9), "Supermarket", null]);
      expect((await db.getTagPksOfTransactions([restPk]))[restPk], ["a"]);
      expect(await db.select(db.compositeTransactions).get(), isEmpty);
      expect(
          (await db.select(db.deleteLogs).get())
              .where((l) => l.type == DeleteLogType.CompositeTransaction),
          hasLength(1));
    });

    test('merging leaves a transfer item as a stand-alone transfer', () async {
      String pk = (await saveComposite(db, bistro()))!;
      await mergeComposite(db, pk, "restaurants");
      List<Transaction> rows = await db.select(db.transactions).get();
      expect(rows, hasLength(3));
      Transaction transferLeg = rows.firstWhere((t) => t.pairedTransactionFk != null);
      expect([transferLeg.compositeFk, transferLeg.name], [null, "Friends' share"]);
      expect(await balance("pending"), 135);
    });

    test('deleting the composite deletes its items and legs', () async {
      String pk = (await saveComposite(db, bistro()))!;
      await deleteComposite(db, pk);
      expect(await db.select(db.transactions).get(), isEmpty);
      expect(await db.select(db.compositeTransactions).get(), isEmpty);
    });

    test('deleting a leg deletes its item, and one item left dissolves', () async {
      CompositeDraft draft = bistro();
      String pk = (await saveComposite(db, draft))!;
      await deleteItems(db, [draft.items[1].legPk!]);
      List<Transaction> rows = await db.select(db.transactions).get();
      expect(rows, hasLength(1));
      expect([rows.single.name, rows.single.compositeFk, rows.single.amount],
          ["My share", null, -45]);
      expect(await db.select(db.compositeTransactions).get(), isEmpty);
      expect(pk, isNotNull);
    });

    test('a partial delete moves the amount to the rest or changes the total', () async {
      CompositeDraft draft = supermarket();
      String pk = (await saveComposite(db, draft))!;
      await deleteItems(db, [draft.items[3].transactionPk!]);
      expect(await balance("card"), closeTo(-84.20, 1e-9));
      await deleteItems(db, [draft.items[4].transactionPk!], lowerTotal: true);
      expect(await balance("card"), closeTo(-72.80, 1e-9));
      CompositeTransaction header =
          await (db.select(db.compositeTransactions)).getSingle();
      expect(header.total, closeTo(-72.80, 1e-9));
      expect((await itemsOf(db, pk)).map((t) => t.compositeOrder), [0, 1, 2, 3, 4]);
    });
  });

  group('repair', () {
    test('restores shared fields, order and legs, and leaves a missing leg alone', () async {
      CompositeDraft draft = bistro();
      String pk = (await saveComposite(db, draft))!;
      await saveComposite(db, supermarket());
      String sharePk = draft.items[0].transactionPk!;
      String legPk = draft.items[1].legPk!;
      // Another device moved one item and broke the leg.
      await (db.update(db.transactions)..where((t) => t.transactionPk.equals(sharePk)))
          .write(TransactionsCompanion(
        dateCreated: Value(DateTime(2026, 3, 9, 12)),
        compositeOrder: Value(7),
        dateTimeModified: Value(DateTime(2030)),
      ));
      await (db.update(db.transactions)..where((t) => t.transactionPk.equals(legPk)))
          .write(TransactionsCompanion(amount: Value(-135), dateCreated: Value(DateTime(2020))));
      expect(await repairComposites(db), isTrue);
      List<Transaction> items = await itemsOf(db, pk);
      expect(items.map((t) => t.dateCreated).toSet(), {DateTime(2026, 3, 9, 12)});
      expect(items.map((t) => t.compositeOrder), [0, 1]);
      Transaction leg = (await db.tryGetTransactionFromPk(legPk))!;
      expect([leg.amount, leg.dateCreated], [135, DateTime(2026, 3, 9, 12)]);
      expect(await repairComposites(db), isFalse);

      await db.deleteTransaction(legPk);
      expect(await repairComposites(db), isFalse);
      expect((await itemsOf(db, pk)), hasLength(2));
    });

    test('clears items of a missing header and dissolves a lone item', () async {
      CompositeDraft draft = supermarket();
      String pk = (await saveComposite(db, draft))!;
      await (db.delete(db.compositeTransactions)).go();
      expect(await repairComposites(db), isTrue);
      expect((await db.select(db.transactions).get()).where((t) => t.compositeFk != null),
          isEmpty);

      String bistroPk = (await saveComposite(db, bistro()))!;
      await (db.delete(db.transactions)
            ..where((t) => t.compositeFk.equals(bistroPk) & t.categoryFk.equals("0")))
          .go();
      expect(await repairComposites(db), isTrue);
      Transaction share = (await db.select(db.transactions).get())
          .firstWhere((t) => t.name == "My share");
      expect(share.compositeFk, isNull);
      expect(await db.select(db.compositeTransactions).get(), isEmpty);
      expect(pk, isNotNull);
    });
  });

  group('rates', () {
    test('a fixed rate on one item is the rate of every item', () async {
      CompositeDraft draft = supermarket()..walletPk = "eurcard";
      String pk = (await saveComposite(db, draft))!;
      await setFixedRate(db, draft.items[2].transactionPk!,
          rate: 4.97, currency: "ron", origin: FixedRateOrigin.user);
      expect((await itemsOf(db, pk)).map((t) => t.exchangeRate).toSet(), {4.97});
      CompositeDraft edited = (await loadCompositeDraft(db, pk))!;
      edited.items.add(item("Gum", -1, "groceries"));
      applyKeepTotal(edited, edited.items.length - 1);
      await saveComposite(db, edited);
      expect((await itemsOf(db, pk)).map((t) => t.exchangeRate).toSet(), {4.97});
    });

    test('a statement rate checks the total and writes every item', () async {
      CompositeDraft draft = supermarket()
        ..walletPk = "eurcard"
        ..total = null;
      String pk = (await saveComposite(db, draft))!;
      StatementAmounts wrong = const StatementAmounts(
          bookedAmount: -80, originalAmount: -400, originalCurrency: "ron");
      DatedRates rates = DatedRates.fromRows(
          snapshotRows: const [],
          customRows: const [],
          todaysRates: {"eur": 1.0, "ron": 4.97});
      expect(await applyStatementRate(db, draft.items[0].transactionPk!, wrong, rates: rates),
          StatementRateResult.notApplicable);
      StatementAmounts booked = const StatementAmounts(
          bookedAmount: -84.20, originalAmount: -418.47, originalCurrency: "ron");
      expect(await applyStatementRate(db, draft.items[0].transactionPk!, booked, rates: rates),
          StatementRateResult.written);
      expect((await itemsOf(db, pk)).map((t) => t.exchangeRateOrigin).toSet(),
          {FixedRateOrigin.statement});
      await setFixedRate(db, draft.items[1].transactionPk!,
          rate: 5.0, currency: "ron", origin: FixedRateOrigin.user);
      expect(await applyStatementRate(db, draft.items[0].transactionPk!, booked, rates: rates),
          StatementRateResult.keptUserRate);
    });
  });

  test('the composites index lists totals, counts, categories and legs', () async {
    CompositeDraft draft = bistro();
    String bistroPk = (await saveComposite(db, draft))!;
    String marketPk = (await saveComposite(db, supermarket()))!;
    AllComposites all = await loadAllComposites(db);
    expect(all.totalOf(marketPk), -84.20);
    expect(all.totalOf(bistroPk), -180);
    expect(all.itemCounts[marketPk], 7);
    expect(all.categoryByComposite[marketPk]?.categoryPk, "groceries");
    expect(all.itemByLegPk[draft.items[1].legPk]?.transactionPk,
        draft.items[1].transactionPk);
    expect(await resolveEntry(db, CashcavalEntryRef(compositePk: marketPk)),
        isA<ResolvedEntry>().having((e) => e.total, 'total', -84.20));
  });

  test('resolves many entries at once and leaves out the ones that are gone', () async {
    CompositeDraft draft = bistro();
    String bistroPk = (await saveComposite(db, draft))!;
    String marketPk = (await saveComposite(db, supermarket()))!;
    // Without a total of its own, a composite counts the sum of its items.
    await (db.update(db.compositeTransactions)..where((c) => c.compositePk.equals(bistroPk)))
        .write(const CompositeTransactionsCompanion(total: Value(null)));
    await db.into(db.compositeTransactions).insert(CompositeTransactionsCompanion.insert(
        compositePk: Value("empty"), name: "No items", total: Value(-5)));
    double itemsSum = sumOf((await itemsOf(db, bistroPk)).map((t) => t.amount));
    CashcavalEntryRef ref(String key) => CashcavalEntryRef(compositePk: key);
    CashcavalEntryRef item = CashcavalEntryRef(transactionPk: draft.items[0].transactionPk);
    Map<CashcavalEntryRef, ResolvedEntry> resolved = await resolveEntries(db, {
      ref(marketPk),
      ref(bistroPk),
      ref("empty"),
      ref("gone"),
      item,
      const CashcavalEntryRef(transactionPk: "gone"),
    });
    expect(resolved.keys, unorderedEquals([ref(marketPk), ref(bistroPk), item]));
    expect(resolved[ref(marketPk)]!.total, -84.20);
    expect(resolved[ref(bistroPk)]!.total, itemsSum);
    expect(resolved[item]!.total, draft.items[0].amount);
    expect(await resolveEntries(db, {}), isEmpty);
  });

  test('combining transactions makes a composite, a transfer leg becomes an item', () async {
    await db.into(db.transactions).insert(TransactionsCompanion.insert(
          transactionPk: Value("lunch"),
          name: "Lunch",
          amount: -45,
          note: "",
          categoryFk: "restaurants",
          walletFk: Value("card"),
          dateCreated: Value(march3),
          paid: Value(true),
        ));
    await db.into(db.categories).insert(CategoriesCompanion.insert(
        categoryPk: Value("0"), name: "Balance Correction", order: 99));
    await db.into(db.transactions).insert(TransactionsCompanion.insert(
          transactionPk: Value("dest"),
          name: "Friends",
          amount: 135,
          note: "",
          categoryFk: "0",
          walletFk: Value("pending"),
          dateCreated: Value(march3),
          paid: Value(true),
        ));
    await db.into(db.transactions).insert(TransactionsCompanion.insert(
          transactionPk: Value("src"),
          name: "Friends",
          amount: -135,
          note: "",
          categoryFk: "0",
          walletFk: Value("card"),
          dateCreated: Value(march3),
          paid: Value(true),
          pairedTransactionFk: Value("dest"),
        ));
    CashcavalEntryRef ref = await combineIntoComposite(db, ["lunch", "src"], name: "Bistro");
    List<Transaction> items = await itemsOf(db, ref.compositePk!);
    expect(items.map((t) => t.transactionPk), ["lunch", "src"]);
    expect(items[1].pairedTransactionFk, "dest");
    expect((await db.tryGetTransactionFromPk("dest"))!.amount, 135);
    expect(await balance("card"), -180);
  });
}

Future<AllWallets> allWalletsOf(FinanceDatabase db) async {
  List<TransactionWallet> wallets = await db.select(db.wallets).get();
  return AllWallets(
      list: wallets, indexedByPk: {for (var w in wallets) w.walletPk: w});
}
