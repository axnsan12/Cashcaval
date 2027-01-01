import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/cleanSlateSheet.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/matchRunner.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/slateHints.dart' show slateIntroSeenSetting;
import 'package:budget/struct/settings.dart' show appStateSettings;
import 'package:budget/widgets/balanceCheckCard.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/day_text.dart';
import 'helpers/statement_harness.dart';
import 'helpers/widget_harness.dart' show dismissSnackbars;

// Balance Check (EA-55) of an account that has just been linked: Cashcaval holds transactions from before the first
// statement, and was off already then. Data is invented.
void main() {
  setUpAll(setUpStatementTests);

  for (var (double scale, bool started) in [(1.0, false), (1.5, true)]) {
    testWidgets(
        "a difference from before the first statement has a way out, at text scale $scale"
        "${started ? ", with a start without a balance" : ""}", (tester) async {
      phoneScreen(tester, width: 360, height: 2600);
      var (FinanceDatabase db, ExternalAccount account) = await openStatementDatabase(tester);
      appStateSettings[slateIntroSeenSetting] = true;
      Future<void> spend(String key, double amount, DateTime day) => db.into(db.transactions).insert(
            TransactionsCompanion.insert(
              transactionPk: Value(key),
              name: key,
              amount: amount,
              note: "",
              categoryFk: "1",
              walletFk: const Value("card"),
              dateCreated: Value(day),
              income: Value(amount > 0),
              paid: const Value(true),
            ),
          );
      await run(tester, () async {
        // The harness links the account with a start on Nov 1, and the link sheet without one.
        if (!started) await db.delete(db.externalBalances).go();
        await db.into(db.categories).insert(CategoriesCompanion.insert(
            categoryPk: const Value("1"), name: "Food", order: 0, income: const Value(false)));
        // The bank had 100.00 before the statement, and Cashcaval 80.00.
        await spend("Start", 100, DateTime(2026, 9, 1));
        await spend("Typed twice", -20, DateTime(2026, 9, 14));
        await spend("Booknook", -10, DateTime(2026, 11, 4));
        ExternalSource source = await db.externalAccountsDao
            .sourceOfKind(account.externalAccountPk, ExternalSourceKind.statement, label: "Statements");
        await ExternalImporter(db).apply(ExternalImportRequest(
          accountPk: account.externalAccountPk,
          sourcePk: source.externalSourcePk,
          rows: [ParsedRow(eventDate: DateTime(2026, 11, 4), amount: -10, counterparty: "BOOKNOOK")],
          periodStart: DateTime(2026, 11, 1),
          periodEnd: DateTime(2026, 11, 30),
          complete: true,
          totals: const ImportTotals(openingBalance: 100, closingBalance: 90),
        ));
        await runMatchingForAccount(db, account.externalAccountPk);
      });
      await pumpAndOpen(tester, (context) => openBalanceCheckPage(context, account), textScale: scale);
      expect(find.text("Before ${dayText(DateTime(2026, 11, 1))}"), findsOneWidget);
      expect(find.text("No statement for that time"), findsOneWidget);
      // The payment that was typed twice is exactly the difference, but the bank has no rows for September.
      expect(find.byType(BalanceCandidateTile), findsNothing);
      expect(find.byKey(const ValueKey("balance-no-explanation")), findsNothing);

      await tester.tap(find.byKey(const ValueKey("balance-earlier-slate")));
      await settle(tester);
      expect(find.byType(CleanSlateSheet), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey("slate-save")));
      await settle(tester);
      BalanceCheckData data = await run(tester, () => loadBalanceCheck(db, account));
      expect(data.check.kind, BalanceCheckKind.ok);
      expect(data.check.earlier, null);
      expect(tester.takeException(), isNull);
      await dismissSnackbars(tester);
    });
  }
}
