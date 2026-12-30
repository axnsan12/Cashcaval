import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/external/externalAccountPage.dart';
import 'package:budget/pages/external/externalTransactionPage.dart';
import 'package:budget/pages/external/externalTransactionsPage.dart';
import 'package:budget/pages/external/typedTransactionSheet.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/typedRows.dart';
import 'package:budget/widgets/balanceCheckCard.dart' show balanceDayText;
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/sheet_rows.dart';
import 'helpers/slate_fixture.dart';
import 'helpers/statement_harness.dart';
import 'helpers/widget_harness.dart' show dismissSnackbars, loadAppFonts;

// Inserting an external transaction by hand (EA-52): the "+" menu, the form and what it warns about, the
// red line that fills it in, and changing the transaction afterwards. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;
  late ExternalAccount account;

  setUpAll(() async {
    await setUpStatementTests();
    await loadAppFonts();
  });

  DateTime daysAgo(int days, [int hour = 0, int minute = 0]) {
    DateTime now = DateTime.now();
    return DateTime(now.year, now.month, now.day - days, hour, minute);
  }

  Finder byKey(String key) => find.byKey(ValueKey(key));

  // An account whose bank listed a payment of 25.00 yesterday, with two readings that differ by 9.50 more
  // than its transactions.
  Future<void> seed(WidgetTester tester) async {
    (db, account) = await openStatementDatabase(tester);
    await run(tester, () async {
      await db.into(db.categories).insert(
          CategoriesCompanion.insert(categoryPk: Value("food"), name: "Food", order: 0));
      await startAccountOn(db, account.externalAccountPk, daysAgo(30));
      await bankListsSince(db, account.externalAccountPk, daysAgo(60));
      ExternalSource bank = await db.externalAccountsDao
          .sourceOfKind(account.externalAccountPk, ExternalSourceKind.psd2, label: "Bank");
      await ExternalImporter(db).apply(ExternalImportRequest(
        accountPk: account.externalAccountPk,
        sourcePk: bank.externalSourcePk,
        rows: [
          ParsedRow(
            eventDate: daysAgo(1),
            bookingDate: daysAgo(1),
            amount: -25,
            counterparty: "PHONE TOP-UP",
            sourceId: "b1",
          ),
        ],
      ));
      for ((String, double, DateTime) r in [
        ("r1", -100, daysAgo(10, 9)),
        ("r2", -109.50, daysAgo(4, 9)),
      ]) {
        await db.externalAccountsDao.saveReading(
          balancePk: r.$1,
          accountPk: account.externalAccountPk,
          amount: r.$2,
          referenceDate: r.$3,
        );
      }
    });
  }

  Future<void> openList(WidgetTester tester, {double textScale = 1}) => pumpAndOpen(
        tester,
        (context) => pushRoute(context, ExternalTransactionsPage(account: account)),
        textScale: textScale,
      );

  Future<void> openForm(WidgetTester tester) async {
    await tester.tap(byKey("external-transactions-add"));
    await settle(tester);
    await tester.tap(byKey("external-add-transaction"));
    await settle(tester);
    expect(find.byType(TypedTransactionSheet), findsOneWidget);
  }

  Future<void> enter(WidgetTester tester, String field, String text) async {
    await tester.enterText(
        find.descendant(of: byKey("external-insert-" + field), matching: find.byType(EditableText)), text);
    await settle(tester);
  }

  Future<void> save(WidgetTester tester) async {
    await tester.tap(byKey("external-insert-save"));
    await settle(tester);
  }

  Future<ExternalTransaction> typed(WidgetTester tester) => run(
      tester,
      () async => (await db.select(db.externalTransactions).get())
          .firstWhere((x) => x.sourceKinds & (1 << ExternalSourceKind.manual.index) != 0));

  for (double scale in [1.0, 1.5]) {
    testWidgets("the end of the list stays clear of the + button, at text scale $scale", (tester) async {
      phoneScreen(tester, width: 360, height: 420);
      await seed(tester);
      await openList(tester, textScale: scale);
      await tester.drag(find.byType(CustomScrollView).first, const Offset(0, -2000));
      await settle(tester);
      expect(
        tester.getRect(byKey("external-balance-r1")).bottom,
        lessThanOrEqualTo(tester.getRect(byKey("external-transactions-add")).top),
      );
    });

    testWidgets("the rows of the + menu line up with its title, at text scale $scale", (tester) async {
      phoneScreen(tester, width: 360, height: 1800);
      await seed(tester);
      await openList(tester, textScale: scale);
      await tester.tap(byKey("external-transactions-add"));
      await settle(tester);
      expectRowsLineUpWithTitle(tester);
    });

    testWidgets("the rows of a balance's sheet line up with its title, at text scale $scale",
        (tester) async {
      phoneScreen(tester, width: 360, height: 1800);
      await seed(tester);
      await openList(tester, textScale: scale);
      await tester.ensureVisible(byKey("external-balance-r2"));
      await settle(tester);
      await tester.tap(byKey("external-balance-r2"));
      await settle(tester);
      expect(byKey("balance-line-insert"), findsOneWidget);
      expectRowsLineUpWithTitle(tester);
    });

    testWidgets("+ inserts a transaction and offers to add it to Cashcaval, at text scale $scale",
        (tester) async {
      phoneScreen(tester, width: 360, height: 1800);
      await seed(tester);
      await openList(tester, textScale: scale);
      await openForm(tester);
      expect(tester.widget<Button>(byKey("external-insert-save")).disabled, isTrue);
      await enter(tester, "amount", "7,20");
      await enter(tester, "name", "Kiosk");
      await enter(tester, "note", "paid in a hurry");
      expect(byKey("external-insert-listed"), findsNothing);
      await save(tester);
      ExternalTransaction x = await typed(tester);
      expect([x.amount, x.displayName, x.note, x.eventTimeKnown], [-7.20, "Kiosk", "paid in a hurry", true]);
      expect(find.text("Transaction inserted"), findsOneWidget);
      expect(find.textContaining("Tap to add to Cashcaval"), findsOneWidget);
      await dismissSnackbars(tester);
      Finder row = byKey("external-row-" + x.externalTransactionPk);
      expect(find.descendant(of: row, matching: find.text("Kiosk")), findsWidgets);
      expect(find.descendant(of: row, matching: find.text("By hand")), findsOneWidget);
    });

    testWidgets("the form names a transaction that is already in the list, at text scale $scale",
        (tester) async {
      phoneScreen(tester, width: 360, height: 1800);
      await seed(tester);
      await openList(tester, textScale: scale);
      await openForm(tester);
      await enter(tester, "amount", "25");
      expect(byKey("external-insert-listed"), findsOneWidget);
      expect(find.textContaining("${balanceDayText(daysAgo(1))} • Bank"), findsOneWidget);
      // Money in of the same amount is something else.
      await tester.tap(find.descendant(
          of: find.byType(TypedTransactionSheet), matching: find.text("Income")));
      await settle(tester);
      expect(byKey("external-insert-listed"), findsNothing);
      await save(tester);
      expect((await typed(tester)).amount, 25);
      await dismissSnackbars(tester);
    });
  }

  testWidgets("Cancel inserts nothing", (tester) async {
    phoneScreen(tester, height: 1800);
    await seed(tester);
    await openList(tester);
    await openForm(tester);
    await enter(tester, "amount", "7.20");
    await tester.tap(byKey("external-insert-cancel"));
    await settle(tester);
    expect(await run(tester, () => db.select(db.externalTransactions).get()), hasLength(1));
  });

  testWidgets("a line that doesn't match fills the form in, and then matches", (tester) async {
    phoneScreen(tester, height: 1800);
    await seed(tester);
    await openList(tester);
    await tester.tap(byKey("external-balance-r2"));
    await settle(tester);
    await tester.tap(byKey("balance-line-insert"));
    await settle(tester);
    TextInput amount = tester.widget(byKey("external-insert-amount"));
    expect(amount.controller!.text, "9.50");
    expect(find.text(balanceDayText(daysAgo(5))), findsOneWidget);
    expect(find.text("No time"), findsOneWidget);
    await save(tester);
    await dismissSnackbars(tester);
    ExternalTransaction x = await typed(tester);
    expect([x.amount, x.eventDate, x.eventTimeKnown], [-9.50, daysAgo(5), false]);
    expect(find.textContaining("Matches • 1 transaction"), findsOneWidget);
  });

  testWidgets("the transaction's page changes it until a source reports it", (tester) async {
    phoneScreen(tester, height: 1800);
    await seed(tester);
    String pk = await run(
      tester,
      () => insertTypedTransaction(
        db,
        account,
        TypedTransaction(amount: -52, date: daysAgo(3, 18, 10), timeKnown: true, name: "Kiosk"),
        now: DateTime.now().subtract(const Duration(minutes: 5)),
      ),
    );
    await pumpAndOpen(
      tester,
      (context) => pushRoute(context, ExternalTransactionPage(externalTransactionPk: pk)),
    );
    // The name is the user's own: no merchant text, no rule and no status.
    expect(find.byIcon(Icons.drive_file_rename_outline_rounded), findsNothing);
    expect(byKey("external-merged-rule"), findsNothing);
    expect(byKey("external-merged-status"), findsNothing);
    expect(find.textContaining("Inserted "), findsOneWidget);

    await tester.tap(byKey("seen-by-edit"));
    await settle(tester);
    expect(find.text("Edit Transaction"), findsOneWidget);
    expect(tester.widget<TextInput>(byKey("external-insert-amount")).controller!.text, "52.00");
    await enter(tester, "amount", "25");
    await save(tester);
    expect((await typed(tester)).amount, -25);

    await run(tester, () async {
      ExternalSource bank = (await db.externalAccountsDao.getSources(account.externalAccountPk))
          .firstWhere((s) => s.kind == ExternalSourceKind.psd2);
      await ExternalImporter(db).apply(ExternalImportRequest(
        accountPk: account.externalAccountPk,
        sourcePk: bank.externalSourcePk,
        rows: [ParsedRow(eventDate: daysAgo(3), amount: -25, counterparty: "LUMEN", sourceId: "b2")],
      ));
    });
    await settle(tester);
    ExternalTransaction x = await typed(tester);
    expect([x.externalTransactionPk, x.displayName], [pk, "Lumen"]);
    expect(byKey("seen-by-edit"), findsNothing);
    expect(find.byIcon(Icons.drive_file_rename_outline_rounded), findsOneWidget);
  });

  testWidgets("the account's page doesn't list By hand as a source", (tester) async {
    phoneScreen(tester, height: 2400);
    await seed(tester);
    await run(tester, () => insertTypedTransaction(db, account, TypedTransaction(amount: -7, date: daysAgo(2))));
    await pumpAndOpen(
      tester,
      (context) => pushRoute(
          context, ExternalAccountPage(externalAccountPk: account.externalAccountPk)),
    );
    expect(byKey("external-source-row-psd2"), findsOneWidget);
    expect(byKey("external-source-row-manual"), findsNothing);
    expect(find.text("By hand"), findsNothing);
  });
}
