import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/entryCallbacks.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/matchRunner.dart';
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/struct/linkedFollow.dart' show MainChange;
import 'package:budget/struct/transactionLinks.dart' show mainTransaction, wholeCompositeKey;
import 'package:budget/widgets/externalTransactionChip.dart' show externalRowsOfEntry;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/matching_fixture.dart';
import 'helpers/passing_time.dart';
import 'helpers/sync_harness.dart';

// The bank transactions of an entry while the user splits it into items and merges it again
// (docs/features/external-accounts.md §9, item 2): each of them, whatever linked it, with another total, and on a synced
// device. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    registerExternalEntryCallbacks(() => global.database);
  });

  DateTime day(int day) => DateTime(2026, 12, day, 12);

  // Splits a stored transaction into two items, the way the page saves it.
  Future<CashcavalEntryRef> split(FinanceDatabase db, String pk, double first, double second) async {
    Transaction before = (await db.tryGetTransactionFromPk(pk))!;
    CompositeDraft draft = draftFromTransaction(before)
      ..items = [
        for ((String, double) item in [("Pizza", first), ("Drinks", second)])
          CompositeItemDraft(name: item.$1, amount: item.$2, kind: CompositeItemKind.expense, categoryPk: "food"),
      ]
      ..total = first + second;
    CashcavalEntryRef whole = CashcavalEntryRef(compositePk: await saveComposite(db, draft));
    await keepAutomaticLinks(db, before, (await mainTransaction(db, wholeCompositeKey(whole.compositePk!)))!);
    return whole;
  }

  // Saves a change of a stored transaction, the way the page saves it.
  Future<void> edit(FinanceDatabase db, String pk, Transaction Function(Transaction t) change) async {
    Transaction before = (await db.tryGetTransactionFromPk(pk))!;
    await db.createOrUpdateTransaction(change(before), originalTransaction: before);
    await keepAutomaticLinks(db, before, (await db.tryGetTransactionFromPk(pk))!);
  }

  Future<List<double?>> amountsOf(FinanceDatabase db, CashcavalEntryRef ref) async =>
      [for (var row in await externalRowsOfEntry(db, ref)) row.transaction.amount];

  group("on one device", () {
    late MatchingFixture f;
    setUp(() async {
      f = MatchingFixture();
      await f.setUp();
    });
    tearDown(() => f.tearDown());

    test("an automatic link goes to the itemized transaction with another total, and back", () async {
      await f.notify([MatchingFixture.row(day(6), -90, "PIZZERIA NAPOLI")]);
      await f.cashcaval("pizza", "Pizzeria Napoli", -90, day(6));
      await f.run();
      expect(await f.decisionOf("NAPOLI"), isNull);
      expect((await f.matchOf("NAPOLI"))!.kind, ExternalMatchKind.autoLinked);

      CashcavalEntryRef whole = await split(f.db, "pizza", -30, -61);
      expect(await amountsOf(f.db, whole), [-90]);
      await f.run();
      expect(await amountsOf(f.db, whole), [-90]);
      expect((await loadReviewQueue(f.db, f.account)).conflicts.single.kind, ExternalConflict.amountsDiffer);

      String row = (await mergeComposite(f.db, whole.compositePk!, "food"))!;
      await f.run();
      expect(await amountsOf(f.db, CashcavalEntryRef(transactionPk: row)), [-90]);
    });

    for (bool automatic in [true, false]) {
      test("a split with another total keeps ${automatic ? "an automatic" : "the user's"} link, and the amounts differ",
          () async {
        await f.notify([MatchingFixture.row(day(6), -90, "PIZZERIA NAPOLI")]);
        await f.cashcaval("pizza", "Pizzeria Napoli", -90, day(6));
        await f.run();
        if (!automatic) {
          await linkExternal(f.db, (await f.external("NAPOLI")).externalTransactionPk,
              const CashcavalEntryRef(transactionPk: "pizza"));
        }
        CashcavalEntryRef whole = await split(f.db, "pizza", -30, -70);
        await f.run();
        expect(await amountsOf(f.db, whole), [-90]);
        ReviewQueue queue = await loadReviewQueue(f.db, f.account);
        expect(queue.conflicts.single.kind, ExternalConflict.amountsDiffer);
        expect(queue.unmatched, isEmpty);
      });
    }

    test("another amount or day keeps an automatic link, and another account or direction doesn't", () async {
      const CashcavalEntryRef pizza = CashcavalEntryRef(transactionPk: "pizza");
      await f.notify([MatchingFixture.row(day(6), -90, "PIZZERIA NAPOLI")]);
      await f.cashcaval("pizza", "Pizzeria Napoli", -90, day(6));
      await f.run();
      await edit(f.db, "pizza", (t) => t.copyWith(name: "Pizza"));
      expect(await f.decisionOf("NAPOLI"), isNull);

      await edit(f.db, "pizza", (t) => t.copyWith(walletFk: "cash", amount: -95));
      expect(await f.decisionOf("NAPOLI"), isNull);
      await edit(f.db, "pizza", (t) => t.copyWith(walletFk: "card", amount: -90));
      await f.run();
      await edit(f.db, "pizza", (t) => t.copyWith(amount: 90, income: true));
      expect(await f.decisionOf("NAPOLI"), isNull);
      await edit(f.db, "pizza", (t) => t.copyWith(amount: -90, income: false));
      await f.run();
      expect((await f.matchOf("NAPOLI"))!.kind, ExternalMatchKind.autoLinked);

      await edit(f.db, "pizza", (t) => t.copyWith(dateCreated: day(20)));
      await f.run();
      expect(await amountsOf(f.db, pizza), [-90]);
      expect((await loadReviewQueue(f.db, f.account)).conflicts, isEmpty);
      await edit(f.db, "pizza", (t) => t.copyWith(amount: -110));
      await f.run();
      expect(await amountsOf(f.db, pizza), [-90]);
      expect((await loadReviewQueue(f.db, f.account)).conflicts.single.kind, ExternalConflict.amountsDiffer);
    });

    test("a transaction that waits to be paid now gives its automatic link up", () async {
      await f.notify([MatchingFixture.row(day(6), -90, "PIZZERIA NAPOLI")]);
      await f.cashcaval("pizza", "Pizzeria Napoli", -90, day(6));
      await f.run();
      await edit(
          f.db,
          "pizza",
          (t) => t.copyWith(
              dateCreated: DateTime(2027, 1, 6, 12), paid: false, type: const Value(TransactionSpecialType.subscription)));
      expect(await f.decisionOf("NAPOLI"), isNull);
      await f.run();
      expect(await amountsOf(f.db, const CashcavalEntryRef(transactionPk: "pizza")), isEmpty);
    });

    test("a fee that moves with its purchase keeps its automatic link", () async {
      await f.notify([MatchingFixture.row(day(6), -2.49, "CARD FEE")]);
      await f.cashcaval("pizza", "Pizzeria Napoli", -90, day(6));
      await f.cashcaval("fee", "Card fee", -2.49, day(6));
      await f.db.createOrUpdateTransaction(
          (await f.db.getTransactionFromPk("fee"))
              .copyWith(linkedTransactionFk: const Value("pizza"), linkType: const Value(TransactionLinkType.fee)));
      await f.run();
      expect((await f.matchOf("CARD FEE"))!.kind, ExternalMatchKind.autoLinked);
      Transaction pizza = await f.db.getTransactionFromPk("pizza");
      await MainChange.between(pizza, pizza.copyWith(dateCreated: day(20)))
          .applyTo(f.db, await f.db.getTransactionFromPk("fee"));
      await f.run();
      expect((await f.db.getTransactionFromPk("fee")).dateCreated.day, 20);
      expect(await amountsOf(f.db, const CashcavalEntryRef(transactionPk: "fee")), [-2.49]);
    });

    test("a chosen bank transaction that goes before its link is finished is left out", () async {
      await f.notify([MatchingFixture.row(day(6), -90, "PIZZERIA NAPOLI")]);
      await f.cashcaval("pizza", "Lunch", -70, day(6));
      String pk = (await f.external("NAPOLI")).externalTransactionPk;
      const CashcavalEntryRef pizza = CashcavalEntryRef(transactionPk: "pizza");
      List<String> linked = await linkChosen(f.db, {pk: null}, pizza);
      expect(linked, [pk]);
      await (f.db.delete(f.db.externalTransactions)..where((x) => x.externalTransactionPk.equals(pk))).go();
      await settleChosen(f.db, linked, {pk: null}, pizza);
    });

    test("several bank transactions go along, and so does a difference that the user accepted", () async {
      await f.notify([
        MatchingFixture.row(day(6), -50, "PIZZERIA NAPOLI"),
        MatchingFixture.row(day(6), -35, "NAPOLI DRINKS"),
      ]);
      await f.cashcaval("pizza", "Dinner", -90, day(6));
      await f.run();
      List<String> pks = [
        for (String text in ["PIZZERIA", "DRINKS"]) (await f.external(text)).externalTransactionPk,
      ];
      await linkGroup(f.db, pks, const CashcavalEntryRef(transactionPk: "pizza"));
      expect((await loadReviewQueue(f.db, f.account)).conflicts, hasLength(1));

      CashcavalEntryRef whole = await split(f.db, "pizza", -50, -35);
      await f.run();
      expect(await amountsOf(f.db, whole), unorderedEquals([-50.0, -35.0]));
      expect((await loadReviewQueue(f.db, f.account)).conflicts, isEmpty);

      String row = (await mergeComposite(f.db, whole.compositePk!, "food"))!;
      await f.run();
      expect(await amountsOf(f.db, CashcavalEntryRef(transactionPk: row)), unorderedEquals([-50.0, -35.0]));
    });
  });

  for (bool automatic in [true, false]) {
    test("a split reaches the other device with ${automatic ? "an automatic" : "the user's"} link", () async {
      Directory folder = Directory.systemTemp.createTempSync("split_links");
      FakeRemote remote = FakeRemote(DateTime.now);
      Device phone = Device("phone", folder);
      Device laptop = Device("laptop", folder);
      addTearDown(() async {
        await phone.db.close();
        await laptop.db.close();
        folder.deleteSync(recursive: true);
      });
      Future<void> exchange() async {
        for (int i = 0; i < 2; i++) {
          await phone.sync(remote);
          await laptop.sync(remote);
        }
        expect(await laptop.content(), await phone.content());
      }

      global.database = phone.db;
      await phone.db.into(phone.db.wallets).insert(
          WalletsCompanion.insert(walletPk: const Value("card"), name: "Card", order: 0, currency: const Value("ron")));
      await phone.db.into(phone.db.categories).insert(
          CategoriesCompanion.insert(categoryPk: const Value("food"), name: "Food", order: 1));
      String accountPk = (await phone.db.externalAccountsDao.createAccount(
        walletPk: "card",
        currency: "ron",
        name: "Northbank card",
        kind: ExternalAccountKind.card,
        matchFrom: DateTime(2026, 11, 1),
      ))
          .externalAccountPk;
      ExternalSource source = await phone.db.externalAccountsDao
          .sourceOfKind(accountPk, ExternalSourceKind.notification, label: "Notifications");
      await ExternalImporter(phone.db).apply(ExternalImportRequest(
        accountPk: accountPk,
        sourcePk: source.externalSourcePk,
        rows: [MatchingFixture.row(day(6), -90, "PIZZERIA NAPOLI")],
      ));
      await phone.db.into(phone.db.transactions).insert(TransactionsCompanion.insert(
            transactionPk: const Value("pizza"),
            name: "Pizzeria Napoli",
            amount: -90,
            note: "",
            categoryFk: "food",
            walletFk: const Value("card"),
            paid: const Value(true),
            dateCreated: Value(day(6)),
          ));
      await runMatchingForAll(phone.db);
      if (!automatic) {
        String x = (await phone.db.select(phone.db.externalTransactions).getSingle()).externalTransactionPk;
        await linkExternal(phone.db, x, const CashcavalEntryRef(transactionPk: "pizza"));
      }
      await exchange();
      expect(await amountsOf(laptop.db, const CashcavalEntryRef(transactionPk: "pizza")), [-90]);

      await letTimePass([phone.db, laptop.db], remote: remote);
      // A sync leaves the database of its device as the one of the app.
      global.database = phone.db;
      CashcavalEntryRef whole = await split(phone.db, "pizza", -30, -61);
      await runMatchingForAll(phone.db);
      await phone.sync(remote);
      await laptop.sync(remote);
      expect(await amountsOf(laptop.db, whole), [-90]);
      global.database = laptop.db;
      await runMatchingForAll(laptop.db);
      await exchange();
      for (Device device in [phone, laptop]) {
        expect(await amountsOf(device.db, whole), [-90], reason: device.name);
        ExternalMatchDecision? decision = await device.db.select(device.db.externalMatchDecisions).getSingleOrNull();
        expect(entryKey(decision!.entryRef!), entryKey(whole), reason: device.name);
      }
    });
  }
}
