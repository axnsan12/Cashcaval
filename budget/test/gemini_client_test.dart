import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:budget/struct/ai/aiClient.dart';
import 'package:budget/struct/ai/geminiClient.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

// An invented key. Tests check that it never appears in a URL or an error message.
const String testKey = "fake-gemini-secret-6789";

AiRequest receiptRequest() => AiRequest(
      purpose: AiPurpose.receipt,
      instructions: "Read the receipt. Return one entry per printed line.",
      data: ["Categories: Groceries, Household"],
      attachments: [
        AiAttachment(
          name: "receipt-1.jpg",
          mimeType: "image/jpeg",
          bytes: Uint8List.fromList([1, 2, 3, 4]),
          width: 1600,
          height: 2900,
        ),
      ],
      responseSchema: {
        "type": "OBJECT",
        "properties": {
          "total": {"type": "NUMBER"},
        },
      },
      model: "gemini-flash-latest",
      temperature: 0.1,
    );

String answer(String text, {String finishReason = "STOP"}) => jsonEncode({
      "candidates": [
        {
          "content": {
            "role": "model",
            "parts": [
              {"text": text}
            ],
          },
          "finishReason": finishReason,
        }
      ],
    });

String errorBody(int code, String status, String message, {String? reason}) =>
    jsonEncode({
      "error": {
        "code": code,
        "message": message,
        "status": status,
        if (reason != null)
          "details": [
            {
              "@type": "type.googleapis.com/google.rpc.ErrorInfo",
              "reason": reason,
            }
          ],
      }
    });

class Recorder {
  final List<http.Request> requests = [];
}

GeminiClient clientAnswering(
  Recorder recorder,
  FutureOr<http.Response> Function(http.Request request) handler, {
  String? key = testKey,
  Duration timeout = const Duration(seconds: 120),
}) {
  return GeminiClient(
    httpClient: () => MockClient((request) async {
      recorder.requests.add(request);
      return handler(request);
    }),
    readKey: () async => key,
    timeout: timeout,
  );
}

Future<AiException> sendExpectingError(GeminiClient client) async {
  try {
    await client.send(receiptRequest());
  } on AiException catch (e) {
    return e;
  }
  fail("send did not throw");
}

// A connection that never answers. Closing it fails the request, as a real one does.
class _ClosingClient extends http.BaseClient {
  int sent = 0;
  bool closed = false;
  final Completer<http.StreamedResponse> _answer = Completer();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    sent++;
    return _answer.future;
  }

  @override
  void close() {
    closed = true;
    if (!_answer.isCompleted) {
      _answer.completeError(http.ClientException("Connection closed"));
    }
  }
}

void main() {
  group('send', () {
    test('posts the encoded body to the model, with the key in a header',
        () async {
      Recorder recorder = Recorder();
      GeminiClient client = clientAnswering(
          recorder, (_) => http.Response(answer('{"total": 84.2}'), 200));
      AiResponse response = await client.send(receiptRequest());

      expect(recorder.requests, hasLength(1));
      http.Request sent = recorder.requests.single;
      expect(sent.method, "POST");
      expect(
          sent.url.toString(),
          "https://generativelanguage.googleapis.com/v1beta/models/"
          "gemini-flash-latest:generateContent");
      expect(sent.url.toString(), isNot(contains(testKey)));
      expect(sent.headers["x-goog-api-key"], testKey);
      expect(jsonDecode(sent.body),
          jsonDecode(jsonEncode(GeminiClient.encodeBody(receiptRequest()))));
      expect(response.json, {"total": 84.2});
      expect(response.finishReason, "STOP");
    });

    test('the body holds the instructions, the text parts, then the files',
        () {
      Map<String, Object?> body = GeminiClient.encodeBody(receiptRequest());
      expect((body["systemInstruction"] as Map)["parts"], [
        {"text": "Read the receipt. Return one entry per printed line."}
      ]);
      List parts = ((body["contents"] as List).single as Map)["parts"];
      expect(parts, [
        {"text": "Categories: Groceries, Household"},
        {
          "inlineData": {
            "mimeType": "image/jpeg",
            "data": base64Encode([1, 2, 3, 4]),
          }
        },
      ]);
      expect(body["generationConfig"], {
        "temperature": 0.1,
        "responseMimeType": "application/json",
        "responseSchema": receiptRequest().responseSchema,
      });
    });

    test('a request without a schema asks for plain text', () {
      AiRequest request = AiRequest(
        purpose: AiPurpose.reconcileRows,
        instructions: "Pair the rows.",
        data: ["row 1"],
        model: "models/gemini-flash-latest",
      );
      expect(GeminiClient.encodeBody(request)["generationConfig"],
          {"temperature": 0.0});
      expect(GeminiClient.generateContentUri(request.model).path,
          "/v1beta/models/gemini-flash-latest:generateContent");
    });

    test('without a key, nothing is sent', () async {
      Recorder recorder = Recorder();
      GeminiClient client = clientAnswering(
          recorder, (_) => http.Response(answer("{}"), 200),
          key: null);
      AiException error = await sendExpectingError(client);
      expect(error.kind, AiErrorKind.noKey);
      expect(error.fixInSettings, isTrue);
      expect(recorder.requests, isEmpty);

      GeminiClient blank = clientAnswering(
          recorder, (_) => http.Response(answer("{}"), 200),
          key: "  ");
      expect((await sendExpectingError(blank)).kind, AiErrorKind.noKey);
      expect(recorder.requests, isEmpty);
    });

    test('a request with nothing to send is refused before any call',
        () async {
      Recorder recorder = Recorder();
      GeminiClient client = clientAnswering(
          recorder, (_) => http.Response(answer("{}"), 200));
      expect(
        () => client.send(AiRequest(
          purpose: AiPurpose.receipt,
          instructions: "x",
          model: "m",
        )),
        throwsArgumentError,
      );
      expect(recorder.requests, isEmpty);
    });
  });

  group('cancelling', () {
    test('ends a request on its way and closes the connection', () async {
      AiCancellation cancellation = AiCancellation();
      _ClosingClient connection = _ClosingClient();
      GeminiClient client = GeminiClient(
          httpClient: () => connection, readKey: () async => testKey);
      Future<AiResponse> answer =
          client.send(receiptRequest(), cancellation: cancellation);
      await pumpEventQueue();
      expect(connection.sent, 1);
      expect(connection.closed, isFalse);
      cancellation.cancel();
      await expectLater(answer, throwsA(isA<AiCancelledException>()));
      expect(connection.closed, isTrue);
    });

    test('before the request goes out, nothing is sent', () async {
      _ClosingClient connection = _ClosingClient();
      GeminiClient client = GeminiClient(
          httpClient: () => connection, readKey: () async => testKey);
      await expectLater(
        client.send(receiptRequest(),
            cancellation: AiCancellation()..cancel()),
        throwsA(isA<AiCancelledException>()),
      );
      expect(connection.sent, 0);
    });
  });

  group('conversations', () {
    AiRequest request({String model = "gemini-flash-lite-latest"}) => AiRequest(
          purpose: AiPurpose.reconcileRows,
          instructions: "Find what belongs together.",
          data: ["b1", "a1"],
          functions: [
            AiFunction(name: "report", description: "Hands in.", parameters: {"type": "OBJECT", "properties": {}}),
          ],
          model: model,
          temperature: 1,
        );
    Map<String, Object?> content(List<Object> parts) => {"role": "model", "parts": parts};
    String body(Object? content, {String finish = "STOP"}) => jsonEncode({
          "candidates": [
            {"content": ?content, "finishReason": finish}
          ],
        });
    Map<String, Object?> called = content([
      {"text": "Looking.", "thought": true},
      {
        "functionCall": {"id": "c1", "name": "report", "args": {"findings": []}},
        "thoughtSignature": "signed",
      },
    ]);

    test('the first request has the functions, and the model picks one', () {
      Map<String, Object?> sent = GeminiClient.encodeConversation(request(), const []);
      expect(sent["contents"], hasLength(1));
      expect(sent["tools"], [
        {
          "functionDeclarations": [
            {"name": "report", "description": "Hands in.", "parameters": {"type": "OBJECT", "properties": {}}},
          ],
        },
      ]);
      expect(sent["toolConfig"], {
        "functionCallingConfig": {"mode": "VALIDATED"},
      });
      expect(sent["generationConfig"], {
        "temperature": 1.0,
        "thinkingConfig": {"thinkingLevel": "medium"},
      });
      expect(
          (GeminiClient.encodeConversation(request(model: "gemini-2.5-flash"), const [])["generationConfig"] as Map)
              .containsKey("thinkingConfig"),
          isFalse);
    });

    test('a later request sends the turn back unchanged, with the result of its call', () async {
      Recorder recorder = Recorder();
      GeminiClient client = clientAnswering(recorder, (_) => http.Response(body(called), 200));
      AiTurn turn = await client.converse(request(), const []);
      expect(turn.calls.single.name, "report");
      expect(turn.calls.single.arguments, {"findings": []});
      expect(turn.text, isEmpty);

      await client.converse(request(), [(turn, [(turn.calls.single, {"ok": true})])], only: "report");
      Map sent = jsonDecode(recorder.requests.last.body) as Map;
      expect((sent["contents"] as List).sublist(1), [
        called,
        {
          "role": "user",
          "parts": [
            {
              "functionResponse": {"id": "c1", "name": "report", "response": {"ok": true}},
            },
          ],
        },
      ]);
      expect(sent["toolConfig"], {
        "functionCallingConfig": {
          "mode": "ANY",
          "allowedFunctionNames": ["report"],
        },
      });
    });

    test('a turn in words is answered with a request for a call', () {
      AiTurn turn = GeminiClient.parseTurn(body(content([{"text": "Let me think."}])));
      expect(turn.calls, isEmpty);
      expect(turn.text, "Let me think.");
      List contents = GeminiClient.encodeConversation(request(), [(turn, [])])["contents"] as List;
      expect(contents.last["parts"], [
        {"text": "Call a function to go on."},
      ]);
    });

    test('an empty turn is malformed, and a withheld one is blocked', () {
      Matcher fails(AiErrorKind kind) =>
          throwsA(isA<AiException>().having((e) => e.kind, "kind", kind));
      expect(() => GeminiClient.parseTurn(body(content([]))), fails(AiErrorKind.malformedAnswer));
      expect(() => GeminiClient.parseTurn(body(null, finish: "MALFORMED_FUNCTION_CALL")),
          fails(AiErrorKind.malformedAnswer));
      expect(() => GeminiClient.parseTurn(body(null, finish: "SAFETY")), fails(AiErrorKind.blocked));
    });
  });

  group('decisions', () {
    const AiRequest request = AiRequest(
      purpose: AiPurpose.reconcileRows,
      instructions: "Rows of a bank account.",
      model: "models/gemini-decision-2",
      questions: [
        AiQuestion(id: "q1", text: "Same payment?", yes: "The texts fit.", no: "They don't."),
        AiQuestion(id: "q2", text: "Same shop?", yes: "One shop.", no: "Two shops."),
      ],
    );

    String answers(Map<String, Object?> yes) => jsonEncode({
          "answers": {
            for (MapEntry<String, Object?> e in yes.entries)
              e.key: {"type": "noul", "noul": e.value, "confidence": 0.9},
          },
        });

    Future<Object> decide(String body, {int status = 200}) async {
      try {
        return await clientAnswering(Recorder(), (_) => http.Response(body, status)).decide(request);
      } on AiException catch (e) {
        return e;
      }
    }

    test('posts the questions to the decisions endpoint and reads how likely a yes is', () async {
      Recorder recorder = Recorder();
      AiDecisions decisions = await clientAnswering(
              recorder, (_) => http.Response(answers({"q1": 0.97, "q2": 0}), 200))
          .decide(request);
      http.Request sent = recorder.requests.single;
      expect(sent.url.toString(), "https://generativelanguage.googleapis.com/v1beta/decisions");
      expect(sent.headers["x-goog-api-key"], testKey);
      expect(jsonDecode(sent.body), {
        "model": "gemini-decision-2",
        "input": "Rows of a bank account.",
        "questions": {
          "q1": {
            "type": "noul",
            "instructions": "Same payment?",
            "criteria": {"true_description": "The texts fit.", "false_description": "They don't."},
          },
          "q2": {
            "type": "noul",
            "instructions": "Same shop?",
            "criteria": {"true_description": "One shop.", "false_description": "Two shops."},
          },
        },
      });
      expect(decisions.yes, {"q1": 0.97, "q2": 0.0});
    });

    test('an answer that leaves out a question, or is no probability, is malformed and kept', () async {
      for (String body in [
        answers({"q1": 0.9}),
        answers({"q1": 0.9, "q2": "yes"}),
        answers({"q1": 0.9, "q2": 1.2}),
        "[]",
        "<html>",
      ]) {
        Object error = await decide(body);
        expect((error as AiException).kind, AiErrorKind.malformedAnswer, reason: body);
        expect(error.answer, body);
        expect(error.toString(), isNot(contains(body)));
      }
    });

    test('a blocked request, in either form, is blocked', () async {
      for ((int, Map<String, Object?>) refusal in [
        (200, {"prompt_feedback": {"block_reason": "safety"}, "answers": {}}),
        (400, {"error": {"code": "prohibited_content", "message": "Blocked."}}),
      ]) {
        Object error = await decide(jsonEncode(refusal.$2), status: refusal.$1);
        expect((error as AiException).kind, AiErrorKind.blocked);
      }
    });

    test('a model that answers no questions is not found', () async {
      Object error = await decide(
          jsonEncode({"error": {"message": "Requested model not found.", "code": "not_found"}}),
          status: 404);
      expect((error as AiException).kind, AiErrorKind.modelNotFound);
    });

    test('without a question, nothing is sent', () async {
      Recorder recorder = Recorder();
      await expectLater(
        clientAnswering(recorder, (_) => http.Response("{}", 200)).decide(const AiRequest(
            purpose: AiPurpose.reconcileRows, instructions: "", model: "m", questions: [])),
        throwsArgumentError,
      );
      expect(recorder.requests, isEmpty);
    });
  });

  group('errors', () {
    Future<AiException> errorFor(int status, String body) async {
      return sendExpectingError(
          clientAnswering(Recorder(), (_) => http.Response(body, status)));
    }

    test('an invalid key', () async {
      AiException error = await errorFor(
          400,
          errorBody(400, "INVALID_ARGUMENT",
              "API key not valid. Please pass a valid API key.",
              reason: "API_KEY_INVALID"));
      expect(error.kind, AiErrorKind.keyRejected);
      expect(error.message(), "gemini-error-key-rejected");
      expect(error.fixInSettings, isTrue);
    });

    test('HTTP 401 and 403 reject the key', () async {
      expect((await errorFor(401, "")).kind, AiErrorKind.keyRejected);
      expect(
          (await errorFor(403,
                  errorBody(403, "PERMISSION_DENIED", "Permission denied")))
              .kind,
          AiErrorKind.keyRejected);
    });

    test('HTTP 402: prepaid billing with no credit', () async {
      AiException error = await errorFor(402, "{}");
      expect(error.kind, AiErrorKind.billing);
      expect(error.statusCode, 402);
      expect(error.message(), "gemini-error-billing");
      expect(error.fixInSettings, isTrue);
    });

    test('HTTP 429: too many requests', () async {
      AiException error = await errorFor(
          429,
          errorBody(429, "RESOURCE_EXHAUSTED",
              "You exceeded your current quota."));
      expect(error.kind, AiErrorKind.quota);
      expect(error.message(), "gemini-error-quota");
    });

    test('HTTP 429 of a limit per minute passes by itself', () async {
      AiException error = await errorFor(
          429,
          jsonEncode({
            "error": {
              "message": "Rate limit exceeded for model gemini-decision-2 (limit: 50000 input tokens per "
                  "minute on Free Tier). Please retry in 3s.",
              "code": "too_many_requests",
            }
          }));
      expect(error.kind, AiErrorKind.minuteLimit);
      expect(error.message(), "gemini-error-minute-limit");
      expect(error.fixInSettings, isFalse);
    });

    test('HTTP 429 of a text model names its limits, and one per day says when it ends', () {
      AiException refused(List<String> limits) => GeminiClient.errorFor(
            http.Response(
                jsonEncode({
                  "error": {
                    "code": 429,
                    "status": "RESOURCE_EXHAUSTED",
                    "message": "You exceeded your current quota. Please retry in 31.2s.",
                    "details": [
                      {
                        "@type": "type.googleapis.com/google.rpc.QuotaFailure",
                        "violations": [for (String id in limits) {"quotaId": id, "quotaValue": "20"}],
                      },
                      {"@type": "type.googleapis.com/google.rpc.RetryInfo", "retryDelay": "31s"},
                    ],
                  }
                }),
                429),
            now: DateTime.utc(2026, 12, 30, 21),
          );
      const String minute = "GenerateRequestsPerMinutePerProjectPerModel-FreeTier";
      const String day = "GenerateRequestsPerDayPerProjectPerModel-FreeTier";
      expect((refused([minute]).kind, refused([minute]).limitEnds), (AiErrorKind.minuteLimit, null));
      for (List<String> limits in [[day], [minute, day]]) {
        AiException error = refused(limits);
        // Midnight in California.
        expect((error.kind, error.limitEnds), (AiErrorKind.quota, DateTime.utc(2026, 12, 31, 8)));
      }
    });

    test('HTTP 404: an unknown model', () async {
      AiException error = await errorFor(
          404, errorBody(404, "NOT_FOUND", "models/x is not found."));
      expect(error.kind, AiErrorKind.modelNotFound);
    });

    test('HTTP 500 and 503: Gemini is unavailable', () async {
      expect((await errorFor(500, "")).kind, AiErrorKind.unavailable);
      expect(
          (await errorFor(
                  503, errorBody(503, "UNAVAILABLE", "The model is overloaded.")))
              .kind,
          AiErrorKind.unavailable);
    });

    test('another refusal keeps Gemini\'s message', () async {
      AiException error = await errorFor(
          400,
          errorBody(400, "FAILED_PRECONDITION",
              "User location is not supported for the API use."));
      expect(error.kind, AiErrorKind.rejected);
      expect(error.detail, "User location is not supported for the API use.");
      expect(error.fixInSettings, isFalse);
    });

    test('a failed connection is a network error', () async {
      GeminiClient socket = clientAnswering(Recorder(),
          (_) => throw SocketException("Failed host lookup"));
      expect((await sendExpectingError(socket)).kind, AiErrorKind.network);
      GeminiClient client = clientAnswering(
          Recorder(), (_) => throw http.ClientException("Connection reset"));
      expect((await sendExpectingError(client)).kind, AiErrorKind.network);
    });

    test('no answer in time is no network error', () async {
      GeminiClient client = clientAnswering(
          Recorder(), (_) => Completer<http.Response>().future,
          timeout: const Duration(milliseconds: 10));
      AiException e = await sendExpectingError(client);
      expect(e.kind, AiErrorKind.tooSlow);
      expect(e.canRetry, isFalse);
    });

    test('an answer that is not JSON, or has no text, is malformed', () async {
      Future<AiErrorKind> kindFor(String body) async =>
          (await errorFor(200, body)).kind;
      expect(await kindFor("<html>"), AiErrorKind.malformedAnswer);
      expect(await kindFor(jsonEncode({"candidates": []})),
          AiErrorKind.malformedAnswer);
      expect(await kindFor(answer("")), AiErrorKind.malformedAnswer);
      expect(await kindFor(answer("Total: 84.20")),
          AiErrorKind.malformedAnswer);
      AiException cutOff =
          await errorFor(200, answer('{"total": 8', finishReason: "MAX_TOKENS"));
      expect(cutOff.kind, AiErrorKind.malformedAnswer);
      expect(cutOff.detail, contains("cut off"));
    });

    test('a withheld answer is blocked', () async {
      expect(
          (await errorFor(
                  200,
                  jsonEncode({
                    "promptFeedback": {"blockReason": "SAFETY"}
                  })))
              .kind,
          AiErrorKind.blocked);
      expect((await errorFor(200, answer("", finishReason: "SAFETY"))).kind,
          AiErrorKind.blocked);
    });

    test('no error message holds the key', () async {
      for (int status in [400, 401, 402, 403, 404, 429, 500]) {
        AiException error = await errorFor(
            status,
            errorBody(status, "X", "Refused",
                reason: status == 400 ? "API_KEY_INVALID" : null));
        expect(error.message(model: "m"), isNot(contains(testKey)));
        expect(error.detail ?? "", isNot(contains(testKey)));
        expect(error.toString(), isNot(contains(testKey)));
      }
    });
  });

  group('answers', () {
    test('thought parts are left out and text parts are joined', () {
      AiResponse response = GeminiClient.parseAnswer(
          jsonEncode({
            "candidates": [
              {
                "content": {
                  "parts": [
                    {"text": "thinking…", "thought": true},
                    {"text": '{"a": '},
                    {"text": '1}'},
                  ]
                },
                "finishReason": "STOP",
              }
            ]
          }),
          expectJson: true);
      expect(response.text, '{"a": 1}');
      expect(response.json, {"a": 1});
    });
  });

  group('key checks and models', () {
    test('Test Key reads the model with the key and generates nothing',
        () async {
      Recorder recorder = Recorder();
      GeminiClient client = clientAnswering(
          recorder,
          (_) => http.Response(
              jsonEncode({
                "name": "models/gemini-flash-latest",
                "displayName": "Gemini Flash Latest",
              }),
              200));
      AiModelInfo info =
          await client.checkKey(model: "gemini-flash-latest");
      expect(info.id, "gemini-flash-latest");
      expect(info.displayName, "Gemini Flash Latest");
      http.Request sent = recorder.requests.single;
      expect(sent.method, "GET");
      expect(sent.url.path, "/v1beta/models/gemini-flash-latest");
      expect(sent.headers["x-goog-api-key"], testKey);
      expect(sent.body, isEmpty);
    });

    test('Test Key maps a rejected key', () async {
      GeminiClient client = clientAnswering(
          Recorder(),
          (_) => http.Response(
              errorBody(400, "INVALID_ARGUMENT", "API key not valid.",
                  reason: "API_KEY_INVALID"),
              400));
      expect(
        () => client.checkKey(model: "gemini-flash-latest"),
        throwsA(isA<AiException>().having(
            (e) => e.kind, "kind", AiErrorKind.keyRejected)),
      );
    });

    test('the model list keeps models that generate content', () async {
      GeminiClient client = clientAnswering(
          Recorder(),
          (_) => http.Response(
              jsonEncode({
                "models": [
                  {
                    "name": "models/gemini-flash-latest",
                    "displayName": "Flash",
                    "supportedGenerationMethods": [
                      "generateContent",
                      "countTokens"
                    ],
                  },
                  {
                    "name": "models/gemini-decision-2",
                    "displayName": "Decision 2",
                    "supportedGenerationMethods": ["createDecision"],
                  },
                  {
                    "name": "models/text-embedding",
                    "supportedGenerationMethods": ["embedContent"],
                  },
                ]
              }),
              200));
      List<AiModelInfo> models = await client.listModels();
      expect(models.map((m) => (m.id, m.kind)), [
        ("gemini-flash-latest", AiModelKind.text),
        ("gemini-decision-2", AiModelKind.decision),
      ]);
    });
  });
}
