import 'package:budget/database/tables.dart';
import 'package:budget/database/transferLinks.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/upcomingTransactionsFunctions.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart' hide Table;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// A repeating transaction without an end date goes on until its goal or loan is reached. Data is
// invented.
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
        "canShowTransactionActionButtonTip": false,
        "notificationsUpcomingTransactions": false,
        "automaticallyPaySubscriptions": false,
        "longTermLoansDifferenceFeature": true,
      }));

  Future<FinanceDatabase> openApp(WidgetTester tester, {AllWallets? allWallets}) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await pumpExternalApp(tester, const Scaffold(), allWallets: allWallets);
    return db;
  }

  Future<void> insertObjective(
    FinanceDatabase db, {
    ObjectiveType type = ObjectiveType.goal,
    required double amount,
    required bool income,
    String wallet = "card",
  }) =>
      db.into(db.objectives).insert(ObjectivesCompanion.insert(
            objectivePk: Value("target"),
            type: Value(type),
            name: "Target",
            amount: amount,
            order: 0,
            income: Value(income),
            walletFk: Value(wallet),
          ));

  // Adds a row of the goal or loan "target": a monthly one that is due, or a paid one.
  Future<void> insertRow(
    FinanceDatabase db,
    String pk,
    double amount, {
    bool loan = false,
    bool inTarget = true,
    bool paid = false,
    String wallet = "card",
    String category = "food",
    String? paired,
    DateTime? date,
    DateTime? endDate,
  }) =>
      db.into(db.transactions).insert(TransactionsCompanion.insert(
            transactionPk: Value(pk),
            name: pk,
            amount: amount,
            note: "",
            categoryFk: category,
            walletFk: Value(wallet),
            income: Value(amount > 0),
            paid: Value(paid),
            type: Value(paid ? null : TransactionSpecialType.repetitive),
            reoccurrence: Value(paid ? null : BudgetReoccurence.monthly),
            periodLength: Value(paid ? null : 1),
            createdAnotherFutureTransaction: Value(paid ? null : false),
            objectiveFk: Value(inTarget && !loan ? "target" : null),
            objectiveLoanFk: Value(inTarget && loan ? "target" : null),
            pairedTransactionFk: Value(paired),
            endDate: Value(endDate),
            dateCreated: Value(date ?? DateTime(2027, 1, 10, 9, 0, amount > 0 ? 31 : 30)),
          ));

  Future<List<Transaction>> due(FinanceDatabase db) => (db.select(db.transactions)
        ..where((t) => t.paid.equals(false) & t.skipPaid.equals(false))
        ..orderBy([(t) => OrderingTerm.asc(t.amount)]))
      .get();

  // Pays the series until it ends, at most `limit` times, and returns the number of payments.
  Future<int> payments(FinanceDatabase db, {int limit = 12}) async {
    for (int i = 0; i < limit; i++) {
      List<Transaction> open = await due(db);
      if (open.isEmpty) return i;
      await markAsPaid(transaction: open.first);
    }
    return limit;
  }

  String? lastTitle() => snackbarKey.currentState!.currentQueue.last.title;

  for ((String, bool, double, double, int) goal in [
    ("an income goal", true, 100, 40, 3),
    ("an expense goal", false, 100, -40, 3),
    ("a goal met exactly", true, 80, 40, 2),
    // Seven times 0.1 adds up to slightly less than 0.7.
    ("a goal of many small payments", true, 0.7, 0.1, 7),
    ("a goal of 0", true, 0, 40, 12),
  ]) {
    testWidgets("${goal.$1} ends the series after ${goal.$5} payments", (tester) async {
      FinanceDatabase db = await openApp(tester);
      await dbRun(tester, () async {
        await insertObjective(db, amount: goal.$3, income: goal.$2);
        await insertRow(db, "row", goal.$4);
        expect(await payments(db), goal.$5);
      });
      expect(lastTitle(), goal.$5 == 12 ? startsWith("Deposited") : "Goal reached!");
      await dismissSnackbars(tester);
    });
  }

  testWidgets("a goal in another currency compares converted amounts", (tester) async {
    appStateSettings["customCurrencyAmounts"] = {"eur": 0.8, "ron": 4.0};
    TransactionWallet euro = testWallets.last.copyWith(currency: Value("eur"));
    FinanceDatabase db = await openApp(tester,
        allWallets: AllWallets(
          list: [testWallets.first, euro],
          indexedByPk: {"card": testWallets.first, "cash": euro},
        ));
    await dbRun(tester, () async {
      // 20 euro are 100 lei.
      await insertObjective(db, amount: 20, income: true, wallet: "cash");
      await insertRow(db, "row", 40);
      expect(await payments(db), 3);
    });
    await dismissSnackbars(tester);
  });

  testWidgets("a skipped occurrence doesn't count, and an end date replaces the goal",
      (tester) async {
    FinanceDatabase db = await openApp(tester);
    await dbRun(tester, () async {
      await insertObjective(db, amount: 50, income: true);
      await insertRow(db, "row", 50);
      await markAsSkipped(transaction: (await due(db)).single);
      expect((await due(db)).single.transactionPk, "row::predict::1");
      expect(await payments(db), 1);
      await insertRow(db, "dated", 50, endDate: DateTime(2027, 3, 10));
      expect(await payments(db), 3);
    });
    expect(lastTitle(), "End Date Reached");
    await dismissSnackbars(tester);
  });

  // Money lent is collected with income, and money borrowed is paid back with expenses.
  for (bool lent in [true, false]) {
    testWidgets("a loan that is ${lent ? "collected" : "paid back"} ends the series",
        (tester) async {
      FinanceDatabase db = await openApp(tester);
      double sign = lent ? 1 : -1;
      await dbRun(tester, () async {
        await insertObjective(db, type: ObjectiveType.loan, amount: 20, income: lent);
        await insertRow(db, "initial", -100 * sign, loan: true, paid: true);
        await insertRow(db, "row", 60 * sign, loan: true);
        // The loan's page adds its own amount of 20 to the 100.
        expect(await payments(db), 2);
      });
      expect(lastTitle(), "Loan Accomplished");
      await dismissSnackbars(tester);
    });
  }

  testWidgets("a loan that only tracks a balance never ends the series", (tester) async {
    FinanceDatabase db = await openApp(tester);
    await dbRun(tester, () async {
      await insertObjective(db, type: ObjectiveType.loan, amount: -1, income: true);
      await insertRow(db, "initial", -50, loan: true, paid: true);
      await insertRow(db, "row", 50, loan: true);
      expect(await payments(db, limit: 3), 3);
    });
    await dismissSnackbars(tester);
  });

  Future<void> insertTransfer(FinanceDatabase db, {DateTime? date}) async {
    await db.into(db.categories).insert(
        CategoriesCompanion.insert(categoryPk: Value("0"), name: "Transfer", order: 1));
    await insertRow(db, "in", 60, wallet: "cash", category: "0", date: date);
    await insertRow(db, "out", -60, inTarget: false, category: "0", paired: "in", date: date);
  }

  for (String paidLeg in ["in", "out"]) {
    testWidgets("a goal on one leg of a transfer ends both, paid from the '$paidLeg' leg",
        (tester) async {
      FinanceDatabase db = await openApp(tester);
      await dbRun(tester, () async {
        await insertObjective(db, amount: 100, income: true);
        await insertTransfer(db);
        for (int left in [2, 0]) {
          await markAsPaid(
              transaction: (await due(db)).singleWhere((t) => t.transactionPk.startsWith(paidLeg)));
          expect(await due(db), hasLength(left));
        }
      });
      expect(lastTitle(), "Goal reached!");
      await dismissSnackbars(tester);
    });
  }

  testWidgets("automatic payment stops both legs of a transfer at the goal", (tester) async {
    FinanceDatabase db = await openApp(tester);
    appStateSettings["automaticallyPayRepetitive"] = true;
    DateTime now = DateTime.now();
    await dbRun(tester, () async {
      await insertObjective(db, amount: 150, income: true);
      await insertTransfer(db, date: DateTime(now.year, now.month - 8, 3, 9));
      await markSubscriptionsAsPaid(navigatorKey.currentContext!);
      List<Transaction> rows = await db.select(db.transactions).get();
      expect(rows.every((t) => t.paid), isTrue);
      expect(rows.where((t) => t.income), hasLength(3));
      expect(rows.where((t) => !t.income), hasLength(3));
      expect({
        for (Transaction t in rows)
          if (!t.income) t.transactionPk: t.pairedTransactionFk
      }, {
        "out": "in",
        "out::predict::1": "in::predict::1",
        "out::predict::2": "in::predict::2",
      });
    });
    await dismissSnackbars(tester);
  });

  testWidgets("automatic payment ends both legs of an old transfer that the upgrade linked", (tester) async {
    FinanceDatabase db = await openApp(tester);
    appStateSettings["automaticallyPayRepetitive"] = true;
    DateTime now = DateTime.now();
    DateTime date = DateTime(now.year, now.month - 8, 3, 9);
    await dbRun(tester, () async {
      await insertObjective(db, amount: 150, income: true);
      // Another transfer in the same minute, without a goal. It goes on.
      await insertRow(db, "other-in", 25, wallet: "cash", category: "0", inTarget: false, date: date);
      await insertRow(db, "other-out", -25, category: "0", inTarget: false, date: date);
      await insertTransfer(db, date: date);
      await db.customStatement("UPDATE transactions SET paired_transaction_fk = NULL");
      expect(await linkTransfersByTime(db), 2);
      await markSubscriptionsAsPaid(navigatorKey.currentContext!);
      List<Transaction> rows = await db.select(db.transactions).get();
      expect(rows.where((t) => t.amount == 60 && t.paid), hasLength(3));
      expect(rows.where((t) => t.amount == -60 && t.paid), hasLength(3));
      expect((await due(db)).map((t) => t.amount), [-25, 25]);
      // Each leg names the one of its own transfer.
      Map<String, double> amounts = {for (Transaction t in rows) t.transactionPk: t.amount};
      for (Transaction t in rows) {
        if (t.pairedTransactionFk != null) expect(amounts[t.pairedTransactionFk], -t.amount);
      }
    });
    await dismissSnackbars(tester);
  });

  // Runs `pay` for the two legs of a transfer that are due on different days, `first` before the other
  // one, until neither is left or `limit` occurrences went by. Returns the payments of each leg.
  Future<(int incoming, int outgoing)> payOnDifferentDays(
    FinanceDatabase db,
    String first,
    Future<void> Function(Transaction leg) pay, {
    int limit = 6,
  }) async {
    for (int i = 0; i < limit; i++) {
      for (String leg in [first, first == "in" ? "out" : "in"]) {
        Transaction? open =
            (await due(db)).where((t) => t.transactionPk.startsWith(leg)).firstOrNull;
        if (open != null) await pay(open);
      }
      // Both legs go on, or neither does.
      expect((await due(db)).length, anyOf(0, 2), reason: "$first first, occurrence $i");
    }
    List<Transaction> rows = await db.select(db.transactions).get();
    return (
      rows.where((t) => t.income && t.paid).length,
      rows.where((t) => !t.income && t.paid).length
    );
  }

  // Lets automatic payment pay only `leg`, as if just its day had come.
  Future<void> payAutomatically(FinanceDatabase db, Transaction leg) async {
    DateTime now = DateTime.now();
    for (Transaction t in await due(db)) {
      int days = t.transactionPk == leg.transactionPk ? -1 : 5;
      await (db.update(db.transactions)..where((r) => r.transactionPk.equals(t.transactionPk)))
          .write(TransactionsCompanion(
              dateCreated: Value(DateTime(now.year, now.month, now.day + days, 9))));
    }
    await markSubscriptionsAsPaid(navigatorKey.currentContext!);
    expect((await db.getTransactionFromPk(leg.transactionPk)).paid, isTrue);
  }

  for (String first in ["in", "out"]) {
    testWidgets("legs due on different days end together, the '$first' leg first", (tester) async {
      FinanceDatabase db = await openApp(tester);
      appStateSettings["automaticallyPayRepetitive"] = true;
      await dbRun(tester, () async {
        await insertObjective(db, amount: 100, income: true);
        await insertTransfer(db);
        expect(await payOnDifferentDays(db, first, (leg) => payAutomatically(db, leg)), (2, 2));
      });
      await dismissSnackbars(tester);
    });

    testWidgets("a loan ends legs due on different days together, the '$first' leg first",
        (tester) async {
      FinanceDatabase db = await openApp(tester);
      appStateSettings["automaticallyPayRepetitive"] = true;
      await dbRun(tester, () async {
        await insertObjective(db, type: ObjectiveType.loan, amount: 0, income: true);
        await insertRow(db, "lent", -100, loan: true, paid: true);
        await insertTransfer(db);
        await (db.update(db.transactions)..where((t) => t.transactionPk.equals("in"))).write(
            const TransactionsCompanion(
                objectiveFk: Value(null), objectiveLoanFk: Value("target")));
        (int, int) paid =
            await payOnDifferentDays(db, first, (leg) => payAutomatically(db, leg));
        // The row that was lent is an outgoing one too.
        expect(paid, (2, 3));
      });
      await dismissSnackbars(tester);
    });

    testWidgets("the second leg paid by hand follows the '$first' leg", (tester) async {
      FinanceDatabase db = await openApp(tester);
      appStateSettings["automaticallyPayRepetitive"] = true;
      await dbRun(tester, () async {
        await insertObjective(db, amount: 100, income: true);
        await insertTransfer(db);
        expect(
            await payOnDifferentDays(
                db,
                first,
                (leg) => leg.transactionPk.startsWith(first)
                    ? payAutomatically(db, leg)
                    : markAsPaid(transaction: leg)),
            (2, 2));
      });
      await dismissSnackbars(tester);
    });

    testWidgets("paying the '$first' leg by hand pays and ends a leg of another day",
        (tester) async {
      FinanceDatabase db = await openApp(tester);
      await dbRun(tester, () async {
        await insertObjective(db, amount: 100, income: true);
        await insertTransfer(db);
        await db.updateDateTimeCreatedOfTransactions(
            [await db.getTransactionFromPk("out")], DateTime(2027, 1, 14, 9));
        expect(await payOnDifferentDays(db, first, (leg) => markAsPaid(transaction: leg)), (2, 2));
      });
      await dismissSnackbars(tester);
    });
  }

  testWidgets("a second leg that reaches the goal early still goes on with the first",
      (tester) async {
    FinanceDatabase db = await openApp(tester);
    appStateSettings["automaticallyPayRepetitive"] = true;
    await dbRun(tester, () async {
      await insertObjective(db, amount: 100, income: true);
      await insertTransfer(db);
      await payAutomatically(db, await db.getTransactionFromPk("out"));
      // More money arrives before the incoming leg is due.
      await insertRow(db, "gift", 90, paid: true);
      await payAutomatically(db, await db.getTransactionFromPk("in"));
      expect((await due(db)).map((t) => t.transactionPk), ["out::predict::1", "in::predict::1"]);
      await markAsPaid(transaction: (await due(db)).first);
      expect(await due(db), isEmpty);
    });
    await dismissSnackbars(tester);
  });

  testWidgets("the next occurrences form a pair once the leg that is due later is paid too",
      (tester) async {
    FinanceDatabase db = await openApp(tester);
    appStateSettings["automaticallyPayRepetitive"] = true;
    DateTime now = DateTime.now();
    await dbRun(tester, () async {
      await insertObjective(db, amount: 1000, income: true);
      await insertTransfer(db, date: DateTime(now.year, now.month, now.day + 1, 9));
      await db.updateDateTimeCreatedOfTransactions(
          [await db.getTransactionFromPk("out")], DateTime(now.year, now.month, now.day - 1));
      await markSubscriptionsAsPaid(navigatorKey.currentContext!);
      expect((await db.getTransactionFromPk("out")).paid, isTrue);
      expect((await db.getTransactionFromPk("in")).paid, isFalse);
      // No link names a row that doesn't exist yet.
      expect(await db.tryGetTransactionFromPk("in::predict::1"), isNull);
      expect((await db.getTransactionFromPk("out::predict::1")).pairedTransactionFk, isNull);
      await markAsPaid(transaction: await db.getTransactionFromPk("in"));
      for ((String, String) legs in [("in", "out"), ("out", "in")]) {
        Transaction next = await db.getTransactionFromPk("${legs.$1}::predict::1");
        expect((await db.getCloselyRelatedBalanceCorrectionTransaction(next))?.transactionPk,
            "${legs.$2}::predict::1");
      }
    });
    await dismissSnackbars(tester);
  });

  for ((ObjectiveType?, double, String) end in [
    (null, 0, "Until Forever"),
    (ObjectiveType.goal, 100, "Until Goal Reached"),
    (ObjectiveType.loan, 100, "Until Loan Reached"),
    (ObjectiveType.loan, -1, "Until Forever"),
  ]) {
    testWidgets("the editor says '${end.$3}' for ${end.$1?.name ?? "no goal"} of ${end.$2}",
        (tester) async {
      FinanceDatabase db = await openApp(tester);
      Transaction row = await dbRun(tester, () async {
        if (end.$1 != null)
          await insertObjective(db, type: end.$1!, amount: end.$2, income: true);
        await insertRow(db, "row", 50, inTarget: end.$1 != null, loan: end.$1 == ObjectiveType.loan);
        return db.getTransactionFromPk("row");
      });
      pushRoute(
          navigatorKey.currentContext!,
          AddTransactionPage(
            transaction: row,
            routesToPopAfterDelete: RoutesToPopAfterDelete.One,
          ));
      await settle(tester);
      await settle(tester);
      expect(find.text(end.$3), findsOneWidget);
    });
  }
}
