import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/externalTransactionPage.dart';
import 'package:budget/pages/external/reviewQueuePage.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/exchangeRateHistory.dart' show loadDatedRates;
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/widgets/textWidgets.dart' show TextFont;
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart' hide Table;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/matching_fixture.dart';
import 'helpers/passing_time.dart';
import 'helpers/review_harness.dart';
import 'helpers/widget_harness.dart';

// What the review queue and the page of a bank row show about a payment in another currency
// (docs/features/transaction-currency.md §3.4, TC-07 to TC-09, TC-16 and TC-17). One euro is 4.97 lei on every day.
// Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
  });
  tearDown(() => currentDatedRates = DatedRates.empty());

  Future<MatchingFixture> open(WidgetTester tester) async {
    await loadAppFonts();
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      appStateSettings["cachedCurrencyExchange"] = {"eur": 1.0, "ron": 4.97};
      currentDatedRates = await loadDatedRates(f.db);
    });
    return f;
  }

  // Adds a notification of 12 euros two days ago, and the payment that Add makes from it.
  Future<String> dinner(MatchingFixture f) async {
    await f.notify([
      MatchingFixture.row(daysAgo(2), null, "TAVERNA LISBOA",
          originalAmount: -12, originalCurrency: "EUR"),
    ]);
    return (await quickAddExternal(
        f.db, (await f.external("TAVERNA")).externalTransactionPk, categoryPk: "food"))!;
  }

  Future<void> book(MatchingFixture f, double amount, {double? euros}) async {
    await f.statement([
      MatchingFixture.row(daysAgo(2), amount, "TAVERNA LISBOA",
          originalAmount: euros, originalCurrency: euros == null ? null : "EUR"),
    ], daysAgo(10), daysAgo(0));
    await f.run();
  }

  // Every text on the screen, with ordinary spaces.
  List<String> texts(WidgetTester tester) => [
        for (Element e in find.byType(TextFont).evaluate())
          (e.widget as TextFont).text.replaceAll("\u00a0", " "),
      ];

  for (double scale in [1.0, 1.5]) {
    testWidgets("Matched says what a settled payment was estimated at, at text scale $scale", (tester) async {
      MatchingFixture f = await open(tester);
      String pk = (await dbWork(tester, () async {
        await dinner(f);
        await letTimePass([f.db]);
        await book(f, -61.18);
        return (await f.external("TAVERNA")).externalTransactionPk;
      }));
      await pumpAndPush(tester,
          ReviewQueuePage(externalAccountPk: f.accountPk, initialSegment: ReviewSegment.matched),
          textScale: scale, size: const Size(360, 1600));
      expect(
          tester
              .widget<TextFont>(find.byKey(ValueKey("review-matched-original-" + pk)))
              .text
              .replaceAll("\u00a0", " "),
          "−12.00 EUR · estimate was ≈ −59.64 RON");
      expect(texts(tester), contains("−61.18 RON"));
      expect(tester.takeException(), isNull);

      await tapKey(tester, "review-undo-" + pk);
      Transaction t = await dbWork(tester, () => f.db.select(f.db.transactions).getSingle());
      expect((t.amount, t.amountSource), (-59.64, AccountAmountSource.dayRate));
      await dismissSnackbars(tester);
    });

    testWidgets("a suggestion compares the bank's amount with the estimate, at text scale $scale",
        (tester) async {
      MatchingFixture f = await open(tester);
      await dbWork(tester, () async {
        await dinner(f);
        await book(f, -64.1);
      });
      await pumpAndPush(tester,
          ReviewQueuePage(externalAccountPk: f.accountPk, initialSegment: ReviewSegment.suggested),
          textScale: scale, size: const Size(360, 1600));
      List<String> shown = texts(tester);
      expect(shown, containsAll(["−64.10 RON", "≈ −59.64 RON"]));
      expect(shown, contains("−12.00 EUR · 4.46 RON over the estimate · same day · names agree"));
      expect(tester.takeException(), isNull);

      await tapKey(tester, "review-card-primary");
      Transaction t = await dbWork(tester, () => f.db.select(f.db.transactions).getSingle());
      expect((t.amount, t.amountSource), (-64.1, AccountAmountSource.bankBooked));
      expect(await dbWork(tester, () => f.db.select(f.db.externalTransactions).get()), hasLength(1));
      await dismissSnackbars(tester);
    });

    testWidgets("Amounts differ names both currencies, at text scale $scale", (tester) async {
      MatchingFixture f = await open(tester);
      await dbWork(tester, () async {
        await f.cashcaval("tip", "Taverna Lisboa", -59.64, daysAgo(2));
        await setTransactionCurrency(f.db, await f.db.getTransactionFromPk("tip"),
            TransactionCurrency.atRate(originalAmount: -12, originalCurrency: "eur", rate: 4.97));
        await book(f, -68.83, euros: -13.5);
        await linkExternal(f.db, (await f.external("TAVERNA")).externalTransactionPk,
            const CashcavalEntryRef(transactionPk: "tip"));
      });
      await pumpAndPush(tester,
          ReviewQueuePage(externalAccountPk: f.accountPk, initialSegment: ReviewSegment.conflicts),
          textScale: scale, size: const Size(360, 1600));
      expect(texts(tester),
          contains("Bank booked −68.83 RON (−13.50 EUR). Cashcaval has ≈ −59.64 RON (−12.00 EUR)."));
      expect(tester.takeException(), isNull);

      await tapKey(tester, "review-conflict-use-bank");
      Transaction t = await dbWork(tester, () => f.db.select(f.db.transactions).getSingle());
      expect((t.originalAmount, t.amount, t.amountSource), (-13.5, -68.83, AccountAmountSource.bankBooked));
      await dismissSnackbars(tester);
    });

    for (bool booked in [false, true]) {
      testWidgets(
          "the page of a bank row shows both amounts ${booked ? "after" : "before"} the bank booked it, at text scale $scale",
          (tester) async {
        MatchingFixture f = await open(tester);
        ExternalTransaction x = await dbWork(tester, () async {
          await dinner(f);
          if (booked) await book(f, -61.18);
          return f.external("TAVERNA");
        });
        await pumpAndPush(tester, ExternalTransactionPage(externalTransactionPk: x.externalTransactionPk),
            textScale: scale, size: const Size(360, 1600));
        List<String> shown = [
          for (Element e in find
              .descendant(
                  of: find.byKey(const ValueKey("external-in-cashcaval-entry")),
                  matching: find.byType(TextFont))
              .evaluate())
            (e.widget as TextFont).text.replaceAll("\u00a0", " "),
        ];
        expect(shown, containsAll([booked ? "−61.18 RON" : "≈ −59.64 RON", "−12.00 EUR"]));
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets("a payment that was typed in lei never was an estimate, and Undo brings it back", (tester) async {
    MatchingFixture f = await open(tester);
    String pk = await dbWork(tester, () async {
      await f.cashcaval("dinner", "Taverna Lisboa", -61.18, daysAgo(2));
      await book(f, -61.18, euros: -12);
      return (await f.external("TAVERNA")).externalTransactionPk;
    });
    await pumpAndPush(tester,
        ReviewQueuePage(externalAccountPk: f.accountPk, initialSegment: ReviewSegment.matched),
        size: const Size(360, 1600));
    expect(tester.widget<TextFont>(find.byKey(ValueKey("review-matched-original-" + pk))).text, "−12.00 EUR");
    Future<List<Object?>> amounts() => dbWork(tester, () async {
          Transaction t = await f.db.getTransactionFromPk("dinner");
          return [t.amount, t.originalAmount, t.amountSource, t.exchangeRate];
        });
    expect(await amounts(), [-61.18, -12, AccountAmountSource.bankBooked, closeTo(12 / 61.18, 1e-12)]);
    await tapKey(tester, "review-undo-" + pk);
    expect(await amounts(), [-61.18, null, null, null]);
    await dismissSnackbars(tester);
  });

  testWidgets("a payment that the user added from a booked row isn't in Matched", (tester) async {
    MatchingFixture f = await open(tester);
    await dbWork(tester, () async {
      await book(f, -61.18, euros: -12);
      await letTimePass([f.db]);
      await quickAddExternal(f.db, (await f.external("TAVERNA")).externalTransactionPk, categoryPk: "food");
    });
    ReviewQueue queue = await dbWork(tester, () => loadReviewQueue(f.db, f.account));
    expect(queue.matched, isEmpty);
    expect(queue.conflicts, isEmpty);
  });
}
