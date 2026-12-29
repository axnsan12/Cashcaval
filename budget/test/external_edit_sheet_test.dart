import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/external/externalTransactionPage.dart';
import 'package:budget/pages/external/typedTransactionSheet.dart';
import 'package:budget/struct/external/editExternal.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/initializeBiometrics.dart' show screenLockForTesting;
import 'package:budget/struct/privateMode.dart';
import 'package:budget/widgets/balanceCheckCard.dart' show balanceDayText;
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/statement_harness.dart';
import 'helpers/widget_harness.dart' show dismissSnackbars, loadAppFonts;

// Editing an external transaction from its page (EA-72): the menu, the form with what the source says, the Edited tag,
// and the way back. Data is invented. external_edit_test.dart covers what happens in the database.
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
  Finder inField(String key) => find.descendant(of: byKey(key), matching: find.byType(EditableText));

  Future<void> import(WidgetTester tester, ExternalSourceKind kind, List<ParsedRow> rows) => run(tester, () async {
        ExternalSource source = await db.externalAccountsDao
            .sourceOfKind(account.externalAccountPk, kind, label: kind.name);
        await ExternalImporter(db).apply(ExternalImportRequest(
          accountPk: account.externalAccountPk,
          sourcePk: source.externalSourcePk,
          rows: rows,
        ));
      });

  ParsedRow payment(double? amount, {double? originalAmount, String? note}) => ParsedRow(
        eventDate: daysAgo(3),
        amount: amount,
        originalAmount: originalAmount,
        originalCurrency: originalAmount == null ? null : "eur",
        counterparty: "TUDOR SAVA",
        note: note,
        sourceId: "t$amount",
        lineText: "t$amount",
      );

  Future<List<ExternalTransaction>> all(WidgetTester tester) =>
      run(tester, () => db.select(db.externalTransactions).get());

  Future<void> openPage(WidgetTester tester, {double textScale = 1}) async {
    String pk = (await all(tester)).last.externalTransactionPk;
    await pumpAndOpen(
      tester,
      (context) => pushRoute(context, ExternalTransactionPage(externalTransactionPk: pk)),
      textScale: textScale,
    );
  }

  Future<void> openMenu(WidgetTester tester) async {
    await tester.tap(find.byIcon(Icons.more_vert_rounded).last);
    await settle(tester);
  }

  Future<void> openForm(WidgetTester tester) async {
    await tester.tap(find.byTooltip("Edit"));
    await settle(tester);
    expect(find.byType(TypedTransactionSheet), findsOneWidget);
  }

  Future<void> save(WidgetTester tester) async {
    await tester.ensureVisible(byKey("external-insert-save"));
    await tester.tap(byKey("external-insert-save"));
    await settle(tester);
    expect(find.byType(TypedTransactionSheet), findsNothing);
  }

  for (bool confirmed in [false, true]) {
    testWidgets("private mode opens the form of a payment in another currency ${confirmed ? "after" : "not without"} the "
        "screen lock", (tester) async {
      int asked = 0;
      screenLockForTesting = () async {
        asked++;
        return confirmed;
      };
      privateMode.value = const PrivateMode(hides: HiddenAmounts.all);
      addTearDown(() {
        privateMode.value = const PrivateMode();
        screenLockForTesting = null;
      });
      phoneScreen(tester, width: 360, height: 1900);
      (db, account) = await openStatementDatabase(tester);
      // The account's amount isn't known yet.
      await import(tester, ExternalSourceKind.notification, [payment(null, originalAmount: -20)]);
      await openPage(tester);
      await tester.tap(find.byTooltip("Edit"));
      await settle(tester);
      expect(asked, 1);
      expect(find.byType(TypedTransactionSheet), confirmed ? findsOneWidget : findsNothing);
      if (confirmed) {
        expect(tester.widget<TextInput>(byKey("external-edit-original")).controller!.text, "20.00");
      }
    });
  }

  for (double scale in [1.0, 1.5]) {
    testWidgets("the sign of a scan is turned and brought back, at text scale $scale", (tester) async {
      phoneScreen(tester, width: 360, height: 1900);
      (db, account) = await openStatementDatabase(tester);
      await import(tester, ExternalSourceKind.scan, [payment(-50, note: "Card")]);
      await openPage(tester, textScale: scale);
      expect(byKey("external-merged-edited"), findsNothing);

      await openForm(tester);
      expect(find.text("Edit Transaction"), findsOneWidget);
      expect(tester.widget<TextInput>(byKey("external-insert-amount")).controller!.text, "50.00");
      expect(find.textContaining("Source:"), findsNothing);
      expect(byKey("external-edit-use-source"), findsNothing);
      expect(byKey("external-edit-original"), findsNothing);
      await tester.tap(find.descendant(of: find.byType(TypedTransactionSheet), matching: find.text("Income")));
      await settle(tester);
      // What the scan read stands right under the amount.
      Rect amount = tester.getRect(byKey("external-insert-amount"));
      Rect source = tester.getRect(byKey("external-edit-source-amount"));
      expect(source.top, greaterThanOrEqualTo(amount.bottom));
      expect(source.bottom, lessThanOrEqualTo(tester.getRect(byKey("external-insert-name")).top));
      expect(find.descendant(of: byKey("external-edit-source-amount"), matching: find.textContaining("50.00")),
          findsOneWidget);
      await save(tester);
      expect((await all(tester)).single.amount, 50);
      expect(find.descendant(of: byKey("external-merged-edited"), matching: find.text("Edited")), findsOneWidget);
      // The scan's card shows its own amount as another one.
      expect(byKey("seen-by-differs"), findsOneWidget);

      await openForm(tester);
      await tester.ensureVisible(byKey("external-edit-use-source"));
      await tester.tap(byKey("external-edit-use-source"));
      await settle(tester);
      expect(find.textContaining("Source:"), findsNothing);
      await save(tester);
      expect((await all(tester)).single.amount, -50);
      expect(byKey("external-merged-edited"), findsNothing);
      expect(byKey("seen-by-differs"), findsNothing);
    });

    testWidgets("every value can be edited, and shows what the source says, at text scale $scale",
        (tester) async {
      phoneScreen(tester, width: 360, height: 2200);
      (db, account) = await openStatementDatabase(tester);
      await import(tester, ExternalSourceKind.scan, [payment(-59.6, originalAmount: -12, note: "Card •• 4821")]);
      await openPage(tester, textScale: scale);
      await openForm(tester);
      // Both amounts say their currency, also while they are filled in.
      for ((String, String) field in [("external-insert-amount", "RON"), ("external-edit-original", "EUR")]) {
        expect(find.descendant(of: byKey(field.$1), matching: find.textContaining(field.$2)).hitTestable(),
            findsWidgets, reason: field.$1);
      }
      await tester.enterText(inField("external-insert-amount"), "74.55");
      await tester.enterText(inField("external-edit-original"), "15");
      await tester.enterText(inField("external-insert-name"), "Lunch with Tudor and the whole team from the office");
      await tester.enterText(inField("external-insert-note"), "paid back later");
      await settle(tester);
      for ((String, String) said in [
        ("amount", "59.60"),
        ("original", "12"),
        ("name", "Source: Tudor Sava"),
        ("note", "Source: Card •• 4821"),
      ]) {
        expect(
          find.descendant(
              of: byKey("external-edit-source-" + said.$1), matching: find.textContaining(said.$2)),
          findsOneWidget,
          reason: said.$1,
        );
      }
      expect(byKey("external-edit-source-date"), findsNothing);
      await save(tester);
      ExternalTransaction x = (await all(tester)).single;
      expect([x.amount, x.originalAmount, x.displayName, x.note],
          [-74.55, -15, "Lunch with Tudor and the whole team from the office", "paid back later"]);
      // The name is the user's own now, so the page offers no rule for it, and still shows the merchant's text.
      expect(byKey("external-merged-rule"), findsNothing);
      expect(find.textContaining("TUDOR SAVA"), findsWidgets);
      await openMenu(tester);
      expect(find.text("Rename Merchant"), findsNothing);
    });
  }

  for (double scale in [1.0, 1.5]) {
    testWidgets("Save stays in view when the source's values appear, at text scale $scale", (tester) async {
      phoneScreen(tester, width: 360, height: 900);
      (db, account) = await openStatementDatabase(tester);
      await import(tester, ExternalSourceKind.scan, [payment(-50, note: "Card")]);
      await openPage(tester, textScale: scale);
      await openForm(tester);
      double before = tester.getRect(byKey("external-insert-save")).bottom;
      expect(before, lessThanOrEqualTo(900));
      await tester.tap(find.descendant(of: find.byType(TypedTransactionSheet), matching: find.text("Income")));
      await settle(tester);
      expect(byKey("external-edit-source-amount"), findsOneWidget);
      expect(tester.getRect(byKey("external-insert-save")).bottom, lessThanOrEqualTo(900));
      await tester.tap(byKey("external-insert-cancel"));
      await settle(tester);
    });
  }

  testWidgets("Save waits for the amounts that the source names", (tester) async {
    phoneScreen(tester, height: 1900);
    (db, account) = await openStatementDatabase(tester);
    await import(tester, ExternalSourceKind.notification, [payment(null, originalAmount: -12)]);
    await openPage(tester);
    await openForm(tester);
    bool disabled() => tester.widget<Button>(byKey("external-insert-save")).disabled;
    // The notification names euros alone, and the account's amount can stay open.
    expect(tester.widget<TextInput>(byKey("external-insert-amount")).controller!.text, "");
    expect(disabled(), isFalse);
    await tester.enterText(inField("external-edit-original"), "");
    await settle(tester);
    expect(disabled(), isTrue);
    await tester.enterText(inField("external-edit-original"), "15");
    await settle(tester);
    await save(tester);
    ExternalTransaction x = (await all(tester)).single;
    expect((x.amount, x.originalAmount), (null, -15));
  });

  testWidgets("the page follows a transaction that turns out to be the bank's", (tester) async {
    phoneScreen(tester, height: 1900);
    (db, account) = await openStatementDatabase(tester);
    await import(tester, ExternalSourceKind.psd2, [payment(50)]);
    await import(tester, ExternalSourceKind.scan, [payment(-50)]);
    List<ExternalTransaction> two = await all(tester);
    String scan = two.firstWhere((x) => x.amount == -50).externalTransactionPk;
    await pumpAndOpen(
      tester,
      (context) => pushRoute(context, ExternalTransactionPage(externalTransactionPk: scan)),
    );
    await openForm(tester);
    await tester.tap(find.descendant(of: find.byType(TypedTransactionSheet), matching: find.text("Income")));
    await settle(tester);
    // The form names the one that the list has.
    expect(find.descendant(of: byKey("external-insert-listed"), matching: find.textContaining("Bank")),
        findsOneWidget);
    await save(tester);
    expect(await all(tester), hasLength(1));
    expect(byKey("external-merged"), findsOneWidget);
    expect(find.textContaining("no longer"), findsNothing);
    // The bank's amount can't be edited.
    expect(find.byTooltip("Edit"), findsNothing);
    await openMenu(tester);
    expect(find.text("Use Source Values"), findsNothing);
    expect(find.text("Delete"), findsOneWidget);
  });

  testWidgets("a name that the user typed before the bank reported the payment can be dropped", (tester) async {
    phoneScreen(tester, height: 1900);
    (db, account) = await openStatementDatabase(tester);
    await import(tester, ExternalSourceKind.scan, [payment(-50)]);
    await openPage(tester);
    await openForm(tester);
    await tester.enterText(inField("external-insert-name"), "Lunch");
    await settle(tester);
    await save(tester);
    await import(tester, ExternalSourceKind.psd2, [payment(-50)]);
    await settle(tester);
    expect((await all(tester)).single.displayName, "Lunch");
    expect(find.byTooltip("Edit"), findsNothing);
    await openMenu(tester);
    await tester.tap(find.text("Use Source Values"));
    await settle(tester);
    expect((await all(tester)).single.displayName, "Tudor Sava");
    // The snackbar takes it back.
    await tester.tap(find.text("Edits removed"));
    await settle(tester);
    expect((await all(tester)).single.displayName, "Lunch");
    await dismissSnackbars(tester);
  });

  testWidgets("another day shows the source's day, and Cancel changes nothing", (tester) async {
    phoneScreen(tester, height: 1900);
    (db, account) = await openStatementDatabase(tester);
    await import(tester, ExternalSourceKind.scan, [payment(-50)]);
    ExternalTransaction before = (await all(tester)).single;
    await run(tester, () async {
      EditableExternal values = (await editableExternal(db, account, before.externalTransactionPk))!;
      expect(values.isEdited, isFalse);
    });
    await openPage(tester);
    await openForm(tester);
    expect(find.descendant(of: byKey("external-insert-date"), matching: find.text(balanceDayText(daysAgo(3)))),
        findsOneWidget);
    await tester.tap(byKey("external-insert-date"));
    await settle(tester);
    // The date picker of the app starts on the day of the transaction. Its field takes another one.
    Finder ok = find.text("OK");
    expect(ok, findsOneWidget);
    await tester.tap(find.text(daysAgo(4).day.toString()).last);
    await settle(tester);
    await tester.tap(ok);
    await settle(tester);
    if (daysAgo(4).month == daysAgo(3).month) {
      expect(find.descendant(of: byKey("external-edit-source-date"), matching: find.byType(RichText)),
          findsWidgets);
    }
    await tester.tap(byKey("external-insert-cancel"));
    await settle(tester);
    expect((await all(tester)).single, before);
  });
}
