import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:budget/struct/gemini/geminiClient.dart';
import 'package:budget/struct/gemini/geminiRequest.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

// An invented key. Tests check that it never appears in a URL or an error message.
const String testKey = "fake-gemini-secret-6789";

GeminiRequest receiptRequest() => GeminiRequest(
      purpose: GeminiPurpose.receipt,
      instructions: "Read the receipt. Return one entry per printed line.",
      data: ["Categories: Groceries, Household"],
      attachments: [
        GeminiAttachment(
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

Future<GeminiException> sendExpectingError(GeminiClient client) async {
  try {
    await client.send(receiptRequest());
  } on GeminiException catch (e) {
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
      GeminiResponse response = await client.send(receiptRequest());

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
      GeminiRequest request = GeminiRequest(
        purpose: GeminiPurpose.reconcile,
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
      GeminiException error = await sendExpectingError(client);
      expect(error.kind, GeminiErrorKind.noKey);
      expect(error.fixInSettings, isTrue);
      expect(recorder.requests, isEmpty);

      GeminiClient blank = clientAnswering(
          recorder, (_) => http.Response(answer("{}"), 200),
          key: "  ");
      expect((await sendExpectingError(blank)).kind, GeminiErrorKind.noKey);
      expect(recorder.requests, isEmpty);
    });

    test('a request with nothing to send is refused before any call',
        () async {
      Recorder recorder = Recorder();
      GeminiClient client = clientAnswering(
          recorder, (_) => http.Response(answer("{}"), 200));
      expect(
        () => client.send(GeminiRequest(
          purpose: GeminiPurpose.receipt,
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
      GeminiCancellation cancellation = GeminiCancellation();
      _ClosingClient connection = _ClosingClient();
      GeminiClient client = GeminiClient(
          httpClient: () => connection, readKey: () async => testKey);
      Future<GeminiResponse> answer =
          client.send(receiptRequest(), cancellation: cancellation);
      await pumpEventQueue();
      expect(connection.sent, 1);
      expect(connection.closed, isFalse);
      cancellation.cancel();
      await expectLater(answer, throwsA(isA<GeminiCancelledException>()));
      expect(connection.closed, isTrue);
    });

    test('before the request goes out, nothing is sent', () async {
      _ClosingClient connection = _ClosingClient();
      GeminiClient client = GeminiClient(
          httpClient: () => connection, readKey: () async => testKey);
      await expectLater(
        client.send(receiptRequest(),
            cancellation: GeminiCancellation()..cancel()),
        throwsA(isA<GeminiCancelledException>()),
      );
      expect(connection.sent, 0);
    });
  });

  group('errors', () {
    Future<GeminiException> errorFor(int status, String body) async {
      return sendExpectingError(
          clientAnswering(Recorder(), (_) => http.Response(body, status)));
    }

    test('an invalid key', () async {
      GeminiException error = await errorFor(
          400,
          errorBody(400, "INVALID_ARGUMENT",
              "API key not valid. Please pass a valid API key.",
              reason: "API_KEY_INVALID"));
      expect(error.kind, GeminiErrorKind.keyRejected);
      expect(error.message(), "gemini-error-key-rejected");
      expect(error.fixInSettings, isTrue);
    });

    test('HTTP 401 and 403 reject the key', () async {
      expect((await errorFor(401, "")).kind, GeminiErrorKind.keyRejected);
      expect(
          (await errorFor(403,
                  errorBody(403, "PERMISSION_DENIED", "Permission denied")))
              .kind,
          GeminiErrorKind.keyRejected);
    });

    test('HTTP 402: prepaid billing with no credit', () async {
      GeminiException error = await errorFor(402, "{}");
      expect(error.kind, GeminiErrorKind.billing);
      expect(error.statusCode, 402);
      expect(error.message(), "gemini-error-billing");
      expect(error.fixInSettings, isTrue);
    });

    test('HTTP 429: too many requests', () async {
      GeminiException error = await errorFor(
          429,
          errorBody(429, "RESOURCE_EXHAUSTED",
              "You exceeded your current quota."));
      expect(error.kind, GeminiErrorKind.quota);
      expect(error.message(), "gemini-error-quota");
    });

    test('HTTP 404: an unknown model', () async {
      GeminiException error = await errorFor(
          404, errorBody(404, "NOT_FOUND", "models/x is not found."));
      expect(error.kind, GeminiErrorKind.modelNotFound);
    });

    test('HTTP 500 and 503: Gemini is unavailable', () async {
      expect((await errorFor(500, "")).kind, GeminiErrorKind.unavailable);
      expect(
          (await errorFor(
                  503, errorBody(503, "UNAVAILABLE", "The model is overloaded.")))
              .kind,
          GeminiErrorKind.unavailable);
    });

    test('another refusal keeps Gemini\'s message', () async {
      GeminiException error = await errorFor(
          400,
          errorBody(400, "FAILED_PRECONDITION",
              "User location is not supported for the API use."));
      expect(error.kind, GeminiErrorKind.rejected);
      expect(error.detail, "User location is not supported for the API use.");
      expect(error.fixInSettings, isFalse);
    });

    test('a failed connection is a network error', () async {
      GeminiClient socket = clientAnswering(Recorder(),
          (_) => throw SocketException("Failed host lookup"));
      expect((await sendExpectingError(socket)).kind, GeminiErrorKind.network);
      GeminiClient client = clientAnswering(
          Recorder(), (_) => throw http.ClientException("Connection reset"));
      expect((await sendExpectingError(client)).kind, GeminiErrorKind.network);
    });

    test('no answer in time is a network error', () async {
      GeminiClient client = clientAnswering(Recorder(), (_) async {
        await Future.delayed(const Duration(seconds: 1));
        return http.Response(answer("{}"), 200);
      }, timeout: const Duration(milliseconds: 10));
      expect((await sendExpectingError(client)).kind, GeminiErrorKind.network);
    });

    test('an answer that is not JSON, or has no text, is malformed', () async {
      Future<GeminiErrorKind> kindFor(String body) async =>
          (await errorFor(200, body)).kind;
      expect(await kindFor("<html>"), GeminiErrorKind.malformedAnswer);
      expect(await kindFor(jsonEncode({"candidates": []})),
          GeminiErrorKind.malformedAnswer);
      expect(await kindFor(answer("")), GeminiErrorKind.malformedAnswer);
      expect(await kindFor(answer("Total: 84.20")),
          GeminiErrorKind.malformedAnswer);
      GeminiException cutOff =
          await errorFor(200, answer('{"total": 8', finishReason: "MAX_TOKENS"));
      expect(cutOff.kind, GeminiErrorKind.malformedAnswer);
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
          GeminiErrorKind.blocked);
      expect((await errorFor(200, answer("", finishReason: "SAFETY"))).kind,
          GeminiErrorKind.blocked);
    });

    test('no error message holds the key', () async {
      for (int status in [400, 401, 402, 403, 404, 429, 500]) {
        GeminiException error = await errorFor(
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
      GeminiResponse response = GeminiClient.parseAnswer(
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
      GeminiModelInfo info =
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
        throwsA(isA<GeminiException>().having(
            (e) => e.kind, "kind", GeminiErrorKind.keyRejected)),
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
                    "name": "models/text-embedding",
                    "supportedGenerationMethods": ["embedContent"],
                  },
                ]
              }),
              200));
      List<GeminiModelInfo> models = await client.listModels();
      expect(models.map((m) => m.id), ["gemini-flash-latest"]);
    });
  });
}
