import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/externalTransactionsPage.dart';
import 'package:budget/pages/external/pairActions.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/widgets/externalTransactionChip.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/statement_harness.dart' show setUpStatementTests;

// The badge of a statement's transaction names the file type on every page, never "Statement".
void main() {
  setUpStatementTests();
  final DateTime today = DateTime.now();
  DateTime daysAgo(int days) => DateTime(today.year, today.month, today.day - days, 12);
  Finder key(String value) => find.byKey(ValueKey(value));

  Future<MatchingFixture> openWithStatement(WidgetTester tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      await f.statement([
        MatchingFixture.row(daysAgo(5), -23.40, "ZIPRIDE"),
        MatchingFixture.row(daysAgo(4), -3.40, "ZIPRIDE TIP"),
        MatchingFixture.row(daysAgo(3), -60.00, "SHOE SHOP"),
        MatchingFixture.row(daysAgo(2), 60.00, "SHOE SHOP"),
      ], daysAgo(20), daysAgo(1));
      await (f.db.update(f.db.externalImports)).write(const ExternalImportsCompanion(fileName: Value("nov.PDF")));
      await f.cashcaval("zip", "Zipride", -23.40, daysAgo(5));
      await linkExternal(f.db, (await f.external("ZIPRIDE")).externalTransactionPk,
          const CashcavalEntryRef(transactionPk: "zip"));
    });
    return f;
  }

  void expectPdf({required int atLeast}) {
    expect(find.text("PDF").evaluate().length, greaterThanOrEqualTo(atLeast));
    expect(find.text("Statement"), findsNothing);
  }

  testWidgets("the list, the linked card and Link Bank Transactions say PDF", (tester) async {
    MatchingFixture f = await openWithStatement(tester);
    await pumpAndPush(tester, ExternalTransactionsPage(account: f.account), size: const Size(400, 1600));
    await settleLong(tester);
    expectPdf(atLeast: 4);
    await tester.pumpWidget(Container());

    await pumpAndPush(
      tester,
      Scaffold(
        body: ListView(children: const [
          ExternalTransactionChip(entry: CashcavalEntryRef(transactionPk: "zip")),
        ]),
      ),
      size: const Size(400, 1600),
    );
    await settleLong(tester);
    expectPdf(atLeast: 1);
    await tester.tap(key("external-transaction-chip"));
    await settleLong(tester);
    expect(find.text("Link Bank Transactions"), findsOneWidget);
    expectPdf(atLeast: 3);
    expect(tester.takeException(), isNull);
  });

  testWidgets("the list of an entry's bank rows and the picker of a refund say PDF", (tester) async {
    MatchingFixture f = await openWithStatement(tester);
    await dbWork(tester, () async => linkExternal(f.db, (await f.external("ZIPRIDE TIP")).externalTransactionPk,
        const CashcavalEntryRef(transactionPk: "zip")));
    await pumpAndPush(
      tester,
      Scaffold(
        body: ListView(children: const [
          ExternalTransactionChip(entry: CashcavalEntryRef(transactionPk: "zip")),
        ]),
      ),
      size: const Size(400, 1600),
    );
    await settleLong(tester);
    await tester.longPress(key("external-transaction-chip"));
    await settleLong(tester);
    expectPdf(atLeast: 2);
    await tester.pumpWidget(Container());

    ExternalTransaction shoes = await dbWork(tester, () async => (await f.db.select(f.db.externalTransactions).get())
        .firstWhere((x) => x.counterparty == "SHOE SHOP" && x.amount! < 0));
    await pumpAndRun(tester, (context) => reviewPickPair(context, shoes, f.account), size: const Size(400, 1600));
    await settleLong(tester);
    expectPdf(atLeast: 1);
    expect(tester.takeException(), isNull);
  });
}
