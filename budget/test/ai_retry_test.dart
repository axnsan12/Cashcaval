import 'dart:convert';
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

const String gemini = "gemini-flash-lite-latest";
const String openRouter = "openrouter:maker/reader";

AiException asks(int seconds) =>
    AiException(AiErrorKind.busy, canRetry: true, retryAfter: Duration(seconds: seconds));

// Gives the middle of every range, so that the waits are the ones in aiRetryRules.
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
      {String model = openRouter, double random = 0.5, AiCancellation? cancellation, int? cancelAfter}) async {
    DateTime begin = tester.binding.clock.now();
    List<int> starts = [];
    Object? result;
    withAiRetries<String>(() async {
      starts.add(tester.binding.clock.now().difference(begin).inSeconds);
      if (starts.length <= errors.length) throw errors[starts.length - 1];
      return "answer";
    }, model: model, cancellation: cancellation, random: _Middle(random))
        .then<void>((value) => result = value, onError: (Object e) => result = e);
    if (cancelAfter != null) {
      await tester.pump(Duration(seconds: cancelAfter));
      cancellation!.cancel();
      await tester.pump();
      expect(result, isA<AiCancelledException>(), reason: "it ends at once");
    }
    // The binding fails the test when a timer is left after it.
    for (int i = 0; i < 30; i++) await tester.pump(const Duration(seconds: 10));
    return (result, starts);
  }

  void expectRun((Object?, List<int>) ran, Object? result, List<int> starts) {
    expect(ran.$1, result);
    expect(ran.$2, starts);
  }

  testWidgets('an answer needs no other try', (tester) async {
    var (Object? result, List<int> starts) = await run(tester, []);
    expect(result, "answer");
    expect(starts, [0]);
  });

  testWidgets('Gemini is asked again after 10, 30 and 90 seconds, because refusals count', (tester) async {
    expectRun(await run(tester, List.filled(3, busy), model: gemini), "answer", [0, 10, 40, 130]);
    expectRun(await run(tester, List.filled(9, busy), model: gemini), busy, [0, 10, 40, 130]);
    expect((await run(tester, List.filled(9, busy), model: gemini, random: 0)).$2, [0, 8, 32, 104]);
    expect((await run(tester, List.filled(9, busy), model: gemini, random: 0.999)).$2, [0, 11, 47, 155]);
  });

  testWidgets('OpenRouter is asked again after 4, 8, 16 and 30 seconds', (tester) async {
    var (Object? result, List<int> starts) = await run(tester, [busy, busy, busy, busy]);
    expect(result, "answer");
    expect(starts, [0, 4, 12, 28, 58]);
  });

  testWidgets('the sixth refusal of OpenRouter is the last', (tester) async {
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

  testWidgets('a longer wait that the provider asks for wins, up to two minutes', (tester) async {
    expect((await run(tester, [asks(20)])).$2, [0, 20]);
    expect((await run(tester, [asks(1)])).$2, [0, 4]);
    expect((await run(tester, [asks(20), asks(20), asks(120)], model: gemini)).$2, [0, 20, 50, 170]);
    AiException tooLong = asks(121);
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

  testWidgets('Cancel ends a wait of a minute and a half', (tester) async {
    AiCancellation cancellation = AiCancellation();
    var (_, List<int> starts) = await run(tester, List.filled(3, busy),
        model: gemini, cancellation: cancellation, cancelAfter: 70);
    expect(starts, [0, 10, 40]);
    expect(cancellation.waiting.value, isNull);
  });

  testWidgets('the requests of one tap to Gemini go on with the wait that they had reached', (tester) async {
    AiCancellation tap = AiCancellation();
    List<(int, int)> shown = [];
    tap.waiting.addListener(() {
      if (tap.waiting.value case AiWait wait) shown.add((wait.nextTry, wait.tries));
    });
    Future<(Object?, List<int>)> next(int refusals, {String model = gemini, AiCancellation? cancellation}) =>
        run(tester, List.filled(refusals, busy), model: model, cancellation: cancellation ?? tap);

    expect((await next(1)).$2, [0, 10]);
    expect((await next(1)).$2, [0, 30]);
    expect((await next(1, model: "gemini-decision-2")).$2, [0, 10], reason: "each model is busy on its own");
    expect((await next(1, cancellation: AiCancellation(earlier: tap))).$2, [0, 90]);
    expect(shown, [(2, 4), (2, 3), (2, 4)]);
    // The longest wait stays, with one more try.
    expectRun(await next(1), "answer", [0, 90]);
    expectRun(await next(2), busy, [0, 90]);
    expect(shown.last, (2, 2));
  });

  testWidgets('an answer at once brings the shortest wait back, and so does another tap', (tester) async {
    AiCancellation tap = AiCancellation();
    await run(tester, List.filled(3, busy), model: gemini, cancellation: tap);
    expect((await run(tester, [], model: gemini, cancellation: tap)).$2, [0]);
    expect((await run(tester, List.filled(2, busy), model: gemini, cancellation: tap)).$2, [0, 10, 40]);
    expect((await run(tester, [busy], model: gemini, cancellation: AiCancellation())).$2, [0, 10]);
  });

  testWidgets('refusals of OpenRouter cost nothing, so every request has all its tries', (tester) async {
    AiCancellation tap = AiCancellation();
    for (int i = 0; i < 2; i++) {
      expect((await run(tester, List.filled(4, busy), cancellation: tap)).$2, [0, 4, 12, 28, 58]);
    }
  });

  testWidgets('a request with little time ends before a wait that would take too much of it', (tester) async {
    AiCancellation short() => AiCancellation(mostWaiting: const Duration(seconds: 15));
    expectRun(await run(tester, List.filled(9, busy), model: gemini, cancellation: short()), busy, [0, 10]);
    expectRun(await run(tester, List.filled(9, busy), cancellation: short()), busy, [0, 4, 12]);
    expectRun(await run(tester, [asks(16)], model: gemini, cancellation: short()), isA<AiException>(), [0]);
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
      for (int i = 0; i < 20; i++) await tester.pump(const Duration(seconds: 10));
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

    testWidgets('sends a request to an overloaded Gemini four times at most', (tester) async {
      answers = List.generate(9, (_) => http.Response("{}", 503));
      expect(await send(tester, request), isA<AiException>().having((e) => e.kind, "kind", AiErrorKind.unavailable));
      expect(sent, hasLength(4));
    });

    testWidgets('the turns of a conversation with Gemini share their waits', (tester) async {
      http.Response turn = http.Response(
          jsonEncode({
            "candidates": [
              {
                "content": {
                  "parts": [
                    {
                      "functionCall": {"name": "report", "args": {}}
                    }
                  ]
                },
                "finishReason": "STOP"
              }
            ]
          }),
          200);
      http.Response overloaded() => http.Response("{}", 503);
      answers = [overloaded(), overloaded(), overloaded(), turn, overloaded(), overloaded(), turn];
      AiCancellation tap = AiCancellation();
      List<Object> results = [];
      for (int i = 0; i < 2; i++) {
        converseAi(request, const [], cancellation: tap)
            .then<void>((turn) => results.add(turn.calls.single.name), onError: (Object e) => results.add(e));
        for (int i = 0; i < 20; i++) await tester.pump(const Duration(seconds: 10));
      }
      expect(results, ["report", isA<AiException>()]);
      expect(sent, hasLength(6));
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
