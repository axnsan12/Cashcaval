import 'dart:async';
import 'dart:convert';

import 'package:budget/pages/aiSettingsPage.dart';
import 'package:budget/pages/promptPreviewPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/defaultPreferences.dart';
import 'package:budget/pages/aiProviderPage.dart';
import 'package:budget/struct/ai/aiClient.dart';
import 'package:budget/struct/ai/aiProvider.dart';
import 'package:budget/struct/ai/geminiClient.dart';
import 'package:budget/struct/ai/aiModels.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/ai/aiSettings.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/askAiSheet.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sliding_sheet/sliding_sheet.dart';

import 'helpers/app_harness.dart';
import 'helpers/widget_harness.dart';

// An invented key. The screens must never show it in full.
const String testKey = "fake-gemini-secret-6789";

class FakeSecretStore implements SecretStore {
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

// Records the HTTP calls of the app's Gemini client and answers each with `respond`.
class FakeGemini {
  FakeGemini() {
    geminiClient = GeminiClient(
        httpClient: () => MockClient((request) async {
              requests.add(request);
              return respond(request);
            }));
  }

  final List<http.Request> requests = [];
  http.Response Function(http.Request request) respond =
      (_) => http.Response('{"candidates": []}', 200);
}

Uint8List bytes(int length, int seed) =>
    Uint8List.fromList([for (int i = 0; i < length; i++) (i * 7 + seed) % 256]);

const Map<String, Object?> receiptSchema = {
  "type": "OBJECT",
  "properties": {
    "merchant": {"type": "STRING"},
    "total": {"type": "NUMBER"},
  },
};

AiRequest receiptRequest(
        {bool categories = true, String model = "gemini-flash-latest"}) =>
    AiRequest(
      purpose: AiPurpose.receipt,
      instructions: "You read shop receipts.\n"
          "Return one entry per printed line that has an amount.",
      data: [if (categories) "Categories: Groceries, Household, Pets"],
      dataLabels: [if (categories) "Category names"],
      attachments: [
        AiAttachment(
            name: "receipt-1.jpg",
            mimeType: "image/jpeg",
            bytes: bytes(4200, 1),
            width: 1600,
            height: 2900),
        AiAttachment(
            name: "receipt-2.jpg",
            mimeType: "image/jpeg",
            bytes: bytes(1800, 2),
            width: 1600,
            height: 1100),
      ],
      responseSchema: receiptSchema,
      model: model,
      temperature: 0.1,
    );

AiRequest statementTemplateRequest() => AiRequest(
      purpose: AiPurpose.statementTemplate,
      instructions: "Describe the layout of this bank statement's table.",
      data: ["Currency: EUR"],
      attachments: [
        AiAttachment(
            name: "statement.pdf",
            mimeType: "application/pdf",
            bytes: bytes(3000, 3)),
      ],
      responseSchema: {"type": "OBJECT"},
      model: "gemini-flash-latest",
    );

AiRequest scanTemplateRequest() => AiRequest(
      purpose: AiPurpose.scanTemplate,
      instructions: "Describe the row format of this app's transaction list.",
      data: [
        "Currency: RON",
        "Today\nCORNER SHOP −73,40\nCard payment · 12:31\nRIVERSIDE CAFE −18,25",
      ],
      dataLabels: ["Account", "Sample rows (digits masked)"],
      model: "gemini-flash-latest",
    );

AiRequest reconcileRequest() => AiRequest(
      purpose: AiPurpose.reconcileRows,
      instructions: "Pair the rows below. Answer with row IDs only.",
      data: ["A1 day+0 −23.40 MERCHANT-1", "B7 day+2 −23.40 MERCHANT-1", ""],
      model: "gemini-pro-latest",
    );

// Returns every text part and every attachment of the encoded body, as strings, sorted.
List<String> bodyTexts(Map<String, Object?> body) => [
      for (Map part in (body["systemInstruction"] as Map)["parts"] as List)
        part["text"] as String,
      for (Map content in body["contents"] as List)
        for (Map part in content["parts"] as List)
          if (part.containsKey("text")) part["text"] as String,
    ]..sort();

List<String> bodyAttachments(Map<String, Object?> body) => [
      for (Map content in body["contents"] as List)
        for (Map part in content["parts"] as List)
          if (part.containsKey("inlineData"))
            (part["inlineData"] as Map)["mimeType"] +
                ":" +
                (part["inlineData"] as Map)["data"],
    ]..sort();

List<String> previewTexts(WidgetTester tester) => [
      for (PromptSentText widget
          in tester.widgetList<PromptSentText>(find.byType(PromptSentText)))
        widget.text
    ]..sort();

List<String> previewAttachments(WidgetTester tester) => [
      for (PromptPreviewAttachmentRow row in tester
          .widgetList<PromptPreviewAttachmentRow>(
              find.byType(PromptPreviewAttachmentRow)))
        row.attachment.mimeType + ":" + base64Encode(row.attachment.bytes)
    ]..sort();

void phone(WidgetTester tester, {double height = 1600}) {
  tester.view.physicalSize = Size(360, height);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

// Opens `sheet` on a page of its own, or as the page with `isPage`, and returns what it popped once
// `act` is done.
Future<Object?> runSheet(
  WidgetTester tester,
  Widget sheet, {
  required Future<void> Function() act,
  double textScale = 1,
  bool isPage = false,
}) async {
  Object? result;
  bool popped = false;
  await pumpApp(
    tester,
    Builder(
      builder: (context) => Scaffold(
        body: TextButton(
          onPressed: () async {
            result = await Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => isPage ? sheet : scrolling(sheet),
            ));
            popped = true;
          },
          child: Text("open"),
        ),
      ),
    ),
    textScale: textScale,
  );
  await tester.tap(find.text("open"));
  await tester.pumpAndSettle();
  await act();
  await tester.pumpAndSettle();
  expect(popped, isTrue, reason: "the sheet did not close");
  return result;
}

void main() {
  late FakeSecretStore store;
  late FakeGemini gemini;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await initializeDateFormatting("en");
    await loadAppFonts();
  });

  setUp(() async {
    await loadTestSettings();
    await global.sharedPreferences.clear();
    linkedAiProviders = {};
    store = FakeSecretStore();
    secretStore = store;
    gemini = FakeGemini();
  });

  group('Prompt Preview', () {
    for (MapEntry<String, AiRequest Function()> kind in {
      "receipt": receiptRequest,
      "statement template": statementTemplateRequest,
      "scan template": scanTemplateRequest,
      "suggestions for unmatched rows": reconcileRequest,
    }.entries) {
      testWidgets(
          'shows every text part and attachment of the encoded body, and nothing else: '
          '${kind.key}', (tester) async {
        phone(tester, height: 4000);
        AiRequest request = kind.value();
        Map<String, Object?> body = GeminiClient.encodeBody(request);
        await pumpApp(tester, scrolling(PromptPreviewContent(request: request)));
        expect(previewTexts(tester), bodyTexts(body));
        expect(previewAttachments(tester), bodyAttachments(body));
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('lists each attachment with its type, size and pixel size',
        (tester) async {
      phone(tester, height: 3000);
      await pumpApp(
          tester, scrolling(PromptPreviewContent(request: receiptRequest())));
      expect(find.text("receipt-1.jpg"), findsOneWidget);
      expect(find.text("image/jpeg · 1600 × 2900 px · 4\u00A0KB as sent"),
          findsOneWidget);
      expect(attachmentDescription(receiptRequest().attachments.first),
          contains("1600 × 2900 px"));
      expect(formatByteSize(4200), "4\u00A0KB");
      expect(formatByteSize(980), "980\u00A0B");
      expect(formatByteSize(1258291), "1.2\u00A0MB");
      expect(find.text("Category names"), findsOneWidget);
      // The schema stays folded until the user opens it.
      expect(find.textContaining('"merchant"'), findsNothing);
      await tester.tap(find.text("Show the JSON schema"));
      await tester.pump();
      expect(find.textContaining('"merchant"'), findsOneWidget);
    });

    testWidgets('says None when there are no attachments', (tester) async {
      phone(tester, height: 3000);
      await pumpApp(tester,
          scrolling(PromptPreviewContent(request: scanTemplateRequest())));
      expect(find.text("None"), findsOneWidget);
      expect(find.byType(PromptPreviewAttachmentRow), findsNothing);
      expect(find.text("Plain text"), findsOneWidget);
    });

    test('Copy Text holds every part', () {
      AiRequest request = receiptRequest();
      String text = promptPreviewText(request);
      expect(text, contains(request.instructions));
      for (String part in request.data) {
        expect(text, contains(part));
      }
      for (AiAttachment attachment in request.attachments) {
        expect(text, contains(attachment.name));
      }
      expect(text, contains('"merchant"'));
    });

    testWidgets('Copy Text copies the request; Send pops true', (tester) async {
      phone(tester);
      List<String> copied = [];
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == "Clipboard.setData") {
          copied.add((call.arguments as Map)["text"] as String);
        }
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null));
      AiRequest request = receiptRequest();
      Object? result = await runSheet(
        tester,
        PromptPreviewPage(request: request, sendLabel: "Send"),
        isPage: true,
        act: () async {
          await tester.tap(find.text("Copy Text"));
          await tester.pump(const Duration(seconds: 4));
          expect(copied, [promptPreviewText(request)]);
          await tester.tap(find.text("Send"));
        },
      );
      expect(result, isTrue);
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('fits a phone at text scale 2', (tester) async {
      phone(tester, height: 900);
      await pumpApp(
          tester,
          PromptPreviewPage(
              request: receiptRequest(), sendLabel: "Agree and Send"),
          textScale: 2);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text("Copy Text"), findsOneWidget);
      expect(find.text("Agree and Send"), findsOneWidget);
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -3000));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });

  group('Ask AI sheet', () {
    // The requests the sheet sent, and what answers them.
    late List<AiRequest> asked;
    late AiSend<Object?> answer;

    setUp(() {
      appStateSettings[geminiModelSetting] = "gemini-flash-latest";
      asked = [];
      answer = (_, __) async => "answer";
    });

    Future<Object?> send(
        AiRequest request, AiCancellation cancellation) {
      asked.add(request);
      return answer(request, cancellation);
    }

    AskAiSheet sheet({bool offerDontAskAgain = false}) => AskAiSheet(
          buildRequest: (options, model) => receiptRequest(
              categories: options["categories"] ?? true, model: model),
          send: send,
          askingTitle: "Reading receipt",
          askingDescription: "Nothing is saved yet.",
          failedTitle: "Couldn't scan the receipt",
          subtitle: "Read the receipt with your Gemini key",
          instructionsSummary: "How to read lines, discounts and deposits",
          attachmentsNote: "Resized to 1600 px, no location data",
          options: [
            AiSendOption(
              key: "categories",
              title: "Share category names",
              description: "To suggest a category per line",
            ),
          ],
          offerDontAskAgain: offerDontAskAgain,
        );

    testWidgets('lists what is sent and asks for consent on the first use',
        (tester) async {
      phone(tester);
      store.values[geminiApiKeySecret] = testKey;
      Object? result = await runSheet(tester, sheet(), act: () async {
        expect(find.text("Ask AI"), findsOneWidget);
        expect(find.text("2 images"), findsOneWidget);
        expect(
            find.textContaining("Resized to 1600 px, no location data"),
            findsOneWidget);
        expect(find.text("Cashcaval's instructions"), findsOneWidget);
        expect(find.text("How to read lines, discounts and deposits"),
            findsOneWidget);
        expect(find.text("Category names"), findsOneWidget);
        expect(find.text("Gemini · gemini-flash-latest"), findsOneWidget);
        expect(find.text(
            "Asked once for receipts with Gemini on this device. Change it in AI settings."), findsOneWidget);
        expect(find.text("Send"), findsNothing);
        // The sheet sends nothing before Send.
        expect(asked, isEmpty);
        await tester.tap(find.text("Agree and Send"));
      });
      expect((result as AiAnswer).value, "answer");
      expect(asked.single, same(result.request));
      expect(hasAiConsent(AiPurpose.receipt), isTrue);
      expect(hasAiConsent(AiPurpose.scanTemplate), isFalse);

      // The client sends exactly the request the sheet showed.
      gemini.respond = (_) => http.Response(
          jsonEncode({
            "candidates": [
              {
                "content": {
                  "parts": [
                    {"text": '{"total": 84.2}'}
                  ]
                },
                "finishReason": "STOP"
              }
            ]
          }),
          200);
      await tester.runAsync(() => geminiClient.send(asked.single));
      expect(gemini.requests, hasLength(1));
      expect(jsonDecode(gemini.requests.single.body),
          jsonDecode(jsonEncode(GeminiClient.encodeBody(receiptRequest()))));
    });

    testWidgets('after consent, Send is a plain Send', (tester) async {
      phone(tester);
      store.values[geminiApiKeySecret] = testKey;
      await tester.runAsync(
          () => setAiConsent(AiPurpose.receipt, true));
      Object? result = await runSheet(tester, sheet(), act: () async {
        expect(find.text(
            "Asked once for receipts with Gemini on this device. Change it in AI settings."), findsNothing);
        expect(find.text("Agree and Send"), findsNothing);
        await tester.tap(find.text("Send"));
      });
      expect(result, isA<AiAnswer>());
    });

    testWidgets('Cancel sends nothing and records no consent', (tester) async {
      phone(tester);
      store.values[geminiApiKeySecret] = testKey;
      Object? result = await runSheet(tester, sheet(), act: () async {
        await tester.tap(find.text("Cancel"));
      });
      expect(result, isNull);
      expect(hasAiConsent(AiPurpose.receipt), isFalse);
      expect(asked, isEmpty);
    });

    testWidgets('an option rebuilds the request that is listed and sent',
        (tester) async {
      phone(tester);
      store.values[geminiApiKeySecret] = testKey;
      Object? result = await runSheet(tester, sheet(), act: () async {
        expect(find.text("Category names"), findsOneWidget);
        await tester.tap(find.text("Share category names"));
        await tester.pump();
        expect(find.text("Category names"), findsNothing);
        await tester.tap(find.text("Agree and Send"));
      });
      expect((result as AiAnswer).request.data, isEmpty);
    });

    testWidgets('See prompt shows the same request, and Send there sends it',
        (tester) async {
      phone(tester);
      store.values[geminiApiKeySecret] = testKey;
      Object? result = await runSheet(tester, sheet(), act: () async {
        await tester.tap(find.text("Share category names"));
        await tester.pump();
        await tester.tapOnText(find.textRange.ofSubstring("See prompt"));
        await tester.pumpAndSettle();
        expect(find.byType(PromptPreviewContent), findsOneWidget);
        expect(previewTexts(tester),
            bodyTexts(GeminiClient.encodeBody(receiptRequest(categories: false))));
        await tester.tap(find.text("Agree and Send").last);
        await tester.pumpAndSettle();
      });
      expect((result as AiAnswer).request.data, isEmpty);
      expect(hasAiConsent(AiPurpose.receipt), isTrue);
    });

    testWidgets('without a key, the sheet offers to add one instead of Send',
        (tester) async {
      phone(tester);
      Object? result = await runSheet(tester, sheet(), act: () async {
        expect(find.byKey(ValueKey("gemini-no-key")), findsOneWidget);
        expect(find.text("Add Key"), findsOneWidget);
        expect(find.text("Agree and Send"), findsNothing);
        await tester.tap(find.text("Cancel"));
      });
      expect(result, isNull);
    });

    testWidgets('Don\'t ask again skips the sheet for that kind afterwards',
        (tester) async {
      phone(tester);
      store.values[geminiApiKeySecret] = testKey;
      await runSheet(tester, sheet(offerDontAskAgain: true), act: () async {
        await tester.tap(find.text("Don't ask again for receipts"));
        await tester.pump();
        await tester.tap(find.text("Agree and Send"));
      });
      expect(isAiSheetSkipped(AiPurpose.receipt), isTrue);
      expect(isAiSheetSkipped(AiPurpose.scanTemplate), isFalse);
    });

    testWidgets('fits a phone at text scale 2', (tester) async {
      phone(tester, height: 2400);
      store.values[geminiApiKeySecret] = testKey;
      Object? result = await runSheet(tester, sheet(offerDontAskAgain: true),
          textScale: 2, act: () async {
        expect(tester.takeException(), isNull);
        await tester.tap(find.text("Agree and Send"));
      });
      expect(result, isA<AiAnswer>());
    });

    testWidgets(
        'after a failure the sheet is as it was before Send, with the error, and Send works again',
        (tester) async {
      phone(tester);
      store.values[geminiApiKeySecret] = testKey;
      answer = (_, __) async =>
          throw const AiException(AiErrorKind.unavailable);
      Object? result = await runSheet(tester, sheet(offerDontAskAgain: true),
          act: () async {
        await tester.tap(find.text("Share category names"));
        await tester.tap(find.text("Don't ask again for receipts"));
        await tester.pump();
        await tester.tap(find.text("Agree and Send"));
        await tester.pumpAndSettle();

        expect(asked, hasLength(1));
        expect(find.text("Ask AI"), findsOneWidget);
        expect(find.text("Couldn't scan the receipt"), findsOneWidget);
        expect(find.text("Gemini didn't answer. Try again later."), findsOneWidget);
        expect(find.text("2 images"), findsOneWidget);
        expect(find.text("Category names"), findsNothing);
        expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);
        expect(isAiSheetSkipped(AiPurpose.receipt), isFalse,
            reason: "the box counts once a request succeeds");

        answer = (_, __) async => "second";
        await tester.tap(find.text("Send"));
        await tester.pump();
        expect(find.byKey(const ValueKey("gemini-error")), findsNothing);
      });
      expect((result as AiAnswer).value, "second");
      expect(asked, hasLength(2));
      expect(asked.last, same(asked.first));
      expect(isAiSheetSkipped(AiPurpose.receipt), isTrue);
    });

    testWidgets('an error that the settings fix opens them, and the sheet takes up the changes',
        (tester) async {
      phone(tester);
      store.values[geminiApiKeySecret] = testKey;
      answer = (_, __) async =>
          throw const AiException(AiErrorKind.keyRejected);
      Object? result = await runSheet(tester, sheet(), act: () async {
        await tester.tap(find.text("Agree and Send"));
        await tester.pumpAndSettle();
        await tester.tap(find.text("Open AI Settings"));
        await tester.pumpAndSettle();
        expect(find.byType(AiSettingsPage), findsOneWidget);
        store.values.remove(geminiApiKeySecret);
        Navigator.of(tester.element(find.byType(AiSettingsPage))).pop();
        await tester.pumpAndSettle();
        expect(find.text("Add Key"), findsOneWidget);
        await tester.tap(find.text("Cancel"));
      });
      expect(result, isNull);
    });

    testWidgets('a key that is gone by the time of Send shows the Add Key state',
        (tester) async {
      phone(tester);
      store.values[geminiApiKeySecret] = testKey;
      answer = (_, __) async {
        store.values.remove(geminiApiKeySecret);
        throw const AiException(AiErrorKind.noKey);
      };
      await runSheet(tester, sheet(), act: () async {
        await tester.tap(find.text("Agree and Send"));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey("gemini-error")), findsNothing);
        expect(find.byKey(const ValueKey("gemini-no-key")), findsOneWidget);
        expect(find.text("Add Key"), findsOneWidget);
        await tester.tap(find.text("Cancel"));
      });
    });

    testWidgets('while a request runs, the sheet says so, then that it is slow, and Cancel stops it',
        (tester) async {
      phone(tester);
      store.values[geminiApiKeySecret] = testKey;
      late AiCancellation cancellation;
      Completer<Object?> late = Completer();
      answer = (_, c) {
        cancellation = c;
        return late.future;
      };
      Object? result = await runSheet(tester, sheet(), act: () async {
        await tester.tap(find.text("Agree and Send"));
        await tester.pump();
        expect(find.text("Reading Receipt"), findsOneWidget);
        expect(find.byType(LinearProgressIndicator), findsOneWidget);
        Finder first = find.text("Nothing is saved yet.").hitTestable();
        Finder slow = find.textContaining("taking longer than usual").hitTestable();
        expect(first, findsOneWidget);
        expect(slow, findsNothing);
        expect(find.text("Agree and Send"), findsNothing);
        double height = tester.getSize(find.byType(AskAiSheet)).height;
        Finder elapsed = find.byKey(const ValueKey("gemini-elapsed"));
        await tester.pump(const Duration(milliseconds: 2900));
        expect(elapsed, findsNothing);
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump();
        expect(find.descendant(of: elapsed, matching: find.text("3\u00A0s")),
            findsOneWidget);
        expect(first, findsOneWidget);
        await tester.pump(const Duration(seconds: 12));
        await tester.pump();
        expect(find.text("15\u00A0s"), findsOneWidget);
        expect(first, findsNothing);
        expect(slow, findsOneWidget);
        expect(tester.getSize(find.byType(AskAiSheet)).height, height);

        await tester.tap(find.byKey(const ValueKey("gemini-cancel-asking")));
        await tester.pump();
        await tester.pump();
        expect(cancellation.isCancelled, isTrue);
        expect(find.text("Ask AI"), findsOneWidget);
        expect(find.text("2 images"), findsOneWidget);
        expect(find.byKey(const ValueKey("gemini-error")), findsNothing);

        // The answer that arrives later doesn't close the sheet.
        late.complete("late");
        await tester.pumpAndSettle();
        expect(find.text("Ask AI"), findsOneWidget);

        // The next request counts from the start.
        Completer<Object?> second = Completer();
        answer = (_, __) => second.future;
        await tester.tap(find.text("Send"));
        await tester.pump(const Duration(seconds: 1));
        expect(elapsed, findsNothing);
        await tester.pump(const Duration(seconds: 3));
        await tester.pump();
        expect(find.text("4\u00A0s"), findsOneWidget);
        second.complete("second");
      });
      expect((result as AiAnswer).value, "second");
    });

    for (double scale in [1.0, 1.5]) {
      testWidgets('a busy model shows when the next try starts at text scale $scale', (tester) async {
        phone(tester);
        store.values[geminiApiKeySecret] = testKey;
        late AiCancellation cancellation;
        Completer<Object?> pending = Completer();
        answer = (_, c) {
          cancellation = c;
          return pending.future;
        };
        Object? result = await runSheet(tester, sheet(), textScale: scale, act: () async {
          await tester.tap(find.text("Agree and Send"));
          await tester.pump(const Duration(seconds: 2));
          double height = tester.getSize(find.byType(AskAiSheet)).height;
          Finder first = find.text("Nothing is saved yet.").hitTestable();
          expect(first, findsOneWidget);

          cancellation.waiting.value =
              const AiWait(length: Duration(milliseconds: 107600), nextTry: 4, tries: 4);
          await tester.pump();
          expect(find.text("Gemini is busy.\nTrying again in 1:48 · try 4 of 4").hitTestable(),
              findsOneWidget);
          expect(first, findsNothing);
          await tester.pump(const Duration(seconds: 5));
          await tester.pump();
          Finder later = find.text("Gemini is busy.\nTrying again in 1:43 · try 4 of 4");
          expect(later.hitTestable(), findsOneWidget);
          expect(tester.getRect(later).right, lessThanOrEqualTo(360));
          expect(tester.getSize(find.byType(AskAiSheet)).height, height);
          for (int i = 0; i < 44; i++) await tester.pump(const Duration(seconds: 1));
          expect(find.text("Gemini is busy.\nTrying again in 59\u00A0s · try 4 of 4").hitTestable(), findsOneWidget);
          expect(tester.takeException(), isNull);

          // The next try runs.
          cancellation.waiting.value = null;
          await tester.pump();
          expect(find.textContaining("The model is taking longer than usual.").hitTestable(), findsOneWidget);
          expect(find.textContaining("Trying again").hitTestable(), findsNothing);
          pending.complete("answer");
        });
        expect((result as AiAnswer).value, "answer");
      });
    }

    for (double scale in [1.0, 1.5]) {
      testWidgets('the elapsed seconds fit beside the title at text scale $scale',
          (tester) async {
        phone(tester);
        store.values[geminiApiKeySecret] = testKey;
        Completer<Object?> pending = Completer();
        answer = (_, __) => pending.future;
        await runSheet(tester, sheet(), textScale: scale, act: () async {
          await tester.tap(find.text("Agree and Send"));
          await tester.pump(const Duration(seconds: 119));
          await tester.pump();
          expect(tester.takeException(), isNull);
          Rect title = tester.getRect(find.text("Reading Receipt"));
          Rect elapsed = tester.getRect(find.text("119\u00A0s"));
          expect(elapsed.left, greaterThanOrEqualTo(title.right));
          // Its right edge is the progress bar's.
          expect(elapsed.right,
              closeTo(tester.getRect(find.byType(LinearProgressIndicator)).right, 1));
          expect(elapsed.top, greaterThanOrEqualTo(title.top));
          expect(elapsed.bottom, lessThanOrEqualTo(title.bottom));
          pending.complete("answer");
        });
      });
    }

    testWidgets('Cancel is the only way out while a request runs on a wide screen', (tester) async {
      tester.view.physicalSize = Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      store.values[geminiApiKeySecret] = testKey;
      Completer<Object?> pending = Completer();
      answer = (_, __) => pending.future;
      await runSheet(tester, sheet(), act: () async {
        // The close button that every sheet has on a wide screen.
        expect(find.byType(IconButton), findsOneWidget);
        await tester.tap(find.text("Agree and Send"));
        await tester.pump(const Duration(seconds: 119));
        await tester.pump();
        expect(find.byType(IconButton), findsNothing);
        expect(tester.getRect(find.text("119\u00A0s")).right,
            closeTo(tester.getRect(find.byType(LinearProgressIndicator)).right, 1));
        await tester.tap(find.text("Cancel"));
        await tester.pumpAndSettle();
        expect(find.text("Send"), findsOneWidget);
        expect(find.byType(IconButton), findsOneWidget);
        await tester.tap(find.byType(IconButton));
      });
    });

    testWidgets('the Model row picks another model for this request and keeps the default',
        (tester) async {
      phone(tester);
      store.values[geminiApiKeySecret] = testKey;
      answer = (_, __) async =>
          throw const AiException(AiErrorKind.unavailable);
      Object? result = await runSheet(tester, sheet(), act: () async {
        await tester.tap(find.text("Share category names"));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey("gemini-send-model")));
        await tester.pumpAndSettle();
        expect(find.text("For this request only. AI settings hold the default."),
            findsOneWidget);
        await tester.tap(
            find.byKey(const ValueKey("gemini-model-gemini-flash-lite-latest")));
        await tester.pumpAndSettle();
        expect(find.byType(AiModelSheet), findsNothing);
        expect(find.text("Gemini · gemini-flash-lite-latest"), findsOneWidget);
        expect(find.text("Category names"), findsNothing);

        // The pick holds after a failure too.
        await tester.tap(find.text("Agree and Send"));
        await tester.pumpAndSettle();
        expect(find.text("Gemini · gemini-flash-lite-latest"), findsOneWidget);
        answer = (_, __) async => "second";
        await tester.tap(find.text("Send"));
      });
      expect((result as AiAnswer).request.model, "gemini-flash-lite-latest");
      expect(asked.map((request) => request.model).toSet(),
          {"gemini-flash-lite-latest"});
      expect(asked.first.data, isEmpty);
      expect(currentGeminiModel(), "gemini-flash-latest");
    });

    testWidgets('a model the key does not offer leads to the model list', (tester) async {
      phone(tester);
      store.values[geminiApiKeySecret] = testKey;
      answer = (_, __) async =>
          throw const AiException(AiErrorKind.modelNotFound);
      await runSheet(tester, sheet(), act: () async {
        await tester.tap(find.text("Agree and Send"));
        await tester.pumpAndSettle();
        expect(find.text("Gemini doesn't offer the model gemini-flash-latest to "
            "this key. Pick another model."), findsOneWidget);
        await tester.tap(find.text("Pick Another Model"));
        await tester.pumpAndSettle();
        expect(find.byType(AiModelSheet), findsOneWidget);
        await tester.tap(
            find.byKey(const ValueKey("gemini-model-gemini-flash-lite-latest")));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey("gemini-error")), findsNothing);
        await tester.tap(find.text("Cancel"));
      });
    });

    group('opened as a sheet', () {
      Object? result;
      late bool closed;

      Future<void> open(WidgetTester tester,
          {Size size = const Size(360, 1200)}) async {
        phone(tester);
        tester.view.physicalSize = size;
        store.values[geminiApiKeySecret] = testKey;
        closed = false;
        await pumpApp(
          tester,
          Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  result = await askAi<Object?>(
                    context,
                    buildRequest: (_, model) => receiptRequest(model: model),
                    send: send,
                    askingTitle: "Reading receipt",
                    askingDescription: "Nothing is saved yet.",
                    offerDontAskAgain: true,
                  );
                  closed = true;
                },
                child: Text("open"),
              ),
            ),
          ),
        );
        await tester.tap(find.text("open"));
        await tester.pumpAndSettle();
      }

      // Pumps frames without waiting for the progress bar, which never settles.
      Future<void> frames(WidgetTester tester) async {
        for (int i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
      }

      testWidgets('a tap outside leaves a running request alone, and Back cancels it',
          (tester) async {
        Completer<Object?> pending = Completer();
        late AiCancellation cancellation;
        answer = (_, c) {
          cancellation = c;
          return pending.future;
        };
        await open(tester);
        await tester.tap(find.text("Agree and Send"));
        await frames(tester);
        expect(find.text("Reading Receipt"), findsOneWidget);

        await tester.tapAt(const Offset(180, 40));
        await frames(tester);
        expect(closed, isFalse);
        expect(find.text("Reading Receipt"), findsOneWidget);
        await tester.drag(find.text("Reading Receipt"), const Offset(0, 300));
        await frames(tester);
        expect(closed, isFalse);
        expect(find.text("Reading Receipt"), findsOneWidget);
        expect(cancellation.isCancelled, isFalse);

        await tester.binding.handlePopRoute();
        await frames(tester);
        expect(cancellation.isCancelled, isTrue);
        expect(closed, isFalse);
        expect(find.text("Ask AI"), findsOneWidget);
        expect(find.text("2 images"), findsOneWidget);
        // The sheet grew back to its full height, with its buttons on the screen.
        await tester.pumpAndSettle();
        expect(tester.getRect(find.text("Send")).bottom, lessThan(1200));

        // Without a request on its way, a tap outside closes the sheet as before.
        await tester.tapAt(const Offset(180, 40));
        await tester.pumpAndSettle();
        expect(closed, isTrue);
        expect(result, isNull);
      });

      // Whether the whole sheet, down to its buttons, is on the screen.
      void expectButtonsShown(WidgetTester tester, String label) {
        double height = tester.view.physicalSize.height;
        expect(tester.getRect(find.text(label)).bottom, lessThan(height));
      }

      for (double scale in [1.0, 1.3]) {
        testWidgets('opens with its buttons above the system navigation bar at text scale $scale',
            (tester) async {
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 48);
          tester.view.padding = const FakeViewPadding(top: 24, bottom: 48);
          await open(tester, size: const Size(360, 800));
          double bottom = tester.getRect(find.widgetWithText(Button, "Agree and Send")).bottom;
          expect(bottom, lessThanOrEqualTo(800 - 48));
          expect(tester.getRect(find.text("Ask AI")).top, greaterThan(24));
          await tester.tap(find.text("Cancel"));
          await tester.pumpAndSettle();
          expect(closed, isTrue);
        });
      }

      testWidgets('the buttons stay in sight while a list higher than the screen scrolls above them',
          (tester) async {
        tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 48);
        tester.view.padding = const FakeViewPadding(top: 24, bottom: 48);
        await open(tester, size: const Size(360, 420));
        Rect button() => tester.getRect(find.widgetWithText(Button, "Agree and Send"));
        Rect opened = button();
        expect(opened.bottom, lessThanOrEqualTo(420 - 48));
        // The end of the list, which the buttons don't cover once the sheet is scrolled.
        Finder end = find.byType(Checkbox);
        expect(tester.getRect(end).bottom, greaterThan(opened.top));
        for (int i = 0; i < 3; i++) {
          await tester.dragFrom(const Offset(180, 250), const Offset(0, -200));
          await tester.pumpAndSettle();
        }
        expect(button(), opened);
        expect(tester.getRect(end).bottom, lessThanOrEqualTo(opened.top));
        await tester.tap(find.text("Cancel"));
        await tester.pumpAndSettle();
        expect(closed, isTrue);
      });

      testWidgets('a sheet that ends at the wrong height after an error corrects itself',
          (tester) async {
        answer = (_, __) async =>
            throw const AiException(AiErrorKind.quota);
        await open(tester, size: const Size(322, 700));
        await tester.drag(find.text("Ask AI"), const Offset(0, -400));
        await tester.pumpAndSettle();
        await tester.tap(find.text("Agree and Send"));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        SheetController sheet =
            SheetController.of(tester.element(find.text("Ask AI")))!;
        sheet.snapToExtent(0.6, clamp: false);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(sheet.state!.isExpanded, isFalse);
        await frames(tester);
        await tester.pumpAndSettle();
        expect(sheet.state!.isExpanded, isTrue);
        expectButtonsShown(tester, "Send");
        await tester.tap(find.text("Cancel"));
        await tester.pumpAndSettle();
        expect(closed, isTrue);
      });

      for (String end in ["Cancel", "Cancel once it is slow", "an error"]) {
        testWidgets('after $end the buttons are on the screen of a tall phone', (tester) async {
          Completer<Object?> pending = Completer();
          answer = (_, __) => pending.future;
          await open(tester, size: const Size(390, 844));
          await tester.drag(find.text("Ask AI"), const Offset(0, -400));
          await tester.pumpAndSettle();
          await tester.tap(find.text("Agree and Send"));
          await frames(tester);
          expectButtonsShown(tester, "Cancel");
          if (end != "Cancel") {
            await tester.pump(aiSlowAfter);
            await frames(tester);
            expectButtonsShown(tester, "Cancel");
          }

          if (end == "an error") {
            pending.completeError(const AiException(AiErrorKind.quota));
          } else {
            await tester.tap(find.text("Cancel"));
          }
          await tester.pump();
          await tester.pumpAndSettle();
          expectButtonsShown(tester, "Send");
          expect(tester.getRect(find.text("Ask AI")).top, greaterThan(0));
          await tester.tap(find.text("Cancel"));
          await tester.pumpAndSettle();
          expect(closed, isTrue);
        });
      }

      // Opens a page with a text field over the sheet, as a tap on a notification does, and types in it.
      Future<void> cover(WidgetTester tester) async {
        navigatorKey.currentState!.push(MaterialPageRoute(
          builder: (_) => Scaffold(
            appBar: AppBar(title: Text("On top")),
            body: TextField(),
          ),
        ));
        await frames(tester);
        await tester.enterText(find.byType(TextField), "typed");
        await tester.pump();
      }

      testWidgets('an answer that comes while another page covers the sheet waits for it',
          (tester) async {
        Completer<Object?> pending = Completer();
        answer = (_, __) => pending.future;
        await open(tester);
        await tester.tap(find.text("Agree and Send"));
        await frames(tester);
        await cover(tester);

        pending.complete("answer");
        await frames(tester);
        expect(find.text("On top"), findsOneWidget);
        expect(find.text("typed"), findsOneWidget);
        expect(closed, isFalse, reason: "what follows would open over the page");

        navigatorKey.currentState!.pop();
        await tester.pumpAndSettle();
        expect(find.text("On top"), findsNothing);
        expect(find.text("Reading Receipt"), findsNothing);
        expect(closed, isTrue);
        expect((result as AiAnswer).value, "answer");
      });

      testWidgets('a failure while another page covers the sheet leaves the page alone',
          (tester) async {
        Completer<Object?> pending = Completer();
        answer = (_, __) => pending.future;
        await open(tester);
        await tester.tap(find.text("Agree and Send"));
        await frames(tester);
        await cover(tester);

        pending.completeError(const AiException(AiErrorKind.network));
        await frames(tester);
        expect(find.text("typed"), findsOneWidget);
        expect(closed, isFalse);

        navigatorKey.currentState!.pop();
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey("gemini-error")), findsOneWidget);
        expectButtonsShown(tester, "Send");
        await tester.tap(find.text("Cancel"));
        await tester.pumpAndSettle();
        expect(closed, isTrue);
        expect(result, isNull);
      });

      testWidgets('picking a model after an error leaves no gap under the buttons', (tester) async {
        answer = (_, __) async =>
            throw const AiException(AiErrorKind.quota);
        await open(tester);
        double gap() => 1200 - tester.getRect(find.text("Cancel").last).bottom;
        await tester.tap(find.text("Agree and Send"));
        await tester.pumpAndSettle();
        double before = gap();
        await tester.tap(find.byKey(const ValueKey("gemini-send-model")));
        await tester.pumpAndSettle();
        await tester.tap(
            find.byKey(const ValueKey("gemini-model-gemini-flash-lite-latest")));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey("gemini-error")), findsNothing);
        expect(gap(), closeTo(before, 1));
        await tester.tap(find.text("Cancel"));
        await tester.pumpAndSettle();
      });

      testWidgets('with Don\'t ask again, the request goes out at once, and a failure shows the sheet',
          (tester) async {
        await tester.runAsync(() async {
          await setAiConsent(AiPurpose.receipt, true);
          await setAiSheetSkipped(AiPurpose.receipt, true);
        });
        answer = (_, __) async =>
            throw const AiException(AiErrorKind.network);
        await open(tester);
        expect(asked, hasLength(1));
        expect(closed, isFalse);
        expect(find.byKey(const ValueKey("gemini-error")), findsOneWidget);
        expect(find.text("2 images"), findsOneWidget);
        expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);

        answer = (_, __) async => "second";
        await tester.tap(find.text("Send"));
        await tester.pumpAndSettle();
        expect(closed, isTrue);
        expect((result as AiAnswer).value, "second");
        expect(isAiSheetSkipped(AiPurpose.receipt), isTrue);
      });
    });

    for (double scale in [1.0, 1.5]) {
      testWidgets('the error fits a 360 dp screen at text scale $scale', (tester) async {
        phone(tester, height: 2400);
        store.values[geminiApiKeySecret] = testKey;
        answer = (_, __) async =>
            throw AiException(AiErrorKind.quota, limitEnds: DateTime(2026, 12, 31, 10));
        await runSheet(tester, sheet(), textScale: scale, act: () async {
          await tester.tap(find.text("Agree and Send"));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          Rect card = tester.getRect(find.byKey(const ValueKey("gemini-error")));
          Rect action =
              tester.getRect(find.byKey(const ValueKey("gemini-error-action")));
          expect(card.left, greaterThanOrEqualTo(0));
          expect(card.right, lessThanOrEqualTo(360));
          expect(action.right, lessThanOrEqualTo(card.right));
          expect(card.bottom, lessThan(tester.getRect(find.text("2 images")).top));
          await tester.tap(find.text("Cancel"));
        });
      });
    }
  });

  group('AI settings', () {
    Future<void> pumpSettings(WidgetTester tester,
        {double textScale = 1}) async {
      phone(tester);
      await pumpApp(tester, scrolling(AiSettings()), textScale: textScale);
      await tester.pumpAndSettle();
    }

    // Shows the page of Gemini's key.
    Future<void> pumpGeminiKey(WidgetTester tester, {double textScale = 1}) async {
      phone(tester);
      await pumpApp(tester, scrolling(AiProviderSettings(provider: AiProvider.gemini)),
          textScale: textScale);
      await tester.pumpAndSettle();
    }

    testWidgets('without a key: Add Key, and no Test or Clear', (tester) async {
      await pumpGeminiKey(tester);
      expect(find.text("Not set"), findsOneWidget);
      expect(find.text("Add Key"), findsOneWidget);
      expect(find.text("Test Key"), findsNothing);
      expect(find.text("Clear Key"), findsNothing);
      await pumpSettings(tester);
      expect(find.text("Not set"), findsNWidgets(2));
      expect(find.text("Gemini · gemini-flash-lite-latest"), findsOneWidget);
      expect(find.text("Cashcaval asks before the first request of each kind."), findsOneWidget);
    });

    testWidgets('Attach Receipt Photos sets how each scan starts', (tester) async {
      await pumpSettings(tester);
      expect(appStateSettings["receiptScanAttachPhoto"], isTrue);
      expect(find.textContaining("starts with Attach the Photo on"), findsOneWidget);
      await tester.tap(find.text("Attach Receipt Photos"));
      await tester.pumpAndSettle();
      expect(appStateSettings["receiptScanAttachPhoto"], isFalse);
      expect(find.textContaining("starts with Attach the Photo off"), findsOneWidget);
    });

    testWidgets('a saved key shows masked, with Replace, Test Key and Clear',
        (tester) async {
      store.values[geminiApiKeySecret] = testKey;
      await pumpGeminiKey(tester);
      expect(find.text("••••••••6789"), findsOneWidget);
      expect(find.textContaining(testKey), findsNothing);
      expect(find.textContaining("fake-gemini"), findsNothing);
      expect(find.text("Replace Key"), findsOneWidget);
      expect(find.text("Test Key"), findsOneWidget);
      expect(find.text("Clear Key"), findsOneWidget);
      expect(gemini.requests, isEmpty);
    });

    testWidgets('Test Key checks the model and says the key works',
        (tester) async {
      store.values[geminiApiKeySecret] = testKey;
      gemini.respond = (_) => http.Response(
          jsonEncode({"name": "models/gemini-flash-lite-latest"}), 200);
      await pumpGeminiKey(tester);
      await tester.tap(find.text("Test Key"));
      await tester.runAsync(pumpEventQueue);
      await tester.pumpAndSettle();
      expect(find.text("The key works with gemini-flash-lite-latest."), findsOneWidget);
      expect(gemini.requests.single.method, "GET");
      expect(gemini.requests.single.headers["x-goog-api-key"], testKey);
    });

    testWidgets('Test Key explains a billing refusal', (tester) async {
      store.values[geminiApiKeySecret] = testKey;
      gemini.respond = (_) => http.Response("{}", 402);
      await pumpGeminiKey(tester);
      await tester.tap(find.text("Test Key"));
      await tester.runAsync(pumpEventQueue);
      await tester.pumpAndSettle();
      expect(find.text(
          "Gemini refused: this project has prepaid billing and no credit left."), findsOneWidget);
    });

    testWidgets('Clear asks first, then removes the key', (tester) async {
      store.values[geminiApiKeySecret] = testKey;
      await pumpGeminiKey(tester);
      await tester.tap(find.text("Clear Key"));
      await tester.pumpAndSettle();
      expect(find.textContaining("removes the key from this device"), findsOneWidget);
      await tester.tap(find.text("Cancel"));
      await tester.pumpAndSettle();
      expect(store.values[geminiApiKeySecret], testKey);

      await tester.tap(find.text("Clear Key"));
      await tester.pumpAndSettle();
      await tester.tap(find.text("Clear Key").last);
      await tester.pumpAndSettle();
      expect(store.values.containsKey(geminiApiKeySecret), isFalse);
      expect(find.text("Not set"), findsOneWidget);
    });

    testWidgets('the key sheet saves the trimmed key in the secret store only',
        (tester) async {
      phone(tester);
      Object? result =
          await runSheet(tester, AiKeySheet(provider: AiProvider.gemini), act: () async {
        await tester.enterText(
            find.descendant(
                of: find.byKey(ValueKey("gemini-key-input")),
                matching: find.byType(EditableText)),
            "  " + testKey + " \n");
        await tester.pump();
        await tester.tap(find.text("Save"));
      });
      expect(result, isTrue);
      expect(store.values[geminiApiKeySecret], testKey);
      expect(jsonEncode(appStateSettings), isNot(contains(testKey)));
      expect(global.sharedPreferences.getString("userSettings") ?? "",
          isNot(contains(testKey)));
    });

    // The body of Gemini's answer that lists `ids`.
    String modelList(List<String> ids) => jsonEncode({
          "models": [
            for (String id in ids)
              {
                "name": "models/" + id,
                "displayName": "Name of " + id,
                "supportedGenerationMethods": ["generateContent"],
              },
          ]
        });

    // Lets the mocked HTTP call finish.
    Future<void> settle(WidgetTester tester) async {
      await tester.runAsync(pumpEventQueue);
      await tester.pumpAndSettle();
    }

    List<String> shownModels(WidgetTester tester) => [
          for (Element element in find
              .byWidgetPredicate((w) =>
                  w is Tappable &&
                  w.key is ValueKey<String> &&
                  (w.key as ValueKey<String>).value.startsWith("gemini-model-"))
              .evaluate())
            (element.widget.key as ValueKey<String>)
                .value
                .substring("gemini-model-".length),
        ];

    testWidgets('the model sheet returns a suggested, loaded or typed model',
        (tester) async {
      phone(tester);
      store.values[geminiApiKeySecret] = testKey;
      gemini.respond =
          (_) => http.Response(modelList(["gemini-pro-latest"]), 200);
      Widget modelSheet() =>
          AiModelSheet(hasKey: true, current: currentGeminiModel());
      Object? picked = await runSheet(tester, modelSheet(), act: () async {
        await tester.tap(find.byKey(ValueKey("gemini-model-gemini-flash-latest")));
      });
      expect(picked, "gemini-flash-latest");

      picked = await runSheet(tester, modelSheet(), act: () async {
        await tester.tap(find.text("Load Models for This Key"));
        await settle(tester);
        await tester.tap(find.text("gemini-pro-latest"));
      });
      expect(picked, "gemini-pro-latest");

      picked = await runSheet(tester, modelSheet(), act: () async {
        await tester.enterText(
            find.descendant(
                of: find.byKey(ValueKey("gemini-model-input")),
                matching: find.byType(EditableText)),
            "models/gemini-custom-001");
        await tester.pump();
        await tester.tap(find.text("Use Model"));
      });
      expect(picked, "gemini-custom-001");
    });

    testWidgets('the decision model has a row and a list of its own', (tester) async {
      store.values[geminiApiKeySecret] = testKey;
      await pumpSettings(tester);
      Finder row = find.byKey(ValueKey("gemini-decision-model-row"));
      expect(find.descendant(of: row, matching: find.text("Gemini · gemini-decision-2")), findsOneWidget);
      gemini.respond = (_) => http.Response(
          jsonEncode({
            "models": [
              {
                "name": "models/gemini-4-helium",
                "supportedGenerationMethods": ["generateContent"],
              },
              {
                "name": "models/gemini-decision-3",
                "supportedGenerationMethods": ["createDecision"],
              },
            ],
          }),
          200);
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(shownModels(tester), ["gemini-decision-2", "gemini-decision-1"]);
      await tester.tap(find.text("Load Models for This Key"));
      await settle(tester);
      expect(shownModels(tester), ["gemini-decision-2", "gemini-decision-3"]);
      await tester.tap(find.byKey(ValueKey("gemini-model-gemini-decision-3")));
      await tester.pumpAndSettle();
      expect(currentModelOf(AiModelKind.decision), "gemini-decision-3");
      expect(currentGeminiModel(), defaultGeminiModel, reason: "the text model stays");

      // The text model's list has no decision model.
      await tester.tap(find.byKey(ValueKey("gemini-model-row")));
      await tester.pumpAndSettle();
      expect(shownModels(tester), ["gemini-flash-lite-latest", "gemini-4-helium"]);
      await tester.tap(find.byKey(ValueKey("gemini-model-gemini-4-helium")));
      await tester.pumpAndSettle();
      expect(currentModelOf(AiModelKind.decision), "gemini-decision-3");
    });

    testWidgets('a model list from before decision models offers the known ones', (tester) async {
      phone(tester);
      store.values[geminiApiKeySecret] = testKey;
      gemini.respond = (_) => http.Response(modelList(["gemini-4-helium"]), 200);
      await tester.runAsync(loadGeminiModels);
      await runSheet(
          tester,
          AiModelSheet(
              hasKey: true, current: defaultDecisionModel, kind: AiModelKind.decision),
          act: () async {
        expect(find.text("Decision Model"), findsOneWidget);
        expect(shownModels(tester), ["gemini-decision-2", "gemini-decision-1"]);
        expect(find.byKey(ValueKey("gemini-refresh-models")), findsOneWidget);
        await tester.tap(find.text("gemini-decision-1"));
      });
    });

    testWidgets('a picked model shows on the page and holds after a restart',
        (tester) async {
      store.values[geminiApiKeySecret] = testKey;
      await pumpSettings(tester);
      gemini.respond = (_) => http.Response(modelList(["gemini-4-helium"]), 200);
      await tester.tap(find.byKey(ValueKey("gemini-model-row")));
      await tester.pumpAndSettle();
      await tester.tap(find.text("Load Models for This Key"));
      await settle(tester);
      await tester.tap(find.byKey(ValueKey("gemini-model-gemini-4-helium")));
      await tester.pumpAndSettle();
      expect(find.byType(AiModelSheet), findsNothing);
      expect(find.text("Gemini · gemini-4-helium"), findsOneWidget);
      expect(currentGeminiModel(), "gemini-4-helium");
      Map<String, dynamic> next =
          (await tester.runAsync<Map<String, dynamic>>(getUserSettings))!;
      expect(currentGeminiModel(next), "gemini-4-helium");
    });

    testWidgets(
        'the loaded list is there the next time, refreshes on request, and goes with the key',
        (tester) async {
      phone(tester);
      store.values[geminiApiKeySecret] = testKey;
      AiModelSheet modelSheet() =>
          AiModelSheet(hasKey: true, current: "gemini-3.8-flash");
      gemini.respond = (_) =>
          http.Response(modelList(["gemini-3.8-flash", "gemini-4-helium"]), 200);
      await runSheet(tester, modelSheet(), act: () async {
        expect(find.byKey(ValueKey("gemini-refresh-models")), findsNothing);
        await tester.tap(find.text("Load Models for This Key"));
        await settle(tester);
        await tester.tap(find.text("gemini-4-helium"));
      });
      expect(gemini.requests, hasLength(1));

      await runSheet(tester, modelSheet(), act: () async {
        expect(gemini.requests, hasLength(1), reason: "read from the device");
        expect(shownModels(tester),
            ["gemini-flash-lite-latest", "gemini-4-helium", "gemini-3.8-flash"]);
        expect(find.text("Name of gemini-4-helium"), findsOneWidget);
        expect(find.textContaining("List loaded on"), findsOneWidget);
        expect(find.text("Load Models for This Key"), findsNothing);

        // A refresh that fails keeps the list.
        gemini.respond = (_) => http.Response("{}", 503);
        await tester.tap(find.byKey(ValueKey("gemini-refresh-models")));
        await settle(tester);
        expect(find.byKey(ValueKey("gemini-models-error")), findsOneWidget);
        expect(find.text("gemini-4-helium"), findsOneWidget);

        gemini.respond =
            (_) => http.Response(modelList(["gemini-5-neon"]), 200);
        await tester.tap(find.byKey(ValueKey("gemini-refresh-models")));
        await settle(tester);
        expect(find.byKey(ValueKey("gemini-models-error")), findsNothing);
        // The model in use stays on the list when Gemini no longer names it.
        expect(shownModels(tester),
            ["gemini-3.8-flash", "gemini-flash-lite-latest", "gemini-5-neon"]);
        await tester.tap(find.text("gemini-5-neon"));
      });

      // The list lives outside the settings, which backups and sync carry.
      expect(jsonEncode(appStateSettings), isNot(contains("gemini-5-neon")));
      expect(savedGeminiModels()!.models.single.id, "gemini-5-neon");
      await tester.runAsync(() => saveGeminiKey(testKey));
      expect(savedGeminiModels(), isNotNull, reason: "the same key again");
      await tester.runAsync(() => saveGeminiKey("fake-gemini-other-1111"));
      expect(savedGeminiModels(), isNull);
    });

    for (double scale in [1.0, 1.5]) {
      testWidgets('the model list fits a 360 dp screen at text scale $scale',
          (tester) async {
        phone(tester, height: 2400);
        store.values[geminiApiKeySecret] = testKey;
        gemini.respond = (_) => http.Response(
            modelList([
              "gemini-2.5-flash-native-audio-preview-12-2025",
              "gemini-3.8-live-extended-thinking",
            ]),
            200);
        await tester.runAsync(loadGeminiModels);
        await runSheet(
            tester, AiModelSheet(hasKey: true, current: "gemini-4-helium"),
            textScale: scale, act: () async {
          expect(tester.takeException(), isNull);
          Rect line = tester.getRect(find.textContaining("List loaded on"));
          Rect refresh =
              tester.getRect(find.byKey(ValueKey("gemini-refresh-models")));
          expect(line.right, lessThanOrEqualTo(refresh.left));
          expect(refresh.right, lessThanOrEqualTo(360));
          expect((line.center.dy - refresh.center.dy).abs(), lessThan(2));
          await tester.tap(find.text("gemini-4-helium"));
        });
      });
    }

    testWidgets('consent shows per kind and can be withdrawn', (tester) async {
      await tester.runAsync(() async {
        await setAiConsent(AiPurpose.receipt, true,
            now: DateTime(2026, 12, 18));
        await setAiSheetSkipped(AiPurpose.receipt, true);
      });
      await pumpSettings(tester);
      expect(find.text("Cashcaval asks before the first request of each kind."), findsNothing);
      expect(find.text("Receipts · Gemini"), findsOneWidget);
      expect(find.text("Ask before sending receipts · Gemini"), findsOneWidget);
      await tester.tap(find.text("Withdraw"));
      await tester.pumpAndSettle();
      expect(hasAiConsent(AiPurpose.receipt), isFalse);
      expect(isAiSheetSkipped(AiPurpose.receipt), isFalse);
      expect(find.text("Cashcaval asks before the first request of each kind."), findsOneWidget);
    });

    Rect buttonRect(WidgetTester tester, String label) => tester.getRect(find
        .ancestor(of: find.text(label), matching: find.byType(Button))
        .first);

    testWidgets('the key buttons share one row and one height at text scale 1.3',
        (tester) async {
      store.values[geminiApiKeySecret] = testKey;
      await pumpGeminiKey(tester, textScale: 1.3);
      expect(tester.takeException(), isNull);
      Rect replace = buttonRect(tester, "Replace Key");
      Rect test = buttonRect(tester, "Test Key");
      Rect clear = buttonRect(tester, "Clear Key");
      expect(test.top, replace.top);
      expect(clear.top, replace.top);
      expect(test.height, replace.height);
      expect(clear.height, replace.height);
    });

    testWidgets('fits a phone at text scale 2', (tester) async {
      store.values[geminiApiKeySecret] = testKey;
      await tester.runAsync(
          () => setAiConsent(AiPurpose.receipt, true));
      await pumpSettings(tester, textScale: 2);
      expect(tester.takeException(), isNull);
      expect(find.text("Withdraw"), findsOneWidget);
      await pumpGeminiKey(tester, textScale: 2);
      expect(tester.takeException(), isNull);
      // The key buttons stack once three labels can't share a row.
      expect(buttonRect(tester, "Replace Key").bottom,
          lessThanOrEqualTo(buttonRect(tester, "Test Key").top));
      expect(buttonRect(tester, "Test Key").bottom,
          lessThanOrEqualTo(buttonRect(tester, "Clear Key").top));
    });

    test('consent and skipped sheets stay with the device', () {
      expect(deviceSettingsKeys, contains(geminiConsentSetting));
      expect(deviceSettingsKeys, contains(geminiSheetSkippedSetting));
      Map<String, dynamic> device = {
        geminiConsentSetting: {"receipt": "2026-12-18T10:00:00.000"},
        geminiSheetSkippedSetting: [],
      };
      Map<String, dynamic> backup = {
        geminiConsentSetting: {"scanTemplate": "2026-01-01T10:00:00.000"},
        geminiSheetSkippedSetting: ["scanTemplate"],
        geminiModelSetting: "gemini-pro-latest",
      };
      Map<String, dynamic> restored = settingsAfterRestore(device, backup);
      expect(restored[geminiConsentSetting], device[geminiConsentSetting]);
      expect(restored[geminiSheetSkippedSetting], isEmpty);
      expect(restored[geminiModelSetting], "gemini-pro-latest");
    });

    test('a model picked on this device survives a restore and the first sync', () async {
      for (Map<String, dynamic> other in [
        // A Cashew backup, a device that kept the default, and one with another model.
        <String, dynamic>{"theme": "light"},
        <String, dynamic>{"theme": "light", geminiModelSetting: ""},
        <String, dynamic>{"theme": "light", geminiModelSetting: "gemini-2.0-flash"},
      ]) {
        await loadTestSettings({
          geminiModelSetting: "gemini-4-helium",
          geminiDecisionModelSetting: "gemini-decision-1",
        });
        Map<String, dynamic> restored = settingsAfterRestore(appStateSettings, other);
        expect(currentGeminiModel(restored), "gemini-4-helium");
        expect(currentModelOf(AiModelKind.decision, restored), "gemini-decision-1");
        await restoreSyncedSettings(jsonEncode({...await getDefaultPreferences(), ...other}));
        expect(currentGeminiModel(), "gemini-4-helium");
        expect(currentModelOf(AiModelKind.decision), "gemini-decision-1");
      }

      // A device without a pick of its own takes the other one's.
      await loadTestSettings();
      Map<String, dynamic> other = {geminiModelSetting: "gemini-4-helium"};
      expect(currentGeminiModel(settingsAfterRestore(appStateSettings, other)),
          "gemini-4-helium");
      await restoreSyncedSettings(jsonEncode({...await getDefaultPreferences(), ...other}));
      expect(currentGeminiModel(), "gemini-4-helium");
    });

    test('models go by the default, then the number, then the ID', () {
      List<String> sorted(List<String> ids) => [
            for (AiModelInfo model
                in sortGeminiModels([for (String id in ids) AiModelInfo(id: id)]))
              model.id
          ];
      expect(
        sorted([
          "gemma-4-27b-it",
          "gemini-flash-latest",
          "gemini-2.5-flash",
          "gemini-3-flash-preview",
          "gemini-4-neon",
          "gemini-helium",
          "gemini-3.10-flash",
          "gemini-3.8-flash",
          "gemini-embedding-2",
          "gemini-4-helium",
          "gemini-flash-lite-latest",
          "gemini-3.8-flash-tts",
        ]),
        [
          "gemini-flash-lite-latest",
          "gemini-4-helium",
          "gemini-4-neon",
          "gemini-3.10-flash",
          "gemini-3.8-flash",
          "gemini-3.8-flash-tts",
          "gemini-3-flash-preview",
          "gemini-2.5-flash",
          "gemini-embedding-2",
          "gemini-flash-latest",
          "gemini-helium",
          "gemma-4-27b-it",
        ],
      );
      expect(sorted(["gemini-4-neon"]), ["gemini-flash-lite-latest", "gemini-4-neon"]);
    });

    test('the key is masked to its last four characters', () {
      expect(maskAiKey(testKey), "••••••••6789");
      expect(maskAiKey("abc"), "•••");
    });
  });
}
