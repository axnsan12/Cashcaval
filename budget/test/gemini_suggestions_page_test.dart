import 'dart:async';
import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/geminiSuggestionsPage.dart';
import 'package:budget/pages/external/reviewQueuePage.dart';
import 'package:budget/pages/promptPreviewPage.dart';
import 'package:budget/struct/external/geminiReconcile.dart';
import 'package:budget/struct/external/geminiSuggestionStore.dart';
import 'package:budget/struct/external/decisions.dart' show linkExternal;
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/reconcilePairs.dart';
import 'package:budget/struct/gemini/geminiClient.dart';
import 'package:budget/struct/gemini/geminiRequest.dart';
import 'package:budget/struct/gemini/geminiSettings.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:budget/widgets/askGeminiSheet.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter/rendering.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'helpers/decision_fixture.dart';
import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/statement_harness.dart' show setUpStatementTests;
import 'helpers/widget_harness.dart';

// The suggestions page (EA-46) and its entries: the cards, their confirmation, rejection and
// layout, and the path from the review queue's row actions through the Ask Gemini sheet. Data is
// invented, and a fake HTTP client stands in for Gemini.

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

// What the device makes of `input` when Gemini is 94% sure of every combination.
ReconcileOutcome _sureOfAll(ReconcileInput input) {
  List<ReconcileCandidate> candidates = reconcileCandidates(input);
  return reconcileOutcome(
    candidates,
    {for (int i = 0; i < candidates.length; i++) reconcileQuestionId(i): 0.94},
    input,
  );
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(setUpStatementTests);

  late _Secrets secrets;
  late GeminiSuggestionStore store;
  late List<http.Request> sent;
  late double Function(String question) yes;

  setUp(() async {
    await loadTestSettings({"selectedWalletPk": "card"});
    secrets = _Secrets()..values[geminiApiKeySecret] = "fake-key";
    secretStore = secrets;
    sent = [];
    yes = (_) => 0.94;
    store = GeminiSuggestionStore(storage: MemorySuggestionStorage());
    geminiSuggestionStore = store;
    geminiClient = GeminiClient(
      httpClient: () => MockClient((request) async {
        sent.add(request);
        return decisionResponse(request, yes);
      }),
    );
  });

  Future<List<ExternalMatchDecision>> decisions(WidgetTester tester, MatchingFixture f) =>
      dbWork(tester, () => f.db.select(f.db.externalMatchDecisions).get());

  Future<MatchingFixture> seeded(WidgetTester tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () => _seed(f));
    return f;
  }

  // Stores every suggestion for the fixture's account, as an earlier request would have.
  Future<List<GeminiSuggestion>> storeAnswer(WidgetTester tester, MatchingFixture f,
      {double? difference}) async {
    return await dbWork(tester, () async {
      ExternalAccount account = (await f.db.externalAccountsDao.getAccount(f.accountPk))!;
      ReconcileInput loaded = await loadReconcileInput(f.db, account);
      // The fixture has no balance, so a difference is given to the request when the test wants one.
      ReconcileInput input = difference == null
          ? loaded
          : ReconcileInput(
              accountPk: loaded.accountPk,
              currency: loaded.currency,
              decimals: loaded.decimals,
              difference: difference,
              banks: loaded.banks,
              cashcaval: loaded.cashcaval,
              others: loaded.others,
              knownNames: loaded.knownNames,
            );
      ReconcileOutcome outcome = _sureOfAll(input);
      await store.replacePending(
        f.accountPk,
        outcome.suggestions,
        ReconcileRun(
          at: DateTime.now(),
          bankRows: input.banks.length,
          cashcavalRows: input.cashcaval.length,
          asked: reconcileCandidates(input).length,
          missing: outcome.missing,
          breakdown: outcome.breakdown,
          difference: input.difference,
        ),
      );
      return outcome.suggestions;
    });
  }

  testWidgets('shows a card for each kind and writes nothing until one is confirmed', (tester) async {
    MatchingFixture f = await seeded(tester);
    List<GeminiSuggestion> stored = await storeAnswer(tester, f, difference: -31.80);
    expect(stored, hasLength(4));

    await pumpAndPush(tester, GeminiSuggestionsPage(externalAccountPk: f.accountPk),
        size: const Size(400, 3200));
    for (GeminiSuggestion s in stored) {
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
    expect(find.text("Ask Gemini again"), findsOneWidget);
    expect(find.textContaining(" transactions · 6 possible matches"), findsOneWidget);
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
    await pumpAndPush(tester, GeminiSuggestionsPage(externalAccountPk: f.accountPk),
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
    await pumpAndPush(tester, GeminiSuggestionsPage(externalAccountPk: f.accountPk),
        size: const Size(400, 3200));
    expect(find.text("That explains the whole difference."), findsOneWidget);
    expect(find.byKey(const ValueKey("gemini-breakdown-unexplained")), findsNothing);
    await dismissSnackbars(tester);
  });

  testWidgets('without a known difference, nothing is explained', (tester) async {
    MatchingFixture f = await seeded(tester);
    await storeAnswer(tester, f);
    await pumpAndPush(tester, GeminiSuggestionsPage(externalAccountPk: f.accountPk),
        size: const Size(400, 3200));
    expect(find.byKey(const ValueKey("gemini-breakdown")), findsNothing);
    await dismissSnackbars(tester);
  });

  testWidgets('the bank rows left over lead to the review queue', (tester) async {
    MatchingFixture f = await seeded(tester);
    await storeAnswer(tester, f);
    await pumpAndPush(tester, GeminiSuggestionsPage(externalAccountPk: f.accountPk),
        size: const Size(400, 3200));
    expect(find.textContaining("1 bank row has no sure match"), findsOneWidget);
    await tapKey(tester, "gemini-open-queue");
    expect(find.byType(ReviewQueuePage), findsOneWidget);
    await dismissSnackbars(tester);
  });

  testWidgets('Link writes the queue\'s decision with the note, and the card shows it', (tester) async {
    MatchingFixture f = await seeded(tester);
    List<GeminiSuggestion> stored = await storeAnswer(tester, f);
    GeminiSuggestion link = stored.firstWhere((s) => s.kind == ReconcileKind.link);
    await pumpAndPush(tester, GeminiSuggestionsPage(externalAccountPk: f.accountPk),
        size: const Size(400, 3200));

    await tapKey(tester, "gemini-confirm-" + link.fingerprint);
    ExternalMatchDecision d = (await decisions(tester, f)).single;
    expect(d.externalTransactionFk, link.externalPks.single);
    expect(d.kind, ExternalDecisionKind.confirmed);
    expect(d.note, "Suggested by Gemini");
    expect(find.byKey(ValueKey("gemini-outcome-" + link.fingerprint)), findsOneWidget);
    expect(find.text("Linked"), findsOneWidget);
    expect(await store.pending(f.accountPk), hasLength(3));
    expect(await store.rejected(), isEmpty);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets('Reject hides the suggestion for good and writes nothing', (tester) async {
    MatchingFixture f = await seeded(tester);
    List<GeminiSuggestion> stored = await storeAnswer(tester, f);
    GeminiSuggestion group = stored.firstWhere((s) => s.kind == ReconcileKind.group);
    await pumpAndPush(tester, GeminiSuggestionsPage(externalAccountPk: f.accountPk),
        size: const Size(400, 3200));

    await tapKey(tester, "gemini-reject-" + group.fingerprint);
    expect(find.text("Rejected"), findsOneWidget);
    expect(await decisions(tester, f), isEmpty);
    expect(await store.rejected(), {group.fingerprint});

    // A later request doesn't ask about it again.
    ReconcileInput input = await dbWork(tester, () async {
      ExternalAccount account = (await f.db.externalAccountsDao.getAccount(f.accountPk))!;
      return loadReconcileInput(f.db, account);
    });
    expect(reconcileCandidates(input).map((c) => c.kind), contains(ReconcileKind.group));
    expect(reconcileCandidates(input, rejected: await store.rejected()).map((c) => c.kind),
        isNot(contains(ReconcileKind.group)));
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets('Delete one deletes the picked entry and links the bank row to the other', (tester) async {
    MatchingFixture f = await seeded(tester);
    List<GeminiSuggestion> stored = await storeAnswer(tester, f);
    GeminiSuggestion twins = stored.firstWhere((s) => s.kind == ReconcileKind.duplicate);
    await pumpAndPush(tester, GeminiSuggestionsPage(externalAccountPk: f.accountPk),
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
    GeminiSuggestion s = await dbWork(tester, () async {
      await f.notify([MatchingFixture.row(daysAgo(6), -19.30, "CITY PARKING")]);
      await f.cashcaval("parking-a", "Parking", -19.30, daysAgo(6));
      await f.cashcaval("parking-b", "Parking", -19.30, daysAgo(6));
      ExternalTransaction row = await f.external("CITY PARKING");
      await linkExternal(f.db, row.externalTransactionPk, entryRefOfKey("t:parking-a"));
      ExternalAccount account = (await f.db.externalAccountsDao.getAccount(f.accountPk))!;
      ReconcileInput input = await loadReconcileInput(f.db, account);
      ReconcileOutcome outcome = _sureOfAll(input);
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
    await pumpAndPush(tester, GeminiSuggestionsPage(externalAccountPk: f.accountPk),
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
    List<GeminiSuggestion> stored = await storeAnswer(tester, f);
    GeminiSuggestion link = stored.firstWhere((s) => s.kind == ReconcileKind.link);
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
    await pumpAndPush(tester, GeminiSuggestionsPage(externalAccountPk: f.accountPk),
        size: const Size(400, 3200));
    expect(find.byKey(ValueKey("gemini-card-" + link.fingerprint)), findsNothing);
    expect(await store.pending(f.accountPk), hasLength(3));
    await dismissSnackbars(tester);
  });

  testWidgets('Move drops a suggestion whose entry is in another currency, and moves nothing',
      (tester) async {
    MatchingFixture f = await seeded(tester);
    List<GeminiSuggestion> stored = await storeAnswer(tester, f);
    GeminiSuggestion wrong = stored.firstWhere((s) => s.kind == ReconcileKind.wrongAccount);
    await pumpAndPush(tester, GeminiSuggestionsPage(externalAccountPk: f.accountPk),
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
      List<GeminiSuggestion> stored = await storeAnswer(tester, f, difference: -31.80);
      await pumpAndPush(tester, GeminiSuggestionsPage(externalAccountPk: f.accountPk),
          textScale: scale, size: const Size(360, 5200));
      for (String key in ["gemini-breakdown-unexplained", "gemini-open-queue"]) {
        Rect part = tester.getRect(find.byKey(ValueKey(key)));
        expect(part.left, greaterThanOrEqualTo(0));
        expect(part.right, lessThanOrEqualTo(360));
      }
      for (GeminiSuggestion s in stored) {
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

  testWidgets('Cancel while Gemini works keeps the page and the earlier suggestions', (tester) async {
    MatchingFixture f = await seeded(tester);
    await storeAnswer(tester, f);
    Completer<http.Response> late = Completer();
    geminiClient = GeminiClient(
      httpClient: () => MockClient((request) {
        sent.add(request);
        return late.future;
      }),
    );
    await pumpAndPush(tester, GeminiSuggestionsPage(externalAccountPk: f.accountPk),
        size: const Size(400, 3200));
    await tapKey(tester, "gemini-ask-again");
    await tester.tap(find.text("Agree and Send"));
    await settleLong(tester);
    expect(sent, hasLength(1));

    // Cancel goes back to the Ask Gemini sheet, and the answer that arrives later is dropped.
    await tester.tap(find.byKey(const ValueKey("gemini-cancel-asking")));
    await tester.pump();
    late.complete(decisionResponse(sent.single, yes));
    await settleLong(tester);
    expect(find.byKey(const ValueKey("gemini-cancel-asking")), findsNothing);
    expect(find.text("Ask Gemini"), findsOneWidget);
    expect(find.byKey(const ValueKey("gemini-send-questions")), findsOneWidget);
    await tester.tap(find.text("Cancel"));
    await settleLong(tester);
    expect(find.text("Ask Gemini"), findsNothing);
    expect(find.byType(GeminiSuggestionsPage), findsOneWidget);
    expect(await store.pending(f.accountPk), hasLength(4));
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets('a failed request stays on the sheet and can be sent again', (tester) async {
    MatchingFixture f = await seeded(tester);
    await storeAnswer(tester, f);
    int status = 503;
    geminiClient = GeminiClient(
      httpClient: () => MockClient((request) async {
        sent.add(request);
        return status == 200 ? decisionResponse(request, yes) : http.Response("{}", status);
      }),
    );
    await pumpAndPush(tester, GeminiSuggestionsPage(externalAccountPk: f.accountPk),
        size: const Size(400, 3200));
    await tapKey(tester, "gemini-ask-again");
    await tester.tap(find.text("Agree and Send"));
    await settleLong(tester);
    expect(find.byKey(const ValueKey("gemini-error")), findsOneWidget);
    expect(find.text("Couldn't ask Gemini"), findsOneWidget);
    expect(find.byKey(const ValueKey("gemini-send-questions")), findsOneWidget);
    expect(await store.pending(f.accountPk), hasLength(4));

    status = 200;
    await tester.tap(find.text("Send"));
    await settleLong(tester);
    expect(find.text("Ask Gemini"), findsNothing);
    expect(sent, hasLength(2));
    expect(sent.last.body, sent.first.body);
    await dismissSnackbars(tester);
  });

  testWidgets('with nothing stored, the page says so and offers to ask again', (tester) async {
    MatchingFixture f = await seeded(tester);
    await pumpAndPush(tester, GeminiSuggestionsPage(externalAccountPk: f.accountPk));
    expect(find.textContaining("Gemini hasn't been asked about"), findsOneWidget);
    expect(find.text("Ask Gemini"), findsOneWidget);
    expect(find.byKey(const ValueKey("gemini-ask-again")), findsOneWidget);
    expect(sent, isEmpty);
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
      // An answer that can't be read makes the sheet offer "Send to the Developers".
      geminiClient = GeminiClient(
        httpClient: () => MockClient((request) async {
          sent.add(request);
          return http.Response('{"answers": {}}', 200);
        }),
      );
      await pumpAndPush(tester, GeminiSuggestionsPage(externalAccountPk: f.accountPk),
          textScale: scale, size: const Size(360, 2400));
      await tapKey(tester, "gemini-ask-again");
      expect(find.text("Hide Names and Numbers"), findsOneWidget);
      String asked() => tester
          .widget<GeminiSendList>(find.byType(GeminiSendList))
          .request
          .questions!
          .map((q) => q.text)
          .join("\n");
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
      await settleLong(tester, rounds: 30);
      expect(sent.single.body, contains("Tudor Sava · invoice 90314477"));
      expect(sent.single.body, isNot(contains("Names are hidden")));

      // What would go to the developers holds the names too, and the sheet says so.
      expect(find.text("Send to the Developers"), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey("gemini-error-action")));
      await settleLong(tester);
      expect(find.textContaining("You turned off hiding"), findsOneWidget);
      expect(find.textContaining("People's names are replaced"), findsNothing);
      expect(tester.takeException(), isNull);
      await dismissSnackbars(tester);
    });
  }

  testWidgets(
      'Ask Gemini from a row: the sheet shows what is sent, nothing goes out before Send, '
      'and the checked suggestions open', (tester) async {
    MatchingFixture f = await seeded(tester);
    ExternalTransaction gadget = await dbWork(tester, () => f.external("GADGETHUB"));
    ReconcileInput input = await dbWork(tester, () async {
      ExternalAccount account = (await f.db.externalAccountsDao.getAccount(f.accountPk))!;
      return loadReconcileInput(f.db, account, focusPk: gadget.externalTransactionPk);
    });
    // The row the user asked about comes first, and so does its question.
    expect(input.banks.first.key, gadget.externalTransactionPk);
    yes = (question) => question.contains("Headphones") ? 0.97 : 0.1;

    await pumpAndPush(tester, ReviewQueuePage(externalAccountPk: f.accountPk),
        size: const Size(400, 3200));
    await tester.tap(find.byKey(const ValueKey("review-segment-unmatched")));
    await settleLong(tester);
    await tapKey(tester, "review-unmatched-" + gadget.externalTransactionPk);
    await tapKey(tester, "review-action-ask-gemini");

    // The Ask Gemini sheet lists the parts of the request and sends nothing yet.
    expect(find.text("Ask Gemini"), findsOneWidget);
    expect(find.text("6 possible matches. Only the texts are sent, without amounts or dates."), findsOneWidget);
    expect(find.text("Decision Model"), findsOneWidget);
    expect(find.text("gemini-decision-2"), findsOneWidget);
    expect(sent, isEmpty);
    expect(await decisions(tester, f), isEmpty);

    // See prompt shows the same questions, and what a yes and a no mean.
    await tester.tapOnText(find.textRange.ofSubstring("See prompt"));
    await settleLong(tester);
    expect(find.byType(PromptPreviewContent), findsOneWidget);
    List<ReconcileCandidate> candidates = reconcileCandidates(input);
    GeminiRequest expected = buildReconcileRequest(candidates, input, model: "gemini-decision-2");
    expect(
      {
        for (PromptSentText text in tester.widgetList<PromptSentText>(find.byType(PromptSentText)))
          ...text.text.split("\n\n"),
      },
      {
        expected.instructions,
        for (GeminiQuestion q in expected.questions!) ...[q.text, q.yes, q.no],
      },
    );
    expect(sent, isEmpty);
    Navigator.of(tester.element(find.byType(PromptPreviewContent))).pop();
    await settleLong(tester);

    await tester.tap(find.text("Agree and Send"));
    await settleLong(tester, rounds: 30);
    expect(sent, hasLength(1));
    expect(sent.single.url.path, endsWith("/v1beta/decisions"));
    Map body = jsonDecode(sent.single.body) as Map;
    expect(body["model"], "gemini-decision-2");
    expect(decisionTexts(body), [expected.instructions, for (GeminiQuestion q in expected.questions!) q.text]);
    expect(find.byType(GeminiSuggestionsPage), findsOneWidget);
    expect(find.text("Link"), findsOneWidget);
    expect(find.text("Confidence 97%"), findsOneWidget);
    expect(await decisions(tester, f), isEmpty, reason: "nothing is written before a confirmation");
    expect(hasGeminiConsent(GeminiPurpose.reconcile), isTrue);

    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets('when Gemini is sure of nothing, the counts end with that', (tester) async {
    MatchingFixture f = await seeded(tester);
    yes = (_) => 0.1;
    await pumpAndPush(tester, GeminiSuggestionsPage(externalAccountPk: f.accountPk),
        size: const Size(400, 3200));
    await tapKey(tester, "gemini-ask-again");
    await tester.tap(find.text("Agree and Send"));
    await settleLong(tester, rounds: 30);
    expect(sent, hasLength(1));
    expect(find.textContaining(" · 6 possible matches · no sure match"), findsOneWidget);
    expect(find.text("Link"), findsNothing);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets('without rows whose amounts fit, nothing is sent and the page says what is left over',
      (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      await f.notify([MatchingFixture.row(daysAgo(9), -12.50, "MONTHLY CARD FEE")]);
      await f.cashcaval("lunch", "Lunch", -33.00, daysAgo(9));
    });
    await pumpAndPush(tester, GeminiSuggestionsPage(externalAccountPk: f.accountPk),
        size: const Size(400, 2400));
    await tapKey(tester, "gemini-ask-again");
    await settleLong(tester);
    expect(find.text("Ask Gemini"), findsNothing);
    expect(sent, isEmpty);
    expect(find.text("1 bank row · 1 transaction · no possible matches"), findsOneWidget);
    expect(find.textContaining("1 bank row has no sure match"), findsOneWidget);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });
}
