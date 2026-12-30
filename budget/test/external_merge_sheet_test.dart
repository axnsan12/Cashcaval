import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/externalTransactionPage.dart';
import 'package:budget/pages/external/externalTransactionsPage.dart';
import 'package:budget/pages/external/mergeExternalsSheet.dart';
import 'package:budget/pages/external/reviewQueuePage.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/reviewQueue.dart' show ReviewSegment;
import 'package:budget/struct/external/statementRates.dart' show linkOf;
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/widget_harness.dart' show dismissSnackbars, loadAppFonts;

// Merging external transactions by hand (EA-71): the action on selected rows, the sheet with its choices and warnings,
// what is refused, Undo, "Merge with…" of the review queue, and Split Sources on the page of a transaction. Data is
// invented. external_manual_merge_test.dart covers what a merge stores.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late MatchingFixture f;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await loadAppFonts();
  });

  Finder byKey(String key) => find.byKey(ValueKey(key));
  Finder inSheet(String text) =>
      find.descendant(of: find.byType(MergeExternalsSheet), matching: find.textContaining(text));

  ParsedRow row(int day, double amount, String merchant, {String? note, bool pending = false}) => ParsedRow(
        eventDate: daysAgo(day),
        bookingDate: pending ? null : daysAgo(day),
        amount: amount,
        counterparty: merchant,
        note: note,
        status: pending ? ExternalRowStatus.pending : ExternalRowStatus.booked,
        lineText: "$merchant $day $amount",
        sourceId: "$merchant:$day:$amount",
      );

  Future<void> import(ExternalSourceKind kind, List<ParsedRow> rows, {bool complete = false}) async {
    ExternalSource source = await f.db.externalAccountsDao.sourceOfKind(f.accountPk, kind, label: kind.name);
    await ExternalImporter(f.db).apply(ExternalImportRequest(
      accountPk: f.accountPk,
      sourcePk: source.externalSourcePk,
      rows: rows,
      periodStart: complete ? daysAgo(40) : null,
      periodEnd: complete ? daysAgo(1) : null,
      complete: complete,
    ));
    await f.run();
  }

  // One payment under two names, and money that came in.
  Future<void> seed(WidgetTester tester) async {
    f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      await import(ExternalSourceKind.psd2, [
        row(5, -500, "ANA MARIN", note: "Transfer for the flat in December"),
        row(6, 40, "BOGDAN SAVA"),
      ]);
      await import(ExternalSourceKind.scan, [row(5, -500, "Credit Refund")]);
    });
  }

  Future<String> pkOf(WidgetTester tester, String name) =>
      dbWork(tester, () async => (await f.external(name)).externalTransactionPk);
  Future<Set<String?>> names(WidgetTester tester) => dbWork(
      tester,
      () async => {
            for (ExternalTransaction x in await f.db.select(f.db.externalTransactions).get()) x.counterparty,
          });

  Future<void> openList(WidgetTester tester, {double textScale = 1}) => pumpAndPush(
        tester,
        ExternalTransactionsPage(account: f.account),
        textScale: textScale,
        size: const Size(360, 1000),
      );

  // Selects the rows with these names in the list.
  Future<void> select(WidgetTester tester, List<String> names) async {
    for (String name in names) {
      Finder found = byKey("external-row-" + await pkOf(tester, name));
      await tester.ensureVisible(found);
      await settleLong(tester, rounds: 2);
      name == names.first ? await tester.longPress(found) : await tester.tap(found);
      await settleLong(tester);
    }
  }

  Future<void> openMenu(WidgetTester tester) async {
    await tester.tap(
        find.descendant(of: byKey("review-selection-bar"), matching: find.byIcon(Icons.more_vert_rounded)));
    await settleLong(tester);
  }

  Future<void> openSheet(WidgetTester tester, List<String> names) async {
    await select(tester, names);
    await openMenu(tester);
    await tester.tap(find.text("Merge"));
    await settleLong(tester);
  }

  Future<void> confirm(WidgetTester tester) async {
    await tester.tap(byKey("external-merge-confirm"));
    await settleLong(tester);
  }

  bool chosen(WidgetTester tester, String key) =>
      find.descendant(of: byKey(key), matching: find.byIcon(Icons.radio_button_checked_rounded)).evaluate().isNotEmpty;

  for (double scale in [1.0, 1.5]) {
    testWidgets("two rows merge under the picked title at text scale $scale, and Undo takes it back",
        (tester) async {
      await seed(tester);
      await openList(tester, textScale: scale);
      String ana = "external-merge-title-" + await pkOf(tester, "ANA");
      String refund = "external-merge-title-" + await pkOf(tester, "Credit Refund");
      await openSheet(tester, ["ANA", "Credit Refund"]);
      expect(tester.takeException(), isNull);
      expect(inSheet("Merge 2 Transactions"), findsOneWidget);
      expect(inSheet("Title and Note"), findsOneWidget);
      expect(inSheet("Transfer for the flat"), findsOneWidget);
      expect(inSheet("Linked Transaction"), findsNothing);
      expect(inSheet("count"), findsNothing);
      // The name that the automatic merge would show is chosen first.
      expect((chosen(tester, ana), chosen(tester, refund)), (false, true));

      for (String key in [ana, refund]) {
        Rect bounds = tester.getRect(byKey(key));
        Rect amount = tester.getRect(find.descendant(of: byKey(key), matching: find.textContaining("500.00")));
        Rect name = tester.getRect(find.descendant(
            of: byKey(key), matching: find.textContaining(key == ana ? "Ana Marin" : "Credit Refund")));
        expect(bounds.left >= 0 && bounds.right <= 360, isTrue);
        expect(name.right, lessThanOrEqualTo(amount.left));
        expect(amount.right, lessThanOrEqualTo(bounds.right));
      }
      // The button stays below the rows and on the screen.
      Rect button = tester.getRect(byKey("external-merge-confirm"));
      expect(button.top, greaterThanOrEqualTo(tester.getRect(byKey(refund)).bottom));
      expect(button.bottom, lessThanOrEqualTo(1000));

      await tester.tap(byKey(ana));
      await settleLong(tester, rounds: 2);
      expect((chosen(tester, ana), chosen(tester, refund)), (true, false));
      await confirm(tester);
      expect(await names(tester), {"ANA MARIN", "BOGDAN SAVA"});
      expect(find.text("2 transactions merged"), findsOneWidget);
      expect(find.textContaining("Ana Marin · Tap to undo"), findsOneWidget);
      expect(find.text("2 selected").hitTestable(), findsNothing);

      await tester.tap(find.text("2 transactions merged"));
      await settleLong(tester);
      expect(await names(tester), {"ANA MARIN", "Credit Refund", "BOGDAN SAVA"});
      await dismissSnackbars(tester);
    });
  }

  testWidgets("one row has no Merge, and closing the sheet keeps the selection", (tester) async {
    await seed(tester);
    await openList(tester);
    await select(tester, ["ANA"]);
    await openMenu(tester);
    expect(find.text("Merge"), findsNothing);
    await tester.tapAt(const Offset(20, 900));
    await settleLong(tester);
    await tester.tap(byKey("external-row-" + await pkOf(tester, "Credit Refund")));
    await settleLong(tester);
    await openMenu(tester);
    await tester.tap(find.text("Merge"));
    await settleLong(tester);
    await tester.tapAt(const Offset(180, 60));
    await settleLong(tester);
    expect(find.byType(MergeExternalsSheet), findsNothing);
    expect(find.text("2 selected"), findsOneWidget);
    expect(await names(tester), hasLength(3));
  });

  testWidgets("money out and money in don't merge", (tester) async {
    await seed(tester);
    await openList(tester);
    await openSheet(tester, ["ANA", "BOGDAN"]);
    expect(find.byType(MergeExternalsSheet), findsNothing);
    expect(find.text("Not merged"), findsOneWidget);
    expect(find.text("Opposite direction"), findsOneWidget);
    expect(find.text("2 selected"), findsOneWidget);
    expect(await names(tester), hasLength(3));
    await dismissSnackbars(tester);
  });

  for (double scale in [1.0, 1.5]) {
    testWidgets("with two links, the user picks the one that stays at text scale $scale", (tester) async {
      await seed(tester);
      await dbWork(tester, () async {
        await f.cashcaval("rent", "Rent", -500, daysAgo(5));
        await f.cashcaval("card", "Refund to card", -500, daysAgo(5));
        for ((String, String) link in [("ANA", "rent"), ("Credit Refund", "card")]) {
          await linkExternal(f.db, (await f.external(link.$1)).externalTransactionPk,
              CashcavalEntryRef(transactionPk: link.$2));
        }
      });
      await openList(tester, textScale: scale);
      await openSheet(tester, ["ANA", "Credit Refund"]);
      expect(tester.takeException(), isNull);
      expect(inSheet("Linked Transaction"), findsOneWidget);
      expect(inSheet("The other transaction stays in Cashcaval without a bank transaction."), findsOneWidget);
      expect((chosen(tester, "external-merge-link-t:rent"), chosen(tester, "external-merge-link-t:card")),
          (false, true));
      await tester.ensureVisible(byKey("external-merge-link-t:rent"));
      await tester.tap(byKey("external-merge-link-t:rent"));
      await settleLong(tester, rounds: 2);
      // The link doesn't change the title.
      expect(chosen(tester, "external-merge-title-" + await pkOf(tester, "Credit Refund")), isTrue);
      await confirm(tester);
      String merged = await pkOf(tester, "Credit Refund");
      expect((await dbWork(tester, () => linkOf(f.db, merged)))?.key, "t:rent");
      expect(await dbWork(tester, () => f.db.select(f.db.transactions).get()), hasLength(2));
      await dismissSnackbars(tester);
    });
  }

  testWidgets("the sheet says when the amounts differ and when one source has several", (tester) async {
    f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      await import(ExternalSourceKind.notification, [row(9, -200, "FUEL HOLD", pending: true)]);
      await import(ExternalSourceKind.psd2, [row(8, -143.5, "ROADSIDE STATION")]);
      await import(ExternalSourceKind.scan, [row(8, -143.5, "Gas and Go")]);
      await import(ExternalSourceKind.scan, [row(7, -143.5, "Quick Pump")]);
    });
    await openList(tester, textScale: 1.5);
    await openSheet(tester, ["FUEL HOLD", "ROADSIDE", "Gas and Go", "Quick Pump"]);
    expect(tester.takeException(), isNull);
    expect(inSheet("Merge 4 Transactions"), findsOneWidget);
    expect(inSheet("The amounts differ. Only −143.50 RON will count."), findsOneWidget);
    expect(inSheet("App scan: 2 separate payments. They will count as one."), findsOneWidget);
    // The button stays in sight under a list that scrolls.
    expect(tester.getRect(byKey("external-merge-confirm")).bottom, lessThanOrEqualTo(1000));
    await confirm(tester);
    expect(await names(tester), hasLength(1));
    await dismissSnackbars(tester);
  });

  testWidgets("Split Sources on the page takes a merge apart, and shows only with several sources",
      (tester) async {
    await seed(tester);
    await openList(tester);
    await openSheet(tester, ["ANA", "Credit Refund"]);
    await confirm(tester);
    await dismissSnackbars(tester);
    Future<void> openDetailMenu(String name) async {
      await tester.tap(byKey("external-row-" + await pkOf(tester, name)));
      await settleLong(tester);
      await tester.tap(find.descendant(
          of: find.byType(ExternalTransactionPage), matching: find.byIcon(Icons.more_vert_rounded)));
      await settleLong(tester);
    }

    await openDetailMenu("Credit Refund");
    await tester.tap(find.text("Split sources"));
    await settleLong(tester);
    expect(find.text("Move To Its Own Row"), findsOneWidget);
    await tester.tap(find.text("ANA MARIN").last);
    await settleLong(tester);
    await dismissSnackbars(tester);
    expect(await names(tester), {"ANA MARIN", "Credit Refund", "BOGDAN SAVA"});
    await tester.tap(find.descendant(
        of: find.byType(ExternalTransactionPage), matching: find.byIcon(Icons.more_vert_rounded)));
    await settleLong(tester);
    expect(find.text("Ignore"), findsOneWidget);
    expect(find.text("Split sources"), findsNothing);
  });

  testWidgets("Merge with… in the review queue asks for the title too", (tester) async {
    f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      await import(ExternalSourceKind.notification, [row(20, -500, "CREDIT REFUND", pending: true)]);
      await import(ExternalSourceKind.statement, [row(20, -500, "ANA MARIN"), row(2, -9, "BOOK CORNER")],
          complete: true);
    });
    await pumpAndPush(
      tester,
      ReviewQueuePage(externalAccountPk: f.accountPk, initialSegment: ReviewSegment.conflicts),
    );
    await tapKey(tester, "review-conflict-merge-with");
    await tapKey(tester, "review-merge-" + await pkOf(tester, "ANA"));
    expect(inSheet("Merge 2 Transactions"), findsOneWidget);
    await tester.tap(byKey("external-merge-title-" + await pkOf(tester, "CREDIT")));
    await settleLong(tester, rounds: 2);
    await confirm(tester);
    await dismissSnackbars(tester);
    expect(await names(tester), {"CREDIT REFUND", "BOOK CORNER"});
  });
}
