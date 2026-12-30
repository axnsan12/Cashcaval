import 'package:budget/database/tables.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/external/externalTransactionPage.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/widgets/externalTransactionChip.dart';
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/itemized_page.dart';
import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/statement_harness.dart' show setUpStatementTests;

// The chip of a linked Cashcaval entry (EA-30): "Linked to Northbank card" with the badges of the sources,
// "2 bank transactions" when two rows map to one entry, on the edit page of a transaction and in a
// composite's editor but not on its items. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(setUpStatementTests);

  Widget chipPage(CashcavalEntryRef entry) => Scaffold(
        body: ListView(children: [ExternalTransactionChip(entry: entry)]),
      );

  Finder chip() => find.byKey(const ValueKey("external-transaction-chip"));

  testWidgets('a linked transaction shows the account and its sources; a tap picks and a long press opens',
      (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      await f.notify([MatchingFixture.row(daysAgo(2), -23.40, "ZIPRIDE")]);
      await f.cashcaval("zip", "ZipRide", -23.40, daysAgo(2));
      await f.cashcaval("other", "Lunch", -11.00, daysAgo(2));
      await f.run();
    });
    await pumpAndPush(tester, chipPage(const CashcavalEntryRef(transactionPk: "zip")));
    expect(chip(), findsOneWidget);
    expect(find.descendant(of: chip(), matching: find.text("Linked to Northbank card")),
        findsOneWidget);
    expect(find.descendant(of: chip(), matching: find.text("Notif")), findsOneWidget);
    await tester.tap(chip());
    await settleLong(tester);
    expect(find.text("Link Bank Transactions"), findsOneWidget);
    Navigator.of(tester.element(find.text("Link Bank Transactions"))).pop();
    await settleLong(tester);
    await tester.longPress(chip());
    await settleLong(tester);
    expect(find.byType(ExternalTransactionPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a transaction no bank row maps to shows no chip', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      await f.notify([MatchingFixture.row(daysAgo(2), -23.40, "ZIPRIDE")]);
      await f.cashcaval("other", "Lunch", -11.00, daysAgo(2));
      await f.run();
    });
    await pumpAndPush(tester, chipPage(const CashcavalEntryRef(transactionPk: "other")));
    expect(chip(), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('two bank rows of one entry read "2 bank transactions"', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      await f.statement(
        [
          MatchingFixture.row(daysAgo(5), 10.00, "INTEREST", kindHint: "interest"),
          MatchingFixture.row(daysAgo(5), -1.50, "INTEREST TAX", kindHint: "tax"),
        ],
        daysAgo(30),
        daysAgo(1),
      );
      await f.cashcaval("interest", "Interest", 8.50, daysAgo(5));
      await f.run();
      await linkGroup(
        f.db,
        [
          (await f.external("INTEREST TAX")).externalTransactionPk,
          for (ExternalTransaction x in await (f.db.select(f.db.externalTransactions)
                ..where((x) => x.amount.equals(10.0)))
              .get())
            x.externalTransactionPk,
        ],
        const CashcavalEntryRef(transactionPk: "interest"),
      );
    });
    await pumpAndPush(tester, chipPage(const CashcavalEntryRef(transactionPk: "interest")));
    expect(find.descendant(of: chip(), matching: find.text("2 bank transactions")), findsOneWidget);
    await tester.longPress(chip());
    await settleLong(tester);
    expect(find.text("Open Bank Transaction"), findsOneWidget);
    await tester.tap(find.text("Interest Tax"));
    await settleLong(tester);
    expect(find.byType(ExternalTransactionPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the edit page shows the chip; a composite shows it in its editor only',
      (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    late String compositePk;
    late Transaction zip;
    late Transaction firstItem;
    await dbWork(tester, () async {
      await f.notify([
        MatchingFixture.row(daysAgo(2), -23.40, "ZIPRIDE"),
        MatchingFixture.row(daysAgo(3), -90.00, "PIZZERIA NAPOLI"),
      ]);
      await f.cashcaval("zip", "ZipRide", -23.40, daysAgo(2));
      CompositeDraft draft = CompositeDraft(
        name: "Pizza night",
        walletPk: "card",
        date: daysAgo(3),
        items: [
          CompositeItemDraft(
              name: "Pizza", amount: -30, kind: CompositeItemKind.expense, categoryPk: "food"),
          CompositeItemDraft(
              name: "Drinks", amount: -60, kind: CompositeItemKind.expense, categoryPk: "food"),
        ],
      );
      compositePk = (await saveComposite(f.db, draft))!;
      await f.run();
      await linkExternal(
        f.db,
        (await f.external("PIZZERIA")).externalTransactionPk,
        CashcavalEntryRef(compositePk: compositePk),
      );
      zip = (await f.db.tryGetTransactionFromPk("zip"))!;
      firstItem = (await itemsOf(f.db, compositePk)).first;
    });

    await pumpAndPush(
      tester,
      AddTransactionPage(transaction: zip, routesToPopAfterDelete: RoutesToPopAfterDelete.One),
      size: const Size(400, 2400),
    );
    expect(chip(), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(Container());
    await pumpAndPush(
      tester,
      AddTransactionPage(transaction: firstItem, routesToPopAfterDelete: RoutesToPopAfterDelete.One),
      size: const Size(400, 2400),
    );
    expect(find.byType(AddTransactionPage), findsOneWidget);
    expect(chip(), findsNothing);

    await tester.pumpWidget(Container());
    CompositeDraft loaded = (await dbWork(tester, () => loadCompositeDraft(f.db, compositePk)))!;
    await pumpAndRun(tester, (context) => openDraft(context, loaded), size: const Size(400, 2400));
    expect(chip(), findsOneWidget);
    expect(find.descendant(of: chip(), matching: find.text("Linked to Northbank card")),
        findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
