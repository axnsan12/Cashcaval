import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/geminiSuggestionsPage.dart';
import 'package:budget/pages/external/reviewQueuePage.dart';
import 'package:budget/pages/promptPreviewPage.dart';
import 'package:budget/struct/diagnostics/diagnosticsDelivery.dart';
import 'package:budget/struct/external/geminiReconcile.dart';
import 'package:budget/struct/external/geminiSuggestionStore.dart';
import 'package:budget/struct/gemini/geminiClient.dart';
import 'package:budget/struct/gemini/geminiRequest.dart';
import 'package:budget/struct/gemini/geminiSettings.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:budget/widgets/askGeminiSheet.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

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

String _geminiBody(Object answer) => jsonEncode({
      "candidates": [
        {
          "content": {
            "parts": [
              {"text": jsonEncode(answer)}
            ]
          },
          "finishReason": "STOP",
        }
      ]
    });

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

// The answer a Gemini that pairs everything would give, for the tokens of `input`.
Map<String, Object?> _fullAnswer(ReconcileInput input) {
  String bank(String text) =>
      input.banks.firstWhere((r) => r.text.toLowerCase() == text.toLowerCase()).token;
  String own(String text, {int index = 0}) =>
      input.cashcaval.where((r) => r.text == text).toList()[index].token;
  return {
    "summary": "Your balance is off by a duplicate parking entry and a card fee that Cashcaval "
        "doesn't have.",
    "suggestions": [
      {
        "kind": "link",
        "rows": [bank("gadgethub"), own("Headphones")],
        "reason": "Same purchase, entered 6 days after the bank dates it.",
      },
      {
        "kind": "duplicate",
        "rows": [own("Parking"), own("Parking", index: 1), bank("city parking")],
        "reason": "Entered twice in Cashcaval; the bank lists it once.",
        "explains": 19.30,
      },
      {
        "kind": "group",
        "rows": [bank("interest"), bank("interest tax"), own("Interest")],
        "reason": "The interest and its tax make the one entry.",
      },
      {
        "kind": "missing",
        "rows": [bank("monthly card fee")],
        "reason": "A card fee that Cashcaval doesn't have.",
        "explains": -12.50,
      },
      {
        "kind": "wrong_account",
        "rows": [bank("freshmart"), input.others.single.token],
        "reason": "FreshMart is in Cash, but the card paid it.",
        "explains": -84.00,
      },
    ],
  };
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(setUpStatementTests);

  late _Secrets secrets;
  late GeminiSuggestionStore store;
  late List<http.Request> sent;
  late String reply;

  setUp(() async {
    await loadTestSettings({"selectedWalletPk": "card"});
    secrets = _Secrets()..values[geminiApiKeySecret] = "fake-key";
    secretStore = secrets;
    sent = [];
    reply = _geminiBody({"suggestions": []});
    store = GeminiSuggestionStore(storage: MemorySuggestionStorage());
    geminiSuggestionStore = store;
    geminiClient = GeminiClient(
      httpClient: () => MockClient((request) async {
        sent.add(request);
        return http.Response(reply, 200);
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

  // Stores the full answer's suggestions for the fixture's account, as an earlier request would have.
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
              anchorDay: loaded.anchorDay,
              difference: difference,
              banks: loaded.banks,
              cashcaval: loaded.cashcaval,
              others: loaded.others,
              knownNames: loaded.knownNames,
            );
      ReconcileOutcome outcome = validateReconcileAnswer(_fullAnswer(input), input);
      await store.replacePending(
        f.accountPk,
        outcome.suggestions,
        ReconcileRun(
          at: DateTime.now(),
          bankRows: input.banks.length,
          cashcavalRows: input.cashcaval.length,
          dropped: outcome.dropped,
          difference: input.difference,
          summary: outcome.summary,
        ),
      );
      return outcome.suggestions;
    });
  }

  testWidgets('shows a card for each kind and writes nothing until one is confirmed', (tester) async {
    MatchingFixture f = await seeded(tester);
    List<GeminiSuggestion> stored = await storeAnswer(tester, f, difference: -31.80);
    expect(stored, hasLength(5));

    await pumpAndPush(tester, GeminiSuggestionsPage(externalAccountPk: f.accountPk),
        size: const Size(400, 3200));
    for (GeminiSuggestion s in stored) {
      expect(find.byKey(ValueKey("gemini-card-" + s.fingerprint)), findsOneWidget);
      expect(find.byKey(ValueKey("gemini-reason-" + s.fingerprint)), findsOneWidget);
    }
    // Gemini's own explanation sits above the cards and says that it is not checked.
    expect(find.byKey(const ValueKey("gemini-suggestions-summary")), findsOneWidget);
    expect(find.textContaining("a duplicate parking entry"), findsOneWidget);
    expect(find.text("Gemini's explanation"), findsOneWidget);
    expect(find.textContaining("Cashcaval checks only the suggestions below"), findsOneWidget);
    expect(find.text("Same payment"), findsOneWidget);
    expect(find.text("One payment in parts"), findsOneWidget);
    // A suggestion that explains part of the difference says how much.
    expect(find.textContaining("of the"), findsNWidgets(3));
    expect(find.textContaining("difference"), findsNWidgets(3));
    expect(find.textContaining("Gemini looked at the"), findsOneWidget);
    expect(find.textContaining("Cashcaval checked the answer"), findsOneWidget);
    expect(await decisions(tester, f), isEmpty);
    expect(tester.takeException(), isNull);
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
    expect(await store.pending(f.accountPk), hasLength(4));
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

    // A later request that returns it again leaves it out and counts it apart.
    ReconcileInput input = await dbWork(tester, () async {
      ExternalAccount account = (await f.db.externalAccountsDao.getAccount(f.accountPk))!;
      return loadReconcileInput(f.db, account);
    });
    ReconcileOutcome again = validateReconcileAnswer(_fullAnswer(input), input,
        rejected: await store.rejected());
    expect(again.repeated, 1);
    expect(again.suggestions.map((s) => s.kind), isNot(contains(ReconcileKind.group)));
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
    expect(await store.pending(f.accountPk), hasLength(4));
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
    expect(await store.pending(f.accountPk), hasLength(4));
    Transaction entry = await dbWork(
        tester, () async => (await f.db.tryGetTransactionFromPk("fresh"))!);
    expect([entry.walletFk, entry.amount], ["cash", -84.00]);
    expect(await decisions(tester, f), isEmpty);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  for (double scale in [1.0, 1.5]) {
    testWidgets('fits 360 dp wide at text scale $scale', (tester) async {
      MatchingFixture f = await seeded(tester);
      List<GeminiSuggestion> stored = await storeAnswer(tester, f);
      await pumpAndPush(tester, GeminiSuggestionsPage(externalAccountPk: f.accountPk),
          textScale: scale, size: const Size(360, 5200));
      for (GeminiSuggestion s in stored) {
        expect(find.byKey(ValueKey("gemini-card-" + s.fingerprint)), findsOneWidget);
        Rect card = tester.getRect(find.byKey(ValueKey("gemini-card-" + s.fingerprint)));
        expect(card.left, greaterThanOrEqualTo(0));
        expect(card.right, lessThanOrEqualTo(360));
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
    late.complete(http.Response(reply, 200));
    await settleLong(tester);
    expect(find.byKey(const ValueKey("gemini-cancel-asking")), findsNothing);
    expect(find.text("Ask Gemini"), findsOneWidget);
    expect(find.text("Bank rows"), findsOneWidget);
    await tester.tap(find.text("Cancel"));
    await settleLong(tester);
    expect(find.text("Ask Gemini"), findsNothing);
    expect(find.byType(GeminiSuggestionsPage), findsOneWidget);
    expect(await store.pending(f.accountPk), hasLength(5));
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
        return http.Response(status == 200 ? reply : "{}", status);
      }),
    );
    await pumpAndPush(tester, GeminiSuggestionsPage(externalAccountPk: f.accountPk),
        size: const Size(400, 3200));
    await tapKey(tester, "gemini-ask-again");
    await tester.tap(find.text("Agree and Send"));
    await settleLong(tester);
    expect(find.byKey(const ValueKey("gemini-error")), findsOneWidget);
    expect(find.text("Couldn't ask Gemini"), findsOneWidget);
    expect(find.text("Bank rows"), findsOneWidget);
    expect(await store.pending(f.accountPk), hasLength(5));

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
    expect(find.textContaining("Gemini found nothing it could pair"), findsOneWidget);
    expect(find.byKey(const ValueKey("gemini-ask-again")), findsOneWidget);
    expect(sent, isEmpty);
    await dismissSnackbars(tester);
  });

  for (double scale in [1.0, 1.5]) {
    testWidgets('the switch sends names and numbers as they are, at text scale $scale', (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      await dbWork(tester, () => f.notify([
            MatchingFixture.row(daysAgo(4), -60.00, "Tudor Sava",
                kindHint: "transfer", note: "invoice 90314477"),
          ]));
      // The dropped suggestion makes the page offer "Send to the Developers".
      reply = _geminiBody({
        "suggestions": [
          {"kind": "link", "rows": ["x1", "c9"], "reason": "Invented row."},
        ],
      });
      await pumpAndPush(tester, GeminiSuggestionsPage(externalAccountPk: f.accountPk),
          textScale: scale, size: const Size(360, 2400));
      await tapKey(tester, "gemini-ask-again");
      expect(find.text("Hide Names and Numbers"), findsOneWidget);
      GeminiRequest shown() => tester.widget<GeminiSendList>(find.byType(GeminiSendList)).request;
      expect(shown().data.join("\n"), contains("Person 1 · invoice "));
      expect(shown().data.join("\n"), isNot(contains("90314477")));

      // Off and on again: the request follows the switch, and shows the same replacements.
      String hidden = shown().data.join("\n");
      await tester.tap(find.text("Hide Names and Numbers"));
      await settleLong(tester, rounds: 3);
      expect(shown().data.join("\n"), contains("Tudor Sava · invoice 90314477"));
      await tester.tap(find.text("Hide Names and Numbers"));
      await settleLong(tester, rounds: 3);
      expect(shown().data.join("\n"), hidden);
      await tester.tap(find.text("Hide Names and Numbers"));
      await settleLong(tester, rounds: 3);
      expect(sent, isEmpty);
      expect(tester.takeException(), isNull);

      await tester.tap(find.text("Agree and Send"));
      await settleLong(tester, rounds: 30);
      expect(sent.single.body, contains("Tudor Sava · invoice 90314477"));
      expect(sent.single.body, contains("Hidden in the texts: nothing"));

      // What would go to the developers holds the names too, and the sheet says so.
      await tester.tap(find.byKey(const ValueKey("gemini-send-diagnostics")));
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
    // The row the user asked about comes first, so it is x1.
    expect(input.banks.first.key, gadget.externalTransactionPk);
    reply = _geminiBody({
      "suggestions": [
        {
          "kind": "link",
          "rows": ["x1", input.cashcaval.firstWhere((r) => r.text == "Headphones").token],
          "reason": "Same purchase.",
        },
        {"kind": "link", "rows": ["x1", "c77"], "reason": "Invented row."},
      ],
    });

    await pumpAndPush(tester, ReviewQueuePage(externalAccountPk: f.accountPk),
        size: const Size(400, 3200));
    await tester.tap(find.byKey(const ValueKey("review-segment-unmatched")));
    await settleLong(tester);
    await tapKey(tester, "review-unmatched-" + gadget.externalTransactionPk);
    await tapKey(tester, "review-action-ask-gemini");

    // The Ask Gemini sheet lists the parts of the request and sends nothing yet.
    expect(find.text("Ask Gemini"), findsOneWidget);
    expect(find.text("Difference to explain"), findsOneWidget);
    expect(find.text("Bank rows"), findsOneWidget);
    expect(find.text("Cashcaval transactions"), findsOneWidget);
    expect(sent, isEmpty);
    expect(await decisions(tester, f), isEmpty);

    // See prompt shows the same request, and no name or date is in it.
    await tester.tapOnText(find.textRange.ofSubstring("See prompt"));
    await settleLong(tester);
    expect(find.byType(PromptPreviewContent), findsOneWidget);
    List<String> previewed = [
      for (PromptSentText text in tester.widgetList<PromptSentText>(find.byType(PromptSentText)))
        text.text,
    ]..sort();
    GeminiRequest expected = buildReconcileRequest(input, model: currentGeminiModel());
    expect(previewed, ([expected.instructions, ...expected.data]..sort()));
    expect(sent, isEmpty);
    Navigator.of(tester.element(find.byType(PromptPreviewContent))).pop();
    await settleLong(tester);

    await tester.tap(find.text("Agree and Send"));
    await settleLong(tester, rounds: 30);
    expect(sent, hasLength(1));
    Map body = jsonDecode(sent.single.body);
    List texts = [
      for (Map content in body["contents"]) for (Map part in content["parts"]) part["text"],
    ];
    expect(texts, expected.data);
    expect(find.byType(GeminiSuggestionsPage), findsOneWidget);
    expect(find.textContaining("1 of Gemini's suggestions didn't check out"), findsOneWidget);
    expect(find.text("Link"), findsOneWidget);
    expect(await decisions(tester, f), isEmpty, reason: "nothing is written before a confirmation");
    expect(hasGeminiConsent(GeminiPurpose.reconcile), isTrue);

    // The dropped suggestion can be sent to the developers: the sheet opens, and nothing is
    // delivered until the user ticks the acknowledgement and presses a button.
    _Delivery delivery = _Delivery();
    diagnosticsDelivery = delivery;
    await tester.tap(find.byKey(const ValueKey("gemini-send-diagnostics")));
    await settleLong(tester);
    expect(find.text("Send to the Developers"), findsWidgets);
    expect(find.textContaining("A person will read it"), findsOneWidget);
    expect(find.text("request.txt"), findsOneWidget);
    expect(find.text("answer.json"), findsOneWidget);
    expect(delivery.calls, isEmpty);
    expect(await decisions(tester, f), isEmpty);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });
}

class _Delivery extends DiagnosticsDelivery {
  final List<String> calls = [];

  @override
  Future<DiagnosticsDeliveryResult> sendByMail({
    required String fileName,
    required Uint8List bytes,
    required String subject,
    required String body,
  }) async {
    calls.add("mail");
    return const DiagnosticsDeliveryResult(mailOpened: true, attached: true);
  }

  @override
  Future<DiagnosticsDeliveryResult> saveFile({
    required String fileName,
    required Uint8List bytes,
  }) async {
    calls.add("save");
    return DiagnosticsDeliveryResult(savedTo: fileName);
  }
}
