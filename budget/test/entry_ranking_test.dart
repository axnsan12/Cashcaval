import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/reviewActions.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/pages/external/aiSuggestionsPage.dart' show SuggestionCardData, loadSuggestionCards;
import 'package:budget/struct/external/aiReconcile.dart';
import 'package:budget/struct/external/aiSuggestionActions.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/decisions.dart' show ExternalConflict;
import 'package:budget/struct/external/links.dart' show entryKey;
import 'package:budget/struct/external/openAmount.dart';
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionLinks.dart' show linkTransaction;
import 'package:budget/widgets/bankRowPicker.dart';
import 'package:budget/widgets/transactionPicker.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart' hide Table;
import 'package:flutter_test/flutter_test.dart';

import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/statement_harness.dart' show setUpStatementTests;
import 'helpers/widget_harness.dart';

// The order of the best matches in the pickers of bank rows and Cashcaval entries, which goes by what the linked bank rows
// of an entry leave open (docs/features/external-accounts.md §5.6). Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(setUpStatementTests);

  const TransactionSpecialType repetitive = TransactionSpecialType.repetitive;
  DateTime noon(int days) => daysAgo(days).add(const Duration(hours: 12));

  Future<MatchingFixture> open(WidgetTester tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    appStateSettings["notificationsUpcomingTransactions"] = false;
    return f;
  }

  // Links the bank row of `text` to an entry, without the engine's run after each link.
  Future<void> link(MatchingFixture f, String text, String pk, {bool accepted = false}) async =>
      f.db.into(f.db.externalMatchDecisions).insertOnConflictUpdate(ExternalMatchDecisionsCompanion.insert(
            externalTransactionFk: (await f.external(text)).externalTransactionPk,
            externalAccountFk: f.accountPk,
            kind: ExternalDecisionKind.confirmed,
            entryRef: Value(CashcavalEntryRef(transactionPk: pk)),
            acceptedDifference: Value(accepted),
          ));

  // Adds a row that only a scan of the bank's app saw.
  Future<ExternalTransaction> scan(MatchingFixture f, int days, double amount, String counterparty) async {
    ExternalSource source =
        await f.db.externalAccountsDao.sourceOfKind(f.accountPk, ExternalSourceKind.scan, label: "Scan");
    await ExternalImporter(f.db).apply(ExternalImportRequest(
      accountPk: f.accountPk,
      sourcePk: source.externalSourcePk,
      rows: [MatchingFixture.row(daysAgo(days), amount, counterparty)],
    ));
    return f.external(counterparty);
  }

  // A month of purchases that all have their bank row, many of them closer to 27.76 than 40 is, and one that has none.
  Future<void> addMonth(MatchingFixture f) async {
    List<double> amounts = [for (int i = 0; i < 30; i++) -20.0 - i * 0.6];
    await f.notify([
      for (int i = 0; i < 30; i++) MatchingFixture.row(daysAgo(i), amounts[i], "MERCHANT ${i + 100}"),
    ]);
    for (int i = 0; i < 30; i++) {
      await f.cashcaval("shop$i", "Shop", amounts[i], noon(i));
      await link(f, "MERCHANT ${i + 100}", "shop$i");
    }
    await f.cashcaval("open", "Market", -30, noon(9));
  }

  // The titles and the entries of the list, from the top.
  List<String> listed(WidgetTester tester) {
    List<(double, String)> parts = [
      for (Element e in find.byType(PickerSectionTitle).evaluate())
        (tester.getTopLeft(find.byWidget(e.widget)).dy, (e.widget as PickerSectionTitle).text),
      for (Element e in find.byType(ReviewEntryRow).evaluate())
        (tester.getTopLeft(find.byWidget(e.widget)).dy, (e.widget as ReviewEntryRow).entry.key.substring(2)),
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    return [for ((double, String) p in parts) p.$2];
  }

  Finder inEntry(String pk, String text) =>
      find.descendant(of: find.byKey(ValueKey("review-entry-t:" + pk)), matching: find.textContaining(text));

  Future<void> search(WidgetTester tester, String text) async {
    await tester.enterText(
        find.descendant(
            of: find.byKey(const ValueKey("review-link-search")), matching: find.byType(TextField)),
        text);
    await settleLong(tester);
  }

  // Whether the names of the payment and its bank row agree.
  for (bool named in [true, false]) {
    testWidgets(
        "a pending payment with another amount is above every linked entry, ${named ? "with" : "without"} its name",
        (tester) async {
      MatchingFixture f = await open(tester);
      late ExternalTransaction row;
      await dbWork(tester, () async {
        await addMonth(f);
        await f.cashcaval("power", named ? "Voltix" : "Electricity", -40, noon(5), paid: false, type: repetitive);
        row = await scan(f, 1, -27.76, "VOLTIX ENERGY 77");
      });
      await pumpAndRun(tester, (context) async => reviewLinkToExisting(context, row, f.account),
          size: const Size(400, 3000));
      List<String> list = listed(tester);
      expect(list.take(4), [named ? "Best match" : "Scheduled", "power", "Other transactions", "open"]);
      // The linked ones follow, the closest amount first.
      expect(list.skip(4), hasLength(30));
      expect(list[4], "shop13");
      expect(inEntry("shop13", "✓ Linked"), findsOneWidget);
      expect(inEntry("power", "Linked"), findsNothing);
      expect(inEntry("open", "Linked"), findsNothing);
      expect(find.text("same amount"), findsNothing);
      await tapKey(tester, "review-entry-t:power");
      await tapKey(tester, "review-link-confirm");
      Transaction paid = await dbWork(tester, () => f.db.getTransactionFromPk("power"));
      expect((paid.paid, paid.amount, paid.dateCreated), (true, -27.76, noon(1)));
      await dismissSnackbars(tester);
    });
  }

  testWidgets("a payment whose amount changes every month is found by its day, not by its amount", (tester) async {
    MatchingFixture f = await open(tester);
    late ExternalTransaction row;
    await dbWork(tester, () async {
      await f.cashcaval("jul", "Voltix", -26.10, noon(155), type: repetitive);
      await f.cashcaval("oct", "Voltix", -28.40, noon(64), type: repetitive);
      await f.cashcaval("nov", "Voltix", -27.76, noon(35), type: repetitive);
      await f.cashcaval("dec", "Voltix", -40, noon(5), paid: false, type: repetitive);
      await f.notify([MatchingFixture.row(daysAgo(34), -27.76, "OLD VOLTIX")]);
      await link(f, "OLD VOLTIX", "nov");
      row = await scan(f, 1, -27.76, "VOLTIX ENERGY 77");
    });
    await pumpAndRun(tester, (context) async => reviewLinkToExisting(context, row, f.account));
    await search(tester, "voltix");
    // The one of November has the same amount, but its bank row already accounts for it.
    expect(listed(tester), ["Best match", "dec", "Other transactions", "oct", "jul", "nov"]);
    expect(inEntry("nov", "✓ Linked"), findsOneWidget);
    expect(inEntry("nov", "same amount"), findsNothing);

    // The app can pay it on its due date by itself, with the scheduled amount.
    await dbWork(
        tester,
        () => (f.db.update(f.db.transactions)..where((t) => t.transactionPk.equals("dec")))
            .write(const TransactionsCompanion(paid: Value(true))));
    await search(tester, "volt");
    expect(listed(tester).take(3), ["Best match", "dec", "Other transactions"]);
  });

  for (double scale in [1.0, 1.5]) {
    testWidgets("an entry is compared with what its bank rows leave open, at text scale $scale", (tester) async {
      await loadAppFonts();
      MatchingFixture f = await open(tester);
      late ExternalTransaction row;
      await dbWork(tester, () async {
        await f.cashcaval("part", "Groceries at the market", -1047, noon(12));
        await f.cashcaval("whole", "Books", -1027, noon(1));
        await f.cashcaval("free", "Shoes", -1025, noon(1));
        await f.cashcaval("more", "Garden", -1020, noon(1));
        await f.notify([
          MatchingFixture.row(daysAgo(12), -20, "FIRST PART"),
          MatchingFixture.row(daysAgo(1), -1027, "BOOKSHOP"),
          MatchingFixture.row(daysAgo(1), -1021, "NURSERY"),
          MatchingFixture.row(daysAgo(2), -1027, "PAYPOINT"),
        ]);
        await link(f, "FIRST PART", "part");
        await link(f, "BOOKSHOP", "whole");
        await link(f, "NURSERY", "more");
        row = await f.external("PAYPOINT");
      });
      await pumpAndRun(tester, (context) async => reviewLinkToExisting(context, row, f.account),
          size: const Size(360, 1800), textScale: scale);
      expect(listed(tester), ["Best match", "part", "Other transactions", "free", "whole", "more"]);
      expect(inEntry("part", "same amount"), findsOneWidget);
      expect(inEntry("part", "✓ Linked · "), findsOneWidget);
      expect(inEntry("part", "1,027.00"), findsOneWidget);
      // The bank took more than the entry says, so nothing is open for another payment.
      expect(inEntry("more", "✓ Linked"), findsOneWidget);
      expect(inEntry("more", "open"), findsNothing);
      expect(inEntry("whole", "same amount"), findsNothing);
      expect(tester.takeException(), isNull);

      // The other orders stay as they are, and tell the state too.
      await tester.tap(find.text("Amount"));
      await settleLong(tester);
      expect(listed(tester), ["part", "whole", "free", "more"]);
      expect(inEntry("whole", "✓ Linked"), findsOneWidget);
      expect(tester.takeException(), isNull);
      await dbWork(tester, () async => updateSettings(PickerSort.entriesKey, "bestMatch:desc", updateGlobalState: false));
    });
  }

  testWidgets("the rows that look for an entry don't count against the one that they are linked to", (tester) async {
    MatchingFixture f = await open(tester);
    await dbWork(tester, () async {
      await f.cashcaval("market", "Market", -47, noon(1));
      await f.notify([
        MatchingFixture.row(daysAgo(1), -20, "FIRST PART"),
        MatchingFixture.row(daysAgo(1), -27, "SECOND PART"),
      ]);
      await link(f, "FIRST PART", "market");
      ExternalTransaction first = await f.external("FIRST"), second = await f.external("SECOND");
      Future<(bool, double?)> found(List<ExternalTransaction> rows) async {
        ReviewEntryChoice c = (await cashcavalEntriesNear(f.db, f.account, rows)).single;
        return (c.linked, c.open);
      }

      expect(await found([second]), (true, -27));
      expect(await found([first, second]), (false, -47));
      // Money that came in doesn't fill what is open of an expense.
      expect(await found([second.copyWith(amount: const Value(27))]), (true, null));
    });
  });

  test("what the rows of an entry leave open", () {
    ExternalTransaction row(double? amount, {double? original, String? currency}) => ExternalTransaction(
          externalTransactionPk: "x$amount$original",
          externalAccountFk: "a",
          eventDate: DateTime(2026, 12, 28),
          eventTimeKnown: false,
          amount: amount,
          originalAmount: original,
          originalCurrency: currency,
          status: ExternalRowStatus.booked,
          sourceKinds: 1,
          sourcesDisagree: false,
          primaryRowFk: "r",
          dateCreated: DateTime(2026, 12, 28),
          mergeLocked: false,
        );
    ResolvedEntry entry(double total, {double? original, String? currency}) => ResolvedEntry(
          date: DateTime(2026, 12, 28),
          walletPk: "card",
          total: total,
          name: "Market",
          originalAmount: original,
          originalCurrency: currency,
        );
    expect(openAmountOf(entry(-47), []), -47);
    expect(openAmountOf(entry(-47), [row(-20)]), closeTo(-27, 1e-9));
    expect(openAmountOf(entry(-47), [row(-20), row(-27)]), isNull);
    expect(openAmountOf(entry(8.5), [row(10)]), closeTo(-1.5, 1e-9));
    expect(openAmountOf(entry(-47), [row(-20)], accepted: true), isNull);
    expect(openAmountOf(entry(-47), [row(null)]), isNull);
    // A payment in another currency goes by what was paid, whatever the bank charged for it.
    ResolvedEntry euros = entry(-60, original: -12, currency: "eur");
    expect(openAmountOf(euros, [row(-61.2, original: -12, currency: "EUR")]), isNull);
    expect(openAmountOf(euros, [row(null, original: -3, currency: "EUR")]), closeTo(-45, 1e-9));
    expect(openAmountOf(euros, [row(-60)]), isNull);
  });

  testWidgets("Link Bank Rows puts the row first that fills what is open", (tester) async {
    MatchingFixture f = await open(tester);
    await dbWork(tester, () async {
      await f.cashcaval("market", "Market", -47, noon(10));
      await f.notify([
        MatchingFixture.row(daysAgo(10), -20, "FIRST PART"),
        MatchingFixture.row(daysAgo(10), -46, "NEAR ROW"),
        MatchingFixture.row(daysAgo(4), -27, "SECOND PART"),
        MatchingFixture.row(daysAgo(6), -47, "WHOLE ROW"),
      ]);
      await link(f, "FIRST PART", "market");
      CashcavalEntryRef ref = const CashcavalEntryRef(transactionPk: "market");
      ResolvedEntry entry = (await resolveEntry(f.db, ref))!;
      expect([
        for (BankRowChoice c in listedBankRows(await bankRowChoices(f.db, f.account, ref, entry), entry))
          c.row.x.counterparty,
      ], ["FIRST PART", "WHOLE ROW", "SECOND PART", "NEAR ROW"]);
    });
  });

  testWidgets("a bank row that has the fee and the cashback in it fits the payment that they are linked to",
      (tester) async {
    MatchingFixture f = await open(tester);
    await dbWork(tester, () async {
      // 500 with a fee of 2 and 3 back. The fee of another day isn't in the bank's amount.
      await f.cashcaval("bill", "Card bill", -500, noon(3));
      for ((String, double, TransactionLinkType, int) t in [
        ("fee", -2, TransactionLinkType.fee, 3),
        ("cashback", 3, TransactionLinkType.cashback, 3),
        ("late fee", -7, TransactionLinkType.fee, 1),
      ]) {
        await f.cashcaval(t.$1, "", t.$2, noon(t.$4));
        await linkTransaction(f.db, await f.db.getTransactionFromPk(t.$1), await f.db.getTransactionFromPk("bill"), t.$3);
      }
      await f.cashcaval("near", "Rent", -499.5, noon(3));
      await f.notify([MatchingFixture.row(daysAgo(3), -499, "BILL PAYMENTS")]);
      ExternalTransaction row = await f.external("BILL");
      ReviewEntryChoice first = (await cashcavalEntriesNear(f.db, f.account, [row])).first;
      expect((first.entry.ref.transactionPk, first.net, first.isBestFor(-499)), ("bill", -499, true));

      CashcavalEntryRef ref = const CashcavalEntryRef(transactionPk: "bill");
      Future<List<ExternalConflict>> conflicts() async =>
          [for (ConflictCard c in (await loadReviewQueue(f.db, f.account)).conflicts) c.kind];
      // Linking what AI suggests leaves the amounts alone, and nothing is left to suggest then.
      AiSuggestion suggestion = AiSuggestion(
        kind: ReconcileKind.link,
        accountPk: f.account.externalAccountPk,
        certainty: 0.9,
        daysApart: 0,
        createdAt: DateTime.now(),
        externalPks: [row.externalTransactionPk],
        entryKeys: [entryKey(ref)],
      );
      Future<List<AiSuggestion>> applicable() => applicableSuggestions(f.db, f.account, [suggestion]);
      Future<int> gaps() async => (await loadReconcileInput(f.db, f.account)).gaps.length;
      SuggestionCardData card = (await loadSuggestionCards(f.db, f.account.externalAccountPk, await applicable())).single;
      expect((card.corrects, card.net), (false, -499));
      await confirmLinkSuggestion(f.db, suggestion);
      expect((await f.db.getTransactionFromPk("bill")).amount, -500);
      expect(await conflicts(), isEmpty);
      expect(await gaps(), 0);
      expect(await applicable(), isEmpty);
      ReviewEntryChoice taken =
          (await cashcavalEntriesNear(f.db, f.account, [row.copyWith(externalTransactionPk: "another")]))
              .singleWhere((c) => c.entry.ref == ref);
      expect((taken.linked, taken.open), (true, null));

      // A fee with a bank row of its own isn't in the amount of the other one.
      await f.notify([MatchingFixture.row(daysAgo(3), -2, "BANK FEE")]);
      await link(f, "BANK FEE", "fee");
      expect(await conflicts(), [ExternalConflict.amountsDiffer]);
      expect(await gaps(), 1);
      expect(await applicable(), hasLength(1));
    });
  });
}
