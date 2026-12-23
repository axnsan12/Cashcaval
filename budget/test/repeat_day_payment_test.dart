import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/repeatDay.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/upcomingTransactionsFunctions.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart' hide Table;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// Paying, skipping and automatic payment of a series on the last day of the month. Data is invented.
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
        "automaticallyPayRepetitive": false,
        "automaticallyPaySubscriptions": false,
      }));

  Future<void> insert(
    FinanceDatabase db,
    String pk,
    DateTime date, {
    int? repeatDay,
    double amount = -30,
    String category = "food",
    String wallet = "card",
    String? paired,
  }) =>
      db.into(db.transactions).insert(
            TransactionsCompanion.insert(
              transactionPk: Value(pk),
              name: pk,
              amount: amount,
              note: "",
              categoryFk: category,
              walletFk: Value(wallet),
              income: Value(amount > 0),
              type: Value(TransactionSpecialType.repetitive),
              reoccurrence: Value(BudgetReoccurence.monthly),
              periodLength: Value(1),
              repeatDay: Value(repeatDay),
              paid: Value(false),
              createdAnotherFutureTransaction: Value(false),
              pairedTransactionFk: Value(paired),
              dateCreated: Value(date),
            ),
          );

  // The occurrences that are still due, oldest first.
  Future<List<Transaction>> due(FinanceDatabase db) => (db.select(db.transactions)
        ..where((t) =>
            t.createdAnotherFutureTransaction.equals(true).not() & t.paid.equals(false))
        ..orderBy([(t) => OrderingTerm.asc(t.dateCreated)]))
      .get();

  Future<FinanceDatabase> openApp(WidgetTester tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await pumpExternalApp(tester, const Scaffold());
    return db;
  }

  testWidgets('paying and skipping keep the last day of the month', (tester) async {
    FinanceDatabase db = await openApp(tester);
    List<(DateTime, int?)> seen = [];
    await dbRun(tester, () async {
      await insert(db, "rent", DateTime(2027, 1, 31, 9));
      for (int i = 0; i < 5; i++) {
        Transaction rent = (await due(db)).single;
        seen.add((rent.dateCreated, rent.repeatDay));
        // Both store today as the date of the occurrence, so it is paid long before it is due.
        await (i.isEven ? markAsPaid(transaction: rent) : markAsSkipped(transaction: rent));
      }
    });
    expect(seen, [
      (DateTime(2027, 1, 31, 9), null),
      (DateTime(2027, 2, 28, 9), 31),
      (DateTime(2027, 3, 31, 9), 31),
      (DateTime(2027, 4, 30, 9), 31),
      (DateTime(2027, 5, 31, 9), 31),
    ]);
    await dismissSnackbars(tester);
  });

  testWidgets('a series on the 30th comes back to it after February', (tester) async {
    FinanceDatabase db = await openApp(tester);
    await dbRun(tester, () async {
      await insert(db, "rent", DateTime(2027, 1, 30, 9));
      await markAsPaid(transaction: (await due(db)).single);
      Transaction february = (await due(db)).single;
      expect((february.dateCreated, february.repeatDay), (DateTime(2027, 2, 28, 9), 30));
      await markAsPaid(transaction: february);
      Transaction march = (await due(db)).single;
      expect((march.dateCreated, march.repeatDay), (DateTime(2027, 3, 30, 9), followsDate));
    });
    await dismissSnackbars(tester);
  });

  testWidgets('a date changed in bulk moves the series', (tester) async {
    FinanceDatabase db = await openApp(tester);
    await dbRun(tester, () async {
      await insert(db, "rent", DateTime(2027, 2, 28, 9), repeatDay: 31);
      await db.updateDateTimeCreatedOfTransactions(await due(db), DateTime(2027, 3, 1),
          keepTime: true);
      Transaction moved = (await due(db)).single;
      expect(moved.dateCreated, DateTime(2027, 3, 1, 9));
      await markAsPaid(transaction: moved);
      Transaction next = (await due(db)).single;
      expect((next.dateCreated, next.repeatDay), (DateTime(2027, 4, 1, 9), followsDate));
    });
    await dismissSnackbars(tester);
  });

  testWidgets('paying late does not move the series', (tester) async {
    FinanceDatabase db = await openApp(tester);
    DateTime now = DateTime.now();
    DateTime lastDay(int monthsFromNow) => DateTime(now.year, now.month + monthsFromNow + 1, 0, 9);
    await dbRun(tester, () async {
      await insert(db, "rent", lastDay(-3), repeatDay: 31);
      await markAsPaid(transaction: (await due(db)).single);
      Transaction next = (await due(db)).single;
      expect((next.dateCreated, next.repeatDay), (lastDay(-2), 31));
      // The paid one is dated today, and changing it later leaves the series alone.
      Transaction paid = await db.getTransactionFromPk("rent");
      expect(DateUtils.dateOnly(paid.dateCreated), DateUtils.dateOnly(now));
      await db.updateDateTimeCreatedOfTransactions([paid], DateTime(2026, 1, 5));
      expect((await due(db)).single.dateCreated, lastDay(-2));
    });
    await dismissSnackbars(tester);
  });

  testWidgets('a new date on one half of a transfer moves both', (tester) async {
    FinanceDatabase db = await openApp(tester);
    await dbRun(tester, () async {
      await db.into(db.categories).insert(
          CategoriesCompanion.insert(categoryPk: Value("0"), name: "Transfer", order: 1));
      await insert(db, "in", DateTime(2027, 2, 28, 9, 0, 31),
          repeatDay: 31, amount: 100, category: "0", wallet: "cash");
      await insert(db, "out", DateTime(2027, 2, 28, 9, 0, 30),
          repeatDay: 31, amount: -100, category: "0", paired: "in");
      Transaction before = await db.getTransactionFromPk("out");
      DateTime date = DateTime(2027, 3, 10, 9, 0, 30);
      // What the add page saves for the edited half, and what "Update Both" makes of the other one.
      Transaction edited = before.copyWith(
        dateCreated: date,
        repeatDay: Value(repeatDayToStore(
          type: before.type,
          reoccurrence: before.reoccurrence,
          date: date,
          repeatDay: chosenRepeatDayOf(before),
        )),
      );
      await db.updateCloselyRelatedBalanceTransfer(
          testAllWallets, edited, await db.getTransactionFromPk("in"),
          editedLegBefore: before);
      await db.createOrUpdateTransaction(edited);
      for (DateTime expected in [DateTime(2027, 3, 10), DateTime(2027, 4, 10)]) {
        List<Transaction> legs = await due(db);
        expect(legs.map((t) => (DateUtils.dateOnly(t.dateCreated), t.amount)),
            [(expected, -100), (expected, 100)]);
        await markAsPaid(transaction: legs.first);
      }
    });
    await dismissSnackbars(tester);
  });

  testWidgets('both halves of a transfer keep the same date', (tester) async {
    FinanceDatabase db = await openApp(tester);
    await dbRun(tester, () async {
      await db.into(db.categories).insert(
          CategoriesCompanion.insert(categoryPk: Value("0"), name: "Transfer", order: 1));
      await insert(db, "in", DateTime(2027, 1, 31, 9, 0, 31),
          amount: 100, category: "0", wallet: "cash");
      await insert(db, "out", DateTime(2027, 1, 31, 9, 0, 30),
          amount: -100, category: "0", paired: "in");
      for (DateTime expected in [
        DateTime(2027, 1, 31),
        DateTime(2027, 2, 28),
        DateTime(2027, 3, 31),
        DateTime(2027, 4, 30),
      ]) {
        List<Transaction> legs = await due(db);
        expect(legs.map((t) => t.amount), [-100, 100]);
        for (Transaction leg in legs) {
          expect(DateUtils.dateOnly(leg.dateCreated), expected);
        }
        await markAsPaid(transaction: legs.first);
      }
    });
    await dismissSnackbars(tester);
  });

  testWidgets('automatic payment walks every last day up to today', (tester) async {
    FinanceDatabase db = await openApp(tester);
    appStateSettings["automaticallyPayRepetitive"] = true;
    DateTime now = DateTime.now();
    DateTime lastDay(int monthsFromNow) => DateTime(now.year, now.month + monthsFromNow + 1, 0, 9);
    await dbRun(tester, () async {
      await insert(db, "rent", lastDay(-8), repeatDay: 31);
      await markSubscriptionsAsPaid(navigatorKey.currentContext!);
      List<Transaction> rows = await (db.select(db.transactions)
            ..orderBy([(t) => OrderingTerm.asc(t.dateCreated)]))
          .get();
      expect(rows.map((t) => t.dateCreated),
          [for (int i = 0; i < rows.length; i++) lastDay(i - 8)]);
      expect(rows.length, greaterThanOrEqualTo(9));
      expect(rows.last.paid, isFalse);
      expect(rows.last.dateCreated.isAfter(now), isTrue);
      expect(rows.take(rows.length - 1).every((t) => t.paid), isTrue);
    });
    await dismissSnackbars(tester);
  });
}
