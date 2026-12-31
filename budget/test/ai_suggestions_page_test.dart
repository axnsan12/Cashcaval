import 'dart:async';
import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/aiSuggestionsPage.dart';
import 'package:budget/pages/external/reviewQueuePage.dart';
import 'package:budget/pages/promptPreviewPage.dart';
import 'package:budget/struct/external/aiReconcile.dart';
import 'package:budget/struct/external/aiSuggestionStore.dart';
import 'package:budget/struct/external/decisions.dart' show linkExternal;
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/compositeTransactions.dart' show combineIntoComposite;
import 'package:budget/struct/external/reconcileConversation.dart';
import 'package:budget/struct/external/reconcileFits.dart';
import 'package:budget/struct/ai/aiClient.dart';
import 'package:budget/struct/ai/aiProvider.dart';
import 'package:budget/struct/ai/aiProviders.dart' show openRouterClient;
import 'package:budget/struct/ai/geminiClient.dart';
import 'package:budget/struct/ai/openRouterClient.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/ai/aiSettings.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:budget/struct/settings.dart' show appStateSettings, updateSettings;
import 'package:budget/widgets/askAiSheet.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter/rendering.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'helpers/account_text.dart';
import 'helpers/matching_fixture.dart';
import 'helpers/reconcile_case.dart';
import 'helpers/review_harness.dart';
import 'helpers/statement_harness.dart' show setUpStatementTests;
import 'helpers/widget_harness.dart';

// The suggestions page (EA-46) and its entries: the cards, their confirmation, rejection and
// layout, and the path from the review queue's row actions through the Ask AI sheet: the
// conversation with either provider, and the entry above the tabs of the review queue. Data is invented, and fake HTTP
// clients stand in for the providers.

class _Secrets implements SecretStore {
  final Map<String, String> values = {};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String? value) async {
    if (value == null || value.isEmpty) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }
}

Future<void> _seed(MatchingFixture f) async {
  await f.notify([
    MatchingFixture.row(daysAgo(20), -49.90, "GADGETHUB"),
    MatchingFixture.row(daysAgo(9), -12.50, "MONTHLY CARD FEE"),
    MatchingFixture.row(daysAgo(6), -19.30, "CITY PARKING"),
    MatchingFixture.row(daysAgo(5), -10.00, "INTEREST"),
    MatchingFixture.row(daysAgo(5), -1.50, "INTEREST TAX"),
    MatchingFixture.row(daysAgo(3), -84.00, "FRESHMART"),
  ]);
  await f.cashcaval("headphones", "Headphones", -49.90, daysAgo(14));
  await f.cashcaval("parking-a", "Parking", -19.30, daysAgo(6));
  await f.cashcaval("parking-b", "Parking", -19.30, daysAgo(6));
  await f.cashcaval("interest", "Interest", -11.50, daysAgo(4));
  await f.cashcaval("fresh", "FreshMart", -84.00, daysAgo(3), wallet: "cash");
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(setUpStatementTests);

  late _Secrets secrets;
  late AiSuggestionStore store;
  late List<http.Request> sent;
  // How likely the decision model finds a yes to a question. Null for one that is down, so that the text model judges.
  double Function(String question)? likely;
  late int decisionRequests;
  http.Response? decided(http.Request request) {
    if (!request.url.path.endsWith("/decisions")) return null;
    decisionRequests++;
    return likely == null ? http.Response("{}", 400) : geminiDecisions(request, likely!);
  }

  // The turns that the model answers with, one for each request.
  late List<List<AiFunctionCall>> turns;

  setUp(() async {
    await loadTestSettings({"selectedWalletPk": "card"});
    secrets = _Secrets()..values[geminiApiKeySecret] = "fake-key";
    secretStore = secrets;
    sent = [];
    turns = [];
    likely = null;
    decisionRequests = 0;
    store = AiSuggestionStore(storage: MemorySuggestionStorage());
    aiSuggestionStore = store;
    geminiClient = GeminiClient(
      httpClient: () => MockClient((request) async {
        if (decided(request) case http.Response answer) return answer;
        sent.add(request);
        return geminiTurn(turns[sent.length - 1], signature: "sig-${sent.length}");
      }),
    );
  });

  Future<ReconcileCase> caseOf(MatchingFixture f) async =>
      loadReconcileCase(f.db, [(await f.db.externalAccountsDao.getAccount(f.accountPk))!]);

  Future<List<ExternalMatchDecision>> decisions(WidgetTester tester, MatchingFixture f) =>
      dbWork(tester, () => f.db.select(f.db.externalMatchDecisions).get());

  Future<MatchingFixture> seeded(WidgetTester tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () => _seed(f));
    return f;
  }

  // Stores every suggestion for the fixture's account, as an earlier request would have.
  Future<List<AiSuggestion>> storeAnswer(WidgetTester tester, MatchingFixture f,
      {double? difference, String? advice}) async {
    return await dbWork(tester, () async {
      ReconcileCase subject = await caseOf(f);
      ReconcileOutcome outcome = sureOutcome(subject);
      await store.replacePending(
        f.accountPk,
        outcome.suggestions,
        ReconcileRun(
          at: DateTime.now(),
          bankRows: subject.banks.length,
          cashcavalRows: subject.entries.length,
          asked: subject.fits.length,
          missing: outcome.missing,
          breakdown: outcome.breakdown,
          // The fixture has no balance, so a test gives the difference that it wants.
          difference: difference,
          found: outcome.suggestions.length,
          model: "gemini-flash-lite-latest",
          advice: advice,
        ),
      );
      return outcome.suggestions;
    });
  }

  testWidgets('shows a card for each kind and writes nothing until one is confirmed', (tester) async {
    MatchingFixture f = await seeded(tester);
    List<AiSuggestion> stored = await storeAnswer(tester, f, difference: -31.80);
    expect(stored, hasLength(4));

    await pumpAndPush(tester, AiSuggestionsPage(externalAccountPk: f.accountPk),
        size: const Size(400, 3200));
    for (AiSuggestion s in stored) {
      expect(find.byKey(ValueKey("gemini-card-" + s.fingerprint)), findsOneWidget);
    }
    expect(find.text("Same payment"), findsOneWidget);
    expect(find.text("One payment in parts"), findsOneWidget);
    // Each card says what fits between its rows, and how sure Gemini is.
    expect(find.text("Same amount · 6 days apart"), findsOneWidget);
    expect(find.text("Same total · 1 day apart"), findsOneWidget);
    expect(find.text("Same amount · same day"), findsNWidgets(2));
    expect(find.text("Confidence 94%"), findsNWidgets(4));
    expect(find.text("Entered twice in Cashcaval"), findsOneWidget);
    expect(find.text("In the wrong account"), findsOneWidget);
    expect(find.text("Ask AI again"), findsOneWidget);
    expect(find.textContaining(" transactions · 7 possible matches"), findsOneWidget);
    expect(await decisions(tester, f), isEmpty);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  // The text at the end of a line of the explanation.
  String shareOf(WidgetTester tester, String key) => tester
      .widgetList<TextFont>(find.descendant(
          of: find.byKey(ValueKey("gemini-breakdown-" + key)), matching: find.byType(TextFont)))
      .last
      .text;

  testWidgets('the difference is explained line by line, with what stays unexplained', (tester) async {
    MatchingFixture f = await seeded(tester);
    await storeAnswer(tester, f, difference: -31.80);
    await pumpAndPush(tester, AiSuggestionsPage(externalAccountPk: f.accountPk),
        size: const Size(400, 3200));
    expect(find.textContaining("The bank shows"), findsOneWidget);
    expect(find.textContaining("less than Cashcaval"), findsOneWidget);
    expect(find.text("1 transaction entered twice"), findsOneWidget);
    expect(shareOf(tester, "duplicates"), allOf(startsWith("+"), contains("19.30")));
    expect(shareOf(tester, "wrong-account"), allOf(startsWith("−"), contains("84.00")));
    expect(shareOf(tester, "missing"), allOf(startsWith("−"), contains("12.50")));
    expect(find.byKey(const ValueKey("gemini-breakdown-extra")), findsNothing);
    // −31.80 − 19.30 + 84.00 + 12.50
    expect(shareOf(tester, "unexplained"), allOf(startsWith("+"), contains("45.40")));
    expect(find.byKey(const ValueKey("gemini-breakdown-explained")), findsNothing);
    await dismissSnackbars(tester);
  });

  testWidgets('a difference that the rows explain says so', (tester) async {
    MatchingFixture f = await seeded(tester);
    await storeAnswer(tester, f, difference: 19.30 - 84.00 - 12.50);
    await pumpAndPush(tester, AiSuggestionsPage(externalAccountPk: f.accountPk),
        size: const Size(400, 3200));
    expect(find.text("That explains the whole difference."), findsOneWidget);
    expect(find.byKey(const ValueKey("gemini-breakdown-unexplained")), findsNothing);
    await dismissSnackbars(tester);
  });

  testWidgets('without a known difference, nothing is explained', (tester) async {
    MatchingFixture f = await seeded(tester);
    await storeAnswer(tester, f);
    await pumpAndPush(tester, AiSuggestionsPage(externalAccountPk: f.accountPk),
        size: const Size(400, 3200));
    expect(find.byKey(const ValueKey("gemini-breakdown")), findsNothing);
    await dismissSnackbars(tester);
  });

  testWidgets('the bank rows left over lead to the review queue', (tester) async {
    MatchingFixture f = await seeded(tester);
    await storeAnswer(tester, f);
    await pumpAndPush(tester, AiSuggestionsPage(externalAccountPk: f.accountPk),
        size: const Size(400, 3200));
    expect(find.textContaining("1 bank transaction has no sure match"), findsOneWidget);
    await tapKey(tester, "gemini-open-queue");
    expect(find.byType(ReviewQueuePage), findsOneWidget);
    await dismissSnackbars(tester);
  });

  testWidgets('Link writes the queue\'s decision with the note, and the card shows it', (tester) async {
    MatchingFixture f = await seeded(tester);
    List<AiSuggestion> stored = await storeAnswer(tester, f);
    AiSuggestion link = stored.firstWhere((s) => s.kind == ReconcileKind.link);
    await pumpAndPush(tester, AiSuggestionsPage(externalAccountPk: f.accountPk),
        size: const Size(400, 3200));

    await tapKey(tester, "gemini-confirm-" + link.fingerprint);
    ExternalMatchDecision d = (await decisions(tester, f)).single;
    expect(d.externalTransactionFk, link.externalPks.single);
    expect(d.kind, ExternalDecisionKind.confirmed);
    expect(d.note, "Suggested by AI");
    expect(find.byKey(ValueKey("gemini-outcome-" + link.fingerprint)), findsOneWidget);
    expect(find.text("Linked"), findsOneWidget);
    expect(await store.pending(f.accountPk), hasLength(3));
    expect(await store.rejected(), isEmpty);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets('Reject hides the suggestion for good and writes nothing', (tester) async {
    MatchingFixture f = await seeded(tester);
    List<AiSuggestion> stored = await storeAnswer(tester, f);
    AiSuggestion group = stored.firstWhere((s) => s.kind == ReconcileKind.group);
    await pumpAndPush(tester, AiSuggestionsPage(externalAccountPk: f.accountPk),
        size: const Size(400, 3200));

    await tapKey(tester, "gemini-reject-" + group.fingerprint);
    expect(find.text("Rejected"), findsOneWidget);
    expect(await decisions(tester, f), isEmpty);
    expect(await store.rejected(), {group.fingerprint});

    // A later request doesn't ask about it again.
    Set<String> rejected = await store.rejected();
    ReconcileCase again = await dbWork(tester, () async => loadReconcileCase(
        f.db, [(await f.db.externalAccountsDao.getAccount(f.accountPk))!],
        rejected: rejected));
    expect(again.fits.map((fit) => fit.reason), isNot(contains(FitReason.sum)));
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets('Delete one deletes the picked entry and links the bank row to the other', (tester) async {
    MatchingFixture f = await seeded(tester);
    List<AiSuggestion> stored = await storeAnswer(tester, f);
    AiSuggestion twins = stored.firstWhere((s) => s.kind == ReconcileKind.duplicate);
    await pumpAndPush(tester, AiSuggestionsPage(externalAccountPk: f.accountPk),
        size: const Size(400, 3200));
    await tapKey(tester, "gemini-confirm-" + twins.fingerprint);
    await tapKey(tester, "gemini-delete-t:parking-a");
    await tester.tap(find.text("Delete").last);
    await settleLong(tester, rounds: 20);
    expect(await dbWork(tester, () => f.db.tryGetTransactionFromPk("parking-a")), isNull);
    ExternalMatchDecision d = (await decisions(tester, f)).single;
    expect([d.externalTransactionFk, entryKey(d.entryRef!)], [twins.externalPks.single, "t:parking-b"]);
    expect(find.byKey(ValueKey("gemini-outcome-" + twins.fingerprint)), findsOneWidget);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets('the twin of a linked entry is deleted without asking which one', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    AiSuggestion s = await dbWork(tester, () async {
      await f.notify([MatchingFixture.row(daysAgo(6), -19.30, "CITY PARKING")]);
      await f.cashcaval("parking-a", "Parking", -19.30, daysAgo(6));
      await f.cashcaval("parking-b", "Parking", -19.30, daysAgo(6));
      ExternalTransaction row = await f.external("CITY PARKING");
      await linkExternal(f.db, row.externalTransactionPk, entryRefOfKey("t:parking-a"));
      ReconcileOutcome outcome = sureOutcome(await caseOf(f));
      await store.replacePending(
        f.accountPk,
        outcome.suggestions,
        ReconcileRun(
          at: DateTime.now(),
          bankRows: 0,
          cashcavalRows: 1,
          asked: 1,
          missing: outcome.missing,
          breakdown: outcome.breakdown,
        ),
      );
      return outcome.suggestions.single;
    });
    expect([s.linkedKey, s.entryKeys.single], ["t:parking-a", "t:parking-b"]);
    await pumpAndPush(tester, AiSuggestionsPage(externalAccountPk: f.accountPk),
        size: const Size(400, 2400));
    expect(find.textContaining("Cashcaval, linked"), findsOneWidget);
    expect(find.text("Delete Extra"), findsOneWidget);
    await tapKey(tester, "gemini-confirm-" + s.fingerprint);
    // The app's own question before it deletes.
    expect(find.byKey(ValueKey("gemini-delete-t:parking-a")), findsNothing);
    await tester.tap(find.text("Delete").last);
    await settleLong(tester, rounds: 20);
    expect(await dbWork(tester, () => f.db.tryGetTransactionFromPk("parking-b")), isNull);
    expect(await dbWork(tester, () => f.db.tryGetTransactionFromPk("parking-a")), isNotNull);
    expect(find.byKey(ValueKey("gemini-outcome-" + s.fingerprint)), findsOneWidget);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets('a suggestion whose row was linked meanwhile is not shown', (tester) async {
    MatchingFixture f = await seeded(tester);
    List<AiSuggestion> stored = await storeAnswer(tester, f);
    AiSuggestion link = stored.firstWhere((s) => s.kind == ReconcileKind.link);
    await dbWork(tester, () async {
      await f.db.into(f.db.externalMatchDecisions).insertOnConflictUpdate(
            ExternalMatchDecisionsCompanion(
              externalTransactionFk: Value(link.externalPks.single),
              externalAccountFk: Value(f.accountPk),
              kind: const Value(ExternalDecisionKind.ignored),
              dateTimeModified: Value(DateTime.now()),
            ),
          );
    });
    await pumpAndPush(tester, AiSuggestionsPage(externalAccountPk: f.accountPk),
        size: const Size(400, 3200));
    expect(find.byKey(ValueKey("gemini-card-" + link.fingerprint)), findsNothing);
    expect(await store.pending(f.accountPk), hasLength(3));
    await dismissSnackbars(tester);
  });

  testWidgets('Move drops a suggestion whose entry is in another currency, and moves nothing',
      (tester) async {
    MatchingFixture f = await seeded(tester);
    List<AiSuggestion> stored = await storeAnswer(tester, f);
    AiSuggestion wrong = stored.firstWhere((s) => s.kind == ReconcileKind.wrongAccount);
    await pumpAndPush(tester, AiSuggestionsPage(externalAccountPk: f.accountPk),
        size: const Size(400, 3200));
    await dbWork(
      tester,
      () => (f.db.update(f.db.wallets)..where((w) => w.walletPk.equals("cash")))
          .write(const WalletsCompanion(currency: Value("eur"))),
    );
    await tapKey(tester, "gemini-confirm-" + wrong.fingerprint);
    expect(find.byKey(ValueKey("gemini-card-" + wrong.fingerprint)), findsNothing);
    expect(await store.pending(f.accountPk), hasLength(3));
    Transaction entry = await dbWork(
        tester, () async => (await f.db.tryGetTransactionFromPk("fresh"))!);
    expect([entry.walletFk, entry.amount], ["cash", -84.00]);
    expect(await decisions(tester, f), isEmpty);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  for (double scale in [1.0, 1.5]) {
    testWidgets('fits 360 dp wide at text scale $scale', (tester) async {
      await tester.runAsync(loadAppFonts);
      MatchingFixture f = await seeded(tester);
      List<AiSuggestion> stored = await storeAnswer(tester, f, difference: -31.80);
      await pumpAndPush(tester, AiSuggestionsPage(externalAccountPk: f.accountPk),
          textScale: scale, size: const Size(360, 5200));
      for (String key in ["gemini-breakdown-unexplained", "gemini-open-queue"]) {
        Rect part = tester.getRect(find.byKey(ValueKey(key)));
        expect(part.left, greaterThanOrEqualTo(0));
        expect(part.right, lessThanOrEqualTo(360));
      }
      for (AiSuggestion s in stored) {
        expect(find.byKey(ValueKey("gemini-card-" + s.fingerprint)), findsOneWidget);
        Rect card = tester.getRect(find.byKey(ValueKey("gemini-card-" + s.fingerprint)));
        expect(card.left, greaterThanOrEqualTo(0));
        expect(card.right, lessThanOrEqualTo(360));
        // The confidence is whole, at the top right of the card, clear of the kind beside it.
        Finder confidence = find.byKey(ValueKey("gemini-confidence-" + s.fingerprint));
        RenderParagraph number = tester.renderObject<RenderParagraph>(
            find.descendant(of: confidence, matching: find.byType(RichText)));
        expect(number.didExceedMaxLines, isFalse);
        Rect confidenceRect = tester.getRect(confidence);
        expect(card.right - confidenceRect.right, lessThan(30));
        expect(confidenceRect.top - card.top, lessThan(30));
        Finder kind = find.descendant(
            of: find.byKey(ValueKey("gemini-card-" + s.fingerprint)),
            matching: find.text(suggestionKindTitle(s.kind)));
        expect(tester.getRect(kind).overlaps(confidenceRect), isFalse);
        RenderParagraph title = tester.renderObject<RenderParagraph>(
            find.descendant(of: kind, matching: find.byType(RichText)));
        expect(title.didExceedMaxLines, isFalse);
      }
      expect(tester.takeException(), isNull);
      await dismissSnackbars(tester);
    });
  }

  testWidgets('Cancel while the model works keeps the page and the earlier suggestions', (tester) async {
    MatchingFixture f = await seeded(tester);
    await storeAnswer(tester, f);
    Completer<http.Response> late = Completer();
    geminiClient = GeminiClient(
      httpClient: () => MockClient((request) async {
        if (decided(request) case http.Response answer) return answer;
        sent.add(request);
        return late.future;
      }),
    );
    await pumpAndPush(tester, AiSuggestionsPage(externalAccountPk: f.accountPk),
        size: const Size(400, 3200));
    await tapKey(tester, "gemini-ask-again");
    await tester.tap(find.text("Agree and Send"));
    await settleLong(tester);
    expect(sent, hasLength(1));

    // Cancel goes back to the Ask AI sheet, and the answer that arrives later is dropped.
    await tester.tap(find.byKey(const ValueKey("gemini-cancel-asking")));
    await tester.pump();
    late.complete(geminiTurn([report(const [])]));
    await settleLong(tester);
    expect(find.byKey(const ValueKey("gemini-cancel-asking")), findsNothing);
    expect(find.byKey(const ValueKey("gemini-send-functions")), findsOneWidget);
    await tester.tap(find.text("Cancel"));
    await settleLong(tester);
    expect(find.text("Ask AI"), findsNothing);
    expect(find.byType(AiSuggestionsPage), findsOneWidget);
    expect(await store.pending(f.accountPk), hasLength(4));
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets('a question that was cut off goes on where it stopped', (tester) async {
    MatchingFixture f = await seeded(tester);
    await storeAnswer(tester, f);
    geminiClient = GeminiClient(
      httpClient: () => MockClient((request) async {
        if (decided(request) case http.Response answer) return answer;
        sent.add(request);
        if (sent.length == 2) return http.Response("{}", 500);
        return geminiTurn(sent.length == 1 ? [fetch({"source": "bank"})] : [report(const [])]);
      }),
    );
    await pumpAndPush(tester, AiSuggestionsPage(externalAccountPk: f.accountPk),
        size: const Size(400, 3200));
    await tapKey(tester, "gemini-ask-again");
    await tester.tap(find.text("Agree and Send"));
    await settleLong(tester);
    expect(find.byKey(const ValueKey("gemini-error")), findsOneWidget);
    expect(find.text("Couldn't ask AI"), findsOneWidget);
    expect(await store.pending(f.accountPk), hasLength(4), reason: "the earlier answer stays");

    await tester.tap(find.text("Send"));
    await settleLong(tester);
    expect(find.text("Ask AI"), findsNothing);
    expect(sent[2].body, sent[1].body, reason: "the rows that the model got aren't asked for again");
    await dismissSnackbars(tester);
  });

  testWidgets('with nothing stored, the page says so and offers to ask', (tester) async {
    MatchingFixture f = await seeded(tester);
    await pumpAndPush(tester, AiSuggestionsPage(externalAccountPk: f.accountPk));
    expect(findAccountText("AI hasn't been asked about ● Card yet."), findsOneWidget);
    expect(find.text("Ask AI"), findsOneWidget);
    expect(find.byKey(const ValueKey("ai-suggestions-clear")), findsNothing);
    expect(sent, isEmpty);
    await dismissSnackbars(tester);
  });

  testWidgets('an answer has its advice and its model, and stays until the user clears it', (tester) async {
    MatchingFixture f = await seeded(tester);
    List<AiSuggestion> stored = await storeAnswer(tester, f, advice: "Look at the card fee.");
    await dbWork(tester, () => store.reject(stored.first));
    await pumpAndPush(tester, AiSuggestionsPage(externalAccountPk: f.accountPk), size: const Size(400, 3200));
    expect(find.descendant(of: find.byKey(const ValueKey("ai-suggestions-advice")), matching: find.text("Look at the card fee.")),
        findsOneWidget);
    expect(find.textContaining("Gemini · gemini-flash-lite-latest · "), findsOneWidget);
    expect(find.byType(SuggestionCard), findsNWidgets(3));

    await tapKey(tester, "ai-suggestions-clear");
    await tester.tap(find.text("Cancel"));
    await settleLong(tester);
    expect(find.byType(SuggestionCard), findsNWidgets(3));
    await tapKey(tester, "ai-suggestions-clear");
    await tester.tap(find.text("Clear"));
    await settleLong(tester);
    expect(find.byType(SuggestionCard), findsNothing);
    expect(findAccountText("AI hasn't been asked about ● Card yet."), findsOneWidget);
    expect(await store.runOf(f.accountPk), isNull);
    expect(await store.rejected(), {stored.first.fingerprint});
    expect(await decisions(tester, f), isEmpty);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  for (double scale in [1.0, 1.5]) {
    testWidgets('the review queue offers Ask AI above its tabs, then the suggestions, at text scale $scale',
        (tester) async {
      MatchingFixture f = await seeded(tester);
      await pumpAndPush(tester, ReviewQueuePage(externalAccountPk: f.accountPk),
          textScale: scale, size: const Size(360, 2400));
      Finder ask = find.byKey(const ValueKey("review-ask-ai"));
      expect(ask, findsOneWidget);
      expect(tester.getRect(ask).bottom,
          lessThanOrEqualTo(tester.getRect(find.byKey(const ValueKey("review-segment-suggested"))).top));
      ReconcileCase subject = await dbWork(tester, () => caseOf(f));
      turns = [
        [report(sureOfAll(subject))],
        [report(const [])],
      ];
      await tapKey(tester, "review-ask-ai");
      await tester.tap(find.text("Agree and Send"));
      await settleLong(tester, rounds: 30);
      expect(find.byType(AiSuggestionsPage), findsOneWidget);
      Navigator.of(tester.element(find.byType(AiSuggestionsPage))).pop();
      await settleLong(tester);
      // The queue keeps its own cards, and the suggestions stand apart.
      expect(ask, findsNothing);
      expect(find.text("4 AI suggestions"), findsOneWidget);
      await tapKey(tester, "ai-suggestions-card");
      expect(find.byType(SuggestionCard), findsNWidgets(4));
      expect(tester.takeException(), isNull);
      await dismissSnackbars(tester);
    });
  }

  // Gives the fixture a second account with rows to review, and returns it.
  Future<ExternalAccount> secondAccount(WidgetTester tester, MatchingFixture f) => dbWork(tester, () async {
        ExternalAccount other = await f.db.externalAccountsDao.createAccount(
          walletPk: "savings",
          currency: "ron",
          name: "Northbank savings",
          kind: ExternalAccountKind.bankAccount,
          matchFrom: daysAgo(60),
        );
        await f.notify([
          MatchingFixture.row(daysAgo(8), -61.00, "BOOK CORNER"),
          MatchingFixture.row(daysAgo(7), -23.00, "PLANT SHOP"),
        ], accountPk: other.externalAccountPk);
        return other;
      });

  for (double scale in [1.0, 1.5]) {
    testWidgets('from one account, Ask AI offers it or all of them, at text scale $scale', (tester) async {
      await tester.runAsync(loadAppFonts);
      MatchingFixture f = await seeded(tester);
      ExternalAccount other = await secondAccount(tester, f);
      turns = [
        [report(const [], advice: "Look at both accounts.")],
        [report(const [])],
      ];
      await pumpAndPush(tester, ReviewQueuePage(externalAccountPk: f.accountPk),
          textScale: scale, size: const Size(360, 2400));
      await tapKey(tester, "review-ask-ai");
      expect(findAccountText("● Card · 6 to review"), findsOneWidget);
      expect(find.text("2 accounts · 8 to review"), findsOneWidget);
      expect(find.byKey(const ValueKey("gemini-open-saved")), findsNothing);
      for (String key in ["gemini-ask-account", "gemini-ask-every-account"]) {
        expect(tester.getRect(find.byKey(ValueKey(key))).right, lessThanOrEqualTo(360));
      }
      await tapKey(tester, "gemini-ask-every-account");
      expect(find.text("2 accounts"), findsOneWidget);
      expect(sent, isEmpty);
      await tester.tap(find.text("Agree and Send"));
      await settleLong(tester, rounds: 30);
      expect(sent.first.body, allOf(contains("-61.00"), contains("-49.90")));
      expect(find.byType(AiSuggestionsPage), findsOneWidget);
      expect(find.text("Look at both accounts."), findsOneWidget);
      expect(await store.runOf(f.accountPk), isNotNull);
      expect(await store.runOf(other.externalAccountPk), isNotNull);
      expect(tester.takeException(), isNull);
      await dismissSnackbars(tester);
    });
  }

  testWidgets('Ask AI again on the page of one account can turn it into that of all', (tester) async {
    MatchingFixture f = await seeded(tester);
    ExternalAccount other = await secondAccount(tester, f);
    await storeAnswer(tester, f);
    turns = [
      for (int i = 0; i < 4; i++) [report(const [])],
    ];
    await pumpAndPush(tester, AiSuggestionsPage(externalAccountPk: f.accountPk), size: const Size(400, 3200));
    await tapKey(tester, "gemini-ask-again");
    expect(find.byKey(const ValueKey("gemini-open-saved")), findsNothing, reason: "the page shows them");
    await tapKey(tester, "gemini-ask-account");
    await tester.tap(find.text("Agree and Send"));
    await settleLong(tester, rounds: 30);
    expect(sent.map((request) => request.body).join(), isNot(contains("-61.00")));
    expect(await store.runOf(other.externalAccountPk), isNull);
    expect(find.text("Savings"), findsNothing);

    await tapKey(tester, "gemini-ask-again");
    await tapKey(tester, "gemini-ask-every-account");
    await tester.tap(find.text("Send"));
    await settleLong(tester, rounds: 30);
    expect(await store.runOf(other.externalAccountPk), isNotNull);
    expect(find.text("Savings"), findsOneWidget);
    expect(find.byType(AiSuggestionsPage), findsOneWidget);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets('with five open rows or fewer, the review queue does not offer Ask AI', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () => f.notify([
          for (int i = 0; i < 5; i++) MatchingFixture.row(daysAgo(3 + i), -10.00 - i, "KIOSK $i"),
        ]));
    await pumpAndPush(tester, ReviewQueuePage(externalAccountPk: f.accountPk), size: const Size(400, 2400));
    expect(find.byKey(const ValueKey("review-ask-ai")), findsNothing);
    await dbWork(tester, () => f.notify([MatchingFixture.row(daysAgo(9), -99.00, "KIOSK LAST")]));
    await settleLong(tester, rounds: 20);
    expect(find.byKey(const ValueKey("review-ask-ai")), findsOneWidget);
    await dismissSnackbars(tester);
  });

  for (double scale in [1.0, 1.5]) {
    testWidgets('the switch sends names and numbers as they are, at text scale $scale', (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      await dbWork(tester, () async {
        await f.notify([
          MatchingFixture.row(daysAgo(4), -60.00, "Tudor Sava",
              kindHint: "transfer", note: "invoice 90314477"),
        ]);
        await f.cashcaval("pizza", "Pizza", -60.00, daysAgo(4));
      });
      // A model that never hands anything in makes the sheet offer "Send to the Developers".
      turns = List.filled(reconcileRounds, [fetch({"source": "bank"})]);
      await pumpAndPush(tester, AiSuggestionsPage(externalAccountPk: f.accountPk),
          textScale: scale, size: const Size(360, 2400));
      await tapKey(tester, "gemini-ask-again");
      expect(find.text("Hide Names and Numbers"), findsOneWidget);
      String asked() => tester.widget<AiSendList>(find.byType(AiSendList)).request.data.join("\n");
      expect(asked(), contains("Person 1 · invoice "));
      expect(asked(), isNot(contains("90314477")));

      // Off and on again: the request follows the switch, and shows the same replacements.
      String hidden = asked();
      await tester.tap(find.text("Hide Names and Numbers"));
      await settleLong(tester, rounds: 3);
      expect(asked(), contains("Tudor Sava · invoice 90314477"));
      await tester.tap(find.text("Hide Names and Numbers"));
      await settleLong(tester, rounds: 3);
      expect(asked(), hidden);
      await tester.tap(find.text("Hide Names and Numbers"));
      await settleLong(tester, rounds: 3);
      expect(sent, isEmpty);
      expect(tester.takeException(), isNull);

      await tester.tap(find.text("Agree and Send"));
      await settleLong(tester, rounds: 40);
      expect(sent, hasLength(reconcileRounds));
      expect(sent.first.body, contains("Tudor Sava · invoice 90314477"));
      expect(sent.first.body, isNot(contains("Names of people are hidden")));

      // What would go to the developers holds the names too, and the sheet says so.
      expect(find.text("Send to the Developers"), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey("gemini-error-send")));
      await settleLong(tester);
      expect(find.textContaining("You turned off hiding"), findsOneWidget);
      expect(find.textContaining("People's names are replaced"), findsNothing);
      expect(tester.takeException(), isNull);
      await dismissSnackbars(tester);
    });
  }

  testWidgets('Ask AI from a row opens the suggestions once they are there', (tester) async {
    MatchingFixture f = await seeded(tester);
    ExternalTransaction gadget = await dbWork(tester, () => f.external("GADGETHUB"));
    ReconcileCase subject = await dbWork(tester, () => caseOf(f));
    turns = [
      [report(sureOfAll(subject))],
      [report(const [])],
    ];
    await pumpAndPush(tester, ReviewQueuePage(externalAccountPk: f.accountPk),
        size: const Size(400, 3200));
    await tester.tap(find.byKey(const ValueKey("review-segment-unmatched")));
    await settleLong(tester);
    await tapKey(tester, "review-unmatched-" + gadget.externalTransactionPk);
    await tapKey(tester, "review-action-ask-gemini");
    expect(find.text("Gemini · gemini-flash-lite-latest"), findsOneWidget);
    expect(sent, isEmpty);
    await tester.tap(find.text("Agree and Send"));
    await settleLong(tester, rounds: 30);
    expect(find.byType(AiSuggestionsPage), findsOneWidget);
    expect(find.text("Confidence 94%"), findsNWidgets(4));
    expect(await decisions(tester, f), isEmpty, reason: "nothing is written before a confirmation");
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets('a model of OpenRouter holds the same conversation, after a consent of its own', (tester) async {
    secrets.values
      ..clear()
      ..[openRouterApiKeySecret] = "fake-key";
    MatchingFixture f = await seeded(tester);
    await updateSettings(geminiModelSetting, openRouterModel("particle-ai/particle-1"), updateGlobalState: false);
    ReconcileCase subject = await dbWork(tester, () => caseOf(f));
    openRouterClient = OpenRouterClient(
      httpClient: () => MockClient((request) async {
        if (decided(request) case http.Response answer) return answer;
        sent.add(request);
        return openRouterTurn(sent.length == 1 ? [report(sureOfAll(subject))] : [report(const [])]);
      }),
    );
    await pumpAndPush(tester, AiSuggestionsPage(externalAccountPk: f.accountPk), size: const Size(400, 3200));
    await tapKey(tester, "gemini-ask-again");
    expect(find.text("OpenRouter · particle-ai/particle-1"), findsOneWidget);
    await tester.tap(find.text("Agree and Send"));
    await settleLong(tester, rounds: 30);
    expect(sent.map((r) => r.url.path).toSet(), {"/api/v1/chat/completions"});
    expect(find.byType(SuggestionCard), findsNWidgets(4));
    expect(hasAiConsent(AiPurpose.reconcileRows, provider: AiProvider.openRouter), isTrue);
    expect(hasAiConsent(AiPurpose.reconcileRows), isFalse);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets('the decision model judges the matches, which the sheet and the preview show before', (tester) async {
    MatchingFixture f = await seeded(tester);
    likely = (question) => question.contains("Parking") ? 0.97 : 0.02;
    turns = [
      [report(const [], advice: "Nothing else.")],
    ];
    await pumpAndPush(tester, AiSuggestionsPage(externalAccountPk: f.accountPk), size: const Size(400, 3200));
    await tapKey(tester, "gemini-ask-again");
    expect(find.descendant(
        of: find.byKey(const ValueKey("gemini-send-decision-model")),
        matching: find.textContaining(RegExp(r"^Gemini · gemini-decision-2 · \d+ questions$"))), findsOneWidget);
    await tester.tapOnText(find.textRange.ofSubstring("See prompt"));
    await settleLong(tester);
    // The questions stand below the conversation's own parts.
    for (int i = 0; i < 12 && find.byKey(const ValueKey("prompt-preview-first")).evaluate().isEmpty; i++) {
      await tester.dragFrom(const Offset(200, 2400), const Offset(0, -2000));
      await settleLong(tester, rounds: 3);
    }
    expect(find.byKey(const ValueKey("prompt-preview-first")), findsOneWidget);
    expect(tester.widgetList<PromptSentText>(find.byType(PromptSentText)).map((text) => text.text).join(),
        contains("Did the user type one payment twice?"));
    Navigator.of(tester.element(find.byType(PromptPreviewContent).first)).pop();
    await settleLong(tester);
    await tester.tap(find.text("Agree and Send"));
    await settleLong(tester, rounds: 30);
    expect((decisionRequests, sent.length), (1, 1));
    expect(find.byType(SuggestionCard), findsOneWidget);
    expect(find.text("Confidence 97%"), findsOneWidget);
    expect(find.text("Nothing else."), findsOneWidget);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  for (bool anotherModel in [false, true]) {
    testWidgets(
        'a text model that fails shows why and no suggestions, and ${anotherModel ? "another model" : "Send"} asks nothing '
        'twice', (tester) async {
      MatchingFixture f = await seeded(tester);
      List<AiSuggestion> earlier = await storeAnswer(tester, f);
      likely = (question) => question.contains("Parking") ? 0.97 : 0.02;
      geminiClient = GeminiClient(
        httpClient: () => MockClient((request) async {
          if (decided(request) case http.Response answer) return answer;
          sent.add(request);
          return switch (sent.length) {
            1 => geminiTurn([fetch({"source": "bank"})]),
            2 => http.Response(
                jsonEncode({
                  "error": {
                    "message": "You exceeded your current quota.",
                    "details": [
                      {
                        "violations": [
                          {"quotaId": "GenerateRequestsPerDayPerProjectPerModel-FreeTier"},
                        ],
                      },
                    ],
                  },
                }),
                429),
            _ => geminiTurn([report(const [], advice: "Nothing else.")]),
          };
        }),
      );
      await pumpAndPush(tester, AiSuggestionsPage(externalAccountPk: f.accountPk), size: const Size(400, 3200));
      await tapKey(tester, "gemini-ask-again");
      await tester.tap(find.text("Agree and Send"));
      await settleLong(tester, rounds: 30);
      expect(find.textContaining(RegExp(r"^Gemini's limit per day is used up\. Try again after \d+:00")), findsOneWidget);
      expect(find.text("Gemini · gemini-flash-lite-latest"), findsOneWidget);
      expect((await store.pending(f.accountPk)).map((s) => s.fingerprint), earlier.map((s) => s.fingerprint));
      expect((decisionRequests, sent.length), (1, 2));

      if (anotherModel) {
        await tester.tap(find.byKey(const ValueKey("gemini-error-action")));
        await settleLong(tester);
        await tester.tap(find.byKey(const ValueKey("gemini-model-gemini-flash-latest")));
        await settleLong(tester);
      }
      await tester.tap(find.text("Send"));
      await settleLong(tester, rounds: 30);
      expect((decisionRequests, sent.length), (1, 3), reason: "the decision model's answers are kept");
      if (anotherModel) {
        expect(sent[2].url.path, contains("gemini-flash-latest:"));
      } else {
        expect(sent[2].body, sent[1].body, reason: "the rows that the model got aren't asked for again");
      }
      expect(find.byType(SuggestionCard), findsOneWidget);
      expect(find.text("Confidence 97%"), findsOneWidget);
      expect(find.text("Nothing else."), findsOneWidget);
      expect(tester.takeException(), isNull);
      await dismissSnackbars(tester);
    });
  }

  for (double scale in [1.0, 1.5]) {
    testWidgets('the decision model can be picked for one question, at text scale $scale', (tester) async {
      MatchingFixture f = await seeded(tester);
      likely = (question) => question.contains("Parking") ? 0.97 : 0.02;
      List<String> deciders = [];
      geminiClient = GeminiClient(
        httpClient: () => MockClient((request) async {
          if (decided(request) case http.Response answer) {
            deciders.add((jsonDecode(request.body) as Map)["model"] as String);
            return answer;
          }
          sent.add(request);
          if (sent.length == 2) return http.Response("{}", 500);
          return geminiTurn(sent.length == 1 ? [fetch({"source": "bank"})] : [report(const [])]);
        }),
      );
      await pumpAndPush(tester, AiSuggestionsPage(externalAccountPk: f.accountPk),
          textScale: scale, size: const Size(360, 3200));
      await tapKey(tester, "gemini-ask-again");
      Finder row = find.byKey(const ValueKey("gemini-send-decision-model"));
      Future<void> pick(String model) async {
        await tester.tap(row);
        await settleLong(tester);
        expect(find.byKey(const ValueKey("gemini-model-gemini-flash-lite-latest")), findsNothing,
            reason: "only decision models are offered");
        expect(tester.takeException(), isNull);
        await tester.tap(find.byKey(ValueKey("gemini-model-" + model)));
        await settleLong(tester);
        expect(find.descendant(of: row, matching: find.textContaining("Gemini · " + model + " · ")), findsOneWidget);
      }

      await pick("gemini-decision-1");
      expect(tester.takeException(), isNull);
      await tester.tap(find.text("Agree and Send"));
      await settleLong(tester, rounds: 30);
      expect(find.byKey(const ValueKey("gemini-error")), findsOneWidget);
      expect((deciders.join(" "), sent.length), ("gemini-decision-1", 2));

      // Another one answers its own questions, and the text model goes on where it stopped.
      await pick("gemini-decision-2");
      await tester.tap(find.text("Send"));
      await settleLong(tester, rounds: 30);
      expect((deciders.join(" "), sent.length), ("gemini-decision-1 gemini-decision-2", 3));
      expect(sent[2].body, sent[1].body);
      expect(find.byType(SuggestionCard), findsOneWidget);
      expect(appStateSettings[geminiDecisionModelSetting], isNot("gemini-decision-1"),
          reason: "the AI settings keep their model");
      expect(tester.takeException(), isNull);
      await dismissSnackbars(tester);
    });
  }

  testWidgets('beside a model of OpenRouter, only decision models of OpenRouter are offered', (tester) async {
    secrets.values[openRouterApiKeySecret] = "fake-key";
    MatchingFixture f = await seeded(tester);
    await updateSettings(geminiModelSetting, openRouterModel("particle-ai/particle-1"), updateGlobalState: false);
    await pumpAndPush(tester, AiSuggestionsPage(externalAccountPk: f.accountPk), size: const Size(400, 3200));
    await tapKey(tester, "gemini-ask-again");
    expect(find.textContaining("OpenRouter · respan/span-01-lite:free · "), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey("gemini-send-decision-model")));
    await settleLong(tester);
    expect(find.byKey(const ValueKey("openrouter-all-models")), findsOneWidget);
    expect(find.byKey(const ValueKey("gemini-model-gemini-decision-2")), findsNothing);
    await tester.tap(find.text("Gemini Decision 2"));
    await settleLong(tester);
    expect(find.textContaining("OpenRouter · google/gemini-decision-2 · "), findsOneWidget);

    // With a text model of Gemini, a decision model of Gemini answers again.
    await tester.tap(find.byKey(const ValueKey("gemini-send-model")));
    await settleLong(tester);
    await tester.tap(find.byKey(const ValueKey("gemini-model-gemini-flash-lite-latest")));
    await settleLong(tester);
    expect(find.textContaining("Gemini · gemini-decision-2 · "), findsOneWidget);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets('a model that is sure of nothing says so', (tester) async {
    MatchingFixture f = await seeded(tester);
    turns = [
      [report(const [])],
      [report(const [])],
    ];
    await pumpAndPush(tester, AiSuggestionsPage(externalAccountPk: f.accountPk),
        size: const Size(400, 3200));
    await tapKey(tester, "gemini-ask-again");
    await tester.tap(find.text("Agree and Send"));
    await settleLong(tester, rounds: 30);
    expect(find.textContaining(" · 7 possible matches · no sure match"), findsOneWidget);
    expect(find.byType(SuggestionCard), findsNothing);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  group('corrections, splits and refunds', () {
    // The payments of `seedConversation`, and what the model finds in them.
    Future<void> seedConversation(MatchingFixture f) async {
      await f.cashcaval("jacket", "Rain jacket", -219.20, daysAgo(200));
      await f.cashcaval("sneakers", "Sneakers", -173.06, daysAgo(200));
      await combineIntoComposite(f.db, ["jacket", "sneakers"], name: "ModaStore autumn order");
      await f.notify([
        MatchingFixture.row(daysAgo(9), 173.06, "PAYLINE REFUND"),
        MatchingFixture.row(daysAgo(7), -132.00, "RESTAURANT LA DUNARE"),
        MatchingFixture.row(daysAgo(5), -98.76, "PETROMAX"),
        MatchingFixture.row(daysAgo(3), -50.00, "FRESHMART"),
      ]);
      await f.cashcaval("dinner", "Dinner out", -120.00, daysAgo(7));
      await f.cashcaval("fuel", "Fuel", 98.76, daysAgo(5));
      await f.cashcaval("bread", "Bread and milk", -30.00, daysAgo(3));
      await f.cashcaval("soap", "Cleaning stuff", -20.00, daysAgo(3));
    }

    // The IDs follow the dates: a1 is the old order, and i1 and i2 are its items.
    List<Map<String, Object?>> found(ReconcileCase subject) => [
          finding("refund", ["b1"], [subject.rows.entries.first.items.firstWhere((i) => i.text == "Sneakers").id]),
          finding("same_payment", ["b2"], ["a2"], confidence: 95),
          finding("same_payment", ["b3"], ["a3"], confidence: 97),
          finding("same_payment", ["b4"], ["a4", "a5"], confidence: 88),
        ];

    Future<(MatchingFixture, ReconcileCase)> seededConversation(WidgetTester tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      ReconcileCase subject = await dbWork(tester, () async {
        await seedConversation(f);
        return caseOf(f);
      });
      return (f, subject);
    }

    testWidgets('the sheet says what goes out, Gemini fetches rows, and the cards open', (tester) async {
      var (MatchingFixture f, ReconcileCase subject) = await seededConversation(tester);
      turns = [
        [fetch({"source": "app", "text": "jacket"})],
        [report(found(subject))],
      ];
      await pumpAndPush(tester, AiSuggestionsPage(externalAccountPk: f.accountPk), size: const Size(400, 3200));
      await tapKey(tester, "gemini-ask-again");
      expect(find.text("Unlinked bank transactions"), findsOneWidget);
      expect(find.textContaining("4 bank transactions · dates, amounts and texts since"), findsOneWidget);
      expect(find.byKey(const ValueKey("gemini-send-functions")), findsOneWidget);
      expect(find.text("Gemini · gemini-flash-lite-latest"), findsOneWidget);
      expect(find.byKey(const ValueKey("gemini-send-questions")), findsNothing);

      // See prompt shows the rows and the functions.
      await tester.tapOnText(find.textRange.ofSubstring("See prompt"));
      await settleLong(tester);
      Iterable<String> shown =
          tester.widgetList<PromptSentText>(find.byType(PromptSentText)).map((text) => text.text);
      expect(shown.where((text) => text.startsWith(getTransactionsFunction)), hasLength(1));
      expect(shown.join(), contains("Unlinked bank rows, 4"));
      expect(sent, isEmpty);
      Navigator.of(tester.element(find.byType(PromptPreviewContent))).pop();
      await settleLong(tester);

      await tester.tap(find.text("Agree and Send"));
      await settleLong(tester, rounds: 30);
      expect(sent, hasLength(2));
      expect(sent.first.url.path, endsWith("/models/gemini-flash-lite-latest:generateContent"));
      List contents = (jsonDecode(sent.last.body) as Map)["contents"] as List;
      expect(contents, hasLength(3));
      expect(contents[1]["parts"][0]["thoughtSignature"], "sig-1", reason: "the model's turn goes back unchanged");
      expect(contents[2]["parts"][0]["functionResponse"]["response"]["rows"], contains("Rain jacket"));
      expect(hasAiConsent(AiPurpose.reconcileRows), isTrue);
      expect(await decisions(tester, f), isEmpty, reason: "nothing is written before a confirmation");
      expect(find.byType(SuggestionCard), findsNWidgets(4));
      expect(find.text("Confidence 97%"), findsOneWidget);
      expect(tester.takeException(), isNull);
      await dismissSnackbars(tester);
    });

    for (double scale in [1.0, 1.5]) {
      testWidgets('each kind of card says what it does and does it, at text scale $scale', (tester) async {
        var (MatchingFixture f, ReconcileCase subject) = await seededConversation(tester);
        await dbWork(tester, () async {
          ReconcileOutcome outcome = subject.outcomeOf(ReconcileFinding.listFrom(found(subject)));
          await store.replacePending(
            f.accountPk,
            outcome.suggestions,
            ReconcileRun(
              at: DateTime.now(),
              bankRows: 4,
              cashcavalRows: 4,
              asked: subject.fits.length,
              missing: outcome.missing,
              breakdown: outcome.breakdown,
              difference: -36.46,
            ),
          );
        });
        await pumpAndPush(tester, AiSuggestionsPage(externalAccountPk: f.accountPk),
            textScale: scale, size: const Size(360, 4200));
        expect(tester.takeException(), isNull);
        expect(find.textContaining("ModaStore autumn order · "), findsOneWidget);
        expect(find.textContaining("Amount differs by "), findsOneWidget);
        expect(find.textContaining("Opposite sign · same day"), findsOneWidget);
        expect(find.text("2 transactions with a wrong amount"), findsOneWidget);
        expect(find.text("1 refund without a transaction"), findsOneWidget);
        expect(find.text("That explains the whole difference."), findsOneWidget);
        expect(find.text("Link and correct"), findsNWidgets(2));

        for (AiSuggestion s in await store.pending(f.accountPk)) {
          await tapKey(tester, "gemini-confirm-" + s.fingerprint);
          await settleLong(tester);
        }
        expect(tester.takeException(), isNull);
        expect(find.text("Linked, with the bank's amount"), findsNWidgets(2));
        expect(find.text("Combined and linked"), findsOneWidget);
        expect(find.text("Refund added and linked"), findsOneWidget);
        expect(await store.pending(f.accountPk), isEmpty);
        await dbWork(tester, () async {
          expect((await f.db.getTransactionFromPk("dinner")).amount, -132.00);
          expect((await f.db.getTransactionFromPk("fuel")).amount, -98.76);
          expect((await f.db.getTransactionFromPk("bread")).compositeFk, isNotNull);
          expect(
              (await f.db.select(f.db.transactions).get())
                  .where((t) => t.linkedTransactionFk == "sneakers")
                  .single
                  .amount,
              173.06);
        });
        await dismissSnackbars(tester);
      });
    }
  });
}
