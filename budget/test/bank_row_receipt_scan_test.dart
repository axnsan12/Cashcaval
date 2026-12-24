import 'dart:convert';
import 'dart:typed_data';

import 'package:budget/database/tables.dart';
import 'package:budget/pages/compositeTransactionPage.dart';
import 'package:budget/pages/external/reviewActions.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/gemini/geminiClient.dart';
import 'package:budget/struct/receiptPhotos.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:budget/struct/settings.dart';
import 'package:easy_localization/easy_localization.dart' show DateFormat;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'fakes/memory_secret_store.dart';
import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/settle_io.dart';
import 'helpers/statement_harness.dart' show setUpStatementTests;
import 'helpers/widget_harness.dart' show dismissSnackbars;

// Scanning a receipt while a bank row is split into items. The row and the receipt are invented.
void main() {
  setUpAll(setUpStatementTests);

  setUp(() {
    keptReceiptPhotos = null;
    secretStore = MemorySecretStore()..values[geminiApiKeySecret] = "fake-gemini-key-1234";
    receiptFilesPicker = (_) async => [
          PickedReceiptFile(
              name: "receipt.pdf",
              bytes: Uint8List.fromList("%PDF-1.7 invented receipt".codeUnits))
        ];
    Map<String, Object?> receipt = {
      "is_receipt": true,
      "merchant": "Corner Market",
      "date": DateFormat("yyyy-MM-dd").format(DateTime.now()),
      "time": "18:12",
      "currency": "RON",
      "total": 21.30,
      "lines": [
        for ((String, double) line in [("MILK", 6.40), ("CHEESE", 14.90)])
          {
            "text": line.$1,
            "kind": "item",
            "quantity": null,
            "unit": null,
            "unit_price": null,
            "amount": line.$2,
            "category": "c1",
            "confidence": "high",
          },
      ],
    };
    geminiClient = GeminiClient(
        httpClient: () => MockClient((_) async => http.Response(
            jsonEncode({
              "candidates": [
                {
                  "content": {
                    "parts": [
                      {"text": jsonEncode(receipt)}
                    ]
                  },
                  "finishReason": "STOP",
                }
              ]
            }),
            200)));
  });

  testWidgets('a scan keeps the charge of the bank row as the total', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    appStateSettings["receiptScanAttachPhoto"] = false;
    appStateSettings["geminiConsent"] = {"receipt": "2026-01-01T00:00:00.000"};
    await dbWork(tester,
        () => f.notify([MatchingFixture.row(daysAgo(2), -50, "CORNER MARKET 0412")]));
    ExternalTransaction bankRow = await dbWork(tester, () => f.external("CORNER MARKET"));
    await pumpAndRun(
        tester, (context) async => await reviewSplit(context, bankRow, f.account));
    CompositeDraft draft = tester
        .widget<CompositeTransactionPage>(find.byType(CompositeTransactionPage))
        .draft;
    expect(draft.total, -50);

    await tapKey(tester, "scan-receipt");
    await tapKey(tester, "receipt-source-file");
    await settleIo(tester, until: appears(find.text("Send")));
    await tester.tap(find.text("Send"));
    await settleIo(tester, until: appears(find.text("Review Receipt")));
    expect(find.text("Expected 50 RON"), findsOneWidget);
    expect(find.text("28.70 RON not itemized"), findsOneWidget);
    await tapKey(tester, "receipt-use-items");
    expect(draft.total, -50);

    await tapKey(tester, "composite-save");
    await settleIo(tester, until: disappears(find.byType(CompositeTransactionPage)));
    List<Transaction> saved =
        await dbWork(tester, () => f.db.select(f.db.transactions).get());
    expect(saved.map((t) => t.amount), unorderedEquals([-6.40, -14.90, -28.70]));
    await dismissSnackbars(tester);
  });
}
