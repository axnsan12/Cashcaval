import 'dart:math';

import 'package:budget/struct/ai/aiClient.dart';
import 'package:budget/struct/ai/aiProvider.dart';
import 'package:budget/struct/ai/aiProviders.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/ai/aiRetry.dart';
import 'package:budget/struct/ai/geminiClient.dart';
import 'package:budget/struct/ai/openRouterClient.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const AiException busy =
    AiException(AiErrorKind.busy, provider: AiProvider.openRouter, statusCode: 429, canRetry: true);
const AiException refusedKey =
    AiException(AiErrorKind.keyRejected, provider: AiProvider.openRouter, statusCode: 401);

// Gives the middle of every range, so that the waits are the ones in aiRetryWaits.
class _Middle implements Random {
  const _Middle(this.value);
  final double value;
  @override
  double nextDouble() => value;
  @override
  bool nextBool() => false;
  @override
  int nextInt(int max) => 0;
}

void main() {
  // Runs a request that fails with `errors` in turn and then answers. Returns its result, or its error,
  // and the second each try started in.
  Future<(Object? result, List<int> starts)> run(WidgetTester tester, List<AiException> errors,
      {double random = 0.5, AiCancellation? cancellation, int? cancelAfter}) async {
    DateTime begin = tester.binding.clock.now();
    List<int> starts = [];
    Object? result;
    withAiRetries<String>(() async {
      starts.add(tester.binding.clock.now().difference(begin).inSeconds);
      if (starts.length <= errors.length) throw errors[starts.length - 1];
      return "answer";
    }, cancellation: cancellation, random: _Middle(random))
        .then<void>((value) => result = value, onError: (Object e) => result = e);
    if (cancelAfter != null) {
      await tester.pump(Duration(seconds: cancelAfter));
      cancellation!.cancel();
    }
    // The binding fails the test when a timer is left after it.
    for (int i = 0; i < 12; i++) await tester.pump(const Duration(seconds: 10));
    return (result, starts);
  }

  testWidgets('an answer needs no other try', (tester) async {
    var (Object? result, List<int> starts) = await run(tester, []);
    expect(result, "answer");
    expect(starts, [0]);
  });

  testWidgets('a busy provider is asked again after 4, 8, 16 and 30 seconds', (tester) async {
    var (Object? result, List<int> starts) = await run(tester, [busy, busy, busy, busy]);
    expect(result, "answer");
    expect(starts, [0, 4, 12, 28, 58]);
  });

  testWidgets('the sixth refusal is the last', (tester) async {
    var (Object? result, List<int> starts) = await run(tester, List.filled(9, busy));
    expect(result, busy);
    expect(starts, [0, 4, 12, 28, 58, 88]);
  });

  testWidgets('an error that another try cannot change ends it', (tester) async {
    var (Object? result, List<int> starts) = await run(tester, [busy, refusedKey, busy]);
    expect(result, refusedKey);
    expect(starts, [0, 4]);
  });

  testWidgets('the waits are spread by up to a fifth', (tester) async {
    expect((await run(tester, [busy, busy], random: 0)).$2, [0, 3, 9]);
    expect((await run(tester, [busy, busy], random: 0.999)).$2, [0, 4, 14]);
  });

  testWidgets('a longer wait that the provider asks for wins, up to a minute', (tester) async {
    AiException asks(int seconds) => AiException(AiErrorKind.busy,
        provider: AiProvider.openRouter, canRetry: true, retryAfter: Duration(seconds: seconds));
    expect((await run(tester, [asks(20)])).$2, [0, 20]);
    expect((await run(tester, [asks(1)])).$2, [0, 4]);
    AiException tooLong = asks(61);
    var (Object? result, List<int> starts) = await run(tester, [tooLong]);
    expect(result, tooLong);
    expect(starts, [0]);
  });

  testWidgets('Cancel during a wait sends nothing more', (tester) async {
    AiCancellation cancellation = AiCancellation();
    var (Object? result, List<int> starts) =
        await run(tester, [busy, busy, busy], cancellation: cancellation, cancelAfter: 6);
    expect(result, isA<AiCancelledException>());
    expect(starts, [0, 4]);
    expect(cancellation.waiting.value, isNull);
  });

  testWidgets('says what it waits for, and only while it waits', (tester) async {
    AiCancellation cancellation = AiCancellation();
    List<(int, int)?> shown = [];
    cancellation.waiting.addListener(() {
      AiWait? wait = cancellation.waiting.value;
      shown.add(wait == null ? null : (wait.nextTry, wait.tries));
    });
    await run(tester, [busy, busy], cancellation: cancellation);
    expect(shown, [(2, 6), null, (3, 6), null]);
  });

  group('sendAi', () {
    const AiRequest request = AiRequest(
      purpose: AiPurpose.receipt,
      instructions: "Read the receipt.",
      data: ["Today is Monday"],
      model: "gemini-flash-lite-latest",
    );
    late List<http.Request> sent;
    late List<http.Response> answers;

    setUp(() {
      sent = [];
      GeminiClient gemini = geminiClient;
      OpenRouterClient openRouter = openRouterClient;
      http.Client fake() => MockClient((request) async {
            sent.add(request);
            return answers.removeAt(0);
          });
      geminiClient = GeminiClient(httpClient: fake, readKey: () async => "invented-gemini");
      openRouterClient = OpenRouterClient(httpClient: fake, readKey: () async => "invented-openrouter");
      addTearDown(() {
        geminiClient = gemini;
        openRouterClient = openRouter;
      });
    });

    Future<Object?> send(WidgetTester tester, AiRequest request) async {
      Object? result;
      sendAi(request).then<void>((value) => result = value.text, onError: (Object e) => result = e);
      for (int i = 0; i < 12; i++) await tester.pump(const Duration(seconds: 10));
      return result;
    }

    testWidgets('sends the same request again when Gemini is overloaded', (tester) async {
      answers = [
        http.Response("{}", 503),
        http.Response(
            '{"candidates": [{"content": {"parts": [{"text": "read"}]}, "finishReason": "STOP"}]}', 200),
      ];
      expect(await send(tester, request), "read");
      expect(sent, hasLength(2));
      expect(sent.first.body, sent.last.body);
      expect(sent.first.url.host, "generativelanguage.googleapis.com");
    });

    testWidgets('sends nothing again after another error of Gemini', (tester) async {
      for (int status in [400, 401, 429, 500]) {
        answers = [http.Response("{}", status)];
        expect(await send(tester, request), isA<AiException>());
      }
      expect(sent, hasLength(4));
    });

    testWidgets('sends a model of OpenRouter to OpenRouter, with its own key', (tester) async {
      answers = [
        http.Response(
            '{"error": {"code": 429, "message": "busy", "metadata": {"provider_name": "Maker"}}}', 429),
        http.Response('{"choices": [{"finish_reason": "stop", "message": {"content": "read"}}]}', 200),
      ];
      expect(await send(tester, request.copyWith(model: "openrouter:maker/reader")), "read");
      expect(sent.map((r) => r.url.host).toSet(), {"openrouter.ai"});
      expect(sent.map((r) => r.headers["Authorization"]).toSet(), {"Bearer invented-openrouter"});
    });
  });
}
