import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeSelection.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/widgets/compositeItemSheet.dart';
import 'package:budget/widgets/selectAmount.dart';
import 'package:budget/widgets/textWidgets.dart' show TextFont;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/settle_io.dart';
import 'helpers/sync_harness.dart';

// Transfer items whose two sides differ, because the user changed one side alone: Card sent 105, and Savings got 100.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final DateTime day = DateTime(2026, 12, 6, 12);

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  // Combines the transfer with its fee of 2. Returns the composite.
  Future<String> combined(MatchingFixture f, {double got = 100}) async {
    await f.cashcaval("in", "To savings", got, day, wallet: "savings", category: "0");
    await f.cashcaval("out", "To savings", -105, day, category: "0", paired: "in");
    await f.cashcaval("fee", "Transfer fee", -2, day, category: "fees");
    return (await combineIntoComposite(f.db, ["out", "fee"], name: "To savings")).compositePk!;
  }

  group("without widgets", () {
    late MatchingFixture f;
    setUp(() async => await (f = MatchingFixture()).setUp());
    tearDown(() => f.tearDown());

    Future<(double, double)> sides() async => (
          (await f.db.getTransactionFromPk("out")).amount,
          (await f.db.getTransactionFromPk("in")).amount,
        );
    Future<CompositeDraft> draft(String pk) async => (await loadCompositeDraft(f.db, pk))!;
    CompositeItemDraft transferOf(CompositeDraft draft) => draft.items.firstWhere((item) => item.isTransfer);

    test("combining keeps what the other account got", () async {
      String pk = await combined(f);
      expect(await sides(), (-105, 100));
      expect(transferOf(await draft(pk)).unevenSides, isTrue);
      expect(await repairComposites(f.db), isFalse);
      expect(await sides(), (-105, 100));
    });

    for (var (String what, Future<void> Function(CompositeDraft draft) change) in [
      ("nothing", (draft) async {}),
      ("the title and the day", (draft) async => draft
        ..name = "Savings"
        ..date = DateTime(2026, 12, 8, 9)),
      ("the account", (draft) async => draft.walletPk = "pending"),
      ("a new item", (draft) async => draft.items.add(
          CompositeItemDraft(name: "Stamp", amount: -1, kind: CompositeItemKind.expense, categoryPk: "fees"))),
      ("the account of the other side", (draft) async => draft.items.firstWhere((item) => item.isTransfer)
        ..legAmount = 100
        ..transferWalletPk = "cash"),
    ]) {
      test("saving with a change of $what keeps both amounts", () async {
        CompositeDraft changed = await draft(await combined(f));
        await change(changed);
        await saveComposite(f.db, changed);
        expect(await sides(), (-105, 100));
      });
    }

    test("another amount of the item leaves the other side, and equal sides stay equal", () async {
      CompositeDraft uneven = await draft(await combined(f));
      transferOf(uneven).amount = -110;
      await saveComposite(f.db, uneven);
      expect(await sides(), (-110, 100));
      // The user can make them equal.
      CompositeDraft both = await draft(uneven.compositePk!);
      transferOf(both)
        ..amount = -112
        ..unevenSides = false;
      await saveComposite(f.db, both);
      expect(await sides(), (-112, 112));
      CompositeDraft even = await draft(uneven.compositePk!);
      expect(transferOf(even).unevenSides, isFalse);
      transferOf(even).amount = -90;
      await saveComposite(f.db, even);
      expect(await sides(), (-90, 90));
    });

    test("merging back leaves the transfer as it was", () async {
      String pk = await combined(f);
      CompositeDraft one = await draft(pk);
      one.items.removeWhere((item) => !item.isTransfer);
      expect(await saveComposite(f.db, one), isNull);
      expect(await sides(), (-105, 100));
      expect((await f.db.getTransactionFromPk("out")).pairedTransactionFk, "in");
    });

    test("a change of the date of a selection keeps both amounts", () async {
      await combined(f);
      CompositeSelection selection = await readSelection(f.db, [await f.db.getTransactionFromPk("fee")]);
      for (Transaction t in await rowsForSharedChange(f.db, selection)) {
        await (f.db.update(f.db.transactions)..where((x) => x.transactionPk.equals(t.transactionPk)))
            .write(TransactionsCompanion(dateCreated: Value(DateTime(2026, 12, 20)), dateTimeModified: Value(DateTime.now())));
      }
      expect(await repairComposites(f.db), isTrue);
      expect(await sides(), (-105, 100));
      expect((await f.db.getTransactionFromPk("in")).dateCreated, DateTime(2026, 12, 20));
    });

    test("another amount for a selection changes only the sides that are selected", () async {
      await combined(f);
      Future<void> change(List<String> pks, double amount) async => changeAmountOfSelection(
          f.db, await readSelection(f.db, [for (String pk in pks) await f.db.getTransactionFromPk(pk)]), amount);
      await change(["in"], 99);
      expect(await sides(), (-105, 99));
      await change(["out"], 104);
      expect(await sides(), (-104, 99));
      await change(["in", "out"], 50);
      expect(await sides(), (-50, 50));
      await change(["in"], 40);
      expect(await sides(), (-40, 40), reason: "equal sides stay equal");
    });

    test("an item that comes back after its deletion has both amounts", () async {
      String pk = await combined(f);
      // Three items, so that the composite stays.
      CompositeDraft more = await draft(pk)
        ..items.add(CompositeItemDraft(name: "Stamp", amount: -1, kind: CompositeItemKind.expense, categoryPk: "fees"));
      await saveComposite(f.db, more);
      Transaction item = await f.db.getTransactionFromPk("out");
      await f.db.deleteTransaction("out");
      await restoreDeletedTransaction(f.db, item);
      expect(await sides(), (-105, 100));
    });

    test("a copy has both amounts", () async {
      String pk = await combined(f);
      String copy = (await duplicateWholeComposite(f.db, pk, date: DateTime(2026, 12, 9)))!;
      CompositeItemDraft item = transferOf(await draft(copy));
      expect((item.amount, item.savedLegAmount, item.unevenSides), (-105, 100, true));
    });

    test("another charge of the card leaves what the other accounts paid, at the rate or not", () async {
      // 40 of 100 euro come from the cash account, which was charged 210 lei, and 20 from savings at the rate.
      CompositeDraft abroad = CompositeDraft(
        name: "Bistro",
        walletPk: "card",
        date: day,
        total: -40,
        categoryPk: "food",
        currency: TransactionCurrency.atRate(originalAmount: -40, originalCurrency: "eur", rate: 5),
        items: [
          CompositeItemDraft(amount: -100, kind: CompositeItemKind.expense, categoryPk: "food"),
          CompositeItemDraft(
              amount: 40, kind: CompositeItemKind.transfer, transferWalletPk: "cash", legAmount: 210, unevenSides: true),
          CompositeItemDraft(amount: 20, kind: CompositeItemKind.transfer, transferWalletPk: "savings"),
        ],
      );
      String pk = (await saveComposite(f.db, abroad))!;
      Future<List<double>> legs() async =>
          [for (CompositeItemDraft item in (await draft(pk)).items) if (item.isTransfer) item.savedLegAmount!];
      expect(await legs(), [-210, -100]);
      await setCompositeCurrency(f.db, pk, (await draft(pk)).payment!.withAccountAmount(-204));
      expect(await legs(), [-210, -100]);
      await repairComposites(f.db);
      expect(await legs(), [-210, -100]);
    });

    // 340 at Garden Depot: 300 from the card, and 40 from cash.
    CompositeDraft depot() => CompositeDraft(
          name: "Garden Depot",
          walletPk: "card",
          date: day,
          total: -300,
          categoryPk: "food",
          items: [
            CompositeItemDraft(amount: -340, kind: CompositeItemKind.expense, categoryPk: "food"),
            CompositeItemDraft(amount: 40, kind: CompositeItemKind.transfer, transferWalletPk: "cash"),
          ],
        );
    // A dinner of 180, of which friends owe 135.
    CompositeDraft dinner() => CompositeDraft(
          name: "Bistro",
          walletPk: "card",
          date: day,
          total: -180,
          items: [
            CompositeItemDraft(name: "My share", amount: -45, kind: CompositeItemKind.expense, categoryPk: "food"),
            CompositeItemDraft(
                name: "Friends", amount: -135, kind: CompositeItemKind.transfer, transferWalletPk: "cash"),
          ],
        );
    for (var (String what, CompositeDraft Function() bill, double booked, List<double> items) in [
      ("of one account's part", depot, -41.5, [-340.0, 40.0]),
      ("of a friend's share", dinner, 130, [-45.0, -135.0]),
    ]) {
      test("Use Bank Amount on the bank row $what changes that side alone", () async {
        CompositeDraft draftOf = bill();
        String pk = (await saveComposite(f.db, draftOf))!;
        double? price = (await loadAllComposites(f.db)).prices[pk];
        ExternalAccount cash = await f.db.externalAccountsDao.createAccount(
            walletPk: "cash", currency: "ron", name: "Southbank", kind: ExternalAccountKind.card, matchFrom: DateTime(2026, 10));
        ExternalSource source = await f.db.externalAccountsDao
            .sourceOfKind(cash.externalAccountPk, ExternalSourceKind.notification, label: "Notifications");
        await ExternalImporter(f.db).apply(ExternalImportRequest(
          accountPk: cash.externalAccountPk,
          sourcePk: source.externalSourcePk,
          rows: [MatchingFixture.row(day, booked, draftOf.name)],
        ));
        ExternalTransaction row = (await f.db.select(f.db.externalTransactions).get()).single;
        String leg = draftOf.items.firstWhere((item) => item.isTransfer).legPk!;
        await linkExternal(f.db, row.externalTransactionPk, CashcavalEntryRef(transactionPk: leg));
        expect(await useBankAmount(f.db, [row.externalTransactionPk]), isTrue);
        CompositeDraft after = await draft(pk);
        expect((await f.db.getTransactionFromPk(leg)).amount, booked);
        expect([for (CompositeItemDraft item in after.items) item.amount], items);
        expect((after.total, after.notItemized), (draftOf.total, 0));
        expect((await loadAllComposites(f.db)).prices[pk], price);
        // The row of the other account keeps the day of its purchase.
        expect((await f.db.getTransactionFromPk(leg)).dateCreated, day);
      });
    }
  });

  group("a sync", () {
    late Directory folder;
    late FakeRemote remote;
    late Device a, b;
    DateTime at(int minute) => DateTime(2026, 12, 7, 9, minute);
    DateTime now = at(0);

    setUp(() async {
      folder = Directory.systemTemp.createTempSync("cashcaval-uneven");
      remote = FakeRemote(() => now);
      a = Device("a", folder, time: () => now);
      b = Device("b", folder, time: () => now);
      now = at(0);
      for (Device d in [a, b]) {
        for (String wallet in ["card", "savings"]) {
          await d.db.into(d.db.wallets).insert(WalletsCompanion.insert(
              walletPk: Value(wallet), name: wallet, order: 0, currency: const Value("ron"), dateTimeModified: Value(at(0))));
        }
        for (var (int order, String category) in ["0", "fees"].indexed) {
          await d.db.into(d.db.categories).insert(CategoriesCompanion.insert(
              categoryPk: Value(category), name: category, order: order, dateTimeModified: Value(at(0))));
        }
      }
      // Card sent 105 with a fee of 2, and Savings got 100.
      now = at(1);
      global.database = a.db;
      await saveComposite(
          a.db,
          CompositeDraft(name: "To savings", walletPk: "card", date: day, items: [
            CompositeItemDraft(
                transactionPk: "out",
                amount: -105,
                kind: CompositeItemKind.transfer,
                transferWalletPk: "savings",
                legPk: "in",
                legAmount: 100,
                unevenSides: true),
            CompositeItemDraft(name: "Fee", amount: -2, kind: CompositeItemKind.expense, categoryPk: "fees"),
          ]),
          modifiedAt: at(1));
    });
    tearDown(() async {
      await a.db.close();
      await b.db.close();
      folder.deleteSync(recursive: true);
    });

    Future<void> sync() async {
      for (Device d in [a, b, a, b]) {
        now = now.add(const Duration(minutes: 1));
        await d.sync(remote, clock: () => now);
      }
    }

    Future<(double, double)> sides(Device d) async => (
          (await d.db.getTransactionFromPk("out")).amount,
          (await d.db.getTransactionFromPk("in")).amount,
        );

    // Writes one side alone, as a merge of two saves can leave it.
    Future<void> write(Device d, String pk, TransactionsCompanion change, int minute) async {
      now = at(minute);
      await (d.db.update(d.db.transactions)..where((t) => t.transactionPk.equals(pk)))
          .write(change.copyWith(dateTimeModified: Value(at(minute))));
    }

    test("brings two amounts that differ to the other device, and keeps them", () async {
      await sync();
      expect(await sides(b), (-105, 100));
      // Another device changes something else on one side alone.
      await write(b, "in", const TransactionsCompanion(note: Value("for the trip")), 20);
      await sync();
      expect((await a.db.getTransactionFromPk("in")).note, "for the trip");
      expect([await sides(a), await sides(b)], [(-105, 100), (-105, 100)]);
    });

    test("puts right what it took from two different saves", () async {
      await sync();
      // Each device made the sides equal at an amount of its own, and each has the newer row of one side.
      await write(a, "in", const TransactionsCompanion(amount: Value(140)), 20);
      await write(b, "out", const TransactionsCompanion(amount: Value(-130)), 21);
      await write(b, "in", const TransactionsCompanion(amount: Value(130)), 22);
      await write(a, "out", const TransactionsCompanion(amount: Value(-140)), 23);
      await sync();
      expect([await sides(a), await sides(b)], [(-140, 140), (-140, 140)]);
    });
  });

  group("the sheet of the item", () {
    Future<(MatchingFixture, CompositeDraft)> open(WidgetTester tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      CompositeDraft draft = await dbWork(tester, () async {
        await f.db.update(f.db.categories).write(const CategoriesCompanion(iconName: Value("image.png")));
        return (await loadCompositeDraft(f.db, await combined(f)))!;
      });
      int index = draft.items.indexWhere((item) => item.isTransfer);
      await pumpAndRun(tester, (context) async {
        CompositeItemSheetResult? result =
            await openCompositeItemSheet(context, item: draft.items[index], draft: draft, isNew: false);
        if (result?.item != null) draft.items[index] = result!.item!;
      }, size: const Size(360, 900));
      return (f, draft);
    }

    Finder key(String name) => find.byKey(ValueKey(name));
    Finder side(String name, String text) => find.descendant(of: key(name), matching: find.text(text));
    Future<void> tap(WidgetTester tester, Finder finder) async {
      await tester.tap(finder);
      await settle(tester);
    }

    Future<void> type(WidgetTester tester, Finder at, String digits) async {
      await tap(tester, at);
      for (String digit in digits.split("")) {
        await tap(tester, find.descendant(of: find.byType(CalculatorButton), matching: find.text(digit)));
      }
      await tap(tester, find.text("Set Amount"));
    }

    for (var (String choice, double sent, double got) in [("Only Current", 110, 100), ("Update Both", 110, 110)]) {
      testWidgets("shows both amounts, and asks before the other one changes: $choice", (tester) async {
        var (MatchingFixture f, CompositeDraft draft) = await open(tester);
        expect((tester.widget(key("item-other-amount")) as TextFont).text, "100 RON");
        // Two amounts in one currency have no rate.
        expect(key("item-rate-line"), findsNothing);
        await tap(tester, key("item-amount"));
        expect(key("transfer-rate"), findsNothing);
        expect(side("transfer-amount-to", "100 RON"), findsOneWidget);
        await type(tester, side("transfer-amount-from", "105 RON"), "110");
        expect(find.text("Update Both Balance Transfers?"), findsOneWidget);
        await tap(tester, find.text(choice));
        expect(side("transfer-amount-to", choice == "Only Current" ? "100 RON" : "110 RON"), findsOneWidget);
        await tap(tester, key("transfer-amounts-done"));
        expect(key("item-other-amount"), choice == "Only Current" ? findsOneWidget : findsNothing);
        await tap(tester, find.text("Done"));
        // The bank box of the closing sheet still watches the database.
        await dbWorkBehind(tester, () => saveComposite(f.db, draft));
        expect(
            await dbWork(tester, () async => (
                  (await f.db.getTransactionFromPk("out")).amount,
                  (await f.db.getTransactionFromPk("in")).amount,
                )),
            (-sent, got));
        expect(tester.takeException(), isNull);
      });
    }
  });
}
