import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/external/awaitingStatementPage.dart';
import 'package:budget/pages/external/externalTransactionPage.dart';
import 'package:budget/pages/external/externalTransactionsPage.dart';
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/matchRunner.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/filter_chips.dart';
import 'helpers/matching_fixture.dart';
import 'helpers/statement_harness.dart';
import 'helpers/widget_harness.dart' show loadAppFonts;

// Payments that the last statement doesn't list yet (docs/features/external-accounts.md §7.7): the list (EA-22) shows the
// state that they have otherwise, and the detail (EA-23) says when the next statement should list them. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;
  late ExternalAccount account;
  late ExternalSource notifications;
  late ExternalSource statements;

  setUpAll(() async {
    await setUpStatementTests();
    await loadAppFonts();
  });

  DateTime nov(int day, [int hour = 12]) => DateTime(2026, 11, day, hour);

  Future<void> importStatement(List<ParsedRow> rows, DateTime start, DateTime end, double closing) =>
      ExternalImporter(db).apply(ExternalImportRequest(
        accountPk: account.externalAccountPk,
        sourcePk: statements.externalSourcePk,
        rows: rows,
        periodStart: start,
        periodEnd: end,
        complete: true,
        totals: ImportTotals(closingBalance: closing),
      ));

  // The statement up to Nov 5 lists the grocer alone. Notifications saw four payments of its last days, which post up to
  // 3 days later: Café Luna is linked, ZipRide has nothing in Cashcaval, BookNook is ignored, and the shop has a
  // transaction that fits except for its name. Streambox came after the statement's end.
  Future<void> seed(WidgetTester tester) async {
    (db, account) = await openStatementDatabase(tester);
    await run(tester, () async {
      ExternalAccountsDao dao = db.externalAccountsDao;
      account = account.copyWith(postingDelayDays: const Value(3));
      await dao.updateAccount(account);
      notifications = await dao.sourceOfKind(account.externalAccountPk, ExternalSourceKind.notification,
          label: "Notifications");
      statements =
          await dao.sourceOfKind(account.externalAccountPk, ExternalSourceKind.statement, label: "Statements");
      await db.into(db.categories).insert(
          CategoriesCompanion.insert(categoryPk: const Value("food"), name: "Food", order: 0));
      for (var (String name, double amount, DateTime at) in [
        ("Salary", 2000.0, DateTime(2026, 10, 10)),
        ("Grocer", -100.0, nov(2)),
        ("Café Luna", -12.0, nov(5)),
        ("Birthday gift", -30.0, nov(4)),
        ("Streambox", -39.99, nov(7)),
      ]) {
        await db.into(db.transactions).insert(TransactionsCompanion.insert(
              transactionPk: Value(name),
              name: name,
              amount: amount,
              note: "",
              categoryFk: "food",
              walletFk: const Value("card"),
              dateCreated: Value(at),
              paid: const Value(true),
            ));
      }
      await ExternalImporter(db).apply(ExternalImportRequest(
        accountPk: account.externalAccountPk,
        sourcePk: notifications.externalSourcePk,
        rows: [
          MatchingFixture.row(nov(5), -12, "CAFE LUNA"),
          MatchingFixture.row(nov(4, 9), -18.2, "ZIPRIDE TRIP"),
          MatchingFixture.row(nov(3), -41.3, "BOOKNOOK"),
          MatchingFixture.row(nov(4), -30, "SHOP 14"),
          MatchingFixture.row(nov(7), -39.99, "STREAMBOX"),
        ],
      ));
      await importStatement([MatchingFixture.row(nov(2), -100, "GROCER", booked: nov(3))],
          DateTime(2026, 10, 6), DateTime(2026, 11, 5), 1900);
      await runMatchingForAccount(db, account.externalAccountPk);
      await ignoreExternal(db, await pkOf(db, "BOOKNOOK"));
    });
  }

  Future<ReviewQueue> queueOf(WidgetTester tester) => run(tester, () async =>
      loadReviewQueue(db, (await db.externalAccountsDao.getAccount(account.externalAccountPk))!));

  Future<String> rowPk(WidgetTester tester, String name) => run(tester, () => pkOf(db, name));

  Future<void> openList(WidgetTester tester, {double textScale = 1}) => pumpAndOpen(
        tester,
        (context) => pushRoute(context, ExternalTransactionsPage(account: account)),
        textScale: textScale,
      );

  Finder rowOf(String pk) => find.byKey(ValueKey("external-row-$pk"));
  Finder byKey(String key) => find.byKey(ValueKey(key));

  Future<Map<String, String>> shownStates(WidgetTester tester) async => {
        for (Element row in find.byType(ExternalTransactionRow).evaluate())
          (row.widget as ExternalTransactionRow).transaction.counterparty!: tester
              .widget<TextFont>(find.descendant(
                  of: find.byWidget(row.widget), matching: byKey("external-row-state")))
              .text,
      };

  Future<String?> noteOn(WidgetTester tester, String name) async {
    await tester.tap(rowOf(await rowPk(tester, name)));
    await settle(tester);
    expect(find.byType(ExternalTransactionPage), findsOneWidget);
    Finder note = byKey("external-merged-next-statement");
    String? text = note.evaluate().isEmpty ? null : tester.widget<TextFont>(note).text;
    Navigator.of(tester.element(find.byType(ExternalTransactionPage))).pop();
    await settle(tester);
    return text;
  }

  String awaitingNote() => "Not on the statement yet · next one by ${externalDateText(DateTime(2026, 12, 5))}";

  for (double scale in [1.0, 1.3]) {
    testWidgets("the list shows the state of a payment that waits for its statement, at text scale $scale",
        (tester) async {
      phoneScreen(tester, width: 360, height: 2400);
      await seed(tester);
      ReviewQueue queue = await queueOf(tester);
      expect(
        {
          for (ExternalTransaction x in queue.state.transactions.values)
            if (queue.nextStatementOf(x.externalTransactionPk) != null) x.counterparty,
        },
        {"CAFE LUNA", "ZIPRIDE TRIP", "SHOP 14"},
      );

      await openList(tester, textScale: scale);
      expect(await shownStates(tester), {
        "STREAMBOX": "✓ Linked",
        "CAFE LUNA": "✓ Linked",
        "ZIPRIDE TRIP": "• Unmatched",
        "SHOP 14": "? Suggested",
        "BOOKNOOK": "– Ignored",
        "GROCER": "✓ Linked",
      });
      expect(find.textContaining("in Cashcaval"), findsNothing);
      expect(find.textContaining("◷"), findsNothing);
      // The amount, and the state below it, end at the same edge in both linked rows.
      Rect state(String pk) =>
          tester.getRect(find.descendant(of: rowOf(pk), matching: byKey("external-row-state")));
      expect(state(await rowPk(tester, "CAFE LUNA")).right,
          closeTo(state(await rowPk(tester, "STREAMBOX")).right, 0.5));

      expect(find.widgetWithText(ChoiceChip, "Awaiting statement"), findsNothing);
      await tapChipIn(tester, "external-transactions-states", "Linked");
      expect((await shownStates(tester)).keys, ["STREAMBOX", "CAFE LUNA", "GROCER"]);
      await tapChipIn(tester, "external-transactions-states", "Linked");
      await tapChipIn(tester, "external-transactions-states", "Unmatched");
      expect((await shownStates(tester)).keys, ["ZIPRIDE TRIP"]);
      expect(tester.takeException(), isNull);
    });

    testWidgets("its own page says when the next statement should list it, at text scale $scale", (tester) async {
      phoneScreen(tester, width: 360, height: 2400);
      await seed(tester);
      await openList(tester, textScale: scale);
      expect(await noteOn(tester, "ZIPRIDE TRIP"), awaitingNote());
      // On the statement, after its end, and ignored.
      expect(await noteOn(tester, "GROCER"), isNull);
      expect(await noteOn(tester, "STREAMBOX"), isNull);
      expect(await noteOn(tester, "BOOKNOOK"), isNull);

      await tester.tap(rowOf(await rowPk(tester, "CAFE LUNA")));
      await settle(tester);
      Finder note = byKey("external-merged-next-statement");
      expect(tester.widget<TextFont>(note).text, awaitingNote());
      // It stands below the badges, at the edge of the dates, and inside the card.
      Rect card = tester.getRect(byKey("external-merged"));
      Rect dates = tester.getRect(byKey("external-merged-dates"));
      expect(tester.getRect(note).left, dates.left);
      expect(tester.getRect(note).top, greaterThan(dates.bottom));
      expect(tester.getRect(note).right, lessThanOrEqualTo(card.right));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets("a statement's balance check and its page still leave these payments out", (tester) async {
    phoneScreen(tester, width: 360, height: 2400);
    await seed(tester);
    StatementCheckpoint checkpoint = (await queueOf(tester)).balances.checkpoints.single;
    expect(checkpoint.point.waiting, contains(await rowPk(tester, "CAFE LUNA")));
    expect(checkpoint.point.cashcavalWithAll - checkpoint.point.cashcaval, closeTo(-12, 1e-9));

    await pumpAndOpen(
      tester,
      (context) => pushRoute(
        context,
        AwaitingStatementPage(
          externalAccountPk: account.externalAccountPk,
          checkpointKey: checkpoint.row.key,
        ),
      ),
    );
    Finder row = byKey("balance-awaiting-${await rowPk(tester, "CAFE LUNA")}");
    expect(find.descendant(of: row, matching: find.text("in Cashcaval ✓")), findsOneWidget);
    expect(
      find.descendant(of: row, matching: find.text("◷ by ${externalDateText(DateTime(2026, 12, 5))}")),
      findsOneWidget,
    );
  });

  testWidgets("a payment that the next statement lacks too becomes a conflict, and loses the note", (tester) async {
    phoneScreen(tester, width: 360, height: 2400);
    await seed(tester);
    await run(tester, () async {
      await importStatement([
        MatchingFixture.row(nov(4, 9), -18.2, "ZIPRIDE TRIP", booked: nov(6)),
        MatchingFixture.row(nov(4), -30, "SHOP 14", booked: nov(6)),
        MatchingFixture.row(nov(7), -39.99, "STREAMBOX", booked: nov(8)),
      ], nov(6, 0), DateTime(2026, 12, 5), 1811.81);
      await runMatchingForAccount(db, account.externalAccountPk);
    });
    await openList(tester);
    Map<String, String> states = await shownStates(tester);
    expect(states["CAFE LUNA"], "⚠ Conflict");
    expect(states["ZIPRIDE TRIP"], "• Unmatched");
    expect((await queueOf(tester)).conflicts.map((c) => (c.kind, c.row.x.counterparty)),
        contains((ExternalConflict.notConfirmed, "CAFE LUNA")));
    expect(await noteOn(tester, "CAFE LUNA"), isNull);
    expect(await noteOn(tester, "ZIPRIDE TRIP"), isNull);
  });

  testWidgets("before the clean slate nothing waits for a statement", (tester) async {
    phoneScreen(tester, width: 360, height: 2400);
    await seed(tester);
    await run(
      tester,
      () => db.externalAccountsDao.saveSlate(
        accountPk: account.externalAccountPk,
        type: ExternalBalanceType.cashcaval,
        amount: 0,
        referenceDate: slateEndOf(nov(6)),
      ),
    );
    await openList(tester);
    expect((await shownStates(tester))["ZIPRIDE TRIP"], "– Ignored");
    expect(await noteOn(tester, "CAFE LUNA"), isNull);
  });
}

// The key of the external transaction with this merchant text.
Future<String> pkOf(FinanceDatabase db, String counterparty) async => (await (db.select(db.externalTransactions)
          ..where((x) => x.counterparty.equals(counterparty)))
        .getSingle())
    .externalTransactionPk;
