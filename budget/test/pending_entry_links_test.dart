import 'package:budget/database/tables.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/external/reviewActions.dart';
import 'package:budget/pages/external/reviewQueuePage.dart';
import 'package:budget/struct/compositeTransactions.dart'
    show CashcavalEntryRef, combineIntoComposite;
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/struct/external/statementRates.dart' show linkOf;
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/upcomingTransactionsFunctions.dart';
import 'package:budget/widgets/externalMatchCard.dart' show ReviewPairLine;
import 'package:budget/widgets/externalTransactionChip.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/navigationFramework.dart' show snackbarKey;
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/textWidgets.dart' show TextFont;
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart' hide Table;
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/widget_harness.dart';

// Linking a bank row to a pending entry marks it paid (docs/features/external-accounts.md §5.6): from the
// suggestion, from the pickers on both sides, and back with Undo. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
  });

  const TransactionSpecialType subscription = TransactionSpecialType.subscription;
  const TransactionSpecialType upcoming = TransactionSpecialType.upcoming;
  const TransactionSpecialType repetitive = TransactionSpecialType.repetitive;
  // The key of the occurrence after `pk`.
  String nextOf(String pk) => updatePredictableKey(pk);
  DateTime noon(int days) => daysAgo(days).add(const Duration(hours: 12));

  // Opens the fixture without the notifications of upcoming transactions, which tests have no plugin for.
  Future<MatchingFixture> open(WidgetTester tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    appStateSettings["notificationsUpcomingTransactions"] = false;
    // The edit page explains the kinds of transaction once, on the first save.
    appStateSettings["canShowTransactionActionButtonTip"] = false;
    return f;
  }

  // The transactions by key.
  Future<Map<String, Transaction>> all(WidgetTester tester, MatchingFixture f) => dbWork(
      tester,
      () async => {
            for (Transaction t in await f.db.select(f.db.transactions).get()) t.transactionPk: t,
          });

  Future<String?> linkedTo(WidgetTester tester, MatchingFixture f, String text) => dbWork(
      tester, () async => (await linkOf(f.db, (await f.external(text)).externalTransactionPk))?.key);

  // The snackbars on screen and behind it.
  List<SnackbarMessage> snackbars() => [...snackbarKey.currentState!.currentQueue];

  // Taps the snackbar, whose action is Undo.
  Future<void> undo(WidgetTester tester) async {
    expect(snackbars().single.description, contains("Tap to undo"));
    snackbars().single.onTap!();
    await settleLong(tester);
  }

  // Everything but the time of the change, which Undo moves on so that it syncs.
  Transaction still(Transaction t) => t.copyWith(dateTimeModified: const Value(null));

  Future<void> openQueue(WidgetTester tester, MatchingFixture f,
          {double textScale = 1, Size size = const Size(400, 2000)}) =>
      pumpAndPush(tester, ReviewQueuePage(externalAccountPk: f.accountPk),
          textScale: textScale, size: size);

  testWidgets("a bill paid before its due date is suggested, marked paid, and Undo takes it back",
      (tester) async {
    MatchingFixture f = await open(tester);
    await dbWork(tester, () async {
      await f.cashcaval("bill", "Streamly", -49, noon(-5), paid: false, type: subscription);
      await f.notify([MatchingFixture.row(daysAgo(1), -50.10, "STREAMLY")]);
      await f.run();
    });
    ExternalMatch match = (await dbWork(tester, () => f.matchOf("STREAMLY")))!;
    expect(match.kind, ExternalMatchKind.markPaidSuggested);
    // Nothing links it by itself.
    expect(await linkedTo(tester, f, "STREAMLY"), isNull);
    Transaction due = (await all(tester, f))["bill"]!;
    expect(due.paid, isFalse);

    await openQueue(tester, f);
    expect(find.text("Amount differs by 1.10 RON · 6 days apart · names agree"), findsOneWidget);
    await tapKey(tester, "review-card-primary");
    Map<String, Transaction> rows = await all(tester, f);
    Transaction paid = rows["bill"]!;
    expect((paid.paid, paid.amount, paid.dateCreated), (true, -50.10, noon(1)));
    expect(paid.originalDateDue, due.dateCreated);
    // The next occurrence keeps the scheduled amount, a month after the due date.
    Transaction next = rows[nextOf("bill")]!;
    expect((next.paid, next.amount), (false, -49));
    expect(next.dateCreated,
        nextRepeatDate(due.dateCreated, BudgetReoccurence.monthly, 1, repeatDay: due.repeatDay));
    expect(await linkedTo(tester, f, "STREAMLY"), "t:bill");
    expect(snackbars().single.title, "Marked as paid and linked");
    expect(snackbars().single.description, startsWith("Created new for "));

    await undo(tester);
    rows = await all(tester, f);
    expect(rows.keys, ["bill"]);
    expect(still(rows["bill"]!), still(due));
    expect(await linkedTo(tester, f, "STREAMLY"), isNull);
    match = (await dbWork(tester, () => f.matchOf("STREAMLY")))!;
    expect((match.kind, entryKey(match.entryRef!)), (ExternalMatchKind.markPaidSuggested, "t:bill"));
    // The suggestion can be taken again.
    await dismissSnackbars(tester);
    await settleLong(tester, rounds: 4);
    await tapKey(tester, "review-card-primary");
    expect((await all(tester, f)).keys, unorderedEquals(["bill", nextOf("bill")]));
    await dismissSnackbars(tester);
  });

  testWidgets("a card shows the whole due date at large text on a narrow screen", (tester) async {
    await loadAppFonts();
    await open(tester);
    for (double scale in [1.0, 1.3, 1.5]) {
      await tester.pumpWidget(Container());
      await pumpAndPush(
        tester,
        Scaffold(
          body: Center(
            child: SizedBox(
              // The room for a line on a card of a 360 dp wide screen.
              width: 304,
              child: ReviewPairLine(
                badge: const Text("Cashcaval"),
                name: "Voltix Energy",
                date: "due Jan 5, 2027",
                amount: -1120,
              ),
            ),
          ),
        ),
        textScale: scale,
        size: const Size(360, 800),
      );
      expect(tester.takeException(), isNull);
      RenderParagraph date = tester.renderObject<RenderParagraph>(find.descendant(
          of: find.widgetWithText(TextFont, "due Jan 5, 2027"), matching: find.byType(RichText)));
      expect(date.didExceedMaxLines, isFalse, reason: "at text scale $scale");
    }
  });

  testWidgets("a repeating transfer is paid on both sides, and Undo takes back both", (tester) async {
    MatchingFixture f = await open(tester);
    await dbWork(tester, () async {
      await f.cashcaval("in", "Savings plan", 500, noon(-2),
          wallet: "savings", category: "0", paid: false, type: repetitive);
      await f.cashcaval("out", "Savings plan", -500, noon(-2),
          category: "0", paired: "in", paid: false, type: repetitive);
      await f.notify([MatchingFixture.row(daysAgo(0), -500, "OWN TRANSFER")]);
      await f.run();
    });
    Map<String, Transaction> before = await all(tester, f);
    await openQueue(tester, f);
    await tapKey(tester, "review-card-primary");
    Map<String, Transaction> rows = await all(tester, f);
    expect(rows.keys, unorderedEquals(["in", "out", nextOf("in"), nextOf("out")]));
    for (String pk in ["in", "out"]) {
      expect(rows[pk]!.paid, isTrue);
      // The seconds put the outgoing leg first.
      expect(rows[pk]!.dateCreated.difference(noon(0)).inMinutes, 0);
      expect(rows[nextOf(pk)]!.paid, isFalse);
    }
    expect(rows[nextOf("out")]!.pairedTransactionFk, nextOf("in"));
    expect(await linkedTo(tester, f, "OWN TRANSFER"), "t:out");

    await undo(tester);
    rows = await all(tester, f);
    expect(rows.keys, unorderedEquals(["in", "out"]));
    for (String pk in ["in", "out"]) {
      expect((rows[pk]!.paid, rows[pk]!.amount), (false, before[pk]!.amount));
      expect(rows[pk]!.dateCreated.difference(before[pk]!.dateCreated).inMinutes, 0);
    }
    await dismissSnackbars(tester);
  });

  testWidgets("Mark Paid and Undo leave a leg alone that was paid before", (tester) async {
    MatchingFixture f = await open(tester);
    await dbWork(tester, () async {
      await f.cashcaval("in", "Savings plan", 500, noon(1),
          wallet: "savings", category: "0", paid: true, type: upcoming);
      await f.cashcaval("out", "Savings plan", -500, noon(1),
          category: "0", paired: "in", paid: false, type: upcoming);
      await f.notify([MatchingFixture.row(daysAgo(0), -490, "OWN TRANSFER")]);
      await f.run();
    });
    Map<String, Transaction> before = await all(tester, f);
    await openQueue(tester, f);
    await tapKey(tester, "review-card-primary");
    Map<String, Transaction> rows = await all(tester, f);
    expect((rows["out"]!.paid, rows["out"]!.amount), (true, -490));
    expect(rows["in"], before["in"]);
    await undo(tester);
    rows = await all(tester, f);
    expect((rows["out"]!.paid, rows["out"]!.amount), (false, -500));
    expect(rows["out"]!.dateCreated.difference(before["out"]!.dateCreated).inMinutes, 0);
    expect(rows["in"], before["in"]);
    await dismissSnackbars(tester);
  });

  for (bool goal in [false, true]) {
    testWidgets(
        "the last payment ${goal ? "towards a goal" : "before the end date"} adds no occurrence",
        (tester) async {
      MatchingFixture f = await open(tester);
      await dbWork(tester, () async {
        if (goal) {
          await f.db.into(f.db.objectives).insert(ObjectivesCompanion.insert(
                objectivePk: const Value("goal"),
                name: "New bike",
                amount: 100,
                order: 0,
                income: const Value(false),
                walletFk: const Value("card"),
              ));
        }
        await f.cashcaval("rate", "Bike shop", -100, noon(1),
            paid: false,
            type: repetitive,
            goal: goal ? "goal" : null,
            endDate: goal ? null : noon(-10));
        await f.notify([MatchingFixture.row(daysAgo(0), -100, "BIKE SHOP")]);
        await f.run();
      });
      Transaction due = (await all(tester, f))["rate"]!;
      await openQueue(tester, f);
      await tapKey(tester, "review-card-primary");
      Map<String, Transaction> rows = await all(tester, f);
      expect(rows.keys, ["rate"]);
      expect(rows["rate"]!.paid, isTrue);
      expect(snackbars().single.description, startsWith(goal ? "Goal reached!" : "End Date Reached"));
      await undo(tester);
      expect(still((await all(tester, f))["rate"]!), still(due));
      await dismissSnackbars(tester);
    });
  }

  testWidgets("Link to Existing offers pending entries, and picking one marks it paid", (tester) async {
    MatchingFixture f = await open(tester);
    await dbWork(tester, () async {
      await f.cashcaval("bill", "Voltix", -120, noon(-20), paid: false, type: upcoming);
      await f.cashcaval("skipped", "Skipped", -61, noon(-20), paid: false, type: upcoming);
      await (f.db.update(f.db.transactions)..where((t) => t.transactionPk.equals("skipped")))
          .write(const TransactionsCompanion(skipPaid: Value(true)));
      await f.cashcaval("salary", "Salary", 61, noon(-20), paid: false, type: upcoming);
      await f.cashcaval("lunch", "Lunch", -8, noon(3));
      await f.notify([MatchingFixture.row(daysAgo(2), -61, "PAYPOINT 77")]);
      await f.run();
    });
    ExternalTransaction row = await dbWork(tester, () => f.external("PAYPOINT"));
    await openQueue(tester, f, textScale: 1.3, size: const Size(360, 2400));
    await tester.tap(find.byKey(const ValueKey("review-segment-unmatched")));
    await settleLong(tester, rounds: 3);
    await tapKey(tester, "review-unmatched-" + row.externalTransactionPk);
    await tapKey(tester, "review-action-link");
    expect(tester.takeException(), isNull);
    Finder entry(String pk) => find.byKey(ValueKey("review-entry-t:" + pk));
    expect(entry("lunch"), findsOneWidget);
    expect(entry("skipped"), findsNothing);
    expect(entry("salary"), findsNothing);
    expect(find.descendant(of: entry("bill"), matching: find.textContaining("Due ")), findsOneWidget);
    expect(find.descendant(of: entry("lunch"), matching: find.textContaining("Due ")), findsNothing);
    expect(find.textContaining("Linking a transaction that is still due marks it paid."),
        findsOneWidget);
    await tapKey(tester, "review-entry-t:bill");
    await tapKey(tester, "review-link-confirm");
    Transaction paid = (await all(tester, f))["bill"]!;
    expect((paid.paid, paid.amount, paid.dateCreated), (true, -61, noon(2)));
    expect(await linkedTo(tester, f, "PAYPOINT"), "t:bill");
    await undo(tester);
    Transaction due = (await all(tester, f))["bill"]!;
    expect((due.paid, due.amount, due.dateCreated), (false, -120, noon(-20)));
    await dismissSnackbars(tester);
  });

  testWidgets("a receipt lines up with the other transactions of the picker", (tester) async {
    MatchingFixture f = await open(tester);
    late String receipt;
    await dbWork(tester, () async {
      await f.cashcaval("p1", "Pizza", -38, noon(2));
      await f.cashcaval("p2", "Drinks", -22, noon(2));
      receipt = (await combineIntoComposite(f.db, ["p1", "p2"], name: "Pizzeria")).compositePk!;
      await f.cashcaval("lunch", "Lunch", -8, noon(3));
      await f.notify([MatchingFixture.row(daysAgo(2), -61, "PAYPOINT")]);
    });
    ExternalTransaction row = await dbWork(tester, () => f.external("PAYPOINT"));
    await pumpAndRun(tester, (context) async => reviewLinkToExisting(context, row, f.account));
    Finder entry(String key) => find.byKey(ValueKey("review-entry-" + key));
    Rect name(String key, String text) =>
        tester.getRect(find.descendant(of: entry(key), matching: find.text(text)));
    expect(name("c:" + receipt, "Pizzeria").left, closeTo(name("t:lunch", "Lunch").left, 0.01));
    expect(tester.getSize(entry("c:" + receipt)).height,
        closeTo(tester.getSize(entry("t:lunch")).height, 0.01));
  });

  testWidgets("several rows pay a pending entry with their sum, on the day of the last one",
      (tester) async {
    MatchingFixture f = await open(tester);
    await dbWork(tester, () async {
      await f.cashcaval("rent", "Rent", -900, noon(-3), paid: false, type: subscription);
      await f.notify([
        MatchingFixture.row(daysAgo(4), -600, "FIRST PART"),
        MatchingFixture.row(daysAgo(1), -310, "SECOND PART"),
      ]);
      await f.run();
    });
    List<ExternalTransaction> rows = [
      await dbWork(tester, () => f.external("FIRST")),
      await dbWork(tester, () => f.external("SECOND")),
    ];
    await pumpAndRun(tester,
        (context) async => reviewLinkSeveral(context, [for (ExternalTransaction x in rows) (x, f.account)]));
    await tapKey(tester, "review-entry-t:rent");
    await tapKey(tester, "review-link-confirm");
    Transaction paid = (await all(tester, f))["rent"]!;
    expect((paid.paid, paid.amount, paid.dateCreated), (true, -910, noon(1)));
    expect(await linkedTo(tester, f, "FIRST"), "t:rent");
    expect(await linkedTo(tester, f, "SECOND"), "t:rent");
    await undo(tester);
    expect((await all(tester, f)).keys, ["rent"]);
    expect(await linkedTo(tester, f, "FIRST"), isNull);
    expect(await linkedTo(tester, f, "SECOND"), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets("rows without an amount in the account's currency keep the scheduled amount",
      (tester) async {
    MatchingFixture f = await open(tester);
    await dbWork(tester, () async {
      await f.cashcaval("rent", "Rent", -900, noon(0), paid: false, type: upcoming);
      await f.notify([
        MatchingFixture.row(daysAgo(1), -100, "FIRST PART"),
        MatchingFixture.row(daysAgo(1), null, "SECOND PART",
            originalAmount: -160, originalCurrency: "eur"),
      ]);
    });
    List<ExternalTransaction> rows = [
      await dbWork(tester, () => f.external("FIRST")),
      await dbWork(tester, () => f.external("SECOND")),
    ];
    expect(rows.last.amount, isNull);
    await pumpAndRun(tester,
        (context) async => reviewLinkSeveral(context, [for (ExternalTransaction x in rows) (x, f.account)]));
    // The title gives no sum, because one is missing.
    expect(find.textContaining("2 bank transactions"), findsOneWidget);
    expect(find.textContaining("100"), findsNothing);
    await tapKey(tester, "review-entry-t:rent");
    await tapKey(tester, "review-link-confirm");
    Transaction paid = (await all(tester, f))["rent"]!;
    expect((paid.paid, paid.amount, paid.dateCreated), (true, -900, noon(1)));
    expect(await linkedTo(tester, f, "FIRST"), "t:rent");
    expect(await linkedTo(tester, f, "SECOND"), "t:rent");
    await dismissSnackbars(tester);
  });

  testWidgets("a row's original amount tells which pending entries it can pay", (tester) async {
    MatchingFixture f = await open(tester);
    late ExternalTransaction usd;
    late ExternalTransaction ron;
    await dbWork(tester, () async {
      await f.cashcaval("bill", "Voltix", -120, noon(0), paid: false, type: upcoming);
      await f.cashcaval("salary", "Payroll", 120, noon(0), paid: false, type: upcoming);
      await f.notify([
        MatchingFixture.row(daysAgo(0), null, "ACME PAYROLL",
            originalAmount: 100, originalCurrency: "usd"),
        MatchingFixture.row(daysAgo(0), -30, "PAYPOINT"),
      ]);
      usd = await f.external("ACME");
      ron = await f.external("PAYPOINT");
    });
    Future<List<String>> offered(List<ExternalTransaction> rows) => dbWork(
        tester,
        () async => [
              for (ReviewEntryChoice c in await cashcavalEntriesNear(f.db, f.account, rows))
                c.entry.key,
            ]);
    expect(await offered([usd]), ["t:salary"]);
    // Money in and money out without a sum: either could be the larger.
    expect(await offered([usd, ron]), unorderedEquals(["t:bill", "t:salary"]));
    expect(await offered([usd.copyWith(originalAmount: const Value(null))]),
        unorderedEquals(["t:bill", "t:salary"]));
  });

  testWidgets("Change to a pending entry, and Undo brings the old link back", (tester) async {
    MatchingFixture f = await open(tester);
    await dbWork(tester, () async {
      await f.cashcaval("lunch", "Lunch", -49, noon(1));
      await f.cashcaval("bill", "Streamly", -49, noon(-20), paid: false, type: upcoming);
      await f.notify([MatchingFixture.row(daysAgo(1), -49, "PAYPOINT")]);
      await linkExternal(f.db, (await f.external("PAYPOINT")).externalTransactionPk,
          const CashcavalEntryRef(transactionPk: "lunch"));
    });
    ExternalTransaction row = await dbWork(tester, () => f.external("PAYPOINT"));
    await pumpAndRun(
      tester,
      (context) async => reviewLinkToExisting(context, row, f.account,
          replacing: const CashcavalEntryRef(transactionPk: "lunch")),
    );
    await tapKey(tester, "review-entry-t:bill");
    await tapKey(tester, "review-link-confirm");
    expect(await linkedTo(tester, f, "PAYPOINT"), "t:bill");
    await undo(tester);
    expect(await linkedTo(tester, f, "PAYPOINT"), "t:lunch");
    expect((await all(tester, f))["bill"]!.paid, isFalse);
    await dismissSnackbars(tester);
  });

  group("the chip of a pending entry", () {
    Finder ghost = find.byKey(const ValueKey("external-transaction-ghost-chip"));

    testWidgets("shows once a bank row can pay it", (tester) async {
      MatchingFixture f = await open(tester);
      late List<Transaction> dues;
      await dbWork(tester, () async {
        await f.cashcaval("soon", "Streamly", -49, noon(-20), paid: false, type: subscription);
        // A payment of today belongs to the occurrence before this one.
        await f.cashcaval("later", "Gym", -300, noon(-40), paid: false, type: subscription);
        await f.cashcaval("lent", "Lent to Ana", -30, noon(1),
            paid: false, type: TransactionSpecialType.credit);
        dues = await f.db.select(f.db.transactions).get();
      });
      for (Transaction due in dues) {
        await tester.pumpWidget(Container());
        await pumpAndPush(
          tester,
          Scaffold(
              body: ExternalTransactionChip(
                  entry: CashcavalEntryRef(transactionPk: due.transactionPk))),
        );
        expect(ghost, due.transactionPk == "soon" ? findsOneWidget : findsNothing,
            reason: due.name);
      }
    });

    testWidgets("saves and closes the edit page, then marks the entry paid", (tester) async {
      MatchingFixture f = await open(tester);
      late Transaction bill;
      await dbWork(tester, () async {
        await f.cashcaval("bill", "Voltix", -120, noon(-20), paid: false, type: upcoming);
        await f.notify([
          MatchingFixture.row(daysAgo(2), -131.50, "PAYPOINT 77"),
          MatchingFixture.row(daysAgo(3), 131.50, "TUDOR SAVA"),
        ]);
        await f.run();
        bill = await f.db.getTransactionFromPk("bill");
      });
      ExternalTransaction row = await dbWork(tester, () => f.external("PAYPOINT"));
      ExternalTransaction credit = await dbWork(tester, () => f.external("TUDOR"));
      await pumpAndPush(
        tester,
        AddTransactionPage(transaction: bill, routesToPopAfterDelete: RoutesToPopAfterDelete.One),
        size: const Size(400, 2400),
      );
      await tester.enterText(find.widgetWithText(TextFormField, "Voltix").first, "Voltix Energy");
      await tester.pump();
      await tapKey(tester, "external-transaction-ghost-chip");
      expect(find.textContaining("Linking marks the transaction paid."), findsOneWidget);
      // Money that came in can't pay a bill.
      expect(find.byKey(ValueKey("external-pick-row-" + credit.externalTransactionPk)), findsNothing);
      await tapKey(tester, "external-pick-row-" + row.externalTransactionPk);
      expect(find.text("Mark Paid"), findsOneWidget);
      await tapKey(tester, "external-pick-link");
      expect(find.byType(AddTransactionPage), findsNothing);
      Transaction paid = (await all(tester, f))["bill"]!;
      expect((paid.name, paid.paid, paid.amount, paid.dateCreated),
          ("Voltix Energy", true, -131.50, noon(2)));
      expect(await linkedTo(tester, f, "PAYPOINT"), "t:bill");
      expect(tester.takeException(), isNull);
      await dismissSnackbars(tester);
    });
  });

  // What the user changes on the edit page before picking a row, and why the row then can't pay the entry.
  for ((String, String) edit in [
    ("Income", "Opposite direction"),
    ("Cash", "Different account"),
  ]) {
    testWidgets("an entry that becomes '${edit.$1}' on the edit page isn't paid by the chip's rows",
        (tester) async {
      MatchingFixture f = await open(tester);
      late Transaction bill;
      await dbWork(tester, () async {
        await f.cashcaval("bill", "Voltix", -120, noon(-20), paid: false, type: upcoming);
        await f.notify([MatchingFixture.row(daysAgo(2), -131.50, "PAYPOINT 77")]);
        await f.run();
        bill = await f.db.getTransactionFromPk("bill");
      });
      ExternalTransaction row = await dbWork(tester, () => f.external("PAYPOINT"));
      await pumpAndPush(
        tester,
        AddTransactionPage(transaction: bill, routesToPopAfterDelete: RoutesToPopAfterDelete.One),
        size: const Size(400, 2400),
      );
      await tester.tap(find.text(edit.$1).first);
      await settleLong(tester, rounds: 4);
      await tapKey(tester, "external-transaction-ghost-chip");
      await tapKey(tester, "external-pick-row-" + row.externalTransactionPk);
      await tapKey(tester, "external-pick-link");
      // The edit is saved, and nothing else happened to the entry.
      Transaction after = (await all(tester, f))["bill"]!;
      bool income = edit.$1 == "Income";
      expect((after.paid, after.income, after.amount, after.walletFk),
          (false, income, income ? 120 : -120, income ? "card" : "cash"));
      expect(await linkedTo(tester, f, "PAYPOINT"), isNull);
      expect((snackbars().single.title, snackbars().single.description), ("Not linked", edit.$2));
      await dismissSnackbars(tester);
    });
  }

  testWidgets("an entry that moved to another account keeps the link that Change would replace",
      (tester) async {
    MatchingFixture f = await open(tester);
    late ExternalTransaction row;
    await dbWork(tester, () async {
      await f.cashcaval("lunch", "Lunch", -49, noon(1));
      await f.cashcaval("bill", "Streamly", -49, noon(0), paid: false, type: upcoming);
      await f.notify([MatchingFixture.row(daysAgo(1), -49, "PAYPOINT")]);
      row = await f.external("PAYPOINT");
      await linkExternal(
          f.db, row.externalTransactionPk, const CashcavalEntryRef(transactionPk: "lunch"));
    });
    await pumpAndRun(
      tester,
      (context) async => reviewLinkToExisting(context, row, f.account,
          replacing: const CashcavalEntryRef(transactionPk: "lunch")),
    );
    // Another device moves the bill while the picker is open.
    await dbWork(
        tester,
        () => (f.db.update(f.db.transactions)..where((t) => t.transactionPk.equals("bill")))
            .write(const TransactionsCompanion(walletFk: Value("savings"))));
    await tapKey(tester, "review-entry-t:bill");
    await tapKey(tester, "review-link-confirm");
    expect((await all(tester, f))["bill"]!.paid, isFalse);
    expect(await linkedTo(tester, f, "PAYPOINT"), "t:lunch");
    expect(snackbars().single.description, "Different account");
    await dismissSnackbars(tester);
  });

  testWidgets("a deposit scheduled at 0 is offered the money that came in", (tester) async {
    MatchingFixture f = await open(tester);
    await dbWork(tester, () async {
      await f.cashcaval("salary", "Salary", 0, noon(-2), paid: false, type: upcoming);
      await (f.db.update(f.db.transactions)).write(const TransactionsCompanion(income: Value(true)));
      await f.notify([
        MatchingFixture.row(daysAgo(2), 5200, "ACME PAYROLL"),
        MatchingFixture.row(daysAgo(2), -31, "PAYPOINT"),
      ]);
      await f.run();
    });
    ExternalTransaction pay = await dbWork(tester, () => f.external("ACME"));
    ExternalTransaction spent = await dbWork(tester, () => f.external("PAYPOINT"));
    await pumpAndPush(
      tester,
      const Scaffold(
          body: ExternalTransactionChip(entry: CashcavalEntryRef(transactionPk: "salary"))),
    );
    await tapKey(tester, "external-transaction-ghost-chip");
    expect(find.byKey(ValueKey("external-pick-row-" + pay.externalTransactionPk)), findsOneWidget);
    expect(find.byKey(ValueKey("external-pick-row-" + spent.externalTransactionPk)), findsNothing);
  });

  testWidgets("a pending entry that a bank row links is offered to no other row", (tester) async {
    MatchingFixture f = await open(tester);
    await dbWork(tester, () async {
      await f.cashcaval("bill", "Streamly", -49, noon(1), paid: false, type: upcoming);
      await f.notify([
        MatchingFixture.row(daysAgo(1), -49, "STREAMLY"),
        MatchingFixture.row(daysAgo(0), -49, "PAYPOINT"),
      ]);
      // A link to an entry whose payment was removed later.
      await linkExternal(f.db, (await f.external("STREAMLY")).externalTransactionPk,
          const CashcavalEntryRef(transactionPk: "bill"));
    });
    ExternalMatch? match = await dbWork(tester, () => f.matchOf("PAYPOINT"));
    expect(match?.kind ?? ExternalMatchKind.none, ExternalMatchKind.none);
    ReviewQueue queue = await dbWork(tester, () => loadReviewQueue(f.db, f.account));
    expect(queue.unmatched.single.x.counterparty, "PAYPOINT");
  });
}
