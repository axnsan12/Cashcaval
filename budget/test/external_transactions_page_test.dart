import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/external/balanceLineRow.dart' show BalanceLineRow;
import 'package:budget/pages/external/externalTransactionPage.dart';
import 'package:budget/pages/external/externalTransactionsPage.dart';
import 'package:budget/widgets/dateDivider.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/filter_chips.dart';
import 'helpers/statement_harness.dart';

// The external transactions list (EA-22) and the detail (EA-23), on invented rows of "Meridian
// Card": a statement source whose last file was a CSV, and a notification source.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;
  late ExternalAccount account;

  setUpAll(setUpStatementTests);

  int bit(ExternalSourceKind kind) => 1 << kind.index;

  Future<void> seed(WidgetTester tester) async {
    (db, account) = await openStatementDatabase(tester);
    await run(tester, () async {
      ExternalAccountsDao dao = db.externalAccountsDao;
      ExternalSource statement = await dao.sourceOfKind(
        account.externalAccountPk,
        ExternalSourceKind.statement,
        label: "Statements",
      );
      ExternalSource notifications = await dao.sourceOfKind(
        account.externalAccountPk,
        ExternalSourceKind.notification,
        label: "Notifications",
      );
      await db
          .into(db.externalImports)
          .insert(
            ExternalImportsCompanion.insert(
              externalImportPk: Value("imp"),
              externalSourceFk: statement.externalSourcePk,
              externalAccountFk: account.externalAccountPk,
              periodStart: DateTime(2026, 10, 6),
              periodEnd: DateTime(2026, 11, 14),
              complete: true,
              status: ExternalImportStatus.applied,
              totalsCheck: ExternalTotalsCheck.passed,
              fileName: Value("meridian-nov.csv"),
              rowCount: 4,
            ),
          );
      await db
          .into(db.merchantRenameRules)
          .insert(
            MerchantRenameRulesCompanion.insert(
              merchantRenameRulePk: Value("rule-zip"),
              pattern: "ZIPRIDE*",
              displayName: "ZipRide",
              origin: RenameRuleOrigin.manual,
            ),
          );

      Future<void> transaction(
        String pk,
        DateTime date,
        String name,
        String raw,
        double amount,
        int kinds, {
        ExternalRowStatus status = ExternalRowStatus.booked,
        bool timeKnown = false,
        DateTime? booked,
        String? rule,
      }) => db
          .into(db.externalTransactions)
          .insert(
            ExternalTransactionsCompanion.insert(
              externalTransactionPk: pk,
              externalAccountFk: account.externalAccountPk,
              status: status,
              eventDate: date,
              eventTimeKnown: Value(timeKnown),
              bookingDate: Value(booked),
              amount: Value(amount),
              counterparty: Value(raw),
              displayName: Value(name),
              renameRuleFk: Value(rule),
              sourceKinds: kinds,
              primaryRowFk: pk + "-row",
              dateCreated: date,
            ),
          );

      Future<void> row(
        String pk,
        String transactionPk,
        ExternalSource source,
        DateTime date,
        String raw,
        double amount, {
        ExternalRowStatus status = ExternalRowStatus.booked,
        String? importPk,
        DateTime? booked,
        String? payload,
        bool timeKnown = false,
      }) => db
          .into(db.externalSourceRows)
          .insert(
            ExternalSourceRowsCompanion.insert(
              externalSourceRowPk: Value(pk),
              externalSourceFk: source.externalSourcePk,
              externalAccountFk: account.externalAccountPk,
              externalImportFk: Value(importPk),
              sourceRef: "ref:$pk",
              status: status,
              eventDate: date,
              eventTimeKnown: Value(timeKnown),
              bookingDate: Value(booked),
              amount: Value(amount),
              counterparty: Value(raw),
              rawPayload: Value(payload),
              externalTransactionFk: Value(transactionPk),
              firstSeen: Value(date.add(const Duration(minutes: 1))),
            ),
          );

      int both =
          bit(ExternalSourceKind.statement) |
          bit(ExternalSourceKind.notification);
      await transaction(
        "e-zip",
        DateTime(2026, 11, 13, 18, 42),
        "ZipRide",
        "ZIPRIDE *TRIP",
        -23.4,
        both,
        timeKnown: true,
        booked: DateTime(2026, 11, 14),
        rule: "rule-zip",
      );
      await row(
        "zip-n",
        "e-zip",
        notifications,
        DateTime(2026, 11, 13, 18, 42),
        "Card ••4821: 23.00 RON paid at ZIPRIDE*TRIP",
        -23.0,
        status: ExternalRowStatus.pending,
        timeKnown: true,
        payload: '{"title":"Meridian","text":"Card ••4821: 23.00 RON paid at ZIPRIDE*TRIP"}',
      );
      await row(
        "zip-s",
        "e-zip",
        statement,
        DateTime(2026, 11, 13),
        "ZIPRIDE *TRIP",
        -23.4,
        importPk: "imp",
        booked: DateTime(2026, 11, 14),
        payload: '{"row":3,"cells":["13.11.2026","ZIPRIDE *TRIP","23,40"]}',
      );

      await transaction(
        "e-fresh",
        DateTime(2026, 11, 13),
        "FreshMart",
        "FRESHMART 0423",
        -84,
        bit(ExternalSourceKind.statement),
      );
      await row(
        "fresh-s",
        "e-fresh",
        statement,
        DateTime(2026, 11, 13),
        "FRESHMART 0423",
        -84,
        importPk: "imp",
      );

      await transaction(
        "e-cafe",
        DateTime(2026, 11, 14, 9, 5),
        "Café Luna",
        "CAFE LUNA SRL",
        -9.5,
        bit(ExternalSourceKind.notification),
        status: ExternalRowStatus.pending,
        timeKnown: true,
      );
      await row(
        "cafe-n",
        "e-cafe",
        notifications,
        DateTime(2026, 11, 14, 9, 5),
        "CAFE LUNA SRL",
        -9.5,
        status: ExternalRowStatus.pending,
      );

      await transaction(
        "e-stream",
        DateTime(2026, 11, 12),
        "Streambox",
        "STREAMBOX",
        -39.99,
        bit(ExternalSourceKind.statement),
        status: ExternalRowStatus.voided,
      );
      await row(
        "stream-s",
        "e-stream",
        statement,
        DateTime(2026, 11, 12),
        "STREAMBOX",
        -39.99,
        importPk: "imp",
        status: ExternalRowStatus.voided,
      );

      await transaction(
        "e-petro",
        DateTime(2026, 10, 20),
        "Petro Plus",
        "PETRO+ 112",
        -210,
        bit(ExternalSourceKind.statement),
      );
      await row(
        "petro-s",
        "e-petro",
        statement,
        DateTime(2026, 10, 20),
        "PETRO+ 112",
        -210,
        importPk: "imp",
      );
    });
  }

  Future<void> openList(WidgetTester tester, {double textScale = 1}) =>
      pumpAndOpen(
        tester,
        (context) =>
            pushRoute(context, ExternalTransactionsPage(account: account)),
        textScale: textScale,
      );

  Finder rowOf(String pk) => find.byKey(ValueKey("external-row-$pk"));

  Set<String> shownRows() => {
    for (Element e in find.byType(ExternalTransactionRow).evaluate())
      (e.widget as ExternalTransactionRow).transaction.externalTransactionPk,
  };

  Future<void> searchFor(WidgetTester tester, String text) async {
    await tester.enterText(
      find.descendant(
        of: find.byKey(const ValueKey("external-transactions-search")),
        matching: find.byType(EditableText),
      ),
      text,
    );
    await settle(tester, rounds: 2);
  }

  testWidgets(
    'rows are grouped by day, with badges, pending, voided and faint old rows',
    (tester) async {
      phoneScreen(tester);
      await seed(tester);
      await openList(tester);

      expect(find.text("Meridian Card"), findsOneWidget);
      List<DateTime> days = [
        for (DateDivider divider in tester.widgetList<DateDivider>(
          find.byType(DateDivider),
        ))
          divider.date,
      ];
      expect(days, [
        DateTime(2026, 11, 14),
        DateTime(2026, 11, 13),
        DateTime(2026, 11, 12),
        // The clean slate that the account starts with.
        DateTime(2026, 11, 1),
        DateTime(2026, 10, 20),
      ]);
      expect(tester.widget<ExternalTransactionRow>(rowOf("e-zip")).beforeSlate, isFalse);
      expect(tester.widget<ExternalTransactionRow>(rowOf("e-petro")).beforeSlate, isTrue);
      expect(
        tester.getTopLeft(rowOf("e-cafe")).dy,
        lessThan(tester.getTopLeft(rowOf("e-zip")).dy),
      );
      expect(
        tester.getTopLeft(rowOf("e-zip")).dy,
        lessThan(tester.getTopLeft(rowOf("e-petro")).dy),
      );

      // ZipRide: the renamed merchant, the raw text below it, and both sources' badges.
      expect(
        find.descendant(of: rowOf("e-zip"), matching: find.text("ZipRide")),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: rowOf("e-zip"),
          matching: find.text("ZIPRIDE *TRIP"),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: rowOf("e-zip"), matching: find.text("Notif")),
        findsOneWidget,
      );
      expect(
        find.descendant(of: rowOf("e-zip"), matching: find.text("CSV")),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: rowOf("e-zip"),
          matching: find.textContaining("23.40"),
        ),
        findsOneWidget,
      );

      // Café Luna's stored status is pending, but only a notification reported it.
      expect(find.byKey(const ValueKey("external-pending-tag")), findsNothing);
      expect(find.widgetWithText(ChoiceChip, "Pending"), findsNothing);

      RichText struck = tester.widget<RichText>(
        find
            .descendant(
              of: rowOf("e-stream"),
              matching: find.byWidgetPredicate(
                (w) =>
                    w is RichText && w.text.toPlainText().contains("Streambox"),
              ),
            )
            .first,
      );
      expect(
        (struck.text as TextSpan).children!.first.style!.decoration,
        TextDecoration.lineThrough,
      );

      Opacity faint(String pk) => tester.widget<Opacity>(
        find.descendant(of: rowOf(pk), matching: find.byType(Opacity)).first,
      );
      expect(faint("e-petro").opacity, 0.5);
      expect(faint("e-fresh").opacity, 1);
    },
  );

  testWidgets('the filter chips and the search narrow the list', (
    tester,
  ) async {
    phoneScreen(tester);
    await seed(tester);
    await openList(tester);
    Set<String> all = {"e-cafe", "e-zip", "e-fresh", "e-stream", "e-petro"};
    expect(shownRows(), all);

    Future<void> tapChip(String label) => tapChipIn(tester, "external-transactions-filters", label);

    Finder lines = find.byType(BalanceLineRow);
    expect(lines, findsWidgets);
    await tapChip("Notifications");
    expect(shownRows(), {"e-cafe", "e-zip"});
    // The rows left would not add up to the balances.
    expect(lines, findsNothing);
    // Several sources at once show what any of them saw.
    await tapChip("Statements");
    expect(shownRows(), all);
    await tapChip("Notifications");
    expect(shownRows(), all.difference({"e-cafe"}));
    await tapChip("Balances");
    expect(shownRows(), all.difference({"e-cafe"}));
    expect(lines, findsWidgets);
    await tapChip("Statements");
    expect(shownRows(), isEmpty);
    expect(lines, findsWidgets);

    await tapChip("Balances");
    expect(shownRows(), all);

    await searchFor(tester, "fresh");
    expect(shownRows(), {"e-fresh"});
    await searchFor(tester, "84");
    expect(shownRows(), {"e-fresh"});
    await searchFor(tester, "23,4");
    expect(shownRows(), {"e-zip"});
    await searchFor(tester, "zipride");
    expect(shownRows(), {"e-zip"});
    await searchFor(tester, "nothing like it");
    expect(shownRows(), isEmpty);
    expect(find.text("No transactions match"), findsOneWidget);
  });

  testWidgets('only a payment that the bank lists as pending shows as pending', (
    tester,
  ) async {
    phoneScreen(tester);
    await seed(tester);
    await run(
      tester,
      () => db
          .into(db.externalTransactions)
          .insert(
            ExternalTransactionsCompanion.insert(
              externalTransactionPk: "e-hold",
              externalAccountFk: account.externalAccountPk,
              status: ExternalRowStatus.pending,
              eventDate: DateTime(2026, 11, 14),
              amount: Value(-61.18),
              counterparty: Value("BOOKNOOK"),
              displayName: Value("BookNook"),
              sourceKinds:
                  bit(ExternalSourceKind.psd2) |
                  bit(ExternalSourceKind.notification),
              primaryRowFk: "e-hold-row",
              dateCreated: DateTime(2026, 11, 14),
            ),
          ),
    );
    await openList(tester);
    Finder tag = find.byKey(const ValueKey("external-pending-tag"));
    expect(tag, findsOneWidget);
    expect(find.descendant(of: rowOf("e-hold"), matching: tag), findsOneWidget);
    await tapChipIn(tester, "external-transactions-states", "Pending");
    expect(shownRows(), {"e-hold"});
    await tapChipIn(tester, "external-transactions-states", "Pending");
    expect(shownRows(), hasLength(greaterThan(1)));

    await tester.tap(rowOf("e-cafe"));
    await settle(tester);
    expect(find.byKey(const ValueKey("external-merged")), findsOneWidget);
    expect(find.byKey(const ValueKey("external-merged-status")), findsNothing);
    expect(find.byKey(const ValueKey("seen-by-cafe-n")), findsOneWidget);
    expect(find.textContaining("Pending"), findsNothing);
  });

  testWidgets(
    'the detail shows the merged values and one Seen By card per source row',
    (tester) async {
      phoneScreen(tester);
      await seed(tester);
      await openList(tester);
      await tester.tap(rowOf("e-zip"));
      await settle(tester);

      expect(find.byType(ExternalTransactionPage), findsOneWidget);
      expect(find.text("External Transaction"), findsOneWidget);
      Finder merged = find.byKey(const ValueKey("external-merged"));
      expect(
        find.descendant(of: merged, matching: find.text("ZipRide")),
        findsOneWidget,
      );
      expect(
        find.descendant(of: merged, matching: find.textContaining("23.40")),
        findsOneWidget,
      );
      String dates = tester
          .widget<Text>(
            find.descendant(
              of: find.byKey(const ValueKey("external-merged-dates")),
              matching: find.byType(Text),
            ),
          )
          .data!;
      expect(dates, startsWith("Nov 13, "));
      expect(dates, contains("booked Nov 14"));
      expect(dates, endsWith("Meridian Card"));
      expect(find.text("Renamed by rule ZIPRIDE* → ZipRide"), findsOneWidget);
      expect(
        find.descendant(of: merged, matching: find.text("Booked")),
        findsOneWidget,
      );

      expect(find.text("Seen By"), findsOneWidget);
      Finder notification = find.byKey(const ValueKey("seen-by-zip-n"));
      Finder statement = find.byKey(const ValueKey("seen-by-zip-s"));
      expect(notification, findsOneWidget);
      expect(statement, findsOneWidget);

      // The notification said 23.00, so its amount is marked. It has no status to compare.
      expect(
        find.descendant(of: notification, matching: find.text("Notif")),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: notification,
          matching: find.textContaining("23.00"),
        ),
        findsWidgets,
      );
      expect(
        find.descendant(of: notification, matching: find.text("other amount")),
        findsOneWidget,
      );
      expect(
        find.descendant(of: notification, matching: find.text("other status")),
        findsNothing,
      );
      expect(
        find.descendant(
          of: statement,
          matching: find.byKey(const ValueKey("seen-by-differs")),
        ),
        findsNothing,
      );
      expect(
        find.descendant(of: statement, matching: find.text("CSV")),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: statement,
          matching: find.textContaining("From meridian-nov.csv"),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: statement,
          matching: find.textContaining("Arrived Nov 13"),
        ),
        findsOneWidget,
      );

      // The raw payload opens on demand.
      expect(find.byKey(const ValueKey("seen-by-payload")), findsNothing);
      await tester.tap(
        find.descendant(
          of: notification,
          matching: find.byKey(const ValueKey("seen-by-toggle-raw")),
        ),
      );
      await settle(tester, rounds: 2);
      expect(find.byKey(const ValueKey("seen-by-payload")), findsOneWidget);
      expect(find.textContaining('"title": "Meridian"'), findsOneWidget);
    },
  );

  for (double scale in [1.0, 1.3]) {
    testWidgets('Show Raw Data lines up with the text of its card at text scale $scale', (tester) async {
      phoneScreen(tester, width: 360, height: 2400);
      await seed(tester);
      await openList(tester, textScale: scale);
      await tester.tap(rowOf("e-zip"));
      await settle(tester);

      Finder card = find.byKey(const ValueKey("seen-by-zip-s"));
      Rect textRect(Pattern text) =>
          tester.getRect(find.descendant(of: card, matching: find.textContaining(text)));
      Rect arrived = textRect("Arrived Nov 13");
      Rect link = textRect("Show Raw Data");
      expect(link.left, arrived.left);
      expect(link.top - arrived.bottom, inInclusiveRange(0, 6));
      // The card's own padding and little more.
      expect(tester.getRect(card).bottom - link.bottom, lessThanOrEqualTo(12 + 4 + 2));
      // The section titles start where the page's content does.
      expect(tester.getTopLeft(find.text("Seen By")).dx, 18);
      expect(tester.getTopLeft(find.text("In Cashcaval")).dx, 18);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('at twice the text size the amounts stay right-aligned', (
    tester,
  ) async {
    phoneScreen(tester, width: 360, height: 2400);
    await seed(tester);
    await openList(tester, textScale: 2);
    expect(tester.takeException(), isNull);
    List<double> rightEdges = [
      for (Element e
          in find.byKey(const ValueKey("external-row-amount")).evaluate())
        tester.getTopRight(find.byElementPredicate((other) => other == e)).dx,
    ];
    expect(rightEdges.length, greaterThanOrEqualTo(3));
    for (double edge in rightEdges) {
      expect(edge, closeTo(rightEdges.first, 0.5));
    }
    expect(rightEdges.first, greaterThan(300));

    await tester.tap(rowOf("e-zip"));
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.text("Seen By"), findsOneWidget);
  });
}
