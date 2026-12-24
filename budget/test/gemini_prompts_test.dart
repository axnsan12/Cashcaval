import 'dart:typed_data';

import 'package:budget/pages/geminiPromptsPage.dart';
import 'package:budget/pages/geminiSettingsPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/gemini/geminiClient.dart';
import 'package:budget/struct/gemini/geminiPrompts.dart';
import 'package:budget/struct/gemini/geminiRequest.dart';
import 'package:budget/struct/receiptScan.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/askGeminiSheet.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/saveBottomButton.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// The Ask Gemini sheet's summary of the built-in receipt prompt, as the scan passes it.
const String receiptSummary = "Read the receipt's lines, amounts and categories";

// An invented prompt.
const String customPrompt =
    "Read the receipt and return its lines as JSON, with the shop's name in merchant.";

class MemorySecretStore implements SecretStore {
  @override
  Future<String?> read(String key) async => null;

  @override
  Future<void> write(String key, String? value) async {}
}

GeminiRequest receiptRequest() => buildReceiptRequest(
      dayFirst: true,
      [
        GeminiAttachment(
          name: "receipt-1.jpg",
          mimeType: "image/jpeg",
          bytes: Uint8List.fromList([1, 2, 3]),
        ),
      ],
      model: "gemini-flash-lite-latest",
    );

// Opens the editor of the receipt prompt from a page with an "open" button.
Future<void> openReceiptPrompt(WidgetTester tester,
    {double textScale = 1}) async {
  await pumpAndOpen(
    tester,
    (context) => Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => GeminiPromptPage(purpose: GeminiPurpose.receipt))),
    textScale: textScale,
  );
}

TextEditingController promptField(WidgetTester tester) => tester
    .widget<TextField>(find.descendant(
        of: find.byKey(const ValueKey("gemini-prompt-input")),
        matching: find.byType(TextField)))
    .controller!;

bool resetDisabled(WidgetTester tester) => tester
    .widget<Button>(find.byKey(const ValueKey("gemini-prompt-reset")))
    .disabled;

bool saveDisabled(WidgetTester tester) => tester
    .widget<SaveBottomButton>(find.byKey(const ValueKey("gemini-prompt-save")))
    .disabled;

final Finder saveButton = find.descendant(
    of: find.byKey(const ValueKey("gemini-prompt-save")),
    matching: find.byType(Button));

void main() {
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
    secretStore = MemorySecretStore();
  });

  group('Prompt lookup', () {
    test('returns the built-in prompt when the user has none', () {
      expect(appStateSettings[geminiPromptsSetting], isEmpty);
      expect(geminiPrompt(GeminiPurpose.receipt), receiptInstructions);
      expect(isGeminiPromptCustom(GeminiPurpose.receipt), isFalse);
      expect(customGeminiPrompt(GeminiPurpose.receipt), isNull);
    });

    test('returns the user\'s own prompt once saved, trimmed', () async {
      await setGeminiPrompt(GeminiPurpose.receipt, "  " + customPrompt + "\n");
      expect(geminiPrompt(GeminiPurpose.receipt), customPrompt);
      expect(isGeminiPromptCustom(GeminiPurpose.receipt), isTrue);
      expect(appStateSettings[geminiPromptsSetting], {"receipt": customPrompt});
    });

    test('reads the prompt from a given settings map', () {
      Map<String, dynamic> settings = {
        geminiPromptsSetting: {"receipt": customPrompt},
      };
      expect(geminiPrompt(GeminiPurpose.receipt, settings), customPrompt);
      expect(geminiPrompt(GeminiPurpose.receipt, {}), receiptInstructions);
      // A blank value counts as no prompt of the user's own.
      expect(
          geminiPrompt(GeminiPurpose.receipt, {
            geminiPromptsSetting: {"receipt": "  "},
          }),
          receiptInstructions);
    });

    test('reset returns to the built-in prompt', () async {
      await setGeminiPrompt(GeminiPurpose.receipt, customPrompt);
      await resetGeminiPrompt(GeminiPurpose.receipt);
      expect(geminiPrompt(GeminiPurpose.receipt), receiptInstructions);
      expect(isGeminiPromptCustom(GeminiPurpose.receipt), isFalse);
      expect(appStateSettings[geminiPromptsSetting], isEmpty);
    });

    test('an empty prompt or the built-in text saves as no prompt of the user\'s own',
        () async {
      await setGeminiPrompt(GeminiPurpose.receipt, customPrompt);
      await setGeminiPrompt(GeminiPurpose.receipt, "   ");
      expect(isGeminiPromptCustom(GeminiPurpose.receipt), isFalse);

      await setGeminiPrompt(GeminiPurpose.receipt, customPrompt);
      await setGeminiPrompt(
          GeminiPurpose.receipt, "\n" + receiptInstructions.trim() + "  ");
      expect(isGeminiPromptCustom(GeminiPurpose.receipt), isFalse);
      expect(geminiPrompt(GeminiPurpose.receipt), receiptInstructions);
    });

    test('the receipt request sends the prompt the lookup returns', () async {
      expect(receiptRequest().instructions, receiptInstructions);
      await setGeminiPrompt(GeminiPurpose.receipt, customPrompt);
      GeminiRequest request = receiptRequest();
      expect(request.instructions, customPrompt);
      Map<String, Object?> body = GeminiClient.encodeBody(request);
      expect((body["systemInstruction"] as Map)["parts"][0]["text"],
          customPrompt);
    });

    test('every built-in prompt has its own kind of request, name and description',
        () {
      Set<GeminiPurpose> purposes = {
        for (BuiltInGeminiPrompt prompt in builtInGeminiPrompts) prompt.purpose
      };
      expect(purposes.length, builtInGeminiPrompts.length);
      for (BuiltInGeminiPrompt prompt in builtInGeminiPrompts) {
        expect(prompt.text.trim(), isNotEmpty);
        expect(builtInGeminiPrompt(prompt.purpose), same(prompt));
      }
    });

    test('a kind of request without a built-in prompt has no prompt to look up',
        () {
      Iterable<GeminiPurpose> without = GeminiPurpose.values.where(
          (purpose) => !builtInGeminiPrompts.any((prompt) => prompt.purpose == purpose));
      for (GeminiPurpose purpose in without) {
        expect(builtInGeminiPrompt(purpose), isNull);
        expect(() => geminiPrompt(purpose), throwsArgumentError);
      }
    });

    test('the prompts travel with backups and settings sync', () {
      expect(deviceSettingsKeys, isNot(contains(geminiPromptsSetting)));
      expect(restoreKeepsDeviceKeys, isNot(contains(geminiPromptsSetting)));
      Map<String, dynamic> restored = settingsAfterRestore(
        {geminiPromptsSetting: {}},
        {
          geminiPromptsSetting: {"receipt": customPrompt},
        },
      );
      expect(restored[geminiPromptsSetting], {"receipt": customPrompt});
    });
  });

  group('Gemini Prompts page', () {
    testWidgets('lists each prompt with its name, description and source',
        (tester) async {
      phoneScreen(tester, width: 360);
      await pumpExternalApp(tester, GeminiPromptsPage());
      expect(find.text("Prompts"), findsWidgets);
      expect(
          find.text("Reads the shop, date, lines and amounts from receipt "
              "photos, and picks a category for each line.\nBuilt-in prompt"),
          findsOneWidget);
      expect(find.text("Receipt Scan"), findsOneWidget);
    });

    testWidgets('shows a prompt of the user\'s own as theirs', (tester) async {
      phoneScreen(tester, width: 360);
      await setGeminiPrompt(GeminiPurpose.receipt, customPrompt);
      await pumpExternalApp(tester, GeminiPromptsPage());
      expect(find.textContaining("Your own prompt"), findsOneWidget);
      // The other built-in prompts are left as they are.
      expect(find.textContaining("Built-in prompt"),
          findsNWidgets(builtInGeminiPrompts.length - 1));
      expect(
        find.descendant(
          of: find.ancestor(
            of: find.text("Receipt Scan"),
            matching: find.byType(ListTile),
          ),
          matching: find.textContaining("Built-in prompt"),
        ),
        findsNothing,
      );
    });

    testWidgets('the editor starts from the prompt that is sent; Save keeps an edit',
        (tester) async {
      phoneScreen(tester, width: 360);
      await openReceiptPrompt(tester);
      expect(promptField(tester).text, receiptInstructions);
      expect(saveDisabled(tester), isTrue);
      expect(resetDisabled(tester), isTrue);

      await tester.enterText(
          find.descendant(
              of: find.byKey(const ValueKey("gemini-prompt-input")),
              matching: find.byType(TextField)),
          customPrompt);
      await tester.pump();
      expect(saveDisabled(tester), isFalse);
      await tester.tap(saveButton);
      await settle(tester);

      expect(find.byType(GeminiPromptPage), findsNothing);
      expect(geminiPrompt(GeminiPurpose.receipt), customPrompt);
    });

    testWidgets('an emptied prompt saves as the built-in one', (tester) async {
      phoneScreen(tester, width: 360);
      await setGeminiPrompt(GeminiPurpose.receipt, customPrompt);
      await openReceiptPrompt(tester);
      expect(promptField(tester).text, customPrompt);
      await tester.enterText(
          find.descendant(
              of: find.byKey(const ValueKey("gemini-prompt-input")),
              matching: find.byType(TextField)),
          "");
      await tester.pump();
      await tester.tap(saveButton);
      await settle(tester);
      expect(isGeminiPromptCustom(GeminiPurpose.receipt), isFalse);
    });

    testWidgets('Reset to Built-in asks first, then restores the built-in prompt',
        (tester) async {
      phoneScreen(tester, width: 360);
      await setGeminiPrompt(GeminiPurpose.receipt, customPrompt);
      await openReceiptPrompt(tester);
      expect(resetDisabled(tester), isFalse);

      await tester.tap(find.byKey(const ValueKey("gemini-prompt-reset")));
      await settle(tester);
      expect(find.text("Reset this prompt?"), findsOneWidget);
      await tester.tap(find.text("Cancel"));
      await settle(tester);
      expect(geminiPrompt(GeminiPurpose.receipt), customPrompt);

      await tester.tap(find.byKey(const ValueKey("gemini-prompt-reset")));
      await settle(tester);
      await tester.tap(find.text("Reset"));
      await settle(tester);
      expect(isGeminiPromptCustom(GeminiPurpose.receipt), isFalse);
      expect(promptField(tester).text, receiptInstructions);
      expect(resetDisabled(tester), isTrue);
      expect(saveDisabled(tester), isTrue);
    });

    testWidgets('leaving with an unsaved edit asks to discard it', (tester) async {
      phoneScreen(tester, width: 360);
      await openReceiptPrompt(tester);
      await tester.enterText(
          find.descendant(
              of: find.byKey(const ValueKey("gemini-prompt-input")),
              matching: find.byType(TextField)),
          customPrompt);
      await tester.pump();
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.text("Discard Changes?"), findsOneWidget);
      await tester.tap(find.text("Discard"));
      await settle(tester);
      expect(find.byType(GeminiPromptPage), findsNothing);
      expect(isGeminiPromptCustom(GeminiPurpose.receipt), isFalse);
    });

    for (double scale in [1.0, 1.3]) {
      testWidgets('the list fits a 360 dp phone at text scale $scale',
          (tester) async {
        phoneScreen(tester, width: 360, height: 800);
        await setGeminiPrompt(GeminiPurpose.receipt, customPrompt);
        await pumpExternalApp(tester, GeminiPromptsPage(), textScale: scale);
        expect(tester.takeException(), isNull);
        Rect row = tester.getRect(
            find.byKey(ValueKey("gemini-prompt-" + GeminiPurpose.receipt.name)));
        expect(row.left, greaterThanOrEqualTo(0));
        expect(row.right, lessThanOrEqualTo(360));
        Rect description = tester.getRect(find.textContaining("Your own prompt"));
        expect(description.right, lessThanOrEqualTo(360));
      });

      testWidgets('the editor fits a 360 dp phone at text scale $scale',
          (tester) async {
        phoneScreen(tester, width: 360, height: 800);
        await openReceiptPrompt(tester, textScale: scale);
        expect(tester.takeException(), isNull);
        Rect field =
            tester.getRect(find.byKey(const ValueKey("gemini-prompt-input")));
        expect(field.left, greaterThanOrEqualTo(0));
        expect(field.right, lessThanOrEqualTo(360));
        Rect save = tester.getRect(saveButton);
        expect(save.left, greaterThanOrEqualTo(0));
        expect(save.right, lessThanOrEqualTo(360));
        expect(save.bottom, lessThanOrEqualTo(800));
        // The reset button sits below the field, inside the screen's width.
        // A drag on the field scrolls the field, so the page jumps to its end instead.
        ScrollableState page = tester.state(find
            .ancestor(
                of: find.byKey(const ValueKey("gemini-prompt-input")),
                matching: find.byType(Scrollable))
            .first);
        page.position.jumpTo(page.position.maxScrollExtent);
        await settle(tester);
        expect(tester.takeException(), isNull);
        Rect reset =
            tester.getRect(find.byKey(const ValueKey("gemini-prompt-reset")));
        expect(reset.top,
            greaterThanOrEqualTo(tester.getRect(find.byKey(const ValueKey("gemini-prompt-input"))).bottom));
        expect(reset.left, greaterThanOrEqualTo(0));
        expect(reset.right, lessThanOrEqualTo(360));
      });
    }
  });

  group('Where the prompts show', () {
    testWidgets('Gemini settings opens the prompts and names the changed ones',
        (tester) async {
      phoneScreen(tester, width: 360);
      await pumpExternalApp(
          tester, Scaffold(body: SingleChildScrollView(child: GeminiSettings())));
      expect(find.text("What Cashcaval tells Gemini for each kind of request"),
          findsOneWidget);

      await setGeminiPrompt(GeminiPurpose.receipt, customPrompt);
      await pumpExternalApp(
          tester, Scaffold(body: SingleChildScrollView(child: GeminiSettings())));
      expect(find.text("Your own: Receipt Scan"), findsOneWidget);

      await tester.tap(find.descendant(
          of: find.byKey(const ValueKey("gemini-prompts-row")),
          matching: find.byType(SettingsContainer)));
      await settle(tester);
      expect(find.byType(GeminiPromptsPage), findsOneWidget);
    });

    testWidgets('the Ask Gemini sheet names a prompt of the user\'s own',
        (tester) async {
      phoneScreen(tester, width: 360);
      await pumpExternalApp(
          tester,
          Scaffold(
              body: GeminiSendList(
                  request: receiptRequest(),
                  instructionsSummary: receiptSummary)));
      expect(find.text("Cashcaval's instructions"), findsOneWidget);
      expect(find.text(receiptSummary), findsOneWidget);

      await setGeminiPrompt(GeminiPurpose.receipt, customPrompt);
      await pumpExternalApp(
          tester,
          Scaffold(
              body: GeminiSendList(
                  request: receiptRequest(),
                  instructionsSummary: receiptSummary)));
      expect(find.text("Your instructions"), findsOneWidget);
      expect(find.text("${customPrompt.length} characters"), findsOneWidget);
      expect(find.text("Cashcaval's instructions"), findsNothing);
    });
  });
}
