import 'package:budget/pages/aiErrorsPage.dart';
import 'package:budget/pages/aiSettingsPage.dart';
import 'package:budget/struct/ai/aiClient.dart';
import 'package:budget/struct/ai/aiErrorLog.dart';
import 'package:budget/struct/ai/aiProvider.dart';
import 'package:budget/struct/ai/aiProviders.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/ai/geminiClient.dart';
import 'package:budget/struct/external/aiSuggestionStore.dart' show MemorySuggestionStorage;
import 'package:budget/struct/secureSecrets.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'fakes/memory_secret_store.dart';
import 'helpers/review_harness.dart';
import 'helpers/statement_harness.dart' show setUpStatementTests;
import 'helpers/widget_harness.dart';

// The failed requests of the AI features, and where the AI settings show them (docs/features/ai-providers.md §5.5). Data
// is invented, and fakes stand in for the providers.

const AiRequest receipt = AiRequest(
  purpose: AiPurpose.receipt,
  instructions: "Read the receipt.",
  data: ["Private data"],
  model: "gemini-flash-lite-latest",
);

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(setUpStatementTests);

  late DateTime now;
  late MemorySuggestionStorage storage;
  setUp(() async {
    await loadTestSettings();
    secretStore = MemorySecretStore();
    now = DateTime.now();
    storage = MemorySuggestionStorage();
    aiErrorLog = AiErrorLog(storage: storage, now: () => now);
  });

  group('the log', () {
    test('keeps the newest errors of 30 days, also after a restart', () async {
      await aiErrorLog.add(receipt, const AiException(AiErrorKind.blocked));
      now = now.add(const Duration(days: 31));
      for (int i = 0; i < maxAiErrors + 5; i++) {
        await aiErrorLog.add(receipt, AiException(AiErrorKind.rejected, statusCode: 400, detail: "error $i"), tries: 2);
      }
      List<LoggedAiError> read = await AiErrorLog(storage: storage, now: () => now).all();
      expect(read, hasLength(maxAiErrors));
      expect((read.first.detail, read.last.detail), ("error 104", "error 5"));
      expect((read.first.purpose, read.first.model, read.first.kind, read.first.statusCode, read.first.tries),
          (AiPurpose.receipt, receipt.model, AiErrorKind.rejected, 400, 2));
      await aiErrorLog.clear();
      expect(await AiErrorLog(storage: storage, now: () => now).all(), isEmpty);
    });

    test('writes every error of requests that fail at the same moment', () async {
      await Future.wait([for (int i = 0; i < 5; i++) aiErrorLog.add(receipt, AiException(AiErrorKind.values[i + 1]))]);
      await pumpEventQueue();
      expect(await AiErrorLog(storage: storage, now: () => now).all(), hasLength(5));
    });

    test('reads what it can of a damaged file', () async {
      storage.json = "nonsense";
      expect(await aiErrorLog.all(), isEmpty);
      storage.json = '[{"at": 1}, {"at": ${now.millisecondsSinceEpoch}, "purpose": "receipt", "model": "m", '
          '"kind": "busy", "tries": 1}, {"at": 1, "purpose": "later", "model": "m", "kind": "busy", "tries": 1}]';
      expect((await AiErrorLog(storage: storage, now: () => now).all()).single.kind, AiErrorKind.busy);
    });

    test('holds nothing of the request, and cuts a long message', () async {
      await aiErrorLog.add(receipt, AiException(AiErrorKind.rejected, detail: "x" * 1000));
      expect((await aiErrorLog.all()).single.detail, hasLength(301));
      expect(storage.json, isNot(contains("Private data")));
    });
  });

  group('a request', () {
    late List<http.Response> answers;
    setUp(() {
      GeminiClient real = geminiClient;
      addTearDown(() => geminiClient = real);
      geminiClient = GeminiClient(
          httpClient: () => MockClient((_) async => answers.removeAt(0)), readKey: () async => "invented");
    });

    // Sends the receipt and lets every wait pass.
    Future<void> send(WidgetTester tester, {AiCancellation? cancellation}) async {
      sendAi(receipt, cancellation: cancellation).then<void>((_) {}, onError: (Object _) {});
      for (int i = 0; i < 20; i++) await tester.pump(const Duration(seconds: 10));
    }

    testWidgets('that stays refused is one error, with its tries', (tester) async {
      answers = List.generate(
          4, (_) => http.Response('{"error": {"code": 503, "message": "The model is overloaded."}}', 503));
      await send(tester);
      LoggedAiError logged = (await aiErrorLog.all()).single;
      expect((logged.kind, logged.statusCode, logged.tries, logged.detail),
          (AiErrorKind.unavailable, 503, 4, "The model is overloaded."));
    });

    testWidgets('that is answered in the end is no error, and neither is one that the user cancels', (tester) async {
      answers = [
        http.Response("{}", 503),
        http.Response('{"candidates": [{"content": {"parts": [{"text": "read"}]}, "finishReason": "STOP"}]}', 200),
        http.Response("{}", 503),
      ];
      await send(tester);
      AiCancellation cancellation = AiCancellation();
      sendAi(receipt, cancellation: cancellation).then<void>((_) {}, onError: (Object _) {});
      await tester.pump(const Duration(seconds: 5));
      cancellation.cancel();
      await tester.pump();
      expect(await aiErrorLog.all(), isEmpty);
    });

    testWidgets('that the app gives up on is too slow', (tester) async {
      answers = [http.Response("{}", 503)];
      AiCancellation cancellation = AiCancellation();
      sendAi(receipt, cancellation: cancellation).then<void>((_) {}, onError: (Object _) {});
      await tester.pump(const Duration(seconds: 5));
      cancellation.cancel(tooSlow: true);
      await tester.pump();
      expect((await aiErrorLog.all()).single.kind, AiErrorKind.tooSlow);
    });

    test('without a key was never sent', () async {
      geminiClient = GeminiClient(readKey: () async => "");
      await expectLater(sendAi(receipt), throwsA(isA<AiException>()));
      expect(await aiErrorLog.all(), isEmpty);
    });
  });

  for (double scale in [1.0, 1.5]) {
    testWidgets('the AI settings name the last error and open the list, at text scale $scale', (tester) async {
      await tester.runAsync(loadAppFonts);
      await pumpAndPush(tester, const AiSettingsPage(), textScale: scale, size: const Size(360, 2600));
      Finder row = find.byKey(const ValueKey("ai-errors-row"));
      expect(find.descendant(of: row, matching: find.text("None")), findsOneWidget);

      await dbWork(tester, () async {
        now = now.subtract(const Duration(days: 1));
        await aiErrorLog.add(receipt.copyWith(model: "openrouter:maker/reader"),
            const AiException(AiErrorKind.tooSlow, provider: AiProvider.openRouter));
        now = now.add(const Duration(days: 1));
        await aiErrorLog.add(
            receipt,
            const AiException(AiErrorKind.unavailable,
                statusCode: 503, detail: "The model is overloaded. Try later."),
            tries: 4);
      });
      await settleLong(tester);
      expect(find.textContaining("Gemini · Busy · "), findsOneWidget);

      await tester.tap(row);
      await settleLong(tester);
      expect(find.byType(AiErrorsPage), findsOneWidget);
      expect(find.text("Busy"), findsOneWidget);
      expect(find.text("Receipts · HTTP\u00A0503 · 4 tries"), findsOneWidget);
      expect(find.text("The model is overloaded. Try later."), findsOneWidget);
      expect(find.text("Too slow"), findsOneWidget);
      expect(find.text("OpenRouter · maker/reader"), findsOneWidget);
      expect(tester.getTopLeft(find.text("Busy")).dy, lessThan(tester.getTopLeft(find.text("Too slow")).dy));
      expect(tester.takeException(), isNull);

      await dbWork(tester, aiErrorLog.clear);
      await settleLong(tester);
      expect(find.text("No errors in the last 30 days"), findsOneWidget);
    });
  }

  test('every kind of error has a name', () {
    for (AiErrorKind kind in AiErrorKind.values) {
      if (kind == AiErrorKind.noKey) continue;
      String name = aiErrorName(LoggedAiError(at: now, purpose: AiPurpose.receipt, model: "m", kind: kind));
      expect(name, isNot(startsWith("ai-error-name")), reason: kind.name);
    }
  });
}
