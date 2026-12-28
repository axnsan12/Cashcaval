import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/reviewActions.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/external/statementRates.dart' show linkOf;
import 'package:budget/struct/repeatDay.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/upcomingTransactionsFunctions.dart';
import 'package:budget/widgets/bankRowPicker.dart';
import 'package:budget/widgets/externalTransactionChip.dart';
import 'package:budget/widgets/transactionPicker.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart' hide Table;
import 'package:flutter_test/flutter_test.dart';

import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/statement_harness.dart' show setUpStatementTests;
import 'helpers/widget_harness.dart';

// How far from its due date a scheduled payment and a bank row are offered to each other, and where Link to Existing lists
// it (docs/features/external-accounts.md §5.5 and §5.6). Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(setUpStatementTests);

  const TransactionSpecialType upcoming = TransactionSpecialType.upcoming;
  const TransactionSpecialType subscription = TransactionSpecialType.subscription;
  const TransactionSpecialType repetitive = TransactionSpecialType.repetitive;
  DateTime noon(int days) => daysAgo(days).add(const Duration(hours: 12));

  Future<void> repeat(MatchingFixture f, String pk, BudgetReoccurence every) =>
      (f.db.update(f.db.transactions)..where((t) => t.transactionPk.equals(pk)))
          .write(TransactionsCompanion(reoccurrence: Value(every)));

  Future<MatchingFixture> open(WidgetTester tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    appStateSettings["notificationsUpcomingTransactions"] = false;
    return f;
  }

  group("Link to Existing offers", () {
    MatchingFixture f = MatchingFixture();
    setUp(() => f.setUp());
    tearDown(() => f.tearDown());

    Future<List<String>> offered(String text) async => [
          for (ReviewEntryChoice c in await cashcavalEntriesNear(f.db, f.account, [await f.external(text)]))
            c.entry.key,
        ];

    test("each payment that a bank row can pay once, however far it is due", () async {
      await f.cashcaval("month", "Phone", -45, DateTime(2027, 1, 29, 12), paid: false, type: subscription);
      await f.cashcaval("month after", "Gym", -45, DateTime(2027, 2, 10), paid: false, type: subscription);
      await f.cashcaval("overdue", "Rent", -900, DateTime(2026, 9, 5), paid: false, type: repetitive);
      await f.cashcaval("year", "Insurance", -600, DateTime(2027, 3, 1), paid: false, type: subscription);
      await repeat(f, "year", BudgetReoccurence.yearly);
      await f.cashcaval("week", "Cleaning", -80, DateTime(2027, 2, 3), paid: false, type: repetitive);
      await repeat(f, "week", BudgetReoccurence.weekly);
      await f.cashcaval("once", "Holiday", -700, DateTime(2027, 6, 20), paid: false, type: upcoming);
      await f.cashcaval("in", "Savings plan", 500, DateTime(2027, 1, 29),
          wallet: "savings", category: "0", paid: false, type: repetitive);
      await f.cashcaval("out", "Savings plan", -500, DateTime(2027, 1, 29),
          category: "0", paired: "in", paid: false, type: repetitive);
      await f.cashcaval("salary", "Salary", 5200, DateTime(2027, 1, 29), paid: false, type: subscription);
      await f.cashcaval("cash", "Magazine", -20, DateTime(2027, 1, 2), wallet: "cash", paid: false, type: subscription);
      await f.cashcaval("skipped", "Skipped", -61, DateTime(2027, 1, 2), paid: false, type: subscription);
      await (f.db.update(f.db.transactions)..where((t) => t.transactionPk.equals("skipped")))
          .write(const TransactionsCompanion(skipPaid: Value(true)));
      String bill = (await saveComposite(
          f.db,
          CompositeDraft(
            name: "Voltmobile",
            walletPk: "card",
            date: DateTime(2027, 1, 29, 12),
            paid: false,
            schedule: CompositeSchedule(
              type: repetitive,
              reoccurrence: BudgetReoccurence.monthly,
              periodLength: 1,
              repeatDay: followsDate,
              createdAnotherFutureTransaction: false,
            ),
            items: [
              for (String name in ["Plan", "TV"])
                CompositeItemDraft(name: name, amount: -20, kind: CompositeItemKind.expense, categoryPk: "food"),
            ],
          )))!;
      await f.cashcaval("far lunch", "Lunch", -61, DateTime(2026, 11, 20));
      await f.notify([
        MatchingFixture.row(DateTime(2026, 12, 29), -61, "PAYPOINT"),
        MatchingFixture.row(DateTime(2026, 10, 20), -61, "OLD KIOSK"),
        MatchingFixture.row(DateTime(2026, 12, 29), 61, "TUDOR SAVA"),
      ]);
      expect(await offered("PAYPOINT"),
          unorderedEquals(["t:month", "t:overdue", "t:year", "t:once", "t:out", "c:$bill"]));
      // The occurrences of January come after ones that were due nearer to this row.
      expect(await offered("KIOSK"), unorderedEquals(["t:overdue", "t:year", "t:once"]));
      expect(await offered("TUDOR"), ["t:salary"]);
    });
  });

  for (double scale in [1.0, 1.5]) {
    testWidgets("Link to Existing has a section for scheduled payments, at text scale $scale", (tester) async {
      await loadAppFonts();
      MatchingFixture f = await open(tester);
      DateTime nextMonth = nextRepeatDate(noon(0), BudgetReoccurence.monthly, 1);
      await dbWork(tester, () async {
        await f.cashcaval("paid", "Streamly", -49, noon(0));
        await f.cashcaval("next", "Streamly", -49, nextMonth, paid: false, type: subscription);
        await f.cashcaval("gym", "Gym", -49, noon(-3), paid: false, type: subscription);
        await f.cashcaval("power", "Voltix Energy", 0, noon(-2), paid: false, type: subscription);
        await f.cashcaval("late", "Rent for the garage", -900, noon(45), paid: false, type: repetitive);
        await f.cashcaval("water", "Water", -70, noon(5), paid: false, type: upcoming);
        await f.cashcaval("phone", "Phone", -45, noon(-6), paid: false, type: upcoming);
        await f.cashcaval("net", "Internet", -40, noon(-9), paid: false, type: upcoming);
        await f.cashcaval("year", "Insurance", -612.50, noon(-60), paid: false, type: subscription);
        await repeat(f, "year", BudgetReoccurence.yearly);
        for (int i = 0; i < 12; i++) {
          await f.cashcaval("shop$i", "Shop $i", -40.0 - i / 10, noon(i));
        }
        await f.notify([MatchingFixture.row(daysAgo(0), -49, "STREAMLY")]);
      });
      ExternalTransaction row = await dbWork(tester, () => f.external("STREAMLY"));
      await pumpAndRun(
        tester,
        (context) async => reviewLinkToExisting(context, row, f.account),
        size: const Size(360, 1800),
        textScale: scale,
      );
      // The titles, entries and buttons of the list, from the top.
      List<String> listed() {
        List<(double, String)> parts = [
          for (Element e in find.byType(PickerSectionTitle).evaluate())
            (tester.getTopLeft(find.byWidget(e.widget)).dy, (e.widget as PickerSectionTitle).text),
          for (Element e in find.byType(ReviewEntryRow).evaluate())
            (tester.getTopLeft(find.byWidget(e.widget)).dy, (e.widget as ReviewEntryRow).entry.key.substring(2)),
          for (Element e in find.byType(PickerShowMore).evaluate())
            (tester.getTopLeft(find.byWidget(e.widget)).dy, (e.widget as PickerShowMore).text),
        ]..sort((a, b) => a.$1.compareTo(b.$1));
        return [for ((double, String) p in parts) p.$2];
      }

      // The next Streamly has the same amount, but it is not the one that was paid today.
      expect(listed().take(12), [
        "Best match", "paid", "gym", //
        "Scheduled", "next", "power", "water", "phone", "net", "Show 2 More", //
        "Other transactions", "shop11",
      ]);
      expect(tester.takeException(), isNull);
      Finder entry(String pk) => find.byKey(ValueKey("review-entry-t:" + pk));
      expect(find.descendant(of: entry("net"), matching: find.textContaining("Due ")), findsOneWidget);
      double rowEnd = tester.getBottomLeft(entry("net")).dy;
      Rect more = tester.getRect(find.byKey(const ValueKey("review-link-more-scheduled")));
      expect(more.top, greaterThanOrEqualTo(rowEnd));
      expect(more.left, greaterThanOrEqualTo(0));
      expect(more.right, lessThanOrEqualTo(360));

      // A search looks through all of them, and what it finds stays in sight once it is chosen.
      Finder search = find.descendant(
          of: find.byKey(const ValueKey("review-link-search")), matching: find.byType(TextField));
      await tester.enterText(search, "insur");
      await settleLong(tester);
      expect(listed(), ["Scheduled", "year"]);
      await tapKey(tester, "review-entry-t:year");
      await tester.enterText(search, "");
      await settleLong(tester);
      expect(listed().sublist(3, 12),
          ["Scheduled", "next", "power", "water", "phone", "net", "year", "Show 1 More", "Other transactions"]);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets("a yearly payment that is due in two months is paid from Link to Existing", (tester) async {
    MatchingFixture f = await open(tester);
    await dbWork(tester, () async {
      for (int i = 0; i < 6; i++) {
        await f.cashcaval("bill$i", "Bill $i", -20.0 - i, noon(-i), paid: false, type: subscription);
      }
      await f.cashcaval("year", "Insurance", -612.50, noon(-60), paid: false, type: subscription);
      await repeat(f, "year", BudgetReoccurence.yearly);
      await f.notify([MatchingFixture.row(daysAgo(1), -640, "PAYPOINT")]);
    });
    DateTime due = (await dbWork(tester, () => f.db.getTransactionFromPk("year"))).dateCreated;
    ExternalTransaction row = await dbWork(tester, () => f.external("PAYPOINT"));
    await pumpAndRun(tester, (context) async => reviewLinkSeveral(context, [(row, f.account)]));
    Finder year = find.byKey(const ValueKey("review-entry-t:year"));
    expect(year, findsNothing);
    await tapKey(tester, "review-link-more-scheduled");
    expect(year, findsOneWidget);
    expect(find.byKey(const ValueKey("review-link-more-scheduled")), findsNothing);
    await tapKey(tester, "review-entry-t:year");
    await tapKey(tester, "review-link-confirm");
    await dbWork(tester, () async {
      Transaction paid = await f.db.getTransactionFromPk("year");
      expect((paid.paid, paid.amount, paid.dateCreated), (true, -640, noon(1)));
      Transaction next = await f.db.getTransactionFromPk(updatePredictableKey("year"));
      expect((next.paid, next.amount), (false, -612.50));
      expect(next.dateCreated, nextRepeatDate(due, BudgetReoccurence.yearly, 1));
      expect((await linkOf(f.db, row.externalTransactionPk))?.key, "t:year");
    });
    await dismissSnackbars(tester);
  });

  testWidgets("a payment that was due before the clean slate can still be paid from its page", (tester) async {
    MatchingFixture f = await open(tester);
    await dbWork(tester, () async {
      await f.cashcaval("late", "Rent", -900, noon(30), paid: false, type: repetitive);
      await f.cashcaval("lunch", "Lunch", -8, noon(30));
      await f.notify([
        MatchingFixture.row(daysAgo(25), -900, "OLD ROW"),
        MatchingFixture.row(daysAgo(2), -900, "NEW ROW"),
      ]);
      await f.db.externalAccountsDao.saveSlate(
          accountPk: f.accountPk, type: ExternalBalanceType.other, referenceDate: daysAgo(20));
    });
    Finder ghost = find.byKey(const ValueKey("external-transaction-ghost-chip"));
    for (String pk in ["lunch", "late"]) {
      await tester.pumpWidget(Container());
      await pumpAndPush(
          tester, Scaffold(body: ExternalTransactionChip(entry: CashcavalEntryRef(transactionPk: pk))));
      expect(ghost, pk == "late" ? findsOneWidget : findsNothing, reason: pk);
    }
    Map<String, String> pks = await dbWork(tester, () async => {
          for (String text in ["OLD ROW", "NEW ROW"]) text: (await f.external(text)).externalTransactionPk,
        });
    await tapKey(tester, "external-transaction-ghost-chip");
    // The clean slate holds the older row.
    expect(find.byKey(ValueKey("external-pick-row-" + pks["OLD ROW"]!)), findsNothing);
    expect(find.byKey(ValueKey("external-pick-row-" + pks["NEW ROW"]!)), findsOneWidget);
  });

  testWidgets("Link Bank Rows offers a scheduled payment the rows that can pay it", (tester) async {
    MatchingFixture f = await open(tester);
    await dbWork(tester, () async {
      await f.cashcaval("late", "Rent", -900, noon(50), paid: false, type: repetitive);
      await f.cashcaval("year", "Insurance", -612.50, noon(-90), paid: false, type: subscription);
      await repeat(f, "year", BudgetReoccurence.yearly);
      await f.cashcaval("lunch", "Lunch", -8, noon(50));
      await f.notify([
        MatchingFixture.row(daysAgo(1), -640, "NEW ROW"),
        MatchingFixture.row(daysAgo(55), -30, "OLD ROW"),
      ]);
    });
    Future<List<String?>> listed(String pk, {bool pending = true}) => dbWork(tester, () async {
          CashcavalEntryRef ref = CashcavalEntryRef(transactionPk: pk);
          ResolvedEntry entry = (await resolveEntry(f.db, ref))!;
          return [
            for (BankRowChoice c in listedBankRows(await bankRowChoices(f.db, f.account, ref, entry), entry,
                due: pending ? await f.db.getTransactionFromPk(pk) : null))
              c.row.x.counterparty,
          ];
        });
    expect(await listed("late"), ["OLD ROW", "NEW ROW"]);
    expect(await listed("year"), ["NEW ROW"]);
    // The payment of something in the past isn't late.
    expect(await listed("lunch", pending: false), ["OLD ROW"]);

    await pumpAndPush(
      tester,
      const Scaffold(body: ExternalTransactionChip(entry: CashcavalEntryRef(transactionPk: "year"))),
    );
    await tapKey(tester, "external-transaction-ghost-chip");
    ExternalTransaction row = await dbWork(tester, () => f.external("NEW ROW"));
    await tapKey(tester, "external-pick-row-" + row.externalTransactionPk);
    await tapKey(tester, "external-pick-link");
    Transaction paid = await dbWork(tester, () => f.db.getTransactionFromPk("year"));
    expect((paid.paid, paid.amount), (true, -640));
    await dismissSnackbars(tester);
  });
}
