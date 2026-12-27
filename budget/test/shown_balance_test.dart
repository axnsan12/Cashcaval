import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/shownBalancePage.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/statement_harness.dart';
import 'helpers/widget_harness.dart';

// What the bank's app shows (EA-38), for an account whose app shows 2,000.00 less than its balance. Cashcaval has
// 14,000.00, and the app showed 12,000.00 an hour ago. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;
  late ExternalAccount account;

  setUpAll(setUpStatementTests);

  final DateTime now = DateTime.now();
  final DateTime today = DateTime(now.year, now.month, now.day);

  Future<void> seed(WidgetTester tester) async {
    (db, account) = await openStatementDatabase(tester);
    await run(tester, () async {
      await db.into(db.categories).insert(
          CategoriesCompanion.insert(categoryPk: Value("food"), name: "Food", order: 0));
      await db.into(db.transactions).insert(TransactionsCompanion.insert(
            name: "Salary",
            amount: 14000,
            note: "",
            categoryFk: "food",
            walletFk: Value("card"),
            dateCreated: Value(DateTime(now.year, now.month - 1, 3)),
            income: Value(true),
            paid: Value(true),
          ));
      account = account.copyWith(
        shownBalanceMode: ExternalShownBalanceMode.balancePlusAmount,
        offsetAppliesTo: defaultOffsetAppliesTo(card: true),
      );
      await db.externalAccountsDao.updateAccount(account);
      await db.externalAccountsDao
          .saveReading(accountPk: account.externalAccountPk, amount: 12000, referenceDate: today);
    });
  }

  Future<List<double>> amounts(WidgetTester tester) => run(tester, () async => [
        for (ExternalBalanceOffset o in await db.externalAccountsDao.getOffsets(account.externalAccountPk)) o.amount,
      ]);

  // Adds an offset the way a version did that kept several for one day.
  Future<void> addRaw(String pk, double amount, {int minute = 0}) =>
      db.into(db.externalBalanceOffsets).insert(ExternalBalanceOffsetsCompanion.insert(
            externalBalanceOffsetPk: Value(pk),
            externalAccountFk: account.externalAccountPk,
            effectiveFrom: today,
            amount: amount,
            dateTimeModified: Value(DateTime(2026, 12, 27, 16, minute)),
          ));

  testWidgets("an amount for the same day replaces the one before it", (tester) async {
    await seed(tester);
    String pk = account.externalAccountPk;
    await run(tester, () async {
      await db.externalAccountsDao.saveOffset(accountPk: pk, effectiveFrom: today, amount: 2000);
      await db.externalAccountsDao.saveOffset(accountPk: pk, effectiveFrom: now, amount: -2000);
      expect(await db.select(db.externalBalanceOffsets).get(), hasLength(1));
    });
    expect(await amounts(tester), [-2000]);

    // Moving one to a day that has another replaces that one too.
    await run(tester, () async {
      String other = await db.externalAccountsDao
          .saveOffset(accountPk: pk, effectiveFrom: DateTime(today.year - 1), amount: 500);
      await db.externalAccountsDao
          .saveOffset(offsetPk: other, accountPk: pk, effectiveFrom: today, amount: 700);
      expect((await db.select(db.externalBalanceOffsets).getSingle()).externalBalanceOffsetPk, other);
    });
    expect(await amounts(tester), [700]);
  });

  testWidgets("of several amounts for one day, the last one counts, and deleting it deletes them all",
      (tester) async {
    await seed(tester);
    await run(tester, () async {
      await addRaw("c", 2000, minute: 1);
      await addRaw("a", -2000, minute: 9);
      await addRaw("b", 2000, minute: 5);
      BalanceCheckData data = await loadBalanceCheck(db, account);
      expect(data.input.shown.offsetAt(now), -2000);
    });
    expect(await amounts(tester), [-2000]);

    phoneScreen(tester);
    await pumpAndOpen(tester, (context) => openShownBalancePage(context, account));
    expect(find.textContaining("From "), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey("balance-offset-remove-a")));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey("balance-offset-remove-a")));
    await settle(tester);
    expect(find.text("Delete this amount?"), findsOneWidget);
    await tester.tap(find.text("Delete"));
    await settle(tester);
    await run(tester, () async => expect(await db.select(db.externalBalanceOffsets).get(), isEmpty));
    expect(find.byKey(const ValueKey("balance-offset-remove-a")), findsNothing);
    await dismissSnackbars(tester);
  });

  for (double scale in [1, 1.5]) {
    testWidgets("the sheet shows what a negative amount makes of the balance, at text scale $scale", (tester) async {
      phoneScreen(tester);
      await seed(tester);
      await run(tester, () => db.externalAccountsDao
          .saveOffset(accountPk: account.externalAccountPk, effectiveFrom: today, amount: 2000));
      await pumpAndOpen(
        tester,
        (context) => openOffsetSheet(context, account, limit: false, defaultDay: today),
        textScale: scale,
      );
      Finder preview = find.byKey(const ValueKey("balance-offset-preview"));
      Finder shows(String text) => find.descendant(of: preview, matching: find.textContaining(text));
      expect(preview, findsNothing);

      await tester.enterText(find.byKey(const ValueKey("balance-offset-amount")), "2000");
      await settle(tester);
      expect(shows("16,000"), findsOneWidget);
      expect(shows("10,000"), findsOneWidget);
      expect(shows("Difference"), findsOneWidget);

      await tester.enterText(find.byKey(const ValueKey("balance-offset-amount")), "-2000");
      await settle(tester);
      // Cashcaval has 14,000, so the app should show 12,000, and the 12,000 that it did show stand for 14,000.
      expect(shows("The app should show"), findsOneWidget);
      expect(shows("Balance: "), findsOneWidget);
      expect(shows("14,000"), findsNWidgets(3));
      expect(shows("Matches Cashcaval"), findsOneWidget);
      expect(find.textContaining("Replaces "), findsOneWidget);
      expect(tester.takeException(), isNull);

      Finder save = find.byKey(const ValueKey("balance-offset-save"));
      await tester.ensureVisible(save);
      await tester.pump();
      await tester.tap(save);
      await settle(tester);
      expect(await amounts(tester), [-2000]);
    });
  }
}
