import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeSelection.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/linkedFollow.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/struct/upcomingTransactionsFunctions.dart';
import 'package:budget/widgets/navigationFramework.dart' show navigatorKey;
import 'package:budget/widgets/selectedTransactionsAppBar.dart';
import 'package:budget/widgets/transactionLinksSection.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart' hide Table;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/scheduled_rows.dart';
import 'helpers/settle_io.dart';
import 'helpers/widget_harness.dart';

// What a change of a main transaction does to the ones linked to it. The rules are the same for a fee of a transfer
// and for a cashback of a purchase, of a whole itemized one and of an item.

// A main transaction with a linked one of its day, "same", and one of the next day, "other". `mains` are the rows of
// the main transaction, and `key` its key.
class Case {
  Case(this.name, this.setUp);
  final String name;
  final Future<({String key, List<String> mains})> Function(FinanceDatabase db, {bool repeats}) setUp;
}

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

  Future<void> addLinked(FinanceDatabase db, String to, TransactionLinkType type, {required bool repeats}) async {
    double amount = type == TransactionLinkType.fee ? -0.51 : 4.8;
    String category = type == TransactionLinkType.fee ? "fees" : "games";
    await addRow(db, "same", amount,
        to: to, type: type, category: category, repeats: repeats, date: dueDay.add(const Duration(hours: 3)));
    await addRow(db, "other", amount,
        to: to, type: type, category: category, repeats: repeats, date: dueDay.add(const Duration(days: 1)));
  }

  final List<Case> cases = [
    Case("a fee of a transfer", (db, {bool repeats = true}) async {
      await addTransfer(db, repeats: repeats);
      await addLinked(db, "out", TransactionLinkType.fee, repeats: repeats);
      return (key: "out", mains: ["out", "in"]);
    }),
    Case("a cashback of a purchase", (db, {bool repeats = true}) async {
      await addRow(db, "game", -480, repeats: repeats);
      await addLinked(db, "game", TransactionLinkType.cashback, repeats: repeats);
      return (key: "game", mains: ["game"]);
    }),
    for (bool whole in [true, false])
      Case("a cashback of ${whole ? "a whole bill" : "an item"}", (db, {bool repeats = true}) async {
        String pk = await addBill(db, repeats: repeats);
        List<String> items = [for (Transaction t in await itemsOf(db, pk)) t.transactionPk];
        await addLinked(db, whole ? wholeCompositeKey(pk) : items.last, TransactionLinkType.cashback,
            repeats: repeats);
        return (key: whole ? wholeCompositeKey(pk) : items.last, mains: items);
      }),
    Case("a cashback of a transfer", (db, {bool repeats = true}) async {
      await addTransfer(db, repeats: repeats);
      await addLinked(db, "out", TransactionLinkType.cashback, repeats: repeats);
      return (key: "out", mains: ["out", "in"]);
    }),
  ];

  Future<Transaction> row(FinanceDatabase db, String pk) => db.getTransactionFromPk(pk);

  for (Case c in cases) {
    group(c.name, () {
      testWidgets('is paid with it on the same day only, and each next one names the next one', (tester) async {
        FinanceDatabase db = await openScheduled(tester);
        await dbRun(tester, () async {
          var main = await c.setUp(db);
          double amount = (await row(db, "same")).amount;
          OccurrencePayment payment = await markAsPaid(transaction: await row(db, main.mains.first));
          for (String pk in [...main.mains, "same"]) {
            expect((await row(db, pk)).paid, isTrue, reason: pk);
          }
          expect((await row(db, "other")).paid, isFalse);
          Transaction next = await row(db, updatePredictableKey("same"));
          expect((next.amount, next.paid), (amount, false));
          expect(mainKeyOf(next), nextMainKey(main.key));
          expect(next.linkType, (await row(db, "same")).linkType);
          expect(await repairLinks(db), isFalse);

          // The other one is paid later and finds the next main transaction too.
          await markAsPaid(transaction: await row(db, "other"));
          expect(mainKeyOf(await row(db, updatePredictableKey("other"))), nextMainKey(main.key));

          await undoPayment(payment);
          for (String pk in [...main.mains, "same"]) {
            expect((await row(db, pk)).paid, isFalse, reason: pk);
          }
          expect(await db.tryGetTransactionFromPk(updatePredictableKey("same")), isNull);
          expect(await mainTransaction(db, nextMainKey(main.key)), isNull);
          expect(mainKeyOf(await row(db, "same")), main.key);
          expect((await row(db, "other")).paid, isTrue);
        });
        await dismissSnackbars(tester);
      });

      testWidgets('is skipped with it on the same day only', (tester) async {
        FinanceDatabase db = await openScheduled(tester);
        await dbRun(tester, () async {
          var main = await c.setUp(db);
          await markAsSkipped(transaction: await row(db, main.mains.first));
          for (String pk in [...main.mains, "same"]) {
            expect((await row(db, pk)).skipPaid, isTrue, reason: pk);
          }
          expect((await row(db, "other")).skipPaid, isFalse);
          expect(mainKeyOf(await row(db, updatePredictableKey("same"))), nextMainKey(main.key));
        });
        await dismissSnackbars(tester);
      });

      testWidgets('is paid alone without touching it', (tester) async {
        FinanceDatabase db = await openScheduled(tester);
        await dbRun(tester, () async {
          var main = await c.setUp(db);
          await markAsPaid(transaction: await row(db, "same"));
          for (String pk in [...main.mains, "other"]) {
            expect((await row(db, pk)).paid, isFalse, reason: pk);
          }
          // Its main transaction has no next one yet. When it gets one, the two find each other.
          expect(mainKeyOf(await row(db, updatePredictableKey("same"))), isNull);
          await markAsPaid(transaction: await row(db, main.mains.first));
          expect(mainKeyOf(await row(db, updatePredictableKey("same"))), nextMainKey(main.key));
        });
        await dismissSnackbars(tester);
      });

      for (bool all in [true, false]) {
        testWidgets('${all ? "moves" : "stays"} when a selection moves it and the user says '
            '${all ? "Update All" : "Only Current"}', (tester) async {
          FinanceDatabase db = await openScheduled(tester);
          var main = await dbRun(tester, () => c.setUp(db));
          List<Transaction> rows = await dbRun(tester, () => db.getTransactionsFromPk(main.mains));
          DateTime moved = DateTime(2027, 2, 3, 18);
          BuildContext context = navigatorKey.currentContext!;
          changeWithLinked(context, rows, () async {
            CompositeSelection selection = await readSelection(db, rows);
            await db.updateDateTimeCreatedOfTransactions(
                await rowsForSharedChange(db, selection), moved, keepTime: false);
          });
          await settle(tester);
          expect(find.text("Update Linked Transactions?"), findsOneWidget);
          expect(find.text("1 linked transaction is on the same day."), findsOneWidget);
          await tester.tap(find.text(all ? "Update All" : "Only Current"));
          await settle(tester);
          await dbRun(tester, () async {
            Transaction same = await row(db, "same");
            expect(same.dateCreated, all ? DateTime(2027, 2, 3, 12) : dueDay.add(const Duration(hours: 3)),
                reason: "it keeps its time");
            expect(mainKeyOf(same), main.key);
            expect((await row(db, "other")).dateCreated, dueDay.add(const Duration(days: 1)));
          });
          expect(find.text("Update Linked Transactions?"), findsNothing);
          expect(tester.takeException(), isNull);
        });
      }

      testWidgets('isn\'t asked about when the selection holds it too', (tester) async {
        FinanceDatabase db = await openScheduled(tester);
        var main = await dbRun(tester, () => c.setUp(db));
        List<Transaction> rows = await dbRun(tester, () => db.getTransactionsFromPk([...main.mains, "same"]));
        changeWithLinked(navigatorKey.currentContext!, rows, () async {
          CompositeSelection selection = await readSelection(db, rows);
          await db.updateDateTimeCreatedOfTransactions(
              await rowsForSharedChange(db, selection), DateTime(2027, 2, 3), keepTime: true);
        });
        await settle(tester);
        expect(find.text("Update Linked Transactions?"), findsNothing);
      });

      testWidgets('gets the new schedule and the new account with it', (tester) async {
        FinanceDatabase db = await openScheduled(tester);
        await dbRun(tester, () async {
          await c.setUp(db);
          Transaction main = await row(db, "same");
          // The rule reads only the day, the schedule and the account of the main transaction.
          Transaction before = main.copyWith(dateCreated: dueDay);
          Transaction after = CompositeSchedule(
            type: TransactionSpecialType.repetitive,
            reoccurrence: BudgetReoccurence.weekly,
            periodLength: 2,
            createdAnotherFutureTransaction: false,
          ).on(before.copyWith(walletFk: "cash"));
          MainChange change = MainChange.between(before, after);
          expect((change.day, change.schedule, change.account), (false, true, true));
          await change.applyTo(db, main);
          Transaction same = await row(db, "same");
          expect((same.reoccurrence, same.periodLength, same.walletFk, same.dateCreated),
              (BudgetReoccurence.weekly, 2, "cash", main.dateCreated));
          expect(mainKeyOf(same), mainKeyOf(main));
        });
      });

      testWidgets('is copied with it, and linked to the copy', (tester) async {
        FinanceDatabase db = await openScheduled(tester);
        await dbRun(tester, () async {
          var main = await c.setUp(db);
          List<Transaction> rows = await db.getTransactionsFromPk([...main.mains, "same"]);
          Set<String> originals = {for (Transaction t in await db.select(db.transactions).get()) t.transactionPk};
          CompositeSelection selection = await readSelection(db, rows);
          var result = await duplicateCompositesOfSelection(db, selection);
          await duplicateMultipleTransactions(null, result.rest, otherCopies: result.copies);
          List<Transaction> copies = [
            for (Transaction t in await db.select(db.transactions).get())
              if (!originals.contains(t.transactionPk)) t
          ];
          expect(copies, hasLength(rows.length));
          Transaction copy = copies.singleWhere((t) => t.name == "same");
          Transaction copyOfMain = (await mainTransaction(db, mainKeyOf(copy)))!;
          expect(mainKeyOf(copy), isNot(main.key));
          expect((copyOfMain.name, copyOfMain.amount, copyOfMain.type),
              ((await mainTransaction(db, main.key))!.name, (await mainTransaction(db, main.key))!.amount, TransactionSpecialType.repetitive));
          expect(mainKeyOf(await row(db, "same")), main.key);
          expect(await repairLinks(db), isFalse);
          expect(await repairComposites(db), isFalse);

          // Alone, a copy has no link, and a copy of the main transaction has no linked ones.
          List<String> alone = await duplicateMultipleTransactions(null, ["same", "other"]);
          for (String pk in alone) {
            expect((mainKeyOf(await row(db, pk)), (await row(db, pk)).linkType), (null, null));
          }
        });
        await dismissSnackbars(tester);
      });
    });
  }

  group('an account in another currency', () {
    // Adds a purchase of 480 lei with a cashback and an itemized refund on its day, and an account in euros. One
    // dollar is 0.80 euro and 4.00 lei. Returns the key of the refund.
    Future<String> setUpPurchase(FinanceDatabase db) async {
      appStateSettings["cachedCurrencyExchange"] = {"eur": 0.8, "ron": 4.0};
      await db.into(db.wallets).insert(
          WalletsCompanion.insert(walletPk: const Value("euro"), name: "Euro", order: 9, currency: const Value("eur")));
      await addRow(db, "game", -480, repeats: false);
      await addRow(db, "same", 4.8, to: "game", type: TransactionLinkType.cashback, repeats: false);
      await db.customStatement(
          "UPDATE transactions SET exchange_rate = 5.1, exchange_rate_currency = 'usd' WHERE transaction_pk = 'same'");
      return addBill(db, repeats: false, total: 60, items: [
        for (String name in ["Card", "Voucher"])
          billItem(name, 30, "games")
            ..quantity = 2
            ..unitPrice = 15
            ..linkedTransactionFk = "game"
            ..linkType = TransactionLinkType.refund,
      ]);
    }

    Future<void> expectLinked(FinanceDatabase db, String refund, double cashback, double item) async {
      Transaction same = await row(db, "same");
      expect((same.walletFk, same.exchangeRate, same.exchangeRateCurrency), ("euro", null, null));
      expect(same.amount, closeTo(cashback, 1e-9));
      CompositeDraft draft = (await loadCompositeDraft(db, refund))!;
      expect((draft.walletPk, draft.notItemized), ("euro", 0));
      expect(draft.total, closeTo(2 * item, 1e-9));
      for (CompositeItemDraft i in draft.items) {
        expect([i.amount, i.unitPrice], [closeTo(item, 1e-9), closeTo(item / 2, 1e-9)]);
      }
      expect(await repairLinks(db), isFalse);
      expect(await repairComposites(db), isFalse);
    }

    testWidgets('a selection converts the linked ones as it converts the purchase', (tester) async {
      FinanceDatabase db = await openScheduled(tester);
      String refund = await dbRun(tester, () => setUpPurchase(db));
      List<Transaction> rows = await dbRun(tester, () => db.getTransactionsFromPk(["game"]));
      List<TransactionWallet> wallets = await dbRun(tester, () => db.select(db.wallets).get());
      changeWithLinked(
          navigatorKey.currentContext!,
          rows,
          () => db.moveWalletTransactions(
              AllWallets(list: wallets, indexedByPk: {for (TransactionWallet w in wallets) w.walletPk: w}), null, "euro",
              transactionsToMove: rows));
      await settle(tester);
      expect(find.text("2 linked transactions are on the same day."), findsOneWidget);
      await tester.tap(find.text("Update All"));
      await settle(tester);
      await dbRun(tester, () async {
        expect((await row(db, "game")).amount, closeTo(-96, 1e-9));
        await expectLinked(db, refund, 0.96, 6);
      });
    });

    for ((String, double, double, double) c in [
      ("keeps the number of the purchase keeps theirs", -480, 4.8, 30),
      ("gives the purchase another amount changes theirs in proportion", -90, 0.9, 5.63),
      ("leaves the purchase without an amount takes the current rate", 0, 0.96, 6),
    ]) {
      testWidgets('an edit that ${c.$1}', (tester) async {
        FinanceDatabase db = await openScheduled(tester);
        await dbRun(tester, () async {
          String refund = await setUpPurchase(db);
          Transaction before = await row(db, "game");
          MainChange change = MainChange.between(before, before.copyWith(walletFk: "euro", amount: c.$2));
          await change.applyTo(db, await row(db, "same"));
          await change.applyTo(db, (await itemsOf(db, refund)).first);
          await expectLinked(db, refund, c.$3, c.$4);
        });
      });
    }

    testWidgets('an itemized one with a transfer to that account stays in its own', (tester) async {
      FinanceDatabase db = await openScheduled(tester);
      await dbRun(tester, () async {
        await setUpPurchase(db);
        String refund = await addBill(db, repeats: false, items: [
          billItem("Card", 30, "games"),
          CompositeItemDraft(
              name: "Share", amount: -10, kind: CompositeItemKind.transfer, transferWalletPk: "euro"),
        ]);
        Transaction before = await row(db, "game");
        await MainChange.between(before, before.copyWith(walletFk: "euro", dateCreated: DateTime(2027, 2, 3, 9)))
            .applyTo(db, (await itemsOf(db, refund)).first);
        for (Transaction t in await itemsOf(db, refund)) {
          expect((t.walletFk, t.dateCreated), ("card", DateTime(2027, 2, 3, 9)));
        }
        expect([for (var i in await billOf(db, refund)) i.$2], [30, -10]);
      });
    });
  });

  testWidgets('a paid transaction asks nothing about its linked ones of another day', (tester) async {
    FinanceDatabase db = await openScheduled(tester);
    await dbRun(tester, () => cases[1].setUp(db, repeats: false));
    Transaction before = await dbRun(tester, () => row(db, "game"));
    offerToUpdateLinked(navigatorKey.currentContext!, [(before, before.copyWith(note: "new", amount: -90))]);
    await settle(tester);
    expect(find.text("Update Linked Transactions?"), findsNothing);
  });

  testWidgets('the question shows which transaction each linked one belongs to only for several at once', (tester) async {
    FinanceDatabase db = await openScheduled(tester);
    late AllLinks links;
    late List<Transaction> rows;
    await dbRun(tester, () async {
      for (String pk in ["game", "console"]) {
        await addRow(db, pk, -480, repeats: false);
        await addRow(db, "fee of $pk", -2, category: "fees", to: pk, repeats: false);
      }
      links = await loadAllLinks(db);
      rows = await db.getTransactionsFromPk(["game", "console"]);
    });
    await pumpExternalApp(tester, const Scaffold(), links: links);
    for (int count in [1, 2]) {
      List<Transaction> changed = rows.take(count).toList();
      changeWithLinked(navigatorKey.currentContext!, changed,
          () => db.updateDateTimeCreatedOfTransactions(changed, DateTime(2027, 2, 2 + count), keepTime: true));
      await settle(tester);
      expect(find.text("Update Linked Transactions?"), findsOneWidget);
      expect(find.byKey(const ValueKey("link-chip")), count == 1 ? findsNothing : findsWidgets);
      await tester.tap(find.text("Only Current"));
      await settle(tester);
    }
    await dismissSnackbars(tester);
  });

  testWidgets('a series that ends leaves the linked one going on without a link', (tester) async {
    FinanceDatabase db = await openScheduled(tester);
    await dbRun(tester, () async {
      await addRow(db, "game", -480, end: DateTime(2027, 2, 1));
      await addRow(db, "same", -1, to: "game", category: "fees");
      await markAsPaid(transaction: await row(db, "game"));
      expect(await db.tryGetTransactionFromPk(updatePredictableKey("game")), isNull);
      expect(mainKeyOf(await row(db, updatePredictableKey("same"))), isNull);
    });
    await dismissSnackbars(tester);
  });

  for (bool split in [true, false]) {
    testWidgets('${split ? "splitting" : "merging"} and moving in one edit asks about the linked ones', (tester) async {
      FinanceDatabase db = await openScheduled(tester);
      late Transaction before, after;
      await dbRun(tester, () async {
        DateTime moved = DateTime(2027, 2, 3, 9);
        String pk;
        if (split) {
          await addRow(db, "game", -65, repeats: false);
          await addRow(db, "fee", -1, category: "fees", to: "game", repeats: false);
          before = await row(db, "game");
          CompositeDraft draft = draftFromTransaction(before)
            ..items = [billItem("Plan", -45, "phone"), billItem("TV", -20, "tv")]
            ..date = moved;
          pk = wholeCompositeKey((await saveComposite(db, draft))!);
        } else {
          String bill = await addBill(db, repeats: false);
          await addRow(db, "fee", -1, category: "fees", to: wholeCompositeKey(bill), repeats: false);
          before = (await mainTransaction(db, wholeCompositeKey(bill)))!;
          CompositeDraft draft = (await loadCompositeDraft(db, bill))!..date = moved;
          pk = draft.items.first.transactionPk!;
          draft.items.removeLast();
          await saveComposite(db, draft);
        }
        after = (await mainTransaction(db, pk))!;
        expect(mainKeyOf(await row(db, "fee")), pk);
      });
      offerToUpdateLinked(navigatorKey.currentContext!, [(before, after)]);
      await settle(tester);
      expect(find.text("Update Linked Transactions?"), findsOneWidget);
      await tester.tap(find.text("Update All"));
      await settle(tester);
      expect((await dbRun(tester, () => row(db, "fee"))).dateCreated, DateTime(2027, 2, 3, 9));
    });
  }

  testWidgets('an itemized refund goes along as one transaction', (tester) async {
    FinanceDatabase db = await openScheduled(tester);
    late String refund;
    await dbRun(tester, () async {
      await addRow(db, "game", -480, repeats: false);
      refund = await addBill(db, repeats: false, items: [
        for (String name in ["Card", "Voucher"])
          billItem(name, 30, "games")
            ..linkedTransactionFk = "game"
            ..linkType = TransactionLinkType.refund,
      ]);
    });
    List<Transaction> rows = await dbRun(tester, () => db.getTransactionsFromPk(["game"]));
    changeWithLinked(navigatorKey.currentContext!, rows,
        () => db.updateDateTimeCreatedOfTransactions(rows, DateTime(2027, 2, 3), keepTime: true));
    await settle(tester);
    expect(find.text("1 linked transaction is on the same day."), findsOneWidget);
    await tester.tap(find.text("Update All"));
    await settle(tester);
    await dbRun(tester, () async {
      for (Transaction t in await itemsOf(db, refund)) {
        expect(t.dateCreated.day, 3);
        expect((mainKeyOf(t), t.linkType), ("game", TransactionLinkType.refund));
      }
    });
    await dismissSnackbars(tester);
  });
}
