import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:budget/struct/ai/aiClient.dart';
import 'package:budget/struct/ai/aiProvider.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/ai/jsonSchema.dart';
import 'package:budget/struct/ai/openRouterClient.dart';
import 'package:budget/struct/external/scan/scanTemplateSession.dart';
import 'package:budget/struct/external/statementTemplateSession.dart';
import 'package:budget/struct/receiptScan.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'helpers/settle_io.dart';

// An invented key. Tests check that it never appears in a URL or an error message.
const String testKey = "sk-or-invented-4321";

AiRequest scanRequest({String model = "openrouter:maker/reader:free", bool pdf = false}) => AiRequest(
      purpose: AiPurpose.receipt,
      instructions: "Read the receipt.",
      data: ["Today is Monday", "2 categories"],
      attachments: [
        AiAttachment(
          name: pdf ? "receipt.pdf" : "receipt-1.jpg",
          mimeType: pdf ? "application/pdf" : "image/jpeg",
          bytes: Uint8List.fromList([1, 2, 3, 4]),
        ),
      ],
      responseSchema: {
        "type": "OBJECT",
        "properties": {
          "total": {"type": "NUMBER", "nullable": true},
        },
        "required": ["total"],
      },
      model: model,
      temperature: 0.5,
    );

const AiQuestion question =
    AiQuestion(id: "q1", text: "Can both be the same payment?", yes: "The title fits", no: "It doesn't");

AiRequest decisionRequest() => const AiRequest(
      purpose: AiPurpose.reconcileRows,
      instructions: "The amounts are equal.",
      questions: [question],
      model: "openrouter:maker/decider:free",
    );

String answer(Object? content, {String finish = "stop", Object? refusal}) => jsonEncode({
      "choices": [
        {
          "finish_reason": finish,
          "message": {"role": "assistant", "content": content, "refusal": refusal},
        },
      ],
    });

String error(int code, String message, {Map<String, Object?>? metadata}) => jsonEncode({
      "error": {"code": code, "message": message, if (metadata != null) "metadata": metadata},
    });

String keyInfo({int used = 3, int limit = 50}) => jsonEncode({
      "data": {
        "usage_monthly": 0.04,
        "limit": 5,
        "free_model_daily_requests": {"used": used, "limit": limit, "remaining": limit - used},
      },
    });

void main() {
  late List<http.Request> sent;

  OpenRouterClient client(
    FutureOr<http.Response> Function(http.Request request) respond, {
    String? key = testKey,
    bool allowTraining = false,
    bool temperature = false,
  }) =>
      OpenRouterClient(
        httpClient: () => MockClient((request) async {
          sent.add(request);
          return respond(request);
        }),
        readKey: () async => key,
        allowTraining: () => allowTraining,
        takesTemperature: (id) => temperature,
      );

  Future<AiException> failure(Future<Object?> request) async {
    try {
      await request;
    } on AiException catch (e) {
      expect(e.provider, AiProvider.openRouter);
      expect("$e ${e.detail}", isNot(contains(testKey)));
      return e;
    }
    fail("The request did not fail");
  }

  setUp(() => sent = []);

  group('the body of a request', () {
    test('a text request has the instructions, every part in order, and the strict schema', () async {
      await client((_) => http.Response(answer('{"total": 5}'), 200)).send(scanRequest());
      http.Request request = sent.single;
      expect(request.url.toString(), "https://openrouter.ai/api/v1/chat/completions");
      expect(request.headers["Authorization"], "Bearer $testKey");
      expect(jsonDecode(request.body), {
        "model": "maker/reader:free",
        "messages": [
          {"role": "system", "content": "Read the receipt."},
          {
            "role": "user",
            "content": [
              {"type": "text", "text": "Today is Monday"},
              {"type": "text", "text": "2 categories"},
              {
                "type": "image_url",
                "image_url": {"url": "data:image/jpeg;base64,AQIDBA=="},
              },
            ],
          },
        ],
        "response_format": {
          "type": "json_schema",
          "json_schema": {
            "name": "receipt",
            "strict": true,
            "schema": {
              "type": "object",
              "properties": {
                "total": {
                  "type": ["number", "null"],
                },
              },
              "required": ["total"],
              "additionalProperties": false,
            },
          },
        },
        "provider": {"require_parameters": true, "data_collection": "deny"},
      });
    });

    test('training is denied unless the user allows it', () {
      Map<String, Object?> provider(OpenRouterClient client, AiRequest request) =>
          (client.encodeBody(request)["provider"] as Map?)?.cast<String, Object?>() ?? {};
      OpenRouterClient denied = client((_) => http.Response("", 200));
      OpenRouterClient allowed = client((_) => http.Response("", 200), allowTraining: true);
      expect(provider(denied, scanRequest())["data_collection"], "deny");
      expect(provider(denied, decisionRequest())["data_collection"], "deny");
      expect(provider(allowed, scanRequest()), {"require_parameters": true});
      expect(allowed.encodeBody(decisionRequest()).containsKey("provider"), isFalse);
    });

    test('a temperature goes only to a model that takes one', () {
      expect(client((_) => http.Response("", 200)).encodeBody(scanRequest()).containsKey("temperature"),
          isFalse);
      expect(client((_) => http.Response("", 200), temperature: true).encodeBody(scanRequest())["temperature"],
          0.5);
    });

    test('a PDF goes only to a model that reads it itself', () {
      Map<String, Object?> body = client((_) => http.Response("", 200)).encodeBody(scanRequest(pdf: true));
      expect(((body["messages"] as List)[1] as Map)["content"].last, {
        "type": "file",
        "file": {"filename": "receipt.pdf", "file_data": "data:application/pdf;base64,AQIDBA=="},
      });
      expect(body["plugins"], [
        {
          "id": "file-parser",
          "pdf": {"engine": "native"},
        },
      ]);
      expect(client((_) => http.Response("", 200)).encodeBody(scanRequest()).containsKey("plugins"), isFalse);
    });

    test('a decision request has the questions with what a yes and a no mean', () async {
      AiDecisions decisions = await client((_) => http.Response(
            jsonEncode({
              "answers": {
                "q1": {"type": "noul", "noul": 0.93},
              },
            }),
            200,
          )).decide(decisionRequest());
      expect(decisions.yes, {"q1": 0.93});
      expect(sent.single.url.toString(), "https://openrouter.ai/api/v1/decisions");
      expect(jsonDecode(sent.single.body), {
        "model": "maker/decider:free",
        "state": "The amounts are equal.",
        "questions": {
          "q1": {
            "type": "noul",
            "instructions": "Can both be the same payment?",
            "criteria": {"true": "The title fits", "false": "It doesn't"},
          },
        },
        "provider": {"data_collection": "deny"},
      });
    });
  });

  group('conversations', () {
    AiRequest request() => const AiRequest(
          purpose: AiPurpose.reconcileRows,
          instructions: "Find what belongs together.",
          data: ["b1", "a1"],
          functions: [
            AiFunction(name: "report", description: "Hands in.", parameters: {
              "type": "OBJECT",
              "properties": {
                "ids": {"type": "ARRAY", "items": {"type": "STRING"}},
                "advice": {"type": "STRING", "description": "Optional."},
              },
              "required": ["ids"],
            }),
          ],
          model: "openrouter:maker/reader",
          temperature: 1,
        );
    String turn(Map<String, Object?> message, {String finish = "tool_calls"}) => jsonEncode({
          "choices": [
            {"finish_reason": finish, "message": {"role": "assistant", ...message}},
          ],
        });
    Map<String, Object?> called(String arguments) => {
          "content": null,
          "reasoning_details": [
            {"type": "reasoning.encrypted", "data": "signed"},
          ],
          "tool_calls": [
            {
              "id": "c1",
              "type": "function",
              "function": {"name": "report", "arguments": arguments},
            },
          ],
        };

    test('the first request has the functions in the standard form, with what is optional left optional', () {
      Map<String, Object?> body = client((_) => http.Response("", 200)).encodeConversation(request(), const []);
      expect(body["messages"], hasLength(2));
      expect(body["tool_choice"], "auto");
      expect(body["tools"], [
        {
          "type": "function",
          "function": {
            "name": "report",
            "description": "Hands in.",
            "parameters": {
              "type": "object",
              "properties": {
                "ids": {"type": "array", "items": {"type": "string"}},
                "advice": {"type": "string", "description": "Optional."},
              },
              "required": ["ids"],
            },
          },
        },
      ]);
      expect((body["provider"] as Map)["data_collection"], "deny");
      expect(body.containsKey("response_format"), isFalse);
    });

    test('a later request sends the turn back with the results of its calls', () async {
      OpenRouterClient asked = client((_) => http.Response(turn(called('{"ids": ["b1"]}')), 200));
      AiTurn first = await asked.converse(request(), const []);
      expect(first.calls.single.arguments, {"ids": ["b1"]});
      await asked.converse(request(), [(first, [(first.calls.single, {"ok": true})])], only: "report");
      Map body = jsonDecode(sent.last.body) as Map;
      expect((body["messages"] as List).sublist(2), [
        {"role": "assistant", ...called('{"ids": ["b1"]}')},
        {"role": "tool", "tool_call_id": "c1", "content": '{"ok":true}'},
      ]);
      expect(body["tool_choice"], {
        "type": "function",
        "function": {"name": "report"},
      });
    });

    test('arguments that are no JSON leave the call without any, and words alone are a turn', () {
      expect(OpenRouterClient.parseTurn(turn(called('{"ids": ["b1"'))).calls.single.arguments, isEmpty);
      AiTurn words = OpenRouterClient.parseTurn(turn({"content": "Let me think."}, finish: "stop"));
      expect(words.calls, isEmpty);
      expect(words.text, "Let me think.");
    });

    test('an empty turn can not be read, and a withheld one is blocked', () async {
      expect((await failure(Future(() => OpenRouterClient.parseTurn(turn({"content": ""}, finish: "length"))))).kind,
          AiErrorKind.malformedAnswer);
      expect((await failure(Future(() => OpenRouterClient.parseTurn(turn({"content": ""}, finish: "content_filter"))))).kind,
          AiErrorKind.blocked);
    });
  });

  group('the standard schema', () {
    test('follows the example in the design', () {
      expect(
        standardJsonSchema({
          "type": "OBJECT",
          "properties": {
            "total": {"type": "NUMBER", "nullable": true},
            "unit": {
              "type": "STRING",
              "enum": ["kg", "l"],
              "nullable": true,
            },
          },
          "propertyOrdering": ["total", "unit"],
        }),
        {
          "type": "object",
          "properties": {
            "total": {
              "type": ["number", "null"],
            },
            "unit": {
              "type": ["string", "null"],
              "enum": ["kg", "l", null],
            },
          },
          "required": ["total", "unit"],
          "additionalProperties": false,
        },
      );
    });

    test('says how long a list can be in words', () {
      expect(
        standardJsonSchema({
          "type": "ARRAY",
          "items": {"type": "STRING"},
          "maxItems": 5,
        }),
        {
          "type": "array",
          "description": "At most 5 items.",
          "items": {"type": "string"},
        },
      );
    });

    // Fails when a schema of the app uses a keyword that the conversion would drop.
    void checkStrict(Map<String, Object?> schema, String path) {
      const Set<String> known = {
        "type", "properties", "required", "items", "enum", "nullable", "propertyOrdering", "description", //
        "maxItems",
      };
      expect(schema.keys.toSet().difference(known), isEmpty, reason: path);
      Map<String, Object?> standard = standardJsonSchema(schema);
      if (schema["properties"] case Map properties) {
        expect(standard["required"], properties.keys.toList(), reason: path);
        expect(standard["additionalProperties"], false, reason: path);
        for (MapEntry property in properties.entries) {
          checkStrict((property.value as Map).cast<String, Object?>(), "$path.${property.key}");
        }
      }
      if (schema["items"] case Map items) checkStrict(items.cast<String, Object?>(), "$path[]");
    }

    test('covers every keyword of the schemas that the app sends', () {
      checkStrict(receiptResponseSchema(categoryKeys: ["c1", "c2.1"]), "receipt");
      checkStrict(statementTemplateResponseSchema(), "statement");
      checkStrict(scanTemplateResponseSchema(), "scan");
    });
  });

  group('answers', () {
    test('a text answer is decoded, also when it comes in parts', () {
      expect(OpenRouterClient.parseAnswer(answer('{"total": 5}'), expectJson: true).json, {"total": 5});
      expect(
        OpenRouterClient.parseAnswer(
          answer([
            {"type": "text", "text": '{"total"'},
            {"type": "text", "text": ': 5}'},
          ]),
          expectJson: true,
        ).json,
        {"total": 5},
      );
    });

    for (var (String name, String body, AiErrorKind kind) in [
      ("no JSON", "<html>", AiErrorKind.malformedAnswer),
      ("no choices", "{}", AiErrorKind.malformedAnswer),
      ("an empty answer", answer(null, finish: "length"), AiErrorKind.malformedAnswer),
      ("text that isn't JSON", answer("Sure! Here it is"), AiErrorKind.malformedAnswer),
      ("a refusal", answer(null, refusal: "I can't help with that"), AiErrorKind.blocked),
      ("a filtered answer", answer("", finish: "content_filter"), AiErrorKind.blocked),
      ("an error in place of an answer", error(503, "overloaded"), AiErrorKind.unavailable),
    ]) {
      test('$name fails without another try', () async {
        AiException e = await failure(client((_) => http.Response(body, 200)).send(scanRequest()));
        expect(e.kind, kind);
        expect(e.canRetry, isFalse);
      });
    }

    test('fields of an unexpected type are no crash', () async {
      String odd = jsonEncode({
        "choices": [
          {
            "finish_reason": 3,
            "message": {"content": '{"total": 5}', "refusal": 7},
          },
        ],
      });
      expect(OpenRouterClient.parseAnswer(odd, expectJson: true).json, {"total": 5});
      OpenRouterKeyInfo info = await client((_) => http.Response(
          jsonEncode({
            "data": {
              "usage_monthly": "0.04",
              "limit": "none",
              "free_model_daily_requests": {"used": "3", "limit": null},
            },
          }),
          200)).checkKey();
      expect((info.freeRequestsUsed, info.spentThisMonth, info.spendingLimit), (null, null, null));
    });

    test('a decision that is refused or left out is not used', () async {
      AiException refused = await failure(client((_) => http.Response(
          jsonEncode({
            "answers": {
              "q1": {"type": "refusal"},
            },
          }),
          200)).decide(decisionRequest()));
      expect(refused.kind, AiErrorKind.blocked);
      AiException missing =
          await failure(client((_) => http.Response('{"answers": {}}', 200)).decide(decisionRequest()));
      expect(missing.kind, AiErrorKind.malformedAnswer);
      expect(missing.answer, '{"answers": {}}');
    });
  });

  group('refusals', () {
    // The bodies are the ones that OpenRouter sent on 2026-12-26, without the account's ID.
    for (var (String name, int status, String body, AiErrorKind kind, bool canRetry) in [
      ("a key it doesn't know", 401, error(401, "User not found."), AiErrorKind.keyRejected, false),
      ("no credit", 402, error(402, "Insufficient credits"), AiErrorKind.billing, false),
      (
        "a PDF file from an account without credit",
        402,
        error(402, "This request requires at least \$0.50 in balance for files."),
        AiErrorKind.filesNeedCredit,
        false
      ),
      ("the key's own limit", 403, error(403, "Key limit exceeded"), AiErrorKind.rejected, false),
      (
        "a model whose provider may train",
        404,
        error(404, "No endpoints found matching your data policy (Free model training).",
            metadata: {"failed_routing_step": "Filter by Data Policy"}),
        AiErrorKind.trainingNotAllowed,
        false
      ),
      (
        "a model that reads no images",
        404,
        error(404, "No endpoints found that support image input",
            metadata: {"failed_routing_step": "Filter by Image Support"}),
        AiErrorKind.imagesNotRead,
        false
      ),
      (
        "a model it doesn't have",
        400,
        error(400, "maker/nope is not a valid model ID"),
        AiErrorKind.modelNotFound,
        false
      ),
      ("another bad request", 400, error(400, "Bad Request"), AiErrorKind.rejected, false),
      (
        "a busy provider",
        429,
        error(429, "Provider returned error", metadata: {"provider_name": "Maker"}),
        AiErrorKind.busy,
        true
      ),
      ("an overloaded provider", 529, error(529, "overloaded"), AiErrorKind.unavailable, true),
      ("a provider that is down", 502, "error code: 502", AiErrorKind.unavailable, true),
    ]) {
      test('$name: ${kind.name}', () async {
        AiException e = await failure(client((request) => request.method == "GET"
            ? http.Response(keyInfo(), 200)
            : http.Response(body, status)).send(scanRequest()));
        expect(e.kind, kind);
        expect(e.statusCode, status);
        expect(e.canRetry, canRetry);
      });
    }

    test('used-up free requests are told apart from a busy provider', () async {
      // By the header that only OpenRouter's own limits have, when it names a time hours away.
      String reset = DateTime.now().add(const Duration(hours: 5)).millisecondsSinceEpoch.toString();
      AiException byHeader = await failure(client((_) => http.Response(error(429, "Rate limit exceeded"), 429,
          headers: {"x-ratelimit-reset": reset})).send(scanRequest()));
      expect(byHeader.kind, AiErrorKind.quota);
      expect(byHeader.canRetry, isFalse);
      expect(sent, hasLength(1));
      // By asking about the key, when the refusal doesn't say.
      AiException byKey = await failure(client((request) => request.method == "GET"
          ? http.Response(keyInfo(used: 50), 200)
          : http.Response(error(429, "Token rate limit exceeded"), 429)).decide(decisionRequest()));
      expect(byKey.kind, AiErrorKind.quota);
      expect(byKey.canRetry, isFalse);
      expect(byKey.limitEnds!.isAfter(DateTime.now()), isTrue);
    });

    test("OpenRouter's limit per minute is waited out, not taken for the one per day", () {
      DateTime now = DateTime.utc(2026, 12, 26, 10, 0, 18);
      AiException limited(DateTime reset) => OpenRouterClient.errorFor(
            http.Response(error(429, "Rate limit exceeded"), 429,
                headers: {"x-ratelimit-reset": reset.millisecondsSinceEpoch.toString()}),
            now: now,
          );
      AiException minute = limited(DateTime.utc(2026, 12, 26, 10, 1));
      expect(minute.kind, AiErrorKind.minuteLimit);
      expect(minute.canRetry, isTrue);
      expect(minute.retryAfter, const Duration(seconds: 42));
      // The clock of the device can be ahead.
      expect(limited(DateTime.utc(2026, 12, 26, 10)).retryAfter, Duration.zero);
      AiException day = limited(DateTime.utc(2026, 12, 27));
      expect(day.kind, AiErrorKind.quota);
      expect(day.canRetry, isFalse);
      expect((minute.limitEnds, day.limitEnds), (null, DateTime.utc(2026, 12, 27)));
    });

    test('a model has longer to answer than OpenRouter itself', () async {
      OpenRouterClient slow({Duration answer = const Duration(days: 1), Duration other = const Duration(days: 1)}) =>
          OpenRouterClient(
            httpClient: () => MockClient((_) => Completer<http.Response>().future),
            readKey: () async => testKey,
            answerTimeout: answer,
            timeout: other,
          );
      const Duration soon = Duration(milliseconds: 10);
      AiException e = await failure(slow(answer: soon).send(scanRequest()));
      expect(e.kind, AiErrorKind.tooSlow);
      expect(e.canRetry, isFalse);
      expect((await failure(slow(answer: soon).decide(decisionRequest()))).kind, AiErrorKind.tooSlow);
      expect((await failure(slow(other: soon).checkKey())).kind, AiErrorKind.tooSlow);
      expect((await failure(slow(other: soon).listModels())).kind, AiErrorKind.tooSlow);
      expect(OpenRouterClient().answerTimeout, greaterThan(OpenRouterClient().timeout));
    });

    test('a request is ended while its answer still arrives', () async {
      // OpenRouter sends the status long before the answer. Closing the client wouldn't end the request in a
      // browser then.
      List<Future<void>> ended = [];
      OpenRouterClient streaming(Duration answerTimeout) => OpenRouterClient(
            httpClient: () => MockClient.streaming((request, _) async {
              ended.add((request as http.Abortable).abortTrigger!);
              return http.StreamedResponse(StreamController<List<int>>().stream, 200);
            }),
            readKey: () async => testKey,
            answerTimeout: answerTimeout,
          );
      expect((await failure(streaming(const Duration(milliseconds: 10)).send(scanRequest()))).kind,
          AiErrorKind.tooSlow);
      await ended.single;

      AiCancellation cancellation = AiCancellation();
      Future<void> cancelled = expectLater(
          streaming(const Duration(days: 1)).send(scanRequest(), cancellation: cancellation),
          throwsA(isA<AiCancelledException>()));
      await waitUntil(() => ended.length == 2);
      cancellation.cancel();
      await cancelled;
      await ended.last;
    });

    test('a paid model has no daily limit to ask about', () async {
      AiException e = await failure(client((_) => http.Response(error(429, "busy"), 429))
          .send(scanRequest(model: "openrouter:maker/reader")));
      expect(e.kind, AiErrorKind.busy);
      expect(sent, hasLength(1));
    });

    test('nothing is sent without a key', () async {
      expect((await failure(client((_) => http.Response("", 200), key: " ").send(scanRequest()))).kind,
          AiErrorKind.noKey);
      expect(sent, isEmpty);
    });
  });

  test('checking the key asks no model and reads what OpenRouter says', () async {
    OpenRouterKeyInfo info = await client((_) => http.Response(keyInfo(used: 27), 200)).checkKey();
    expect(sent.single.method, "GET");
    expect(sent.single.url.toString(), "https://openrouter.ai/api/v1/key");
    expect((info.freeRequestsUsed, info.freeRequestsLimit), (27, 50));
    expect((info.spentThisMonth, info.spendingLimit), (0.04, 5.0));
    expect(info.freeRequestsUsedUp, isFalse);
  });
}
