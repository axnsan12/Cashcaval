import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/aiSuggestionsPage.dart';
import 'package:budget/pages/external/externalTransactionsPage.dart';
import 'package:budget/pages/external/reviewQueuePage.dart';
import 'package:budget/pages/homePage/homePageReviewQueue.dart';
import 'package:budget/struct/external/aiReconcile.dart';
import 'package:budget/struct/external/aiSuggestionActions.dart' show suggestionsAbout;
import 'package:budget/struct/external/aiSuggestionStore.dart';
import 'package:budget/struct/external/decisions.dart' show ignoreExternal;
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/matchRunner.dart' show runMatchingForAll;
import 'package:budget/struct/external/notificationRuntime.dart' show newRowNotifier;
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/reconcilePairs.dart' show ReconcileBreakdown, ReconcileShare;
import 'package:budget/widgets/externalMatchCard.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryTag.dart' show TransactionTag;
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:visibility_detector/visibility_detector.dart';

import 'helpers/matching_fixture.dart';
import 'helpers/account_text.dart';
import 'helpers/review_harness.dart';
import 'helpers/statement_harness.dart' show setUpStatementTests;
import 'helpers/two_accounts.dart';
import 'helpers/widget_harness.dart' show dismissSnackbars, loadAppFonts;

// The cards of a transfer between two linked accounts on the pages (docs/features/external-accounts.md §5.6): in the
// review queue of each account and of all of them, and among the AI suggestions. Data is invented.

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    await setUpStatementTests();
    await loadAppFonts();
    VisibilityDetectorController.instance.updateInterval = Duration.zero;
  });

  setUp(() {
    newRowNotifier = SilentNewRowNotifier();
    aiSuggestionStore = AiSuggestionStore(storage: MemorySuggestionStorage());
  });

  // 500.00 left the card 4 days ago and reached the savings a day later. With `typed`, the savings have an entry that
  // the arrived money may be as well.
  Future<(MatchingFixture, SecondAccount)> open(WidgetTester tester, {bool typed = false}) async {
    MatchingFixture f = await openReviewFixture(tester);
    SecondAccount savings = await dbWork(tester, () async {
      SecondAccount savings = await SecondAccount.open(f, matchFrom: daysAgo(60));
      if (typed) await f.cashcaval("deposit", "Deposit", 500, daysAgo(1), wallet: "savings");
      await f.notify([MatchingFixture.row(daysAgo(4), -500, "TO SAVINGS")]);
      await savings.notify([MatchingFixture.row(daysAgo(3), 500, "FROM CARD")]);
      await runMatchingForAll(f.db);
      return savings;
    });
    return (f, savings);
  }

  void push(WidgetTester tester, Type over, Widget page) =>
      Navigator.of(tester.element(find.byType(over))).push(MaterialPageRoute<void>(builder: (_) => page));
  Future<void> back(WidgetTester tester, Type page) async {
    Navigator.of(tester.element(find.byType(page).last)).pop();
    await settleLong(tester);
  }

  // The names and amounts of the pair lines of the only card, from the top.
  List<String> lines(WidgetTester tester) => [
        for (ReviewPairLine line in tester.widgetList<ReviewPairLine>(find.descendant(
            of: find.byType(ExternalSuggestionCard), matching: find.byType(ReviewPairLine))))
          "${shownAccountText(line.name)} ${line.amountText}",
      ];
  Finder create = find.text("Create Transfer");

  testWidgets('the card reads from the side of the queue that it stands in', (tester) async {
    var (MatchingFixture f, SecondAccount savings) = await open(tester);
    await pumpAndPush(tester, ReviewQueuePage(externalAccountPk: savings.pk));
    expect(findAccountText("● Card → ● Savings · looks like a transfer"), findsOneWidget);
    expect(lines(tester), ["Into ● Savings +500.00 RON", "Out of ● Card −500.00 RON"]);
    expect(create, findsOneWidget);

    await tapKey(tester, "review-card-more");
    await tapKey(tester, "review-go-to-transaction");
    ExternalTransactionsPage list() => tester.widget(find.byType(ExternalTransactionsPage));
    expect([list().account.externalAccountPk, list().scrollTo!.counterparty], [savings.pk, "FROM CARD"]);
    await back(tester, ExternalTransactionsPage);
    await tapKey(tester, "review-card-more");
    await tapKey(tester, "review-go-to-candidate");
    expect([list().account.externalAccountPk, list().scrollTo!.counterparty], [f.accountPk, "TO SAVINGS"]);
    await back(tester, ExternalTransactionsPage);
    await back(tester, ReviewQueuePage);

    // The queue of every account has the card of the account that the money left.
    for (String? account in [f.accountPk, null]) {
      await pumpAndPush(tester, ReviewQueuePage(externalAccountPk: account));
      expect(findAccountText("● Card → ● Savings · looks like a transfer"), findsOneWidget);
      expect(lines(tester), ["Out of ● Card −500.00 RON", "Into ● Savings +500.00 RON"]);
      await back(tester, ReviewQueuePage);
    }
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets('both lines name the file type of their own account', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    SecondAccount savings = await dbWork(tester, () async {
      SecondAccount savings = await SecondAccount.open(f, matchFrom: daysAgo(60));
      for ((String, ParsedRow, String) s in [
        (f.accountPk, MatchingFixture.row(daysAgo(4), -500, "TO SAVINGS"), "card.pdf"),
        (savings.pk, MatchingFixture.row(daysAgo(3), 500, "FROM CARD"), "savings.csv"),
      ]) {
        ExternalSource source = await f.db.externalAccountsDao
            .sourceOfKind(s.$1, ExternalSourceKind.statement, label: "Statements");
        await ExternalImporter(f.db).apply(ExternalImportRequest(
          accountPk: s.$1,
          sourcePk: source.externalSourcePk,
          rows: [s.$2],
          periodStart: daysAgo(30),
          periodEnd: daysAgo(1),
          complete: true,
          fileName: s.$3,
        ));
      }
      await runMatchingForAll(f.db);
      return savings;
    });
    List<String> badges() => [
          for (TransactionTag tag in tester.widgetList<TransactionTag>(find.descendant(
              of: find.byType(ExternalSuggestionCard), matching: find.byType(TransactionTag))))
            tag.name,
        ];
    for ((Widget, List<String>) page in [
      (ReviewQueuePage(externalAccountPk: f.accountPk), ["PDF", "CSV"]),
      (ReviewQueuePage(externalAccountPk: savings.pk), ["CSV", "PDF"]),
      (const ReviewQueuePage(), ["PDF", "CSV"]),
      (Scaffold(body: ListView(children: const [HomePageReviewQueue()])), ["PDF", "CSV"]),
    ]) {
      await pumpAndPush(tester, page.$1);
      expect(badges(), page.$2);
      await back(tester, page.$1.runtimeType);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('accepting it in one queue takes it off the queues below', (tester) async {
    var (MatchingFixture f, SecondAccount savings) = await open(tester);
    await pumpAndPush(tester, Scaffold(body: ListView(children: const [HomePageReviewQueue()])));
    expect(find.text("1 to review"), findsOneWidget);
    expect(create, findsOneWidget);
    await tapKey(tester, "home-review-queue-open");
    expect(create, findsOneWidget);
    push(tester, ReviewQueuePage, ReviewQueuePage(externalAccountPk: f.accountPk));
    await settleLong(tester);
    push(tester, ReviewQueuePage, ReviewQueuePage(externalAccountPk: savings.pk));
    await settleLong(tester);
    await tester.tap(create.last);
    await settleLong(tester);
    for (int page = 0; page < 3; page++) {
      expect(create.hitTestable(), findsNothing);
      await back(tester, ReviewQueuePage);
    }
    expect(find.byKey(const ValueKey("home-review-queue")), findsNothing);
    expect(find.byKey(const ValueKey("home-review-queue-clear")), findsOneWidget);
    List<Transaction> legs = await dbWork(tester, () => f.db.select(f.db.transactions).get());
    expect({for (Transaction t in legs) t.walletFk: t.amount}, {"card": -500, "savings": 500});
    await dismissSnackbars(tester);
  });

  testWidgets('Undo after Ignore brings it back to the queue below', (tester) async {
    var (_, SecondAccount savings) = await open(tester);
    await pumpAndPush(tester, const ReviewQueuePage());
    push(tester, ReviewQueuePage, ReviewQueuePage(externalAccountPk: savings.pk));
    await settleLong(tester);
    await tester.tap(find.byKey(const ValueKey("review-card-more")).last);
    await settleLong(tester);
    await tapKey(tester, "review-more-ignore");
    await tester.tap(find.byKey(const ValueKey("review-ignore-confirm")));
    await settleLong(tester);
    expect(create, findsNothing);
    await tester.tap(find.textContaining("Tap to undo"));
    await settleLong(tester);
    expect(create.hitTestable(), findsOneWidget);
    await back(tester, ReviewQueuePage);
    expect(create.hitTestable(), findsOneWidget);
    await dismissSnackbars(tester);
  });

  testWidgets('each account shows the amount of an exchange in its own currency', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    SecondAccount euro = await dbWork(tester, () async {
      SecondAccount euro = await SecondAccount.open(f,
          wallet: "euro", currency: "eur", name: "Southbank euro", matchFrom: daysAgo(60));
      await f.notify([MatchingFixture.row(daysAgo(2), -497.50, "EXCHANGED TO EUR", kindHint: "exchange")]);
      await euro.notify([MatchingFixture.row(daysAgo(2), 100, "EXCHANGED FROM RON", kindHint: "exchange")]);
      await runMatchingForAll(f.db);
      return euro;
    });
    for ((String?, List<String>) queue in [
      (f.accountPk, ["Out of ● Card −497.50 RON", "Into ● Euro +100.00 EUR"]),
      (euro.pk, ["Into ● Euro +100.00 EUR", "Out of ● Card −497.50 RON"]),
      (null, ["Out of ● Card −497.50 RON", "Into ● Euro +100.00 EUR"]),
    ]) {
      await pumpAndPush(tester, ReviewQueuePage(externalAccountPk: queue.$1));
      expect(lines(tester), queue.$2);
      await back(tester, ReviewQueuePage);
    }
  });

  for (double scale in [1, 1.5]) {
    testWidgets('a row can have a proposal of its own beside the transfer, at text scale $scale', (tester) async {
      var (_, SecondAccount savings) = await open(tester, typed: true);
      ExternalTransaction row = await dbWork(tester, () => savings.external("FROM CARD"));
      for (Widget page in [
        ReviewQueuePage(externalAccountPk: savings.pk),
        const ReviewQueuePage(),
        Scaffold(
          body: SingleChildScrollView(
            child: ExternalRowSuggestion(account: savings.account, externalTransactionPk: row.externalTransactionPk),
          ),
        ),
      ]) {
        await pumpAndPush(tester, page, textScale: scale, size: const Size(360, 2400));
        expect(find.byType(ExternalSuggestionCard), findsNWidgets(2));
        expect(create, findsOneWidget);
        expect(tester.takeException(), isNull);
        await back(tester, page.runtimeType);
      }
    });
  }

  group('a suggestion of the AI', () {
    // An answer about `about` that found the transfer. With `both`, the other account has one too, without suggestions.
    Future<AiSuggestion> answer(WidgetTester tester, MatchingFixture f, SecondAccount savings, String about,
            {bool both = true}) =>
        dbWork(tester, () async {
          AiSuggestion transfer = AiSuggestion(
            kind: ReconcileKind.transfer,
            accountPk: about,
            certainty: 0.9,
            daysApart: 1,
            createdAt: DateTime.now(),
            externalPks: [
              (await f.external("TO SAVINGS")).externalTransactionPk,
              (await savings.external("FROM CARD")).externalTransactionPk,
            ],
          );
          for (String pk in [f.accountPk, savings.pk]) {
            if (both || pk == about) {
              await aiSuggestionStore.replacePending(pk, [if (pk == about) transfer], _run(found: pk == about ? 1 : 0));
            }
          }
          return transfer;
        });

    // The names of the bank rows on the card, from the top.
    List<String> rowsOf(WidgetTester tester) => [
          for (Text text in tester.widgetList<Text>(
              find.descendant(of: find.byType(SuggestionCard), matching: find.byType(Text))))
            if (["TO SAVINGS", "FROM CARD"].contains(text.data?.toUpperCase())) text.data!.toUpperCase(),
        ];

    testWidgets('stands on the pages of both accounts, and once on that of all', (tester) async {
      var (MatchingFixture f, SecondAccount savings) = await open(tester);
      AiSuggestion transfer = await answer(tester, f, savings, f.accountPk);
      for ((String?, List<String>) page in [
        (f.accountPk, ["TO SAVINGS", "FROM CARD"]),
        (savings.pk, ["FROM CARD", "TO SAVINGS"]),
        (null, ["TO SAVINGS", "FROM CARD"]),
      ]) {
        await pumpAndPush(tester, ReviewQueuePage(externalAccountPk: page.$1));
        expect(find.text("1 AI suggestion"), findsOneWidget);
        await tapKey(tester, "ai-suggestions-card");
        expect(find.byType(SuggestionCard), findsOneWidget);
        expect(rowsOf(tester), page.$2);
        // The answer about the savings themselves found nothing, which only the page of every account says.
        expect(find.textContaining("no sure match"), page.$1 == null ? findsOneWidget : findsNothing);
        await back(tester, AiSuggestionsPage);
        await back(tester, ReviewQueuePage);
      }

      // From the account that nobody asked first, it goes to that account's row and to the other one.
      await pumpAndPush(tester, AiSuggestionsPage(externalAccountPk: savings.pk));
      ExternalTransactionsPage list() => tester.widget(find.byType(ExternalTransactionsPage));
      for ((String, String) goTo in [
        ("review-go-to-transaction", "FROM CARD"),
        ("review-go-to-candidate", "TO SAVINGS"),
      ]) {
        await tapKey(tester, "review-card-more");
        await tapKey(tester, goTo.$1);
        expect(list().scrollTo!.counterparty, goTo.$2);
        await back(tester, ExternalTransactionsPage);
      }
      expect(find.byKey(ValueKey("gemini-card-" + transfer.fingerprint)), findsOneWidget);
      expect(tester.takeException(), isNull);
      await dismissSnackbars(tester);
    });

    testWidgets('is accepted from the other account, and leaves the pages below', (tester) async {
      var (MatchingFixture f, SecondAccount savings) = await open(tester);
      AiSuggestion transfer = await answer(tester, f, savings, f.accountPk);
      await pumpAndPush(tester, const ReviewQueuePage());
      push(tester, ReviewQueuePage, ReviewQueuePage(externalAccountPk: savings.pk));
      await settleLong(tester);
      await tester.tap(find.byKey(const ValueKey("ai-suggestions-card")).last);
      await settleLong(tester);
      await tapKey(tester, "gemini-confirm-" + transfer.fingerprint);
      expect(find.byKey(ValueKey("gemini-outcome-" + transfer.fingerprint)), findsOneWidget);
      await back(tester, AiSuggestionsPage);
      for (int page = 0; page < 2; page++) {
        // Neither the AI's suggestion nor the one of the matching is left.
        expect(find.text("1 AI suggestion").hitTestable(), findsNothing);
        expect(create.hitTestable(), findsNothing);
        await back(tester, ReviewQueuePage);
      }
      List<Transaction> legs = await dbWork(tester, () => f.db.select(f.db.transactions).get());
      expect({for (Transaction t in legs) t.walletFk: t.amount}, {"card": -500, "savings": 500});
      await dismissSnackbars(tester);
    });

    testWidgets('is there for an account that nobody asked about, which still offers Ask AI', (tester) async {
      var (MatchingFixture f, SecondAccount savings) = await open(tester);
      await dbWork(tester, () async {
        await savings.notify([
          for (int i = 0; i < 6; i++) MatchingFixture.row(daysAgo(10 + i), -11.0 - i, "SHOP NUMBER $i"),
        ]);
        await runMatchingForAll(f.db);
      });
      await answer(tester, f, savings, f.accountPk, both: false);
      await pumpAndPush(tester, ReviewQueuePage(externalAccountPk: savings.pk));
      expect(find.text("1 AI suggestion"), findsOneWidget);
      expect(find.byKey(const ValueKey("review-ask-ai")), findsOneWidget);
      await tapKey(tester, "ai-suggestions-card");
      expect(find.byType(SuggestionCard), findsOneWidget);

      // Clearing the page of this account takes the transfer off the other one as well.
      await tapKey(tester, "ai-suggestions-clear");
      await tester.tap(find.text("Clear").last);
      await settleLong(tester);
      expect(find.byType(SuggestionCard), findsNothing);
      expect(await dbWork(tester, () => suggestionsAbout(f.db, f.accountPk)), isEmpty);
      expect(tester.takeException(), isNull);
      await dismissSnackbars(tester);
    });

    testWidgets('goes from both pages once either side is ignored', (tester) async {
      var (MatchingFixture f, SecondAccount savings) = await open(tester);
      await answer(tester, f, savings, savings.pk);
      await dbWork(tester, () async =>
          ignoreExternal(f.db, (await savings.external("FROM CARD")).externalTransactionPk));
      for (String pk in [f.accountPk, savings.pk]) {
        await pumpAndPush(tester, AiSuggestionsPage(externalAccountPk: pk));
        expect(find.byType(SuggestionCard), findsNothing);
        await back(tester, AiSuggestionsPage);
      }
    });

    testWidgets('between two currencies says nothing about the amounts', (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      SecondAccount euro = await dbWork(tester, () async {
        SecondAccount euro = await SecondAccount.open(f,
            wallet: "euro", currency: "eur", name: "Southbank euro", matchFrom: daysAgo(60));
        await f.notify([MatchingFixture.row(daysAgo(2), -497.50, "TO SAVINGS")]);
        await euro.notify([MatchingFixture.row(daysAgo(2), 100, "FROM CARD")]);
        return euro;
      });
      await answer(tester, f, euro, f.accountPk);
      for (String pk in [f.accountPk, euro.pk]) {
        await pumpAndPush(tester, AiSuggestionsPage(externalAccountPk: pk));
        expect(find.text("Same day"), findsOneWidget);
        expect(find.text("−497.50 RON"), findsOneWidget);
        expect(find.text("+100.00 EUR"), findsOneWidget);
        await back(tester, AiSuggestionsPage);
      }
    });
  });
}

ReconcileRun _run({required int found}) => ReconcileRun(
      at: DateTime.now(),
      bankRows: 1,
      cashcavalRows: 0,
      asked: 1,
      found: found,
      missing: const [],
      breakdown: const ReconcileBreakdown(
        duplicates: ReconcileShare(0, 0),
        wrongAccount: ReconcileShare(0, 0),
        missing: ReconcileShare(0, 0),
        extra: ReconcileShare(0, 0),
      ),
      model: "gemini-flash-lite-latest",
    );
