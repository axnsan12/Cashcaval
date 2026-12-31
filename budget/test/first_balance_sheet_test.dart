import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/balanceForm.dart';
import 'package:budget/pages/external/balanceHistoryPage.dart';
import 'package:budget/pages/external/balanceLineRow.dart';
import 'package:budget/pages/external/cleanSlateSheet.dart';
import 'package:budget/pages/external/externalTransactionsPage.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/slateHints.dart';
import 'package:budget/struct/external/slateKeys.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/balanceCheckCard.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/settle_io.dart' show settleIo, appears;
import 'helpers/statement_harness.dart' show setUpStatementTests;
import 'helpers/widget_harness.dart' show loadAppFonts;

// The line and the sheet of the first balance of an account with a bank connection (docs/features/balance-checks.md BC-03
// and §5.7), from the database to the screens. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    await setUpStatementTests();
    await loadAppFonts();
  });

  Finder byKey(String key) => find.byKey(ValueKey(key));
  Finder inKey(String key, String text) => find.descendant(
        of: byKey(key),
        matching: find.textContaining(text, findRichText: true),
      );
  DateTime at(int days, [int hour = 12]) => daysAgo(days).add(Duration(hours: hour));

  // An account whose bank connection lists all of the last 60 days, and the bank's balance of three days ago. Cashcaval has
  // the same transactions, besides those of `more` and `rows`. `opening` is what the bank had before.
  Future<String> connect(
    MatchingFixture f, {
    double opening = 0,
    List<(String, double, int)> more = const [],
    List<(String, double, int)> rows = const [],
  }) async {
    ExternalAccountsDao dao = f.db.externalAccountsDao;
    await dao.deleteSlate(firstSlateKey(f.accountPk));
    await dao.updateAccount(f.account.copyWith(
      shownBalanceMode: ExternalShownBalanceMode.balance,
      kind: ExternalAccountKind.bankAccount,
      newRowAction: ExternalNewRowAction.review,
    ));
    f.account = (await dao.getAccount(f.accountPk))!;
    List<(String, double, int)> both = [
      ("Northwind Salary", 2400, 50),
      ("Harbor Rent", -800, 46),
      for (int i = 0; i < 9; i++) ("Freshmart", -40.0 - i, 44 - i * 3),
      ("Lumen Internet", -50, 12),
      ("Booknook", -25.50, 6),
    ];
    for (var (int i, (String, double, int) p) in [...both, ...more].indexed) {
      await f.cashcaval("k$i", p.$1, p.$2, at(p.$3));
    }
    ExternalSource bank = await dao.sourceOfKind(f.accountPk, ExternalSourceKind.psd2, label: "Bank");
    List<ParsedRow> listed = [
      for ((String, double, int) p in [...both, ...rows])
        MatchingFixture.row(daysAgo(p.$3), p.$2, p.$1, booked: daysAgo(p.$3)),
    ];
    await ExternalImporter(f.db).apply(ExternalImportRequest(
      accountPk: f.accountPk,
      sourcePk: bank.externalSourcePk,
      rows: listed,
      periodStart: daysAgo(60),
      periodEnd: DateTime.now(),
    ));
    await dao.recordSourceRun(bank.externalSourcePk, status: ExternalSourceStatus.active);
    double balance = opening;
    for ((String, double, int) p in [...both, ...rows]) {
      if (p.$3 >= 3) balance += p.$2;
    }
    await dao.saveSourceBalance(
      accountPk: f.accountPk,
      sourcePk: bank.externalSourcePk,
      type: ExternalBalanceType.closingBooked,
      amount: (balance * 100).round() / 100,
      referenceDate: daysAgo(3),
    );
    await f.run();
    return (await f.db.select(f.db.externalBalances).get()).single.externalBalancePk;
  }

  Future<void> openLine(WidgetTester tester, MatchingFixture f, String pk, {required double scale}) async {
    await pumpAndPush(tester, ExternalTransactionsPage(account: f.account),
        textScale: scale, size: const Size(360, 1400));
    await settleIo(tester, until: appears(byKey("external-balance-$pk")));
  }

  // Every row of the sheet stays inside the screen, below the one before it.
  void expectInOrder(WidgetTester tester, List<String> keys) {
    double bottom = 0;
    for (String key in keys) {
      Rect rect = tester.getRect(byKey(key));
      expect(rect.top, greaterThanOrEqualTo(bottom), reason: key);
      expect((rect.left >= 0, rect.right <= 360), (true, true), reason: key);
      bottom = rect.bottom;
    }
  }

  for (double scale in [1.0, 1.5]) {
    testWidgets("lists the bank's transactions since the last match, at text scale $scale", (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      // The user typed a dinner that the bank never had, and the bank has two payments that Cashcaval lacks.
      String pk = await dbWork(
          tester,
          () => connect(f,
              more: [("Night Owl Grill", -96.40, 9)], rows: [("Corner Kiosk", -11.30, 8), ("Violet Cinema", -38, 5)]));
      await openLine(tester, f, pk, scale: scale);
      expect(tester.takeException(), isNull);
      expect(inKey("external-balance-$pk", "Matches • 3 transactions • since ${balanceDayText(daysAgo(10))}"),
          findsOneWidget);
      Rect status = tester.getRect(
          find.descendant(of: byKey("external-balance-$pk"), matching: byKey("balance-line-status")));
      expect(status.right, lessThanOrEqualTo(360));

      await tapKey(tester, "external-balance-$pk");
      expect(find.byType(BalanceLineSheet), findsOneWidget);
      expect(tester.takeException(), isNull);
      Finder sheet = find.byType(BalanceLineSheet);
      Finder shows(String text) =>
          find.descendant(of: sheet, matching: find.textContaining(text, findRichText: true));
      expect(shows("Last match ${balanceDayText(daysAgo(10))}"), findsOneWidget);
      for (String name in ["Corner Kiosk, ", "Booknook, ", "Violet Cinema, "]) {
        expect(shows(name), findsOneWidget, reason: name);
      }
      expect(shows("Night Owl Grill"), findsNothing);
      expect(shows("Lumen Internet"), findsNothing);
      expect(shows("✓ Matches"), findsOneWidget);
      expect(byKey("balance-line-difference"), findsNothing);
      expect(byKey("balance-line-bank-before"), findsNothing);
      expect(byKey("balance-line-slate-before"), findsNothing);
      expect(byKey("balance-line-correct"), findsNothing);
      expect(byKey("balance-line-slate"), findsOneWidget);
    });

    testWidgets("says what the bank had before, with the way out, at text scale $scale", (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      appStateSettings[slateIntroSeenSetting] = true;
      String pk = await dbWork(tester, () => connect(f, opening: 350));
      await openLine(tester, f, pk, scale: scale);
      String first = balanceDayText(daysAgo(50));
      expect(inKey("external-balance-$pk", "−350.00 • 13 transactions • since $first"), findsOneWidget);

      await tapKey(tester, "external-balance-$pk");
      expect(tester.takeException(), isNull);
      Finder sheet = find.byType(BalanceLineSheet);
      expect(find.descendant(of: sheet, matching: find.text("Before $first")), findsOneWidget);
      expect(inKey("balance-line-bank-before", "Bank before $first"), findsOneWidget);
      expect(inKey("balance-line-bank-before", "350.00"), findsOneWidget);
      expect(find.descendant(of: sheet, matching: find.textContaining("Booknook, ")), findsOneWidget);
      expect(find.descendant(of: sheet, matching: find.text("5 earlier transactions")), findsOneWidget);
      expect(byKey("balance-line-insert"), findsNothing);
      expectInOrder(tester, [
        "balance-line-difference",
        "balance-line-bank-before",
        "balance-line-slate-before",
        "balance-line-correct",
        "balance-line-add",
      ]);

      await tapKey(tester, "balance-line-slate-before");
      expect(find.byType(CleanSlateSheet), findsOneWidget);
      expect((tester.state(find.byType(CleanSlateSheet)) as BalanceFormState).amount.text, "350.00");
      await tapKey(tester, "slate-save");
      BalanceCheckData data = await dbWork(tester, () => loadBalanceCheck(f.db, f.account));
      expect(data.check.allMatch, isTrue);
      expect(data.reconciler.lines.slate!.row.time, endOfDay(daysAgo(51)));
    });
  }

  testWidgets("a match shows as one, on the line, the card and in Balance History", (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    String pk = await dbWork(tester, () => connect(f));
    String text = "Matches • 13 transactions • since ${balanceDayText(daysAgo(50))}";
    await openLine(tester, f, pk, scale: 1);
    expect(inKey("external-balance-$pk", text), findsOneWidget);
    await tester.pumpWidget(Container());
    await settleLong(tester, rounds: 4);
    await pumpAndPush(tester, BalanceHistoryPage(externalAccountPk: f.accountPk));
    await settleIo(tester, until: appears(byKey("balance-history-$pk")));
    expect(inKey("balance-history-$pk", "✓"), findsOneWidget);
    await tester.pumpWidget(Container());
    await settleLong(tester, rounds: 4);
    await pumpAndPush(tester, Scaffold(body: SingleChildScrollView(child: BalanceCheckCard(account: f.account))));
    await settleIo(tester, until: appears(find.text("Balance matches")));
  });

  testWidgets("a balance without any transaction has its sheet too", (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    String pk = await dbWork(tester, () async {
      String pk = await connect(f);
      await f.db.delete(f.db.transactions).go();
      await f.db.delete(f.db.externalSourceRows).go();
      await f.db.delete(f.db.externalTransactions).go();
      await f.db.delete(f.db.externalMatches).go();
      return pk;
    });
    await openLine(tester, f, pk, scale: 1);
    expect(inKey("external-balance-$pk", "• no transactions"), findsOneWidget);
    await tapKey(tester, "external-balance-$pk");
    expect(tester.takeException(), isNull);
    expect(byKey("balance-line-difference"), findsOneWidget);
    expect(byKey("balance-line-bank-before"), findsNothing);
  });

  testWidgets("Balance History compares it with Cashcaval, as every balance", (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    String pk = await dbWork(tester, () => connect(f, more: [("Night Owl Grill", -96.40, 9)]));
    await pumpAndPush(tester, BalanceHistoryPage(externalAccountPk: f.accountPk));
    await settleIo(tester, until: appears(byKey("balance-history-$pk")));
    expect(inKey("balance-history-$pk", "96.40"), findsOneWidget);
    expect(inKey("balance-history-$pk", "✓"), findsNothing);
  });
}
