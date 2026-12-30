import 'dart:async';
import 'dart:convert';

import 'package:budget/struct/ai/aiClient.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/ai/geminiClient.dart';
import 'package:budget/struct/ai/openRouterClient.dart';
import 'package:budget/struct/receiptScan.dart';
import 'package:budget/struct/receiptSum.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

// The check of a scanned receipt's lines against its total, on invented receipts.

ReceiptLine line(String text, double amount, [ReceiptLineKind kind = ReceiptLineKind.item]) =>
    ReceiptLine(text: text, kind: kind, amount: amount);
ReceiptLine off(String text, double amount) => line(text, amount, ReceiptLineKind.discount);
ReceiptLine deposit(double amount) => line("BOTTLE DEPOSIT", amount, ReceiptLineKind.deposit);
ReceiptLine voucher(double amount) => line("DEPOSIT VOUCHER", amount, ReceiptLineKind.depositRefund);

ReceiptScanResult receipt(double? total, List<ReceiptLine> lines) =>
    ReceiptScanResult(merchant: "FreshMart", total: total, lines: lines);

// A basket of 30.00 with 5.00 off, printed as a share under each product.
List<ReceiptLine> get basket => [
      line("MILK", 10),
      off("CLUB CARD", -2),
      line("CHEESE", 20),
      off("CLUB CARD", -3),
    ];

Map<String, Object?> answer(double total, List<(String, String, double)> lines) => {
      "is_receipt": true,
      "merchant": "FreshMart",
      "total": total,
      "lines": [
        for (var (String text, String kind, double amount) in lines)
          {"text": text, "kind": kind, "amount": amount, "confidence": "high"},
      ],
    };

const AiRequest request = AiRequest(
  purpose: AiPurpose.receipt,
  instructions: "Read the receipt.",
  data: ["Today is Wednesday."],
  model: "gemini-flash-lite-latest",
);

// A model that gives these answers one after another, and keeps the requests. An answer that isn't a map is thrown.
class FakeModel {
  FakeModel(this.answers);

  final List<Object> answers;
  final List<AiRequest> requests = [];

  Future<T> ask<T>(AiRequest request, T Function(AiResponse response) read, {AiCancellation? cancellation}) async {
    requests.add(request);
    Object next = answers[requests.length - 1];
    if (next is Completer) {
      await Future.any([next.future, cancellation!.whenCancelled]);
      throw const AiCancelledException();
    }
    if (next is! Map) throw next;
    return read(AiResponse(text: jsonEncode(next), json: next));
  }
}

void main() {
  group('the gap', () {
    test('is what the lines come to above or below the total', () {
      expect(receiptGap(receipt(25, basket)), 0);
      expect(receiptGap(receipt(24.5, basket)), 0.5);
      expect(receiptGap(receipt(30, basket)), -5);
      expect(receiptGap(receipt(null, basket)), isNull);
    });

    test('takes a deposit voucher as part of the total or as a payment, whichever fits better', () {
      expect(receiptGap(receipt(25, [...basket, voucher(-4)])), 0);
      expect(receiptGap(receipt(21, [...basket, voucher(-4)])), 0);
      expect(receiptGap(receipt(24, [...basket, voucher(-4)])), 1);
    });
  });

  group('lines that repeat others under the total', () {
    List<double> kept(ReceiptScanResult result) =>
        [for (ReceiptLine l in withoutRepeatedLines(result).lines) l.amount];

    test('a coupon that names the sum of its shares again goes', () {
      expect(kept(receipt(25, [...basket, off("5 OFF YOUR BASKET", -5)])), [10, -2, 20, -3]);
    });

    test('coupons that repeat the discounts of their products go', () {
      expect(kept(receipt(25, [...basket, off("COUPON MILK", -2), off("COUPON CHEESE", -3)])), [10, -2, 20, -3]);
    });

    test('a single discount that is named again goes', () {
      expect(kept(receipt(8, [line("MILK", 10), off("CLUB CARD", -2), off("COUPON", -2)])), [10, -2]);
    });

    test('deposits that are summed up again go, also beside a voucher', () {
      List<ReceiptLine> drinks = [line("COLA", 6), deposit(0.5), line("WATER", 3), deposit(0.5)];
      expect(kept(receipt(10, [...drinks, deposit(1)])), [6, 0.5, 3, 0.5]);
      expect(kept(receipt(10, [...drinks, deposit(1), voucher(-4)])), [6, 0.5, 3, 0.5, -4]);
      expect(kept(receipt(10, [...drinks, voucher(-4), deposit(1)])), [6, 0.5, 3, 0.5, -4]);
    });

    test('nothing goes when the lines add up, or when the repeats are not the whole difference', () {
      List<ReceiptLine> twice = [...basket, off("5 OFF YOUR BASKET", -5)];
      expect(kept(receipt(20, twice)), hasLength(5));
      expect(kept(receipt(26, twice)), hasLength(5));
      expect(kept(receipt(null, twice)), hasLength(5));
    });

    test('a discount that repeats nothing stays, and so do equal discounts between the products', () {
      expect(kept(receipt(25, [...basket, off("STAFF", -4)])), hasLength(5));
      expect(kept(receipt(29, [line("MILK", 10), off("CLUB CARD", -1), line("RICE", 20), off("CLUB CARD", -1), line("SALT", 0)])),
          hasLength(5));
    });
  });

  group('the second request', () {
    AiFollowUp followUp(ReceiptScanResult result) =>
        receiptCheckRequest(request, answer: "first answer", result: result).followUps.single;

    test('keeps the first one, and states both sums and the difference', () {
      AiRequest check = receiptCheckRequest(request, answer: "first answer", result: receipt(30, basket));
      expect(check.data, request.data);
      expect(check.instructions, request.instructions);
      expect(check.followUps.single.answer, "first answer");
      expect(check.followUps.single.message,
          startsWith("The lines of your answer add up to 25.00, but the total is 30.00. That is 5.00 too little."));
      expect(check.followUps.single.message, isNot(contains("exactly this difference")));
    });

    test('names a line whose amount is the difference', () {
      AiFollowUp message = followUp(receipt(29, [...basket, line("BAG", 4), line("BAG", 4)]));
      expect(message.message, contains('add up to 33.00, but the total is 29.00. That is 4.00 too much.'));
      expect(message.message, contains('The amount of the line "BAG" is exactly this difference'));
    });

    test('leaves a voucher that paid part of the total out of the sum', () {
      expect(followUp(receipt(24, [...basket, voucher(-4)])).message,
          startsWith("The lines of your answer, without the deposit vouchers, add up to 25.00, but the total is 24.00."));
    });

    test('goes to Gemini and to OpenRouter as turns after the first message', () {
      AiRequest check = request.copyWith(followUps: const [AiFollowUp(answer: "{}", message: "Look again.")]);
      expect((GeminiClient.encodeBody(check)["contents"] as List).skip(1), [
        {
          "role": "model",
          "parts": [
            {"text": "{}"}
          ],
        },
        {
          "role": "user",
          "parts": [
            {"text": "Look again."}
          ],
        },
      ]);
      List messages = OpenRouterClient()
          .encodeBody(check.copyWith(model: "openrouter:particle-ai/particle-1"))["messages"] as List;
      expect(messages.map((m) => m["role"]), ["system", "user", "assistant", "user"]);
      expect(messages.skip(2).map((m) => m["content"]), ["{}", "Look again."]);
      expect(GeminiClient.encodeBody(request)["contents"], hasLength(1));
    });
  });

  group('a scan', () {
    final Map right = answer(30, [("MILK", "item", 10), ("CHEESE", "item", 20)]);
    final Map missing = answer(30, [("MILK", "item", 10)]);
    int checks = 0;
    setUp(() => checks = 0);

    Future<ReceiptScanResult> scan(FakeModel model, {AiCancellation? cancellation, Duration? checkTime}) =>
        scanReceipt(
          request,
          read: (response) => parseReceipt(response.json),
          cancellation: cancellation ?? AiCancellation(),
          ask: model.ask,
          onCheck: () => checks++,
          checkTime: checkTime ?? receiptCheckTime,
        );

    test('that adds up asks once', () async {
      FakeModel model = FakeModel([right]);
      expect((await scan(model)).lines, hasLength(2));
      expect(model.requests, hasLength(1));
      expect(checks, 0);
    });

    test('without a printed total asks once', () async {
      FakeModel model = FakeModel([
        {...missing, "total": null}
      ]);
      await scan(model);
      expect(model.requests, hasLength(1));
    });

    test('with a coupon that is counted twice is put right without a second request', () async {
      FakeModel model = FakeModel([
        answer(8, [("MILK", "item", 10), ("CLUB CARD", "discount", -2), ("COUPON", "discount", -2)])
      ]);
      expect((await scan(model)).linesSum, 8);
      expect(model.requests, hasLength(1));
    });

    test('that misses a line asks again and takes the answer that adds up', () async {
      FakeModel model = FakeModel([missing, right]);
      ReceiptScanResult result = await scan(model);
      expect(result.lines.map((l) => l.text), ["MILK", "CHEESE"]);
      expect(checks, 1);
      expect(model.requests.last.followUps.single.answer, jsonEncode(missing));
    });

    test('keeps the first answer when the second one does not add up, fails or holds no receipt', () async {
      for (Object second in [
        answer(30, [("MILK", "item", 10), ("BREAD", "item", 4)]),
        const AiException(AiErrorKind.quota),
        const {"is_receipt": false, "lines": []},
      ]) {
        FakeModel model = FakeModel([missing, second]);
        expect((await scan(model)).lines.map((l) => l.text), ["MILK"], reason: "$second");
        expect(model.requests, hasLength(2));
      }
    });

    test('keeps the first answer when the second one takes too long', () async {
      FakeModel model = FakeModel([missing, Completer<void>()]);
      expect((await scan(model, checkTime: const Duration(milliseconds: 1))).lines, hasLength(1));
    });

    for (var (int before, int after, int sent) in [(0, 1, 3), (0, 9, 3), (1, 9, 3)]) {
      testWidgets('of a busy Gemini, refused $before times first and then $after times, sends $sent requests',
          (tester) async {
        http.Response read(Map answer) => http.Response(
            jsonEncode({
              "candidates": [
                {
                  "content": {
                    "parts": [
                      {"text": jsonEncode(answer)}
                    ]
                  },
                  "finishReason": "STOP"
                }
              ]
            }),
            200);
        List<http.Response> busy(int times) => List.generate(times, (_) => http.Response("{}", 503));
        List<http.Response> answers = [...busy(before), read(missing), ...busy(after), read(right)];
        int requests = 0;
        GeminiClient real = geminiClient;
        addTearDown(() => geminiClient = real);
        geminiClient = GeminiClient(
            httpClient: () => MockClient((_) async => answers[requests++]), readKey: () async => "invented");
        ReceiptScanResult? result;
        scanReceipt(request,
                read: (response) => parseReceipt(jsonDecode(response.text)), cancellation: AiCancellation())
            .then((r) => result = r);
        // The check may take 30 seconds, so a refusal that would wait longer ends it.
        for (int i = 0; i < 28; i++) await tester.pump(const Duration(seconds: 1));
        expect(requests, sent);
        expect(result?.lines, hasLength(after == 1 ? 2 : 1));
      });
    }

    test('stops when the user cancels the second request', () async {
      AiCancellation cancellation = AiCancellation();
      Future<ReceiptScanResult> result = scan(FakeModel([missing, Completer<void>()]), cancellation: cancellation);
      cancellation.cancel();
      await expectLater(result, throwsA(isA<AiCancelledException>()));
    });

    test('throws what the first request throws', () async {
      await expectLater(
          scan(FakeModel([const AiException(AiErrorKind.network)])), throwsA(isA<AiException>()));
      await expectLater(scan(FakeModel([const {"is_receipt": false, "lines": []}])),
          throwsA(isA<ReceiptParseException>()));
    });
  });
}
