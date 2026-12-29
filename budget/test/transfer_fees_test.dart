import 'package:budget/database/tables.dart';
import 'package:budget/pages/transferBalancePage.dart';
import 'package:budget/struct/balanceTransfer.dart';
import 'package:budget/struct/compositeTransactions.dart' show CompositeSchedule;
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/struct/upcomingTransactionsFunctions.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/navigationFramework.dart' show navigatorKey;
import 'package:budget/widgets/tappable.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart' hide Table;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/scheduled_rows.dart';
import 'helpers/settle_io.dart';
import 'helpers/widget_harness.dart';

// A transfer of 1,000 with fees on either side: saving, paying and repeating it, and the Transfer page.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await loadAppFonts();
  });

  setUp(() => loadTestSettings({
        "selectedWalletPk": "card",
        "notificationsUpcomingTransactions": false,
        "markAsPaidOnOriginalDay": true,
      }));

  Future<void> save({
    CompositeSchedule schedule = const CompositeSchedule(),
    List<TransferFee> source = const [],
    List<TransferFee> destination = const [],
  }) =>
      saveBalanceTransfer(
        legs: const BalanceTransferLegs(sourceAmount: -1000, destinationAmount: 1000),
        source: testWallets.first,
        destination: testWallets.last,
        dateTime: dueDay,
        note: "",
        sourceTitle: "Savings",
        destinationTitle: "Savings",
        schedule: schedule,
        sourceFees: source,
        destinationFees: destination,
      );

  Future<List<Transaction>> all(FinanceDatabase db) => (db.select(db.transactions)
        ..orderBy([(t) => OrderingTerm.asc(t.dateCreated), (t) => OrderingTerm.asc(t.amount)]))
      .get();

  // What a side of a transfer is, without its keys and times.
  Object sideOf(Transaction t) => (t.name, t.amount, t.walletFk, t.categoryFk, t.paid, t.type,
      t.reoccurrence, t.periodLength, t.repeatDay, t.createdAnotherFutureTransaction, t.dateCreated);

  const TransferFee sent = TransferFee(amount: 0.51, categoryPk: "fees");
  const TransferFee received = TransferFee(amount: 5, categoryPk: "phone", subCategoryPk: null);

  for ((String, List<TransferFee>, List<TransferFee>) c in [
    ("one on the side that sends", [sent], []),
    ("one on the side that receives", [], [received]),
    ("fees on both sides", [sent], [received]),
  ]) {
    testWidgets('a repeating transfer with ${c.$1} has the same sides as one without', (tester) async {
      FinanceDatabase db = await openScheduled(tester);
      await dbRun(tester, () async {
        await save(schedule: monthly(dueDay));
        List<Object> plain = [for (Transaction t in await all(db)) sideOf(t)];
        await db.delete(db.transactions).go();

        await save(schedule: monthly(dueDay), source: c.$2, destination: c.$3);
        List<Transaction> rows = await all(db);
        List<Transaction> sides = [for (Transaction t in rows) if (t.categoryFk == "0") t];
        List<Transaction> fees = [for (Transaction t in rows) if (t.categoryFk != "0") t];
        expect([for (Transaction t in sides) sideOf(t)], plain);
        expect(sides.first.pairedTransactionFk, sides.last.transactionPk);
        expect(fees, hasLength(c.$2.length + c.$3.length));
        for (Transaction fee in fees) {
          Transaction side = sides.singleWhere((t) => t.walletFk == fee.walletFk);
          expect((mainKeyOf(fee), fee.linkType), (side.transactionPk, TransactionLinkType.fee));
          expect((fee.amount, fee.categoryFk), fee.walletFk == "card" ? (-0.51, "fees") : (-5, "phone"));
          expect((fee.type, fee.reoccurrence, fee.periodLength, fee.repeatDay, fee.paid, fee.income),
              (side.type, side.reoccurrence, side.periodLength, side.repeatDay, false, false));
        }
        expect(await repairLinks(db), isFalse);

        // Paying either side pays the other side and every fee, and the next ones are like these.
        await markAsPaid(transaction: sides.last, paidAmount: 900);
        for (Transaction t in rows) {
          Transaction paid = await db.getTransactionFromPk(t.transactionPk);
          expect((paid.paid, paid.amount), (true, t.categoryFk == "0" ? t.amount.sign * 900 : t.amount));
          Transaction next = await db.getTransactionFromPk(updatePredictableKey(t.transactionPk));
          expect((next.paid, next.amount, next.dateCreated.month, next.dateCreated.day), (false, t.amount, 2, 28));
          expect(mainKeyOf(next), isLinked(t) ? updatePredictableKey(mainKeyOf(t)!) : null);
        }
        expect(await all(db), hasLength(rows.length * 2));
      });
      await dismissSnackbars(tester);
    });
  }

  testWidgets('automatic payment pays each on its own, and the next ones are linked', (tester) async {
    FinanceDatabase db = await openScheduled(tester);
    appStateSettings["automaticallyPayRepetitive"] = true;
    DateTime now = DateTime.now();
    DateTime first = DateTime(now.year, now.month, 1);
    await dbRun(tester, () async {
      await addTransfer(db, date: first);
      await addRow(db, "fee", -0.51, category: "fees", to: "out", date: first);
      await markSubscriptionsAsPaid(navigatorKey.currentContext!);
      for (String pk in ["out", "in", "fee"]) {
        expect((await db.getTransactionFromPk(pk)).paid, isTrue, reason: pk);
      }
      Transaction next = await db.getTransactionFromPk(updatePredictableKey("fee"));
      expect((next.paid, mainKeyOf(next)), (false, updatePredictableKey("out")));
      expect((await db.getTransactionFromPk(updatePredictableKey("out"))).pairedTransactionFk,
          updatePredictableKey("in"));
      expect(await db.tryGetTransactionFromPk(updatePredictableKey(updatePredictableKey("fee"))), isNull);
    });
    await dismissSnackbars(tester);
  });

  Future<void> type(WidgetTester tester, String amount) async {
    for (String key in amount.split("")) {
      await tester.tap(find.text(key).last);
      await tester.pump();
    }
    await tester.tap(find.byKey(const Key("addSuccess")));
    await settle(tester);
  }

  for (double scale in [1.0, 1.5]) {
    testWidgets('the page adds a fee and repeats, at text scale $scale', (tester) async {
      phoneScreen(tester, width: 360, height: 1500);
      FinanceDatabase db = await openTestDatabase(tester);
      await dbRun(tester, () async {
        for (String c in ["0", "fees"]) {
          await db.into(db.categories).insert(
              CategoriesCompanion.insert(categoryPk: Value(c), name: c == "0" ? "Transfer" : "Bank fees", order: 1));
        }
        if (scale != 1) {
          await addRow(db, "old", -5, category: "food", repeats: false, date: DateTime(2026));
          await addRow(db, "old fee", -1, category: "fees", to: "old", repeats: false, date: DateTime(2026));
          await addRow(db, "old transfer", -9, category: "0", repeats: false, date: DateTime(2026));
          await addRow(db, "old back", 1,
              category: "fees",
              to: "old transfer",
              type: TransactionLinkType.cashback,
              repeats: false,
              date: DateTime(2026));
        }
      });
      await pumpAndOpen(
        tester,
        (context) => openTransferBalancePage(context,
            walletFrom: testWallets.first,
            initialWalletTo: testWallets.last,
            initialAmount: 1000,
            initialTitle: "Monthly savings",
            initialDate: dueDay),
        textScale: scale,
      );
      expect(find.text("Transfer Amount"), findsOneWidget);
      Finder addFee = find.byKey(const ValueKey("transfer-add-fee"));
      Finder addRefund = find.byKey(const ValueKey("transfer-add-refund"));
      expect(addFee, findsNWidgets(2));
      expect(addRefund, findsNWidgets(2));
      expect(find.descendant(of: addFee, matching: find.byIcon(Icons.add_rounded)), findsNWidgets(2));
      await tester.tap(addFee.first);
      await settle(tester);
      expect(find.text("Enter Fee"), findsOneWidget);
      await type(tester, "0.51");
      if (scale == 1) {
        // Without an earlier fee, the category is asked for.
        await tester.tap(find
            .descendant(
                of: find.ancestor(of: find.text("Bank fees"), matching: find.byType(CategoryIcon)),
                matching: find.byType(Tappable))
            .first);
        await settle(tester);
      }
      expect(addFee, findsOneWidget);
      expect(addRefund, findsNWidgets(2));
      Finder fee = find.byKey(const ValueKey("transfer-fee-0"));
      expect(find.descendant(of: fee, matching: find.text("Bank fees")), findsOneWidget);
      expect(find.textContaining("1,000.51"), findsWidgets);
      expect(tester.takeException(), isNull);
      await tester.tap(addRefund.first);
      await settle(tester);
      expect(find.text("Enter Refund"), findsOneWidget);
      await type(tester, "2");
      if (scale == 1) {
        // No money came back for a transfer yet.
        await tester.tap(find
            .descendant(
                of: find.ancestor(of: find.text("Bank fees").last, matching: find.byType(CategoryIcon)),
                matching: find.byType(Tappable))
            .first);
        await settle(tester);
      }
      expect(addRefund, findsOneWidget);
      expect(find.textContaining("998.51"), findsWidgets);
      expect(tester.takeException(), isNull);

      await tester.tap(find.text("Repetitive"));
      await settle(tester);
      expect(find.text("Repeat every"), findsOneWidget);
      await tester.ensureVisible(find.text("Add Transaction"));
      expect(tester.takeException(), isNull);
      await tester.tap(find.text("Add Transaction"));
      await settle(tester);
      List<Transaction> rows = [
        for (Transaction t in await dbRun(tester, () => all(db)))
          if (!t.name.startsWith("old")) t
      ];
      expect([for (Transaction t in rows) (t.amount, t.walletFk, t.categoryFk, t.paid)],
          unorderedEquals([
            (-1000, "card", "0", false),
            (-0.51, "card", "fees", false),
            (2, "card", "fees", false),
            (1000, "cash", "0", false),
          ]));
      expect({for (Transaction t in rows) if (isLinked(t)) (t.amount, t.linkType, t.income)},
          {(-0.51, TransactionLinkType.fee, false), (2, TransactionLinkType.refund, true)});
      expect({for (Transaction t in rows) (t.type, t.periodLength, t.reoccurrence)},
          {(TransactionSpecialType.repetitive, 1, BudgetReoccurence.monthly)});
      expect(find.byType(TransferBalancePage), findsNothing);
      await dismissSnackbars(tester);
    });
  }

  testWidgets('the page changes and removes a fee, and takes the category of the last one', (tester) async {
    FinanceDatabase db = await openScheduled(tester);
    await dbRun(tester, () async {
      await addRow(db, "game", -480, repeats: false);
      await addRow(db, "old fee", -1, to: "game", category: "fees", repeats: false);
    });
    openTransferBalancePage(navigatorKey.currentContext!,
        walletFrom: testWallets.first,
        initialWalletTo: testWallets.last,
        initialAmount: 1000,
        initialDestinationFees: const [received]);
    await settle(tester);
    Finder addFee = find.byKey(const ValueKey("transfer-add-fee"));
    expect(addFee, findsOneWidget);
    await tester.tap(addFee);
    await settle(tester);
    await type(tester, "2");
    expect(find.descendant(of: find.byType(TransferAccountCard).first, matching: find.text("fees")),
        findsOneWidget);
    // The fee of the other account goes.
    Finder other = find.descendant(
        of: find.byType(TransferAccountCard).last, matching: find.byKey(const ValueKey("transfer-fee-0")));
    await tester.tap(find.descendant(of: other, matching: find.textContaining("5")));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey("remove-fee")));
    await settle(tester);
    expect(other, findsNothing);
    await tester.tap(find.text("Transfer Amount"));
    await settle(tester);
    List<Transaction> rows = await dbRun(tester, () => all(db));
    Transaction fee = rows.singleWhere((t) => isFee(t) && t.name != "old fee");
    expect((fee.amount, fee.categoryFk, fee.walletFk, fee.paid, fee.type), (-2, "fees", "card", true, null));
    await dismissSnackbars(tester);
  });
}
