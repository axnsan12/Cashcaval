import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:archive/archive.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/receiptReviewPage.dart';
import 'package:budget/struct/ai/aiClient.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/ai/geminiClient.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/diagnostics/diagnosticsBundle.dart';
import 'package:budget/struct/diagnostics/diagnosticsDelivery.dart';
import 'package:budget/struct/diagnostics/diagnosticsEnvelope.dart';
import 'package:budget/struct/itemRenameRules.dart';
import 'package:budget/struct/receiptDiagnostics.dart';
import 'package:budget/struct/receiptPhotos.dart';
import 'package:budget/struct/receiptScan.dart';
import 'package:budget/struct/receiptScanRecord.dart';
import 'package:budget/struct/receiptSum.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/userFolders.dart';
import 'package:budget/widgets/compositeItemSheet.dart';
import 'package:budget/widgets/diagnosticsSheet.dart';
import 'package:budget/widgets/receiptScanFlow.dart';
import 'package:budget/widgets/sendReceiptScan.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'diagnostics_envelope_test.dart' show testPrivateKey, testPublicKey;
import 'fakes/memory_secret_store.dart';
import 'helpers/category_picker.dart';
import 'helpers/external_pages_harness.dart';
import 'helpers/settle_io.dart';
import 'helpers/widget_harness.dart';

// The diagnostics of a receipt scan (docs/diagnostics.md): what the menu of the review sends, and what it leaves out.
// The receipts, the names and the key are invented.

const String _key = "fake-gemini-key-1234";
const String _notJson = '{"is_receipt": true, "merchant": "Corner';

const DiagnosticsEnvironment _environment = DiagnosticsEnvironment(
  appVersion: "7.0.1",
  buildNumber: "70001",
  platform: "test",
);

Map<String, Object?> _line(String text, double amount, {String kind = "item", String? category}) => {
      "text": text,
      "kind": kind,
      "quantity": null,
      "unit": null,
      "unit_price": null,
      "amount": amount,
      "category": category,
      "confidence": "high",
    };

// Its lines add up to its total. The answer gives the screws no category.
final Map<String, Object?> _receipt = {
  "is_receipt": true,
  "merchant": "Corner Market",
  "date": "2026-03-04",
  "time": "18:12",
  "currency": "RON",
  "total": 60.30,
  "lines": [
    _line("MILK 1L", 6.40, category: "c1"),
    _line("CHEESE 250G", 14.90, category: "c1"),
    _line("DISCOUNT CHEESE", -2.00, kind: "discount"),
    _line("SCREWS M4", 11.00),
    _line("LAMP OIL", 30.00, category: "c2"),
  ],
};

// The receipt with other lines than the first `keep`, such as an answer that misses the last one.
Map<String, Object?> _receiptWith(int keep, [List<Map<String, Object?>> more = const []]) =>
    {..._receipt, "lines": [...(_receipt["lines"] as List).take(keep), ...more]};

http.Response _answer(String text) => http.Response(
      jsonEncode({
        "candidates": [
          {
            "content": {
              "parts": [
                {"text": text}
              ]
            },
            "finishReason": "STOP",
          }
        ]
      }),
      200,
    );

class _Delivery extends DiagnosticsDelivery {
  final List<Uint8List> sent = [];

  @override
  Future<DiagnosticsDeliveryResult> sendByMail({
    required String fileName,
    required Uint8List bytes,
    required String subject,
    required String body,
  }) async {
    sent.add(bytes);
    return const DiagnosticsDeliveryResult(mailOpened: true, attached: true);
  }

  @override
  Future<DiagnosticsDeliveryResult> saveFile(
      {required String fileName, required Uint8List bytes, required UserFolder? folder}) async {
    sent.add(bytes);
    return DiagnosticsDeliveryResult(savedTo: fileName);
  }
}

// The text of a file of `bundle`.
String _text(DiagnosticsBundle bundle, String name) =>
    utf8.decode(bundle.files.firstWhere((file) => file.name == name).bytes);

dynamic _json(DiagnosticsBundle bundle, String name) => jsonDecode(_text(bundle, name));

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final Uint8List photo = img.encodeJpg(img.Image(width: 30, height: 60));
  late List<http.Response> answers;
  late _Delivery delivery;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await initializeDateFormatting("en");
    await loadAppFonts();
  });

  setUp(() async {
    await loadTestSettings({
      "selectedWalletPk": "card",
      "geminiConsent": {"receipt": "2026-01-01T00:00:00.000"},
    });
    keptReceiptPhotos = null;
    secretStore = MemorySecretStore()..values[geminiApiKeySecret] = _key;
    answers = [];
    geminiClient = GeminiClient(
      httpClient: () => MockClient(
        (_) async => answers.isEmpty ? _answer(jsonEncode(_receipt)) : answers.removeAt(0),
      ),
    );
    diagnosticsDelivery = delivery = _Delivery();
  });
  tearDown(() => diagnosticsDelivery = const PlatformDiagnosticsDelivery());

  AiRequest request({List<AiAttachment>? photos}) => buildReceiptRequest(
        photos ?? [AiAttachment(name: "receipt-1.jpg", mimeType: "image/jpeg", bytes: photo)],
        model: "gemini-test",
        dayFirst: true,
      );

  group('the record', () {
    test('keeps the answer of a request, and of one whose answer is no receipt', () async {
      ReceiptScanRecord record = ReceiptScanRecord();
      await record.ask(request(), (response) => parseReceipt(response.json));
      answers.add(_answer('{"is_receipt": false, "lines": []}'));
      await expectLater(
        record.ask(request(), (response) => parseReceipt(response.json)),
        throwsA(isA<ReceiptParseException>()),
      );
      expect(record.turns.map((turn) => turn.answer),
          [jsonEncode(_receipt), '{"is_receipt": false, "lines": []}']);
      expect(record.turns.map((turn) => turn.finishReason), ["STOP", "STOP"]);
      expect(record.turns.first.error, isNull);
      expect(record.turns.last.error, isA<ReceiptParseException>());
    });

    test('keeps the text of an answer that is cut off, and the reason of a refusal', () async {
      ReceiptScanRecord record = ReceiptScanRecord();
      answers.add(_answer(_notJson));
      answers.add(http.Response(jsonEncode({"error": {"message": "Invented refusal"}}), 400));
      for (int i = 0; i < 2; i++) {
        await expectLater(
          record.ask(request(), (response) => parseReceipt(response.json)),
          throwsA(isA<AiException>()),
        );
      }
      expect(record.turns.map((turn) => turn.answer), [_notJson, null]);
      expect((record.turns.last.error as AiException).detail, "Invented refusal");
    });

    test('leaves out a request that the user cancelled', () async {
      ReceiptScanRecord record = ReceiptScanRecord();
      AiCancellation cancellation = AiCancellation()..cancel();
      await expectLater(
        record.ask(request(), (response) => response, cancellation: cancellation),
        throwsA(isA<AiCancelledException>()),
      );
      expect(record.turns, isEmpty);
    });

    // Scans a receipt whose first answer misses a line, with a second look that gets no answer.
    Future<ReceiptScanResult> scanWithoutSecondAnswer(ReceiptScanRecord record, AiCancellation cancellation) {
      int asked = 0;
      geminiClient = GeminiClient(
        httpClient: () => MockClient((_) async =>
            asked++ == 0 ? _answer(jsonEncode(_receiptWith(4))) : await Completer<http.Response>().future),
      );
      return scanReceipt(
        request(),
        read: (response) => parseReceipt(response.json),
        cancellation: cancellation,
        ask: record.ask,
      );
    }

    // The client gives up on the answer that never comes, so that its timer doesn't outlive the test.
    Future<void> letClientTimeOut(WidgetTester tester) => tester.pump(geminiClient.timeout);

    testWidgets('keeps a second look that ran out of time', (tester) async {
      ReceiptScanRecord record = ReceiptScanRecord();
      Future<ReceiptScanResult> scan = scanWithoutSecondAnswer(record, AiCancellation());
      await tester.pump();
      await tester.pump(receiptCheckTime);
      ReceiptScanResult result = await scan;
      expect(record.turns, hasLength(2));
      expect((record.turns.last.error as AiException).kind, AiErrorKind.tooSlow);
      expect(record.turns.last.request.followUps, hasLength(1));
      expect(record.turnOf(result), record.turns.first);
      await letClientTimeOut(tester);
    });

    testWidgets('leaves out a second look that the user cancelled', (tester) async {
      ReceiptScanRecord record = ReceiptScanRecord();
      AiCancellation cancellation = AiCancellation();
      Future<void> scan =
          expectLater(scanWithoutSecondAnswer(record, cancellation), throwsA(isA<AiCancelledException>()));
      await tester.pump();
      cancellation.cancel();
      await scan;
      expect(record.turns, hasLength(1));
      await letClientTimeOut(tester);
    });
  });

  group('the bundle', () {
    ReceiptScanRecord recordOf(AiRequest request, {int turns = 1}) {
      ReceiptScanRecord record = ReceiptScanRecord();
      for (int i = 0; i < turns; i++) {
        record.turns.add(ReceiptScanTurn(
          request: request,
          at: DateTime(2026, 3, 4),
          elapsed: const Duration(seconds: 2),
          answer: "{}",
          finishReason: "STOP",
        ));
      }
      return record;
    }

    DiagnosticsBundle bundleOf(ReceiptScanRecord record) => receiptDiagnosticsBundle(
          record,
          preview: const {},
          environment: _environment,
        );

    test('opens with the key and holds each photo once, also after a second request', () async {
      DiagnosticsBundle bundle = bundleOf(recordOf(request(), turns: 2));
      Uint8List envelope = await bundle.encrypt(recipientPublicKey: await testPublicKey());
      Archive zip = ZipDecoder().decodeBytes(await decryptDiagnostics(envelope, privateKey: testPrivateKey));
      expect(zip.files.map((file) => file.name),
          ["report.json", "receipt-1.jpg", "requests.json", "preview.json"]);
      expect(zip.findFile("receipt-1.jpg")!.readBytes(), photo);
      List requests = jsonDecode(utf8.decode(zip.findFile("requests.json")!.readBytes()!));
      expect(requests, hasLength(2));
      expect(requests.first["instructions"], contains("You read photos of one shop receipt"));
      expect(requests.first["ownInstructions"], isFalse);
      expect(requests.first["attachments"], ["receipt-1.jpg"]);
      expect(requests.first["temperature"], 0);
      expect(requests.first["responseSchema"], isNotNull);
      expect(bundle.encryptedFileName, startsWith("cashcaval-receipt-"));
    });

    test('fits an email with three photos of the largest size', () async {
      // Noise is what a JPEG compresses worst, so a real receipt is far smaller.
      Random random = Random(1);
      img.Image noise = img.Image(width: receiptPhotoMaxSide, height: receiptPhotoMaxSide);
      for (img.Pixel pixel in noise) {
        pixel.setRgb(random.nextInt(256), random.nextInt(256), random.nextInt(256));
      }
      Uint8List largest = img.encodeJpg(noise, quality: 85);
      Uint8List envelope = await bundleOf(recordOf(request(photos: [
        for (int i = 1; i <= receiptPhotoLimit; i++)
          AiAttachment(name: "receipt-$i.jpg", mimeType: "image/jpeg", bytes: largest),
      ]))).encrypt(recipientPublicKey: await testPublicKey());
      // Mail carries a file as base64, which takes four bytes for three.
      expect(envelope.length * 4 / 3, lessThan(25 * 1000 * 1000));
    });
  });

  group('the review', () {
    late FinanceDatabase db;

    Future<void> tap(WidgetTester tester, Finder finder) async {
      await tester.ensureVisible(finder);
      await settle(tester);
      await tester.tap(finder);
      await settle(tester);
    }

    // Scans the receipt into `draft`, a new transaction without one, up to the Ask AI sheet.
    Future<void> openScan(WidgetTester tester,
        {CompositeDraft? draft, double textScale = 1, bool offerExisting = false}) async {
      db = await openTestDatabase(tester);
      await dbRun(tester, () async {
        await db.into(db.categories).insert(
            CategoriesCompanion.insert(categoryPk: const Value("home"), name: "Household", order: 1));
        await db.into(db.transactions).insert(TransactionsCompanion.insert(
              transactionPk: const Value("other"),
              name: "Another Purchase",
              amount: -77.77,
              note: "Secret note",
              categoryFk: "food",
              walletFk: const Value("card"),
              dateCreated: Value(DateTime(2026, 3, 1)),
            ));
      });
      phoneScreen(tester, width: 360, height: 2600);
      await pumpAndOpen(
        tester,
        (context) => scanReceiptInto(
          context,
          draft ?? CompositeDraft(walletPk: "card", date: DateTime(2026, 3, 4)),
          startFrom: ReceiptPhotoSet(
            files: [PickedReceiptFile(name: "IMG_1.jpg", bytes: photo)],
            photos: [AiAttachment(name: "receipt-1.jpg", mimeType: "image/jpeg", bytes: photo)],
          ),
          offerExisting: offerExisting,
        ),
        textScale: textScale,
      );
    }

    Future<void> send(WidgetTester tester) async {
      await tap(tester, find.text("Send"));
      await settleIo(tester, until: appears(find.byType(ReceiptReviewPage)));
      expect(find.byType(ReceiptReviewPage), findsOneWidget);
      await settle(tester);
    }

    DiagnosticsBundle shownBundle(WidgetTester tester) =>
        tester.widget<SendToDevelopersSheet>(find.byType(SendToDevelopersSheet)).bundle;

    // Opens the sheet from the menu and returns the files that it would send.
    Future<DiagnosticsBundle> openDiagnostics(WidgetTester tester) async {
      await tap(tester, find.byIcon(Icons.more_vert_rounded));
      await tap(tester, find.text("Send to the Developers"));
      return shownBundle(tester);
    }

    // Sends the request once and waits for its error on the sheet.
    Future<void> sendInVain(WidgetTester tester) async {
      await tap(tester, find.text("Send"));
      await settleIo(tester, until: appears(find.byKey(const ValueKey("gemini-error"))));
      await settle(tester);
    }

    final Finder sendFailed = find.byKey(const ValueKey("gemini-error-send"));

    // The items of the preview, by name.
    Map<String, Map> itemsOf(DiagnosticsBundle bundle) => {
          for (Map item in _json(bundle, "preview.json")["items"]) item["name"] as String: item,
        };

    testWidgets('sends the photo, the request, the answer and the items, and nothing before the tap',
        (tester) async {
      await openScan(tester);
      await send(tester);
      DiagnosticsBundle bundle = await openDiagnostics(tester);

      expect(bundle.files.map((file) => file.name),
          ["report.json", "receipt-1.jpg", "requests.json", "preview.json"]);
      expect(bundle.files[1].bytes, photo);
      Map sent = (_json(bundle, "requests.json") as List).single;
      expect(sent["provider"], "gemini");
      expect(sent["answer"], jsonEncode(_receipt));
      expect(sent["data"].last, contains("c2: Household"));

      Map preview = _json(bundle, "preview.json");
      expect(preview["receipt"]["request"], 1);
      expect(preview["receipt"]["merchant"], "Corner Market");
      expect(preview["receipt"]["shopHasOwnName"], isFalse);
      expect(preview["receipt"]["dateShown"], "2026-03-04T18:12");
      expect(preview["lines"], hasLength(5));
      expect(preview["check"], {
        "itemsSum": 60.30,
        "paid": 60.30,
        "target": 60.30,
        "targetFrom": "receipt",
        "difference": 0,
        "intoExisting": false,
        "existingOffered": false,
        "otherCurrency": false,
      });
      Map<String, Map> items = itemsOf(bundle);
      expect(items.keys, ["MILK 1L", "CHEESE 250G", "SCREWS M4", "LAMP OIL"]);
      expect(items["CHEESE 250G"], {
        "line": 1,
        "name": "CHEESE 250G",
        "amount": -12.90,
        "kind": "expense",
        "category": "Food",
        "categoryFrom": "model",
        "printedAmount": 14.90,
        "discount": -2.00,
      });
      expect(items["LAMP OIL"]!["category"], "Household");
      expect(items["SCREWS M4"]!["categoryFrom"], "fallback");
      expect(items["SCREWS M4"]!["flagged"], isTrue);

      Map report = _json(bundle, "report.json");
      expect(report["kind"], "receipt");
      expect(report["facts"]["categoriesShared"], isTrue);
      expect(report["stages"].single["stage"], "request-1");
      expect(report["stages"].single["ok"], isTrue);

      // Neither the key, nor the account, nor another transaction is in any of the files.
      for (DiagnosticsFile file in bundle.files) {
        String text = latin1.decode(file.bytes);
        for (String secret in [_key, "Card", "Another Purchase", "77.77", "Secret note"]) {
          expect(text, isNot(contains(secret)), reason: "$secret in ${file.name}");
        }
      }

      // The page says what the file holds, and nothing leaves before the user confirms.
      expect(find.textContaining("This sends the whole receipt"), findsOneWidget);
      expect(find.textContaining("the names of all your categories are in the file too"), findsOneWidget);
      await tap(tester, find.byKey(const ValueKey("diagnostics-send-by-mail")));
      expect(delivery.sent, isEmpty);
      await tap(tester, find.byKey(const ValueKey("diagnostics-understood")));
      await tap(tester, find.byKey(const ValueKey("diagnostics-send-by-mail")));
      await settleIo(tester, until: () async => delivery.sent.isNotEmpty);
      expect(delivery.sent, hasLength(1));
      await tap(tester, find.byKey(const ValueKey("diagnostics-done")));
      expect(find.byType(ReceiptReviewPage), findsOneWidget);
    });

    testWidgets('tells a name that an item rename rule gave from the printed one and from a typed one', (tester) async {
      await openScan(tester);
      await dbRun(tester, () async {
        await saveItemRenameRule(db, const ItemRenameRule(printed: "MILK 1L", name: "Milk", categoryPk: "home"));
        await saveItemRenameRule(db, const ItemRenameRule(printed: "LAMP OIL", name: "Oil"));
      });
      await send(tester);
      await tap(tester, find.text("Oil"));
      await tester.enterText(
          find.descendant(of: find.byType(CompositeItemSheet), matching: find.widgetWithText(TextField, "Oil")),
          "Lamp oil");
      await settle(tester);
      await tap(tester, find.descendant(of: find.byType(CompositeItemSheet), matching: find.text("Done")));

      DiagnosticsBundle bundle = await openDiagnostics(tester);
      expect(_json(bundle, "preview.json")["lines"][0]["text"], "MILK 1L");
      Map<String, Map> items = itemsOf(bundle);
      Map milk = items["Milk"]!;
      expect((milk["nameFrom"], milk["categoryFrom"]), ("itemRule", "itemRule"));
      expect(milk.keys, isNot(contains("beforeChange")));
      Map oil = items["Lamp oil"]!;
      expect(oil.keys, isNot(contains("nameFrom")));
      expect((oil["beforeChange"]["name"], oil["beforeChange"]["nameFrom"]), ("Oil", "itemRule"));
      expect(items["CHEESE 250G"]!.keys, isNot(contains("nameFrom")));
    });

    testWidgets("says what the user changed, without the text of a note", (tester) async {
      await openScan(tester);
      await send(tester);
      await tap(tester, find.text("SCREWS M4"));
      await tap(tester, find.byKey(const ValueKey("category-heading")));
      await tester.tap(categoryInPicker("home"));
      await settle(tester);
      Finder note = find.descendant(
          of: find.byType(CompositeItemSheet), matching: find.widgetWithText(TextField, "Notes"));
      await tester.ensureVisible(note);
      await tester.enterText(note, "For the shed");
      await settle(tester);
      await tap(tester, find.descendant(of: find.byType(CompositeItemSheet), matching: find.text("Done")));
      await tap(tester, find.text("MILK 1L"));
      await tap(tester, find.descendant(of: find.byType(CompositeItemSheet), matching: find.text("Delete Item")));

      DiagnosticsBundle bundle = await openDiagnostics(tester);
      Map<String, Map> items = itemsOf(bundle);
      expect(items.keys, ["CHEESE 250G", "SCREWS M4", "LAMP OIL"]);
      Map screws = items["SCREWS M4"]!;
      expect(screws["category"], "Household");
      expect(screws["categoryFrom"], "user");
      expect(screws["beforeChange"]["category"], "Food");
      expect(screws["beforeChange"]["categoryFrom"], "fallback");
      expect(screws["otherFieldsChanged"], ["note"]);
      expect(items["CHEESE 250G"]!.keys, isNot(contains("beforeChange")));
      List lines = _json(bundle, "preview.json")["lines"];
      expect([for (Map line in lines) if (line["removedByUser"] == true) line["text"]], ["MILK 1L"]);
      expect(_text(bundle, "preview.json"), isNot(contains("For the shed")));
    });

    testWidgets('holds the failed tries of the same photo, and forgets them after a rescan', (tester) async {
      await openScan(tester);
      answers.add(_answer(_notJson));
      await sendInVain(tester);
      await send(tester);
      List requests = _json(await openDiagnostics(tester), "requests.json");
      expect(requests.map((r) => r["answer"]), [_notJson, jsonEncode(_receipt)]);
      expect(requests.first["error"], contains("answer is not JSON"));
      expect(requests.last["error"], isNull);
      await tap(tester, find.byKey(const ValueKey("diagnostics-cancel")));

      await tap(tester, find.byKey(const ValueKey("receipt-rescan")));
      receiptFilesPicker = (_) async => [PickedReceiptFile(name: "other.pdf", bytes: photo)];
      await tap(tester, find.byKey(const ValueKey("receipt-source-file")));
      await settleIo(tester, until: appears(find.text("Send")));
      await send(tester);
      DiagnosticsBundle second = await openDiagnostics(tester);
      expect(_json(second, "requests.json"), hasLength(1));
      expect(second.files[1].name, "receipt-1.pdf");
    });

    testWidgets('holds a second look at the receipt with what it was told, and says which answer counted',
        (tester) async {
      await openScan(tester);
      String short = jsonEncode(_receiptWith(4));
      answers.add(_answer(short));
      await send(tester);
      DiagnosticsBundle bundle = await openDiagnostics(tester);
      List requests = _json(bundle, "requests.json");
      expect(requests.map((r) => r["answer"]), [short, jsonEncode(_receipt)]);
      expect(requests.first.keys, isNot(contains("followUps")));
      Map followUp = (requests.last["followUps"] as List).single;
      expect(followUp["answer"], short);
      expect(followUp["message"], startsWith("The lines of your answer add up to 30.30, but the total is 60.30."));
      expect(_json(bundle, "report.json")["stages"].map((s) => s["stage"]), ["request-1", "request-2"]);
      Map preview = _json(bundle, "preview.json");
      expect(preview["receipt"]["request"], 2);
      expect(preview["lines"], hasLength(5));
      expect(preview["check"]["difference"], 0);
      expect(bundle.files.map((file) => file.name).where((name) => name.endsWith(".jpg")), hasLength(1));
    });

    testWidgets('says when the first answer stayed, and by how much it does not add up', (tester) async {
      await openScan(tester);
      answers.addAll([_answer(jsonEncode(_receiptWith(4))), _answer(jsonEncode(_receiptWith(1)))]);
      await send(tester);
      Map preview = _json(await openDiagnostics(tester), "preview.json");
      expect(preview["receipt"]["request"], 1);
      expect(preview["lines"], hasLength(4));
      expect(preview["check"]["difference"], 30);
    });

    testWidgets('names the lines that the app left out as repeated', (tester) async {
      await openScan(tester);
      answers.add(_answer(jsonEncode(_receiptWith(5, [_line("CLUB COUPON", -2.00, kind: "discount")]))));
      await send(tester);
      DiagnosticsBundle bundle = await openDiagnostics(tester);
      expect(_json(bundle, "requests.json"), hasLength(1));
      Map preview = _json(bundle, "preview.json");
      expect(preview["lines"], hasLength(5));
      expect((preview["repeatedLines"] as List).single, containsPair("text", "CLUB COUPON"));
      expect(preview["check"]["difference"], 0);
    });

    testWidgets('without shared names, the request has none and the page says so', (tester) async {
      await updateSettings("receiptScanShareCategories", false, updateGlobalState: false);
      await openScan(tester);
      await send(tester);
      DiagnosticsBundle bundle = await openDiagnostics(tester);
      expect(_text(bundle, "requests.json"), isNot(contains("Household")));
      expect(_json(bundle, "report.json")["facts"]["categoriesShared"], isFalse);
      expect(find.textContaining("names of all your categories"), findsNothing);
      expect(find.textContaining("the items on this page and their categories are in the file too"),
          findsOneWidget);
    });

    testWidgets('names shared in a failed try are in the file, and the page says so', (tester) async {
      await openScan(tester);
      answers.add(_answer(_notJson));
      await sendInVain(tester);
      await tap(tester, find.text("Share Category Names"));
      await send(tester);
      List requests = _json(await openDiagnostics(tester), "requests.json");
      expect([for (Map r in requests) (r["data"] as List).length], [2, 1]);
      expect(find.textContaining("the names of all your categories are in the file too"), findsOneWidget);
    });

    testWidgets('a scan into a saved transaction says what the items must add up to, and not its texts',
        (tester) async {
      await openScan(
        tester,
        draft: CompositeDraft(
          adoptPk: "other",
          walletPk: "card",
          date: DateTime(2026, 3, 1),
          name: "Another Purchase",
          note: "Secret note",
          total: -77.77,
          items: [],
        ),
      );
      await send(tester);
      DiagnosticsBundle bundle = await openDiagnostics(tester);
      Map check = _json(bundle, "preview.json")["check"];
      expect(check["target"], 77.77);
      expect(check["targetFrom"], "transaction");
      expect(check["intoExisting"], isTrue);
      expect(check["difference"], 17.47);
      expect((_json(bundle, "preview.json")["receipt"] as Map).keys, isNot(contains("dateShown")));
      for (DiagnosticsFile file in bundle.files) {
        String text = latin1.decode(file.bytes);
        expect(text, isNot(contains("Another Purchase")));
        expect(text, isNot(contains("Secret note")));
      }
    });

    testWidgets('a saved transaction that takes the items gives its amount alone, and the shop its printed name',
        (tester) async {
      DateTime paidAt = DateTime(2026, 3, 4, 9, 41);
      await openScan(tester, offerExisting: true);
      await dbRun(tester, () async {
        await db.into(db.transactions).insert(TransactionsCompanion.insert(
              transactionPk: const Value("paid"),
              name: "Weekend with Ana",
              amount: -60.30,
              note: "Hidden words",
              categoryFk: "food",
              walletFk: const Value("cash"),
              paid: const Value(true),
              dateCreated: Value(paidAt),
            ));
        await db.externalAccountsDao.saveRule(MerchantRenameRulesCompanion.insert(
            pattern: "CORNER MARKET*", displayName: "Our Own Shop", origin: RenameRuleOrigin.manual));
      });
      await send(tester);
      await settleIo(tester, until: appears(find.byKey(const ValueKey("receipt-existing-take"))));
      expect(find.text("Weekend with Ana"), findsOneWidget);
      expect(find.text("Our Own Shop"), findsOneWidget);

      // Before the user takes it, the report only says that there was one.
      DiagnosticsBundle offered = await openDiagnostics(tester);
      expect(_json(offered, "preview.json")["check"], containsPair("existingOffered", true));
      expect(_json(offered, "preview.json")["check"], containsPair("intoExisting", false));
      await tap(tester, find.byKey(const ValueKey("diagnostics-cancel")));
      await tap(tester, find.byKey(const ValueKey("receipt-existing-take")));
      expect(find.text("Adding to Existing"), findsOneWidget);
      DiagnosticsBundle taken = await openDiagnostics(tester);
      Map preview = _json(taken, "preview.json");
      expect(preview["check"]["intoExisting"], isTrue);
      expect(preview["check"]["target"], 60.30);
      expect(preview["check"]["targetFrom"], "transaction");
      expect(preview["receipt"].keys, isNot(contains("dateShown")));
      expect(preview["receipt"]["merchant"], "Corner Market");
      expect(preview["receipt"]["shopHasOwnName"], isTrue);

      // The report has the time of the scan, so the transaction's time of day alone could be in it by chance.
      List<String> paidTimes = [
        for (DateTime time in [paidAt, paidAt.toUtc()]) time.toIso8601String().substring(0, 16),
      ];
      for (DiagnosticsBundle bundle in [offered, taken]) {
        for (DiagnosticsFile file in bundle.files) {
          String text = latin1.decode(file.bytes);
          for (String secret in ["Weekend with Ana", "Hidden words", "Cash", ...paidTimes, "Our Own Shop"]) {
            expect(text, isNot(contains(secret)), reason: "$secret in ${file.name}");
          }
        }
      }
    });

    testWidgets('a photo without a receipt can be sent from the Ask AI sheet', (tester) async {
      const String noReceipt = '{"is_receipt": false, "lines": []}';
      await openScan(tester);
      answers.add(_answer(noReceipt));
      await sendInVain(tester);
      expect(find.text("Pick Another Photo"), findsOneWidget);
      await tap(tester, sendFailed);

      DiagnosticsBundle bundle = shownBundle(tester);
      expect(bundle.files.map((file) => file.name), ["report.json", "receipt-1.jpg", "requests.json"]);
      expect(bundle.files[1].bytes, photo);
      Map request = (_json(bundle, "requests.json") as List).single;
      expect(request["answer"], noReceipt);
      expect(request["error"], contains("not a receipt"));
      expect(_json(bundle, "report.json")["stages"].single["ok"], isFalse);
      expect(_text(bundle, "requests.json"), isNot(contains(_key)));
      expect(find.textContaining("This sends the photos or the file you picked"), findsOneWidget);
      expect(find.textContaining("the names of all your categories are in the file too"), findsOneWidget);
      expect(find.textContaining("the items on this page"), findsNothing);
      expect(delivery.sent, isEmpty);

      // The Ask AI sheet is still there with the photo.
      await tap(tester, find.byKey(const ValueKey("diagnostics-cancel")));
      await send(tester);
    });

    testWidgets('an answer that cannot be read can be sent, without the names of the categories', (tester) async {
      await updateSettings("receiptScanShareCategories", false, updateGlobalState: false);
      await openScan(tester);
      answers.add(_answer(_notJson));
      await sendInVain(tester);
      expect(find.text("Pick Another Photo"), findsNothing);
      await tap(tester, sendFailed);
      expect((_json(shownBundle(tester), "requests.json") as List).single["answer"], _notJson);
      expect(find.textContaining("The model's answer is in the file too."), findsOneWidget);
      expect(
        find.descendant(of: find.byType(SendToDevelopersSheet), matching: find.textContaining("categories")),
        findsNothing,
      );
    });

    testWidgets('an error that the developers cannot help with offers no report', (tester) async {
      await openScan(tester);
      answers.add(http.Response(jsonEncode({"error": {"message": "Quota exceeded"}}), 429));
      await sendInVain(tester);
      expect(sendFailed, findsNothing);
      expect(
        [
          for (AiErrorKind kind in AiErrorKind.values)
            if (receiptErrorForDevelopers(AiException(kind))) kind,
        ],
        [AiErrorKind.malformedAnswer, AiErrorKind.blocked, AiErrorKind.rejected],
      );
    });

    testWidgets('nothing of it is stored', (tester) async {
      await openScan(tester);
      await send(tester);
      String settings = jsonEncode(appStateSettings);
      Set<String> preferences = global.sharedPreferences.getKeys();
      Future<int> writes() => dbRun(tester, () async =>
          (await db.customSelect("SELECT total_changes() AS n").getSingle()).read<int>("n"));
      int before = await writes();
      await openDiagnostics(tester);
      await tap(tester, find.byKey(const ValueKey("diagnostics-understood")));
      await tap(tester, find.byKey(const ValueKey("diagnostics-save-file")));
      await settleIo(tester, until: () async => delivery.sent.isNotEmpty);
      await tap(tester, find.byKey(const ValueKey("diagnostics-done")));
      Navigator.of(tester.element(find.byType(ReceiptReviewPage))).pop();
      await settle(tester);
      expect(find.byType(ReceiptReviewPage), findsNothing);
      expect(jsonEncode(appStateSettings), settings);
      expect(global.sharedPreferences.getKeys(), preferences);
      expect(await writes(), before);
    });

    for (double scale in [1.0, 1.5]) {
      testWidgets('the menu and the page fit 360 dp at text scale $scale', (tester) async {
        await openScan(tester, textScale: scale);
        await send(tester);
        await tap(tester, find.byIcon(Icons.more_vert_rounded));
        Rect entry = tester.getRect(find.text("Send to the Developers"));
        expect(entry.left, greaterThanOrEqualTo(0));
        expect(entry.right, lessThanOrEqualTo(360));
        expect(tester.takeException(), isNull);
        await tap(tester, find.text("Send to the Developers"));
        expect(tester.takeException(), isNull);
        for (String key in [
          "diagnostics-warning",
          "diagnostics-never-included",
          "diagnostics-acknowledgement",
          "diagnostics-send-by-mail",
          "diagnostics-save-plain-file",
          "diagnostics-cancel",
        ]) {
          Finder part = find.byKey(ValueKey(key));
          await tester.ensureVisible(part);
          await settle(tester);
          Rect box = tester.getRect(part);
          expect(box.left, greaterThanOrEqualTo(0), reason: key);
          expect(box.right, lessThanOrEqualTo(360), reason: key);
        }
        expect(tester.takeException(), isNull);
      });

      testWidgets('a failed scan and its page fit 360 dp at text scale $scale', (tester) async {
        await openScan(tester, textScale: scale);
        answers.add(_answer('{"is_receipt": false, "lines": []}'));
        await sendInVain(tester);
        Rect other = tester.getRect(find.text("Pick Another Photo"));
        Rect link = tester.getRect(find.text("Send to the Developers"));
        expect(link.top, greaterThanOrEqualTo(other.bottom));
        expect(link.left, other.left);
        expect(link.right, lessThanOrEqualTo(360));
        await tap(tester, sendFailed);
        await tester.ensureVisible(find.byKey(const ValueKey("diagnostics-save-plain-file")));
        await settle(tester);
        expect(tester.takeException(), isNull);
      });
    }
  });
}
