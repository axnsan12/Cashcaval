import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositePayments.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/struct/upcomingTransactionsFunctions.dart';
import 'package:budget/widgets/navigationFramework.dart' show navigatorKey;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/scheduled_rows.dart';
import 'helpers/widget_harness.dart';

// Paying, skipping and undoing an itemized transaction that repeats, and the end of its series.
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

  const List<(String, double, String)> scheduled = [("Plan", -45, "phone"), ("TV", -20, "tv")];

  Future<Transaction> firstItem(FinanceDatabase db, String pk) async => (await itemsOf(db, pk)).first;

  group('what was paid', () {
    CompositeDraft draft({double? total, List<CompositeItemDraft>? items}) => CompositeDraft(
          name: "Bill",
          walletPk: "card",
          date: dueDay,
          total: total,
          items: items ?? [billItem("Plan", -45, "phone"), billItem("TV", -20, "tv")],
        );
    List<double> amounts(CompositeDraft d) => [for (CompositeItemDraft i in d.items) i.amount];

    test('more than the items is left for a rest', () {
      CompositeDraft d = draft();
      applyPaidTotal(d, -66.2);
      expect(amounts(d), [-45, -20]);
      expect([d.total, d.notItemized], [-66.2, closeTo(-1.2, 1e-9)]);
    });

    test('less comes out of the largest item, and never turns an amount around', () {
      CompositeDraft d = draft();
      applyPaidTotal(d, -63);
      expect(amounts(d), [-43, -20]);
      d = draft();
      applyPaidTotal(d, -10);
      expect(amounts(d), [0, -10]);
    });

    test('the rest takes a difference, and only what it lacks comes out of an item', () {
      CompositeDraft d = draft(total: -75);
      expect(d.notItemized, -10);
      applyPaidTotal(d, -80);
      expect([d.total, d.notItemized], [-80, -15]);
      d = draft(total: -75);
      applyPaidTotal(d, -70);
      expect([...amounts(d), d.notItemized], [-45, -20, -5]);
    });

    test('an item with a quantity gets a new price for one', () {
      CompositeDraft d = draft(items: [
        billItem("Data", -40, "phone")
          ..quantity = 4
          ..unitPrice = 10,
      ]);
      applyPaidTotal(d, -30);
      expect([...amounts(d), d.items.single.unitPrice], [-30, 7.5]);
    });
  });

  for ((String, double?, List<(String, double, String)>) c in [
    ("the scheduled amounts", null, scheduled),
    ("more, which becomes a rest", -66.2, [...scheduled, ("", -1.2, "phone")]),
    ("less, which the largest item takes", -63, [("Plan", -43, "phone"), ("TV", -20, "tv")]),
  ]) {
    testWidgets('paying a bill with ${c.$1}, and the next one is as scheduled', (tester) async {
      FinanceDatabase db = await openScheduled(tester);
      await dbRun(tester, () async {
        String pk = await addBill(db);
        await markAsPaid(transaction: await firstItem(db, pk), paidAmount: c.$2);
        expect(await billOf(db, pk), c.$3);
        for (Transaction t in await itemsOf(db, pk)) {
          expect((t.paid, t.createdAnotherFutureTransaction, t.dateCreated, t.originalDateDue),
              (true, true, dueDay, dueDay));
        }
        String next = updatePredictableKey(pk);
        expect(await billOf(db, next), scheduled);
        for (Transaction t in await itemsOf(db, next)) {
          expect((t.paid, t.skipPaid, t.createdAnotherFutureTransaction, t.dateCreated),
              (false, false, false, DateTime(2027, 2, 28, 9)));
          expect(t.type, TransactionSpecialType.repetitive);
        }
        expect((await mainTransaction(db, wholeCompositeKey(next)))!.name, "Phone bill");
        expect(await repairComposites(db), isFalse);
      });
      await dismissSnackbars(tester);
    });
  }

  testWidgets('amounts entered for items count for this payment only', (tester) async {
    FinanceDatabase db = await openScheduled(tester);
    await dbRun(tester, () async {
      String pk = await addBill(db);
      Transaction tv = (await itemsOf(db, pk)).last;
      await markAsPaid(transaction: tv, itemAmounts: {tv.transactionPk: -21.2});
      expect(await billOf(db, pk), [("Plan", -45, "phone"), ("TV", -21.2, "tv")]);
      expect(await billOf(db, updatePredictableKey(pk)), scheduled);
    });
    await dismissSnackbars(tester);
  });

  testWidgets('the kept total stays the scheduled one in the next bill', (tester) async {
    FinanceDatabase db = await openScheduled(tester);
    await dbRun(tester, () async {
      String pk = await addBill(db, items: [billItem("Rent", -1700, "phone"), billItem("", -150, "phone")], total: -1850);
      await markAsPaid(transaction: await firstItem(db, pk), paidAmount: -1862.4);
      expect([for (var i in await billOf(db, pk)) i.$2], [-1700, -162.4]);
      expect([for (var i in await billOf(db, updatePredictableKey(pk))) i.$2], [-1700, -150]);
      expect((await loadCompositeDraft(db, updatePredictableKey(pk)))!.total, -1850);
    });
    await dismissSnackbars(tester);
  });

  testWidgets('a skipped bill counts nothing and goes on', (tester) async {
    FinanceDatabase db = await openScheduled(tester);
    await dbRun(tester, () async {
      String pk = await addBill(db);
      await markAsSkipped(transaction: await firstItem(db, pk));
      expect([for (Transaction t in await itemsOf(db, pk)) (t.paid, t.skipPaid)], List.filled(2, (false, true)));
      expect(await billOf(db, updatePredictableKey(pk)), scheduled);
    });
    await dismissSnackbars(tester);
  });

  testWidgets('undoing a payment brings back the amounts and takes the next bill away', (tester) async {
    FinanceDatabase db = await openScheduled(tester);
    await dbRun(tester, () async {
      String pk = await addBill(db);
      OccurrencePayment payment =
          await markAsPaid(transaction: await firstItem(db, pk), paidAmount: -66.2);
      // A change made in the meantime stays.
      CompositeDraft draft = (await loadCompositeDraft(db, pk))!..name = "Phone";
      await saveComposite(db, draft);
      await undoPayment(payment);
      expect(await billOf(db, pk), scheduled);
      expect((await mainTransaction(db, wholeCompositeKey(pk)))!.name, "Phone");
      expect((await firstItem(db, pk)).createdAnotherFutureTransaction, isFalse);
      expect(await db.select(db.transactions).get(), hasLength(2));
      expect(await db.select(db.compositeTransactions).get(), hasLength(1));
      // Paying again adds the next one again.
      await markAsPaid(transaction: await firstItem(db, pk));
      expect(await billOf(db, updatePredictableKey(pk)), scheduled);
    });
    await dismissSnackbars(tester);
  });

  testWidgets('undoing keeps a next bill that was paid in the meantime', (tester) async {
    FinanceDatabase db = await openScheduled(tester);
    await dbRun(tester, () async {
      String pk = await addBill(db);
      OccurrencePayment payment = await markAsPaid(transaction: await firstItem(db, pk));
      String next = updatePredictableKey(pk);
      await markAsPaid(transaction: await firstItem(db, next));
      await undoPayment(payment);
      expect((await firstItem(db, pk)).paid, isFalse);
      expect((await firstItem(db, next)).paid, isTrue);
      await markAsPaid(transaction: await firstItem(db, pk));
      expect(await db.select(db.compositeTransactions).get(), hasLength(3));
    });
    await dismissSnackbars(tester);
  });

  testWidgets('a bill ends on its end date, counted from the day it was due', (tester) async {
    FinanceDatabase db = await openScheduled(tester);
    await dbRun(tester, () async {
      String pk = await addBill(db, end: DateTime(2027, 2, 28));
      await markAsPaid(transaction: await firstItem(db, pk));
      String second = updatePredictableKey(pk);
      expect(await billOf(db, second), scheduled);
      OccurrencePayment last = await markAsPaid(transaction: await firstItem(db, second));
      expect(last.addedComposites, isEmpty);
      expect(await db.select(db.compositeTransactions).get(), hasLength(2));
    });
    await dismissSnackbars(tester);
  });

  testWidgets('a transfer item moves its amount with each payment', (tester) async {
    FinanceDatabase db = await openScheduled(tester);
    await dbRun(tester, () async {
      String pk = await addBill(db, items: [
        billItem("My share", -15, "tv"),
        CompositeItemDraft(
            name: "Friends", amount: -45, kind: CompositeItemKind.transfer, transferWalletPk: "cash"),
      ]);
      Future<Transaction> legOf(String composite) async =>
          (await db.getTransactionFromPk((await itemsOf(db, composite)).last.pairedTransactionFk!));
      Transaction leg = await legOf(pk);
      expect((leg.amount, leg.paid, leg.type), (45, false, TransactionSpecialType.repetitive));
      // The circle of the row in the other account pays the whole bill.
      await markAsPaid(transaction: leg);
      expect([for (Transaction t in await itemsOf(db, pk)) t.paid], [true, true]);
      expect((await legOf(pk)).paid, isTrue);
      Transaction nextLeg = await legOf(updatePredictableKey(pk));
      expect((nextLeg.amount, nextLeg.paid, nextLeg.walletFk), (45, false, "cash"));
      expect(await repairComposites(db), isFalse);
    });
    await dismissSnackbars(tester);
  });

  group('an amount of 0', () {
    // Pays a bill with other amounts for some items, by their place. Checks that every item keeps its direction and
    // every link its rows, that the next bill is as scheduled, and that Undo brings everything back.
    Future<void> payAndUndo(
      WidgetTester tester, {
      required List<CompositeItemDraft> items,
      double? total,
      Map<int, double> amounts = const {},
      double? paidTotal,
      Map<int, TransactionLinkType> back = const {},
      TransactionLinkType? wholeBack,
      required List<double> paid,
    }) async {
      FinanceDatabase db = await openScheduled(tester);
      await dbRun(tester, () async {
        String pk = await addBill(db, items: items, total: total);
        List<Transaction> before = await itemsOf(db, pk);
        // The other side of each transfer item comes after the items.
        Future<List<(String, double, bool, bool)>> rows() async => [
              for (Transaction t in before)
                for (String key in [t.transactionPk, ?t.pairedTransactionFk])
                  if (await db.tryGetTransactionFromPk(key) case Transaction row)
                    (row.transactionPk, row.amount, row.income, row.paid)
            ];
        List<(String, double, bool, bool)> scheduledRows = await rows();
        List<bool> directions = [for (var r in scheduledRows) r.$3];
        for (MapEntry<int, TransactionLinkType> link in back.entries) {
          Transaction main = before[link.key];
          await addRow(db, "back-${link.key}", main.income ? -1 : 1, to: main.transactionPk, type: link.value);
        }
        if (wholeBack != null) {
          bool income = (await mainTransaction(db, wholeCompositeKey(pk)))!.income;
          await addRow(db, "back", income ? -1 : 1, to: wholeCompositeKey(pk), type: wholeBack);
        }
        Future<List<String?>> links() async => [
              for (int place in back.keys) mainKeyOf(await db.getTransactionFromPk("back-$place")),
              if (wholeBack != null) mainKeyOf(await db.getTransactionFromPk("back")),
            ];
        List<String?> scheduledLinks = await links();
        expect(scheduledLinks, everyElement(isNotNull));

        Future<void> check(String when) async {
          expect([for (var r in await rows()) r.$3], directions, reason: when);
          expect(await repairLinks(db), isFalse, reason: when);
          expect(await repairComposites(db), isFalse, reason: when);
          expect(await links(), scheduledLinks, reason: when);
        }

        List<(String, double, String)> scheduled = await billOf(db, pk);
        OccurrencePayment payment = await markAsPaid(
          transaction: before.first,
          paidAmount: paidTotal,
          itemAmounts: paidTotal != null
              ? null
              : {for (var a in amounts.entries) before[a.key].transactionPk: a.value},
        );
        expect([for (var i in await billOf(db, pk)) i.$2], paid);
        expect([for (Transaction t in await itemsOf(db, pk)) t.transactionPk],
            [for (Transaction t in before) t.transactionPk]);
        await check("paid");
        String next = updatePredictableKey(pk);
        expect(await billOf(db, next), scheduled);
        expect([for (Transaction t in await itemsOf(db, next)) t.income], [for (Transaction t in before) t.income]);

        // Saving the paid bill again leaves it as it is.
        await saveComposite(db, (await loadCompositeDraft(db, pk))!);
        expect([for (var i in await billOf(db, pk)) i.$2], paid);

        await undoPayment(payment);
        expect(await rows(), scheduledRows);
        expect((await loadCompositeDraft(db, pk))!.total, total);
        await check("undone");
      });
      await dismissSnackbars(tester);
    }

    CompositeItemDraft shared(double amount) => CompositeItemDraft(
        name: "Friends", amount: amount, kind: CompositeItemKind.transfer, transferWalletPk: "cash");

    testWidgets('a discount stays money that came in', (tester) => payAndUndo(
          tester,
          items: [billItem("Plan", -45, "phone"), billItem("Discount", 0.97, "phone")],
          amounts: {1: 0},
          back: {0: TransactionLinkType.refund, 1: TransactionLinkType.refund},
          wholeBack: TransactionLinkType.cashback,
          paid: [-45, 0],
        ));

    testWidgets('a bill paid with 0 stays an expense', (tester) => payAndUndo(
          tester,
          items: [billItem("Plan", -45, "phone"), billItem("TV", -20, "tv"), billItem("Discount", 0.97, "phone")],
          paidTotal: 0,
          back: {0: TransactionLinkType.refund},
          wholeBack: TransactionLinkType.refund,
          paid: [0, -0.97, 0.97],
        ));

    testWidgets('an income paid with 0 stays an income', (tester) => payAndUndo(
          tester,
          items: [billItem("Salary", 5000, "phone"), billItem("Bonus", 300, "tv")],
          amounts: {0: 0, 1: 0},
          back: {1: TransactionLinkType.refund},
          wholeBack: TransactionLinkType.refund,
          paid: [0, 0],
        ));

    testWidgets('a transfer into the account keeps its direction', (tester) => payAndUndo(
          tester,
          items: [billItem("Plan", -45, "phone"), shared(15), shared(-5)],
          amounts: {1: 0, 2: 0},
          paid: [-45, 0, 0],
        ));

    testWidgets('an income item that is scheduled at 0 takes an amount', (tester) => payAndUndo(
          tester,
          items: [
            billItem("Salary", 5000, "phone"),
            CompositeItemDraft(name: "Bonus", amount: 0, kind: CompositeItemKind.income, categoryPk: "tv"),
          ],
          amounts: {1: 300},
          back: {1: TransactionLinkType.refund},
          paid: [5000, 300],
        ));

    testWidgets('a rest that nothing is left for stays, so the bill stays itemized', (tester) => payAndUndo(
          tester,
          items: [billItem("Rent", -1700, "phone"), billItem("", -150, "phone")],
          total: -1850,
          paidTotal: -1700,
          back: {1: TransactionLinkType.refund},
          paid: [-1700, 0],
        ));

    testWidgets('a rest at 0 stays between other items too', (tester) => payAndUndo(
          tester,
          items: [billItem("Rent", -1700, "phone"), billItem("", -150, "phone"), billItem("Water", -50, "tv")],
          total: -1900,
          amounts: {1: 0},
          paid: [-1700, 0, -50],
        ));

    testWidgets('less than the items lack empties the rest first', (tester) => payAndUndo(
          tester,
          items: [billItem("Rent", -1700, "phone"), billItem("", -150, "phone")],
          total: -1850,
          paidTotal: 0,
          paid: [0, 0],
        ));

    testWidgets('a rest that is scheduled at 0 is in the next bill too', (tester) async {
      FinanceDatabase db = await openScheduled(tester);
      await dbRun(tester, () async {
        String pk = await addBill(db, items: [billItem("Rent", -1700, "phone"), billItem("", -150, "phone")], total: -1850);
        CompositeDraft draft = (await loadCompositeDraft(db, pk))!;
        applyPaidTotal(draft, -1700);
        await saveComposite(db, draft, keepEmptyRest: true);
        await markAsPaid(transaction: await firstItem(db, pk), paidAmount: -1750);
        expect([for (var i in await billOf(db, pk)) i.$2], [-1700, -50]);
        expect([for (var i in await billOf(db, updatePredictableKey(pk))) i.$2], [-1700, 0]);
      });
      await dismissSnackbars(tester);
    });
  });

  testWidgets('automatic payment catches up with several missed bills', (tester) async {
    FinanceDatabase db = await openScheduled(tester);
    appStateSettings["automaticallyPayRepetitive"] = true;
    DateTime now = DateTime.now();
    // Due on the first of the month, two months ago.
    DateTime first = DateTime(now.year, now.month - 2, 1, 0, 0);
    await dbRun(tester, () async {
      String pk = await addBill(db, date: first);
      await addRow(db, "cashback", 1, date: first, to: wholeCompositeKey(pk), type: TransactionLinkType.cashback);
      await markSubscriptionsAsPaid(navigatorKey.currentContext!);
      List<String> pks = [pk];
      for (int i = 0; i < 3; i++) {
        pks.add(updatePredictableKey(pks.last));
      }
      expect([for (String k in pks) (await firstItem(db, k)).paid], [true, true, true, false]);
      expect([for (String k in pks) (await firstItem(db, k)).dateCreated],
          [for (int i = 0; i < 4; i++) DateTime(first.year, first.month + i, 1)]);
      String back = "cashback";
      for (String k in pks) {
        Transaction t = await db.getTransactionFromPk(back);
        expect(mainKeyOf(t), wholeCompositeKey(k));
        back = updatePredictableKey(back);
      }
    });
    await dismissSnackbars(tester);
  });
}
