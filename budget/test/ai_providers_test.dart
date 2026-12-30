import 'dart:convert';

import 'package:budget/pages/aiProviderPage.dart';
import 'package:budget/pages/aiSettingsPage.dart';
import 'package:budget/pages/openRouterModelsPage.dart';
import 'package:budget/struct/ai/aiClient.dart';
import 'package:budget/struct/ai/aiProvider.dart';
import 'package:budget/struct/ai/aiProviders.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/ai/aiSettings.dart';
import 'package:budget/struct/ai/openRouterClient.dart';
import 'package:budget/struct/ai/openRouterModels.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/receiptScan.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/askAiSheet.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/navigationFramework.dart' show navigatorKey;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes/memory_secret_store.dart';
import 'helpers/app_harness.dart';
import 'helpers/settle_io.dart';
import 'helpers/widget_harness.dart';

// OpenRouter beside Gemini in the settings and on the Ask AI sheet (docs/features/ai-providers.md §3, §5).

// Invented keys. The screens must never show them in full.
const String geminiKey = "invented-gemini-1111";
const String openRouterKey = "invented-openrouter-2222";

const String freeReader = "openrouter:particle-ai/particle-1:free";
const String paidReader = "openrouter:particle-ai/particle-1";
const String freeDecider = "openrouter:respan/span-01-lite:free";

// A list as OpenRouter gives it, with models that can and can't answer.
String modelsBody() => jsonEncode({
      "data": [
        for (var (String id, String name, List<String> reads, List<String> takes, String price) in [
          ("maker/reader", "Maker: Reader", ["text", "image"], ["structured_outputs", "tools", "tool_choice", "temperature"], "0.0000003"),
          ("maker/reader:batch", "Maker: Reader (batch)", ["text", "image"], ["structured_outputs"], "0.0000001"),
          ("maker/router", "Router", ["text", "image"], ["structured_outputs"], "-1"),
          ("maker/blind", "Maker: Blind", ["text"], ["structured_outputs"], "0.0000001"),
          ("maker/mute", "Maker: Mute", ["text", "image"], ["structured_outputs"], "0.0000001"),
          ("maker/loose", "Maker: Loose", ["text", "image"], ["temperature"], "0.0000001"),
          ("particle-ai/particle-1:free", "Particle AI: Particle-1 (free)", ["text", "image"], ["structured_outputs", "tools", "tool_choice"], "0"),
        ])
          {
            "id": id,
            "name": name,
            "architecture": {"input_modalities": reads},
            "supported_parameters": takes,
            "pricing": {"prompt": price, "completion": price},
          },
      ],
    });

String decisionsBody() => jsonEncode({
      "data": [
        {
          "id": "maker/decider",
          "name": "Maker: Decider",
          "architecture": {"input_modalities": ["text"]},
          "supported_parameters": <String>[],
          "pricing": {"prompt": "0.0000001", "completion": "0"},
        },
      ],
    });

void main() {
  late MemorySecretStore store;
  late List<http.Request> sent;
  late http.Response Function(http.Request request) respond;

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
    SecretStore before = secretStore;
    OpenRouterClient client = openRouterClient;
    secretStore = store = MemorySecretStore();
    sent = [];
    respond = (request) => request.url.query.contains("decisions")
        ? http.Response(decisionsBody(), 200)
        : http.Response(modelsBody(), 200);
    openRouterClient = OpenRouterClient(
      httpClient: () => MockClient((request) async {
        sent.add(request);
        return respond(request);
      }),
      allowTraining: openRouterTrainingAllowed,
    );
    addTearDown(() {
      secretStore = before;
      openRouterClient = client;
      linkedAiProviders = {};
    });
  });

  void link({bool gemini = false, bool openRouter = false}) {
    if (gemini) store.values[geminiApiKeySecret] = geminiKey;
    if (openRouter) store.values[openRouterApiKeySecret] = openRouterKey;
  }

  void phone(WidgetTester tester, {double height = 2000}) {
    tester.view.physicalSize = Size(360, height);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  Future<void> show(WidgetTester tester, Widget child, {double textScale = 1}) async {
    phone(tester);
    await pumpApp(tester, scrolling(child), textScale: textScale);
    await settle(tester);
  }

  Button buttonOf(WidgetTester tester, String label) =>
      tester.widget<Button>(find.ancestor(of: find.text(label), matching: find.byType(Button)).last);

  group('the model that answers', () {
    for (var (String name, bool gemini, bool openRouter, String picked, String answers) in [
      ("Gemini alone", true, false, "", "gemini-flash-lite-latest"),
      ("OpenRouter alone", false, true, "", freeReader),
      ("both, nothing picked", true, true, "", "gemini-flash-lite-latest"),
      ("both, a model of OpenRouter picked", true, true, paidReader, paidReader),
      ("Gemini alone, a model of OpenRouter picked", true, false, paidReader, "gemini-flash-lite-latest"),
      ("OpenRouter alone, a model of Gemini picked", false, true, "gemini-flash-latest", freeReader),
    ]) {
      test(name, () async {
        link(gemini: gemini, openRouter: openRouter);
        await loadLinkedAiProviders();
        appStateSettings[geminiModelSetting] = picked;
        expect(currentModelOf(AiModelKind.text), answers);
        // The pick stays for when its provider is linked again.
        expect(pickedModelOf(AiModelKind.text), picked == "" ? null : picked);
      });
    }

    test('each kind has a provider of its own', () async {
      link(gemini: true, openRouter: true);
      await loadLinkedAiProviders();
      appStateSettings[geminiDecisionModelSetting] = freeDecider;
      expect(currentModelOf(AiModelKind.text), "gemini-flash-lite-latest");
      expect(currentModelOf(AiModelKind.decision), freeDecider);
    });

    test('the decision model beside a text model is of its provider', () async {
      link(gemini: true, openRouter: true);
      await loadLinkedAiProviders();
      String other = openRouterModel("google/gemini-decision-2");
      expect(decisionModelBeside(defaultGeminiModel), defaultDecisionModel);
      expect(decisionModelBeside(defaultGeminiModel, picked: "gemini-decision-1"), "gemini-decision-1");
      expect(decisionModelBeside(defaultGeminiModel, picked: other), defaultDecisionModel);
      expect(decisionModelBeside(freeReader), openRouterModel("respan/span-01-lite:free"));
      await setModelOf(AiModelKind.decision, other);
      expect(decisionModelBeside(freeReader), other);
      expect(decisionModelBeside(freeReader, picked: "gemini-decision-1"), other,
          reason: "a pick for the other provider gives way to the one of the AI settings");
    });

    test('with OpenRouter alone, decisions work at once and text waits for permission', () async {
      link(openRouter: true);
      await loadLinkedAiProviders();
      expect(currentModelOf(AiModelKind.decision), freeDecider);
      expect(aiModelNeedsTraining(freeDecider), isFalse);
      expect(aiModelNeedsTraining(freeReader), isTrue);
      expect(aiModelNeedsTraining(paidReader), isFalse);
      await setOpenRouterTrainingAllowed(true);
      expect(aiModelNeedsTraining(freeReader), isFalse);
    });
  });

  group('consent and keys', () {
    test('consent and a skipped sheet count for one provider', () async {
      // As earlier versions stored them.
      appStateSettings[geminiConsentSetting] = {"receipt": "2026-01-01T00:00:00.000"};
      appStateSettings[geminiSheetSkippedSetting] = ["receipt"];
      expect(hasAiConsent(AiPurpose.receipt), isTrue);
      expect(isAiSheetSkipped(AiPurpose.receipt), isTrue);
      expect(hasAiConsent(AiPurpose.receipt, provider: AiProvider.openRouter), isFalse);
      expect(isAiSheetSkipped(AiPurpose.receipt, provider: AiProvider.openRouter), isFalse);

      await setAiConsent(AiPurpose.receipt, true, provider: AiProvider.openRouter);
      expect(appStateSettings[geminiConsentSetting].keys, ["receipt", "openrouter.receipt"]);
      await setAiConsent(AiPurpose.receipt, false);
      expect(aiConsentedUses(), [(purpose: AiPurpose.receipt, provider: AiProvider.openRouter)]);
    });

    test('the key stays in the secret store, and another key drops the model list', () async {
      await saveAiKey(AiProvider.openRouter, " $openRouterKey ");
      expect(store.values[openRouterApiKeySecret], openRouterKey);
      expect(linkedAiProviders, {AiProvider.openRouter});
      await loadOpenRouterModels();
      expect(savedOpenRouterModels()!.models, isNotEmpty);
      expect(jsonEncode(appStateSettings), isNot(contains(openRouterKey)));
      await saveAiKey(AiProvider.openRouter, "another");
      expect(savedOpenRouterModels(), isNull);
      await saveAiKey(AiProvider.openRouter, null);
      expect(linkedAiProviders, isEmpty);
    });

    test('whether training is allowed stays with the device', () {
      expect(deviceSettingsKeys, contains(openRouterAllowTrainingSetting));
      Map<String, dynamic> restored = settingsAfterRestore(
        {openRouterAllowTrainingSetting: false},
        {openRouterAllowTrainingSetting: true, geminiModelSetting: paidReader},
      );
      expect(restored[openRouterAllowTrainingSetting], isFalse);
      // The model comes along, and answers once OpenRouter is linked here.
      expect(restored[geminiModelSetting], paidReader);
    });
  });

  test('the list holds only models that can answer', () async {
    link(openRouter: true);
    OpenRouterModelList list = await loadOpenRouterModels();
    expect(list.of(AiModelKind.text).map((m) => m.id), ["maker/reader", "particle-ai/particle-1:free"]);
    expect(list.of(AiModelKind.decision).map((m) => m.id), ["maker/decider"]);
    OpenRouterModel reader = savedOpenRouterModels()!.models.first;
    expect((reader.name, reader.takesTemperature), ("Reader", true));
    expect(reader.inputPrice, closeTo(0.3, 1e-9));
    expect(openRouterModelTakesTemperature("maker/reader"), isTrue);
    expect(openRouterModelTakesTemperature("maker/decider"), isFalse);
    expect(openRouterModelTakesTemperature("maker/unknown"), isFalse);
  });

  test('free shipping is no line of a receipt', () {
    ReceiptScanResult scan = parseReceipt({
      "is_receipt": true,
      "lines": [
        {"text": "Kettle", "kind": "item", "amount": 20, "confidence": "high"},
        {"text": "Shipping", "kind": "fee", "amount": 0, "confidence": "high"},
        {"text": "Bag", "kind": "fee", "amount": 1, "confidence": "high"},
      ],
    }, dayFirst: true);
    expect(scan.lines.map((line) => line.text), ["Kettle", "Bag"]);
  });

  group('AI settings', () {
    testWidgets('say that the free text model is off, until training is allowed', (tester) async {
      link(openRouter: true);
      await show(tester, AiSettings());
      expect(find.text("Text requests don't work yet"), findsOneWidget);
      expect(find.textContaining("Particle-1, a free model whose provider may train"), findsOneWidget);
      expect(find.textContaining("Off until you allow training"), findsOneWidget);

      await tester.tap(find.text("Allow Training"));
      await tester.pumpAndSettle();
      expect(find.textContaining("such as receipts and statement rows"), findsOneWidget);
      await tester.tap(find.text("Cancel"));
      await tester.pumpAndSettle();
      expect(openRouterTrainingAllowed(), isFalse);

      await tester.tap(find.text("Allow Training"));
      await tester.pumpAndSettle();
      await tester.tap(find.text("Allow"));
      await tester.pumpAndSettle();
      expect(openRouterTrainingAllowed(), isTrue);
      expect(find.text("Text requests don't work yet"), findsNothing);
      expect(find.textContaining("Off until you allow training"), findsNothing);
      expect(sent, isEmpty);
    });

    testWidgets('picking another model clears the card too', (tester) async {
      link(openRouter: true);
      await show(tester, AiSettings());
      await tester.tap(find.text("Pick Another Model"));
      await tester.pumpAndSettle();
      // Gemini isn't linked, so its models aren't offered.
      expect(find.byKey(const ValueKey("gemini-model-gemini-flash-latest")), findsNothing);
      await tester.tap(find.byKey(const ValueKey("openrouter-model-particle-ai/particle-1")));
      await tester.pumpAndSettle();
      expect(currentModelOf(AiModelKind.text), paidReader);
      expect(find.text("Text requests don't work yet"), findsNothing);
      expect(find.text("OpenRouter · particle-ai/particle-1"), findsOneWidget);
    });

    testWidgets('with both linked, one sheet offers the models of both', (tester) async {
      link(gemini: true, openRouter: true);
      await show(tester, AiSettings());
      expect(find.text("••••••••1111"), findsOneWidget);
      expect(find.text("••••••••2222"), findsOneWidget);
      expect(find.text("Text requests don't work yet"), findsNothing);
      await tester.tap(find.byKey(const ValueKey("gemini-decision-model-row")));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey("gemini-model-gemini-decision-1")), findsOneWidget);
      expect(find.byKey(const ValueKey("openrouter-model-particle-ai/particle-1")), findsNothing);
      await tester.tap(find.byKey(const ValueKey("openrouter-model-respan/span-01-lite:free")));
      await tester.pumpAndSettle();
      expect(currentModelOf(AiModelKind.decision), freeDecider);
      expect(currentModelOf(AiModelKind.text), "gemini-flash-lite-latest");
    });

    testWidgets('Test Key shows what OpenRouter says about the key', (tester) async {
      link(openRouter: true);
      respond = (_) => http.Response(
          jsonEncode({
            "data": {
              "usage_monthly": 0.0412,
              "limit": 5,
              "free_model_daily_requests": {"used": 27, "limit": 50},
            },
          }),
          200);
      await show(tester, AiProviderSettings(provider: AiProvider.openRouter));
      expect(sent, isEmpty);
      await tester.tap(find.text("Test Key"));
      await settle(tester);
      expect(find.text("The key works."), findsOneWidget);
      expect(find.text("27 of 50"), findsOneWidget);
      expect(find.text("\$0.04"), findsOneWidget);
      expect(find.text("\$5.00"), findsOneWidget);
    });

    testWidgets('Test Key names no model of Gemini when OpenRouter is busy', (tester) async {
      link(openRouter: true);
      respond = (_) => http.Response(
          '{"error": {"code": 429, "message": "busy", "metadata": {"provider_name": "Maker"}}}', 429);
      await show(tester, AiProviderSettings(provider: AiProvider.openRouter));
      await tester.tap(find.text("Test Key"));
      await settle(tester);
      expect(find.text("OpenRouter is busy. Try again later."), findsOneWidget);
    });

    testWidgets('the training switch asks before it goes on, and not before it goes off', (tester) async {
      link(openRouter: true);
      await show(tester, AiProviderSettings(provider: AiProvider.openRouter));
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      await tester.tap(find.text("Cancel"));
      await tester.pumpAndSettle();
      expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      await tester.tap(find.text("Allow"));
      await tester.pumpAndSettle();
      expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      expect(openRouterTrainingAllowed(), isFalse);
    });

    for (double scale in [1.0, 1.3, 2.0]) {
      testWidgets('fit a 360 dp screen at text scale $scale', (tester) async {
        link(openRouter: true);
        await show(tester, AiSettings(), textScale: scale);
        expect(tester.takeException(), isNull);
        await show(tester, AiProviderSettings(provider: AiProvider.openRouter), textScale: scale);
        expect(tester.takeException(), isNull);
        await show(
          tester,
          AiModelSheet(hasKey: true, hasOpenRouterKey: true, current: freeReader),
          textScale: scale,
        );
        expect(tester.takeException(), isNull);
      });
    }
  });

  testWidgets('all models can be searched, and any ID can be typed', (tester) async {
    link(openRouter: true);
    phone(tester);
    Object? picked;
    await pumpApp(
      tester,
      Builder(
        builder: (context) => TextButton(
          onPressed: () async => picked = await Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => OpenRouterModelsPage(kind: AiModelKind.text, current: paidReader))),
          child: Text("open"),
        ),
      ),
    );
    await tester.tap(find.text("open"));
    await tester.pumpAndSettle();
    await settle(tester);
    expect(find.text("Reader"), findsOneWidget);
    expect(find.text("Tested with Cashcaval"), findsOneWidget);
    await tester.enterText(
        find.descendant(
            of: find.byKey(const ValueKey("openrouter-search")), matching: find.byType(EditableText)),
        "MAKER");
    await tester.pumpAndSettle();
    expect(find.text("Reader"), findsOneWidget);
    expect(find.text("Particle-1 (free)"), findsNothing);
    await tester.enterText(
        find.descendant(
            of: find.byKey(const ValueKey("openrouter-model-input")), matching: find.byType(EditableText)),
        " maker/other ");
    await tester.pumpAndSettle();
    await tester.tap(find.text("Use Model"));
    await tester.pumpAndSettle();
    expect(picked, "openrouter:maker/other");
  });

  group('the Ask AI sheet', () {
    late List<AiRequest> asked;
    late Future<Object?> Function() answer;

    AskAiSheet sheet() => AskAiSheet(
          buildRequest: (options, model) => AiRequest(
            purpose: AiPurpose.receipt,
            instructions: "Read the receipt.",
            data: ["Today is Monday"],
            model: model,
          ),
          send: (request, cancellation) {
            asked.add(request);
            return answer();
          },
          askingTitle: "Reading receipt",
          askingDescription: "Nothing is saved yet.",
          failedTitle: "Couldn't scan the receipt",
          offerDontAskAgain: true,
        );

    setUp(() {
      asked = [];
      answer = () async => "answer";
    });

    Future<void> open(WidgetTester tester, {double textScale = 1}) async {
      phone(tester);
      await pumpApp(
        tester,
        Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context)
                .push(MaterialPageRoute(builder: (_) => scrolling(sheet()))),
            child: Text("open"),
          ),
        ),
        textScale: textScale,
      );
      await tester.tap(find.text("open"));
      await settle(tester);
    }

    testWidgets('sends nothing to a model that needs training allowed', (tester) async {
      link(openRouter: true);
      await open(tester);
      expect(find.text("This model needs your permission"), findsOneWidget);
      expect(buttonOf(tester, "Agree and Send").disabled, isTrue);
      expect(find.textContaining("OpenRouter passes this", findRichText: true), findsNothing);
      await tester.tap(find.text("Agree and Send"));
      await tester.pumpAndSettle();
      expect(asked, isEmpty);

      await tester.tap(find.text("Allow Training"));
      await tester.pumpAndSettle();
      await tester.tap(find.text("Allow"));
      await tester.pumpAndSettle();
      expect(find.text("This model needs your permission"), findsNothing);
      expect(find.textContaining("which may keep it and train on it", findRichText: true), findsOneWidget);
      await tester.tap(find.text("Agree and Send"));
      await tester.pumpAndSettle();
      expect(asked.single.model, freeReader);
      expect(hasAiConsent(AiPurpose.receipt, provider: AiProvider.openRouter), isTrue);
      expect(hasAiConsent(AiPurpose.receipt), isFalse);
    });

    testWidgets('asks again for consent when the model is of another provider', (tester) async {
      link(gemini: true, openRouter: true);
      await setAiConsent(AiPurpose.receipt, true);
      await open(tester);
      expect(find.text("Send"), findsOneWidget);
      expect(find.textContaining("Google may use what you send", findRichText: true), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey("gemini-send-model")));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey("openrouter-model-particle-ai/particle-1")));
      await tester.pumpAndSettle();
      expect(find.text("Agree and Send"), findsOneWidget);
      expect(find.textContaining("leaves out those it knows to train on it", findRichText: true), findsOneWidget);
      expect(find.text("OpenRouter · particle-ai/particle-1"), findsOneWidget);
      await tester.tap(find.text("Agree and Send"));
      await tester.pumpAndSettle();
      expect(asked.single.model, paidReader);
      // The pick was for this request.
      expect(currentModelOf(AiModelKind.text), "gemini-flash-lite-latest");
    });

    bool ticked(WidgetTester tester) => tester.widget<Checkbox>(find.byType(Checkbox)).value!;

    testWidgets("Don't ask again of one provider doesn't tick the box for another", (tester) async {
      link(gemini: true, openRouter: true);
      await setAiConsent(AiPurpose.receipt, true);
      await setAiSheetSkipped(AiPurpose.receipt, true);
      answer = () async => throw const AiException(AiErrorKind.keyRejected, provider: AiProvider.gemini);
      await open(tester);
      expect(ticked(tester), isTrue);
      await tester.tap(find.text("Send"));
      await settle(tester);
      // The user picks a model of OpenRouter in the settings that the error leads to.
      await tester.tap(find.text("Open AI Settings"));
      await settle(tester);
      expect(find.byType(AiSettingsPage), findsOneWidget);
      await setModelOf(AiModelKind.text, paidReader);
      navigatorKey.currentState!.pop();
      await settle(tester);
      expect(ticked(tester), isFalse);
      answer = () async => "answer";
      await tester.tap(find.text("Agree and Send"));
      await settle(tester);
      expect(asked.last.model, paidReader);
      expect(isAiSheetSkipped(AiPurpose.receipt, provider: AiProvider.openRouter), isFalse);
      expect(isAiSheetSkipped(AiPurpose.receipt), isTrue);
    });

    testWidgets("Don't ask again stays ticked with another model of the same provider", (tester) async {
      link(gemini: true, openRouter: true);
      await open(tester);
      await tester.tap(find.byType(Checkbox));
      await tester.tap(find.byKey(const ValueKey("gemini-send-model")));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey("gemini-model-gemini-flash-latest")));
      await settle(tester);
      expect(ticked(tester), isTrue);
      await tester.tap(find.text("Agree and Send"));
      await settle(tester);
      expect(asked.single.model, "gemini-flash-latest");
      expect(isAiSheetSkipped(AiPurpose.receipt), isTrue);
    });

    AiException refusal(AiErrorKind kind) => AiException(kind, provider: AiProvider.openRouter);

    testWidgets('a used-up day says when the next one starts, and leads to another model', (tester) async {
      link(openRouter: true);
      await setModelOf(AiModelKind.text, paidReader);
      answer = () async => throw AiException(AiErrorKind.quota,
          provider: AiProvider.openRouter, limitEnds: DateTime(2026, 12, 31, 2));
      await open(tester);
      await tester.tap(find.text("Agree and Send"));
      await tester.pumpAndSettle();
      expect(find.textContaining(RegExp(r"^Today's free OpenRouter requests are used up\. Try again after 2:00")),
          findsOneWidget);
      expect(find.text("Pick Another Model"), findsOneWidget);
    });

    testWidgets('a busy model leads to another one', (tester) async {
      link(openRouter: true);
      await setModelOf(AiModelKind.text, paidReader);
      answer = () async => throw refusal(AiErrorKind.busy);
      await open(tester);
      await tester.tap(find.text("Agree and Send"));
      await tester.pumpAndSettle();
      expect(find.text("Particle-1 is busy. Try again later."), findsOneWidget);
      await tester.tap(find.text("Pick Another Model"));
      await tester.pumpAndSettle();
      expect(find.byType(AiModelSheet), findsOneWidget);
    });

    testWidgets('a model that takes too long is no connection problem, and leads to another one', (tester) async {
      link(openRouter: true);
      await setModelOf(AiModelKind.text, paidReader);
      answer = () async => throw refusal(AiErrorKind.tooSlow);
      await open(tester);
      await tester.tap(find.text("Agree and Send"));
      await settle(tester);
      expect(find.text("Particle-1 took too long to answer. Try again later."), findsOneWidget);
      expect(find.text("Pick Another Model"), findsOneWidget);
    });

    for (bool allowed in [false, true]) {
      testWidgets(
          'a refusal over training names ${allowed ? "the account" : "the settings"} that denies it',
          (tester) async {
        link(openRouter: true);
        await setModelOf(AiModelKind.text, "openrouter:maker/reader");
        await setOpenRouterTrainingAllowed(allowed);
        answer = () async => throw refusal(AiErrorKind.trainingNotAllowed);
        await open(tester);
        await tester.tap(find.text("Agree and Send"));
        await tester.pumpAndSettle();
        expect(find.textContaining("your OpenRouter account doesn't allow that"),
            allowed ? findsOneWidget : findsNothing);
        expect(find.textContaining("your settings don't allow that"),
            allowed ? findsNothing : findsOneWidget);
        expect(find.text(allowed ? "Open OpenRouter" : "OpenRouter Settings"), findsOneWidget);
      });
    }

    for (double scale in [1.0, 1.3, 2.0]) {
      testWidgets('with a blocked model fits a 360 dp screen at text scale $scale', (tester) async {
        link(openRouter: true);
        await open(tester, textScale: scale);
        expect(find.text("This model needs your permission"), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  });
}
