import 'package:budget/database/tables.dart';
import 'package:budget/pages/subscriptionsPage.dart';
import 'package:budget/pages/upcomingOverdueTransactionsPage.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/scheduledEntries.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/struct/upcomingTransactionsFunctions.dart';
import 'package:budget/widgets/scheduledEntryRow.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryTypeButton.dart';
import 'package:budget/widgets/watchAllWallets.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart' hide Table;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/scheduled_rows.dart';
import 'helpers/settle_io.dart';
import 'helpers/widget_harness.dart';

// A due bill is one entry on Scheduled and Subscriptions, one payment in the counts and one reminder. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await loadAppFonts();
  });

  setUp(() => loadTestSettings({"selectedWalletPk": "card", "notificationsUpcomingTransactions": false}));

  // Noon in some days, so that an hour later is still the same day, whenever the test runs.
  DateTime noonIn(int days) {
    DateTime now = DateTime.now();
    return DateTime(now.year, now.month, now.day + days, 12);
  }

  // A due bill with a transfer item, its fee, a due transfer with a fee, and a plain subscription, in this order.
  Future<String> seed(FinanceDatabase db) async {
    DateTime first = noonIn(3);
    String bill = await addBill(db, date: first, items: [
      billItem("Plan", -45, "phone"),
      billItem("TV", -20, "tv"),
      CompositeItemDraft(name: "Friends", amount: -30, kind: CompositeItemKind.transfer, transferWalletPk: "cash"),
    ]);
    await addRow(db, "bill fee", -1, category: "fees", to: wholeCompositeKey(bill), date: first);
    await addTransfer(db, date: first.add(const Duration(days: 1)));
    await addRow(db, "fee", -0.51, category: "fees", to: "out", date: first.add(const Duration(days: 1, hours: 1)));
    await addRow(db, "late fee", -2, category: "fees", to: "out", date: first.add(const Duration(days: 2)));
    await addRow(db, "music", -9, date: first.add(const Duration(days: 4)));
    return bill;
  }

  testWidgets('the rows of a bill and of its transfer item are one entry', (tester) async {
    FinanceDatabase db = await openScheduled(tester);
    await dbRun(tester, () async {
      String bill = await seed(db);
      List<Transaction> rows = await db.watchAllOverdueUpcomingTransactions(null).first;
      expect(rows, hasLength(10));
      List<ScheduledEntry> entries = scheduledEntries(rows, await loadAllComposites(db));
      expect([for (ScheduledEntry e in entries) e.compositePk ?? e.first.name],
          [bill, "bill fee", "out", "in", "fee", "late fee", "music"]);
      expect([for (Transaction t in entries.first.rows) t.name], ["Plan", "TV", "Friends"]);
      expect([for (Transaction t in entries.first.legs) t.amount], [30]);
      expect(entries.first.summed.amount, -95);
      // Without its bill, the row in the other account is an entry of its own.
      Transaction leg = entries.first.legs.single;
      expect(scheduledEntries([leg], await loadAllComposites(db)).single.compositePk, isNull);

      TotalWithCount count =
          (await db.watchTotalWithCountOfUpcomingOverdue(allWallets: testAllWallets, isOverdueTransactions: null).first)!;
      expect([count.count, count.total], [7, closeTo(-95 + 30 - 1 - 0.51 - 2 - 9, 0.001)]);
      // The other account alone counts the row that the bill puts there.
      count = (await db
          .watchTotalWithCountOfUpcomingOverdue(
              allWallets: AllWallets(list: [testWallets.last], indexedByPk: testAllWallets.indexedByPk),
              isOverdueTransactions: null)
          .first)!;
      expect(count.count, 2);
    });
  });

  testWidgets('a bill gets one reminder with its name, and what goes along with it gets none', (tester) async {
    FinanceDatabase db = await openScheduled(tester);
    await dbRun(tester, () async {
      String bill = await seed(db);
      Future<List<Transaction>> reminders() async =>
          transactionsToRemind(db, await db.watchAllOverdueUpcomingTransactions(null).first);
      List<Transaction> all = await reminders();
      expect([for (Transaction t in all) t.name], ["Phone bill", "out", "in", "late fee", "music"]);
      await setReminder(db, all.first, false);
      expect([for (Transaction t in await itemsOf(db, bill)) t.upcomingTransactionNotification], [false, false, false]);
      expect((await reminders()).first.upcomingTransactionNotification, isFalse);
      // Once the bill is paid, its fee that isn't reminds on its own.
      CompositeDraft draft = (await loadCompositeDraft(db, bill))!..paid = true;
      await saveComposite(db, draft);
      expect([for (Transaction t in await reminders()) t.name], contains("bill fee"));
    });
  });

  for (double scale in [1.0, 1.5]) {
    testWidgets('Scheduled shows a bill with one circle that pays all of it, at text scale $scale', (tester) async {
      phoneScreen(tester, width: 360, height: 2400);
      FinanceDatabase db = await openTestDatabase(tester);
      late String bill;
      await dbRun(tester, () async {
        for (String c in ["0", "phone", "tv", "fees", "games"]) {
          await db.into(db.categories).insert(CategoriesCompanion.insert(categoryPk: Value(c), name: c, order: 1));
        }
        bill = await seed(db);
      });
      await pumpAndOpen(
        tester,
        (context) => Navigator.push(
            context,
            MaterialPageRoute(
                builder: (_) => const WatchAllComposites(
                    child: UpcomingOverdueTransactions(overdueTransactions: null)))),
        textScale: scale,
      );
      await settle(tester);
      expect(find.byType(ScheduledEntryRow), findsNWidgets(7));
      expect(find.text("Phone bill"), findsOneWidget);
      expect(find.text("3 items"), findsOneWidget);
      Finder entry = find.widgetWithText(ScheduledEntryRow, "Phone bill");
      Finder circles = find.descendant(of: entry, matching: find.byType(ActionButton));
      // One for the bill, and one on the row that its transfer item names.
      expect(circles, findsNWidgets(2));
      expect(tester.takeException(), isNull);

      await tester.tap(circles.first);
      await settle(tester);
      expect(find.text("Pay?"), findsOneWidget);
      expect(find.text("Phone bill"), findsNWidgets(2));
      await tester.tap(find.text("Pay").last);
      await settle(tester);
      await dbRun(tester, () async {
        for (Transaction t in await itemsOf(db, bill)) {
          expect(t.paid, isTrue);
        }
        expect((await db.getTransactionFromPk("bill fee")).paid, isTrue);
        expect(await itemsOf(db, updatePredictableKey(bill)), hasLength(3));
      });
      expect(tester.takeException(), isNull);
      await dismissSnackbars(tester);
    });
  }

  testWidgets('Subscriptions lists a bill as one entry with its cost per month', (tester) async {
    FinanceDatabase db = await openScheduled(tester);
    await dbRun(tester, () async {
      DateTime date = noonIn(3);
      String bill = await addBill(db, date: date);
      CompositeDraft draft = (await loadCompositeDraft(db, bill))!
        ..schedule = CompositeSchedule(
          type: TransactionSpecialType.subscription,
          reoccurrence: BudgetReoccurence.yearly,
          periodLength: 1,
          createdAnotherFutureTransaction: false,
        );
      await saveComposite(db, draft);
    });
    await pumpAndOpen(
        tester,
        (context) => Navigator.push(context,
            MaterialPageRoute(builder: (_) => const WatchAllComposites(child: SubscriptionsPage()))));
    await settle(tester);
    expect(find.byType(ScheduledEntryRow), findsOneWidget);
    expect(find.textContaining("5.42"), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}
