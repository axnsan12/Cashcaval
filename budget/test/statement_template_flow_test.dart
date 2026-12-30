import 'dart:convert';
import 'dart:typed_data';

import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/statementUploadPage.dart';
import 'package:budget/struct/diagnostics/diagnosticsDelivery.dart';
import 'package:budget/struct/diagnostics/diagnosticsEnvelope.dart';
import 'package:budget/struct/external/pdfiumText.dart';
import 'package:budget/struct/external/statementImport.dart';
import 'package:budget/struct/external/statementTemplateSession.dart'
    show statementTemplateFromAnswer;
import 'package:budget/struct/ai/geminiClient.dart';
import 'package:budget/struct/ai/aiSettings.dart';
import 'package:budget/struct/userFolders.dart';
import 'package:budget/widgets/navigationFramework.dart' show navigatorKey;
import 'package:budget/struct/recognizedLanguages.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:budget/struct/settings.dart' show appStateSettings;
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'fakes/fake_pdf_reader.dart';
import 'fakes/memory_secret_store.dart';
import 'helpers/file_storage.dart';
import 'helpers/pdf_statement_fixtures.dart';
import 'helpers/settle_io.dart' hide settle;
import 'helpers/statement_harness.dart';
import 'helpers/template_statement_fixtures.dart';
import 'helpers/widget_harness.dart';

class FakeDelivery extends DiagnosticsDelivery {
  final List<(String, Uint8List)> mailed = [];
  final List<(String, Uint8List)> saved = [];

  @override
  Future<DiagnosticsDeliveryResult> sendByMail({
    required String fileName,
    required Uint8List bytes,
    required String subject,
    required String body,
  }) async {
    mailed.add((fileName, bytes));
    return const DiagnosticsDeliveryResult(mailOpened: true, attached: true);
  }

  @override
  Future<DiagnosticsDeliveryResult> saveFile({
    required String fileName,
    required Uint8List bytes,
    required UserFolder? folder,
  }) async {
    saved.add((fileName, bytes));
    return const DiagnosticsDeliveryResult(
      savedTo: "/Downloads/cashcaval-statement.ccdg",
    );
  }
}

String geminiBody(Object answer) => jsonEncode({
  "candidates": [
    {
      "content": {
        "parts": [
          {"text": jsonEncode(answer)},
        ],
      },
      "finishReason": "STOP",
    },
  ],
});

// The upload of a PDF statement in a layout that no parser reads (EA9a): the unknown layout sheet,
// Ask AI, the template preview, the stored template, and Send to the developers. Data is
// invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;
  late ExternalAccount account;
  late List<StatementFile> picks;
  late List<http.Request> sent;
  late List<Object> answers;
  late FakeDelivery delivery;
  late FakePdfReader reader;

  setUpAll(() async {
    await setUpStatementTests();
    await loadAppFonts();
  });

  setUp(() async {
    picks = [];
    sent = [];
    answers = [];
    secretStore = MemorySecretStore()
      ..values[geminiApiKeySecret] = "fake-gemini-key-1234";
    geminiClient = GeminiClient(
      httpClient: () => MockClient((request) async {
        sent.add(request);
        return http.Response(geminiBody(answers.removeAt(0)), 200);
      }),
    );
    pickStatementFile = () async => picks.isEmpty ? null : picks.removeAt(0);
    await connectTestFiles();
    delivery = FakeDelivery();
    diagnosticsDelivery = delivery;
    reader = FakePdfReader(auroraStatement());
    statementPdfReader = reader;
    addTearDown(() {
      statementPdfReader = const PdfiumStatementReader();
      diagnosticsDelivery = const PlatformDiagnosticsDelivery();
    });
  });

  StatementFile auroraFile() => StatementFile(
    name: "aurora-nov.pdf",
    bytes: Uint8List.fromList(utf8.encode("%PDF-1.7 aurora")),
  );

  final Finder newLayoutActions = find.byKey(
    const ValueKey("statement-preview-new-layout"),
  );

  Future<void> upload(WidgetTester tester) async {
    phoneScreen(tester, width: 400, height: 2400);
    (db, account) = await openStatementDatabase(tester);
    await pumpAndOpen(
      tester,
      (context) => openStatementUpload(context, account),
    );
    // The preview compares the rows with the whole account.
    await settle(tester);
  }

  testWidgets(
    'an unknown layout offers Gemini and sends nothing until the user presses Send',
    (tester) async {
      picks = [auroraFile()];
      await upload(tester);

      expect(
        find.text("Cashcaval Can't Read This Statement Yet"),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey("statement-ask-gemini")),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey("statement-send-to-developers")),
        findsOneWidget,
      );
      expect(sent, isEmpty);

      await tester.tap(find.byKey(const ValueKey("statement-ask-gemini")));
      await settle(tester);
      // The Ask AI sheet lists what goes out, with the mask switch on.
      expect(find.text("Statement Format"), findsOneWidget);
      expect(find.text("Mask Digits"), findsOneWidget);
      expect(find.text("Statement lines"), findsOneWidget);
      expect(find.text("10 lines, digits masked"), findsOneWidget);
      expect(sent, isEmpty);

      // Cancelling sends nothing and returns to the unknown layout sheet.
      await tester.tap(find.text("Cancel"));
      await settle(tester);
      expect(sent, isEmpty);
      expect(
        find.text("Cashcaval Can't Read This Statement Yet"),
        findsOneWidget,
      );
      expect(delivery.mailed, isEmpty);
      expect(delivery.saved, isEmpty);
    },
  );

  testWidgets('the unknown layout sheet names the language of dates that are not read, until it is on', (tester) async {
    tester.platformDispatcher.localesTestValue = const [Locale("en", "US")];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    addTearDown(() => appStateSettings[recognizedLanguagesKey] = null);
    statementPdfReader = FakePdfReader(
      auroraStatementLike(["Meridian Bank", "3. Dez. 2026  Cafe Luna  -9,50", "28. Mrz. 2026  Bakery  -12,40"]),
    );
    picks = [auroraFile()];
    await upload(tester);
    Finder hint = find.textContaining("Dates in Another Language: de");
    expect(hint, findsOneWidget);
    await tester.tap(find.byKey(const ValueKey("statement-recognized-languages")));
    await settle(tester);
    // The missing language comes right after the one that is on.
    Finder sheet = find.byKey(const ValueKey("recognized-languages"));
    double top(String language) =>
        tester.getTopLeft(find.descendant(of: sheet, matching: find.text(language))).dy;
    expect(top("de"), lessThan(top("fr")));
    await tester.tap(find.descendant(of: sheet, matching: find.text("de")));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.text("Cashcaval Can't Read This Statement Yet"), findsOneWidget);
    expect(hint, findsNothing);
    // Romanian comes from the account in lei.
    expect(appStateSettings[recognizedLanguagesKey], ["en", "ro", "de"]);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Gemini drafts a template that is previewed, stored on import, and reused',
    (tester) async {
      picks = [auroraFile(), auroraFile()];
      answers = [auroraAnswer()];
      await upload(tester);

      await tester.tap(find.byKey(const ValueKey("statement-ask-gemini")));
      await settle(tester);
      await tester.tap(find.text("Agree and Send"));
      await settle(tester);

      // One request, with the masked lines and no real figure in it.
      expect(sent, hasLength(1));
      List parts = jsonDecode(sent.single.body)["contents"][0]["parts"];
      String lines = parts.first["text"];
      expect(lines, contains("Aurora Bank"));
      expect(lines, isNot(contains("45.20")));
      expect(lines, isNot(contains("03.11.2026  FRESHMART")));
      expect(sent.single.headers["x-goog-api-key"], "fake-gemini-key-1234");

      // The preview shows the rows the template read and says where the format came from.
      expect(find.text("Statement Preview"), findsOneWidget);
      expect(find.text("Import 3 Rows"), findsOneWidget);
      expect(find.text("Freshmart Store"), findsOneWidget);
      expect(
        find.textContaining("Format drafted by AI for Aurora Bank"),
        findsOneWidget,
      );
      // Nothing is stored before the import.
      expect(
        await run(
          tester,
          () => db.externalAccountsDao.statementTextTemplates(),
        ),
        isEmpty,
      );

      await scrollAndTap(tester, find.text("Import 3 Rows"));
      await settle(tester);
      List<ExternalParseTemplate> stored = await run(
        tester,
        () => db.externalAccountsDao.statementTextTemplates(),
      );
      expect(stored, hasLength(1));
      expect(stored.single.kind, ExternalTemplateKind.statementText);
      expect(stored.single.origin, ExternalTemplateOrigin.gemini);
      expect(stored.single.issuer, "Aurora Bank");
      ExternalImport imported = (await run(
        tester,
        () => db.select(db.externalImports).get(),
      )).single;
      expect(
        imported.parserId,
        "statementText:${stored.single.externalParseTemplatePk}",
      );

      // The next statement in this layout is read on the device: no sheet, no request.
      Navigator.of(navigatorKey.currentContext!)
          .popUntil((route) => route.isFirst);
      await settle(tester);
      await tester.tap(find.text("open"));
      await settle(tester);
      expect(find.text("Statement Preview"), findsOneWidget);
      expect(
        find.textContaining("Read with the stored format for Aurora Bank"),
        findsOneWidget,
      );
      expect(sent, hasLength(1));
      // Its totals pass, so there is no offer to replace the format.
      expect(newLayoutActions, findsNothing);
    },
  );

  testWidgets(
    'a failed request stays on the Ask AI sheet, and Send tries again',
    (tester) async {
      picks = [auroraFile()];
      answers = [auroraAnswer()];
      int status = 429;
      geminiClient = GeminiClient(
        httpClient: () => MockClient((request) async {
          sent.add(request);
          return status == 200
              ? http.Response(geminiBody(answers.removeAt(0)), 200)
              : http.Response("{}", status);
        }),
      );
      await upload(tester);
      await tester.tap(find.byKey(const ValueKey("statement-ask-gemini")));
      await settle(tester);
      await tester.tap(find.text("Mask Digits"));
      await settle(tester);
      await tester.tap(find.text("Agree and Send"));
      await settle(tester);

      expect(sent, hasLength(1));
      expect(find.text("Couldn't ask AI"), findsOneWidget);
      expect(find.textContaining("too many requests"), findsOneWidget);
      expect(find.text("Mask Digits"), findsOneWidget);

      status = 200;
      await tester.tap(find.text("Send"));
      await settle(tester);
      expect(sent, hasLength(2));
      // The user's choice held: the digits still go out as they are.
      expect(sent.last.body, sent.first.body);
      expect(sent.last.body, contains("45.20"));
      expect(find.text("Statement Preview"), findsOneWidget);
    },
  );

  testWidgets(
    'the model picked for a statement holds for the second try, also after Back',
    (tester) async {
      reader = FakePdfReader(auroraStatement(debits: "80.00"));
      statementPdfReader = reader;
      picks = [auroraFile()];
      answers = [auroraAnswer(), auroraAnswer()];
      await upload(tester);

      await tester.tap(find.byKey(const ValueKey("statement-ask-gemini")));
      await settle(tester);
      expect(find.text("Gemini · gemini-flash-lite-latest"), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey("gemini-send-model")));
      await settle(tester);
      await tester.tap(
        find.byKey(const ValueKey("gemini-model-gemini-flash-latest")),
      );
      await settle(tester);
      await tester.tap(find.text("Agree and Send"));
      await settle(tester);
      expect(find.text("The Drafted Format Didn't Fit"), findsOneWidget);

      // Back returns to the first sheet, and asking from there is the second try.
      await tester.tap(find.byKey(const ValueKey("statement-template-back")));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey("statement-ask-gemini")));
      await settle(tester);
      expect(find.text("Second Try"), findsOneWidget);
      expect(find.text("Gemini · gemini-flash-latest"), findsOneWidget);
      await tester.tap(find.text("Send"));
      await settle(tester);
      expect(
        sent.map((request) => request.url.path.split("/").last),
        everyElement("gemini-flash-latest:generateContent"),
      );
      expect(sent, hasLength(2));
      expect(currentGeminiModel(), "gemini-flash-lite-latest");
    },
  );

  // Stores a layout that reads only money out, so the money in is missing from its rows, and opens
  // the upload. Returns the stored template's key.
  Future<String> uploadWithOutdatedLayout(
    WidgetTester tester, {
    double width = 400,
    double textScale = 1,
  }) async {
    phoneScreen(tester, width: width, height: 2400);
    (db, account) = await openStatementDatabase(tester);
    String pk = await run(
      tester,
      () => db.externalAccountsDao.saveStatementTextTemplate(
        name: "Aurora Bank",
        issuer: "Aurora Bank",
        definition: statementTemplateFromAnswer(
          auroraAnswer(
            rowPattern:
                r"^(?<date>\d{2}\.\d{2}\.\d{4})\s{2}(?<description>.+?)\s{2}(?<amount>-[\d.,]+)$",
          ),
        ).toJson(),
      ),
    );
    await pumpAndOpen(
      tester,
      (context) => openStatementUpload(context, account),
      textScale: textScale,
    );
    return pk;
  }

  testWidgets(
    'a stored layout that misses the totals is replaced by the one the user imports with',
    (tester) async {
      picks = [auroraFile(), auroraFile()];
      answers = [auroraAnswer()];
      String pk = await uploadWithOutdatedLayout(tester);

      // The usual choices stay, next to the two new ones. Nothing goes out by itself.
      expect(find.text("Statement Preview"), findsOneWidget);
      expect(find.text("Import Anyway"), findsOneWidget);
      expect(find.text("Review Rows"), findsOneWidget);
      expect(newLayoutActions, findsOneWidget);
      expect(find.text("Send to the Developers"), findsOneWidget);
      expect(sent, isEmpty);

      // Cancelling the Ask AI sheet returns to the same preview.
      await tester.tap(find.text("Ask AI for a New Format"));
      await settle(tester);
      expect(find.text("Statement Format"), findsOneWidget);
      await tester.tap(find.text("Cancel").last);
      await settle(tester);
      expect(sent, isEmpty);
      expect(newLayoutActions, findsOneWidget);

      await tester.tap(find.text("Ask AI for a New Format"));
      await settle(tester);
      await tester.tap(find.text("Agree and Send"));
      await settle(tester);
      expect(sent, hasLength(1));
      expect(sent.single.body, isNot(contains("45.20")));

      // The preview shows the new layout's rows. The stored one stays until the import.
      expect(find.text("Import 3 Rows"), findsOneWidget);
      expect(find.text("Import Anyway"), findsNothing);
      expect(newLayoutActions, findsNothing);
      expect(
        find.textContaining("It replaces the stored one when you import."),
        findsOneWidget,
      );
      Future<ExternalParseTemplate> onlyTemplate() async => (await run(
        tester,
        () => db.externalAccountsDao.statementTextTemplates(),
      )).single;
      String before = (await onlyTemplate()).definition;

      await scrollAndTap(tester, find.text("Import 3 Rows"));
      await settle(tester);
      ExternalParseTemplate after = await onlyTemplate();
      expect(after.externalParseTemplatePk, pk);
      expect(after.definition, isNot(before));
      ExternalImport imported = (await run(
        tester,
        () => db.select(db.externalImports).get(),
      )).single;
      expect(imported.parserId, "statementText:$pk");
      expect(imported.totalsCheck, ExternalTotalsCheck.passed);

      // The next statement reads with the new layout, without Gemini.
      Navigator.of(navigatorKey.currentContext!)
          .popUntil((route) => route.isFirst);
      await settle(tester);
      await tester.tap(find.text("open"));
      await settle(tester);
      expect(find.text("Import 3 Rows"), findsOneWidget);
      expect(newLayoutActions, findsNothing);
      expect(sent, hasLength(1));
    },
  );

  testWidgets(
    'a statement that a stored layout misreads can go to the developers',
    (tester) async {
      picks = [auroraFile()];
      await uploadWithOutdatedLayout(tester);
      await tester.tap(find.text("Send to the Developers"));
      await settle(tester);
      expect(find.byKey(const ValueKey("diagnostics-warning")), findsOneWidget);
      expect(find.text("statement.pdf"), findsOneWidget);
      expect(find.text("report.json"), findsOneWidget);
      expect(delivery.mailed, isEmpty);
      expect(delivery.saved, isEmpty);
      expect(sent, isEmpty);
    },
  );

  testWidgets(
    'the new layout choices fit a 360 dp screen at text scale 1.5',
    (tester) async {
      picks = [auroraFile()];
      await uploadWithOutdatedLayout(tester, width: 360, textScale: 1.5);
      expect(tester.takeException(), isNull);
      Rect card = tester.getRect(
        find.byKey(const ValueKey("statement-preview-totals")),
      );
      for (String key in [
        "statement-preview-ask-gemini",
        "statement-preview-send-to-developers",
        "statement-preview-review-rows",
      ]) {
        Rect button = tester.getRect(find.byKey(ValueKey(key)));
        expect(button.left, greaterThanOrEqualTo(card.left), reason: key);
        expect(button.right, lessThanOrEqualTo(card.right), reason: key);
        expect(button.bottom, lessThanOrEqualTo(card.bottom), reason: key);
      }
    },
  );

  testWidgets(
    'a built-in parser whose totals fail offers no new layout',
    (tester) async {
      // The last November line is left out, so the rows miss it.
      List<List<BtLine>> lines = [
        ...btNovemberLines.take(btNovemberLines.length - 1),
        btNovemberLines.last.sublist(0, btNovemberLines.last.length - 1),
      ];
      reader = FakePdfReader(fragmentsOf(btNovember(lines: lines)));
      statementPdfReader = reader;
      picks = [auroraFile()];
      await upload(tester);
      expect(find.text("Import Anyway"), findsOneWidget);
      expect(find.text("Review Rows"), findsOneWidget);
      expect(newLayoutActions, findsNothing);
      expect(find.text("Send to the Developers"), findsNothing);
    },
  );

  for (double textScale in [1.0, 1.5]) {
    testWidgets(
      'a template that no total checks can be used anyway (text scale $textScale)',
      (tester) async {
        // The statement prints no totals, only a limit and what is left of it.
        reader = FakePdfReader(
          auroraStatementLike([
            "Aurora Bank  Account statement",
            "03.11.2026  FRESHMART STORE  -45.20",
            "07.11.2026  SALARY ACME LTD  +2,000.00",
            "Credit limit  5,000.00",
            "Available credit  4,100.00",
          ]),
        );
        statementPdfReader = reader;
        picks = [auroraFile()];
        answers = [auroraAnswer()];
        phoneScreen(tester, width: 360, height: 2400);
        (db, account) = await openStatementDatabase(tester);
        await pumpAndOpen(
          tester,
          (context) => openStatementUpload(context, account),
          textScale: textScale,
        );
        await tester.tap(find.byKey(const ValueKey("statement-ask-gemini")));
        await settle(tester);
        await tester.tap(find.text("Agree and Send"));
        await settle(tester);

        expect(find.text("The Drafted Format Isn't Confirmed"), findsOneWidget);
        expect(find.textContaining("found no total on the statement"), findsOneWidget);
        double last = 0;
        for (String key in [
          "statement-template-ask-again",
          "statement-template-use-anyway",
          "statement-send-to-developers",
          "statement-template-back",
        ]) {
          Rect button = tester.getRect(find.byKey(ValueKey(key)));
          expect(button.left, greaterThanOrEqualTo(0), reason: key);
          expect(button.right, lessThanOrEqualTo(360), reason: key);
          expect(button.top, greaterThanOrEqualTo(last), reason: key);
          last = button.bottom;
        }
        expect(tester.takeException(), isNull);

        await tester.tap(find.byKey(const ValueKey("statement-template-use-anyway")));
        await settle(tester);
        expect(sent, hasLength(1));
        expect(find.text("Statement Preview"), findsOneWidget);
        expect(find.text("Import 2 Rows"), findsOneWidget);
      },
    );
  }

  testWidgets(
    'a template that misses the totals gets one repair round, then is rejected',
    (tester) async {
      reader = FakePdfReader(auroraStatement(debits: "80.00"));
      statementPdfReader = reader;
      picks = [auroraFile()];
      answers = [auroraAnswer(), auroraAnswer()];
      await upload(tester);

      await tester.tap(find.byKey(const ValueKey("statement-ask-gemini")));
      await settle(tester);
      await tester.tap(find.text("Agree and Send"));
      await settle(tester);
      expect(sent, hasLength(1));
      expect(find.text("The Drafted Format Didn't Fit"), findsOneWidget);
      expect(
        find.textContaining("don't add up to the totals printed"),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey("statement-template-ask-again")),
        findsOneWidget,
      );

      // The second request needs its own go-ahead, and carries the first template and what was wrong.
      await tester.tap(
        find.byKey(const ValueKey("statement-template-ask-again")),
      );
      await settle(tester);
      expect(find.text("Second Try"), findsOneWidget);
      expect(find.text("Previous template"), findsWidgets);
      expect(find.text("What was wrong"), findsWidgets);
      expect(sent, hasLength(1));
      await tester.tap(find.text("Send"));
      await settle(tester);
      expect(sent, hasLength(2));
      List parts = jsonDecode(sent.last.body)["contents"][0]["parts"];
      expect(parts, hasLength(3));
      expect(parts[1]["text"], startsWith("Previous template"));
      expect(parts[2]["text"], contains("do not reproduce the totals"));

      // No third round: the sheet offers the developers instead.
      expect(find.text("The Drafted Format Didn't Fit"), findsOneWidget);
      expect(
        find.byKey(const ValueKey("statement-template-ask-again")),
        findsNothing,
      );
      expect(
        find.text("The model has used its second try.", findRichText: true),
        findsNothing,
      );
      expect(
        find.textContaining("The model has used its second try."),
        findsOneWidget,
      );
      expect(find.text("Statement Preview"), findsNothing);
      expect(
        await run(
          tester,
          () => db.externalAccountsDao.statementTextTemplates(),
        ),
        isEmpty,
      );

      // Send to the developers: the plain statement is named, and nothing goes before the confirmation.
      await tester.tap(
        find.byKey(const ValueKey("statement-send-to-developers")),
      );
      await settle(tester);
      expect(find.textContaining("plain PDF"), findsOneWidget);
      expect(find.textContaining("including AI coding assistants, may read it."), findsOneWidget);
      expect(find.textContaining("aurora"), findsNothing);
      expect(find.text("statement.pdf"), findsOneWidget);
      expect(find.text("text.txt"), findsOneWidget);
      expect(find.text("layout.json"), findsOneWidget);
      expect(find.text("report.json"), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey("diagnostics-save-file")));
      await settle(tester);
      expect(delivery.saved, isEmpty);
      expect(delivery.mailed, isEmpty);

      await tester.tap(find.byKey(const ValueKey("diagnostics-understood")));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey("diagnostics-send-by-mail")));
      await settleIo(tester, until: () async => delivery.mailed.isNotEmpty);
      await settle(tester);
      expect(delivery.mailed, hasLength(1));
      expect(delivery.saved, isEmpty);
      // What leaves is the envelope: no plain text of the statement or of the report is in it.
      Uint8List file = delivery.mailed.single.$2;
      expect(file.sublist(0, 4), diagnosticsEnvelopeMagic);
      String raw = latin1.decode(file);
      expect(raw, isNot(contains("FRESHMART")));
      expect(raw, isNot(contains("Aurora")));
      expect(delivery.mailed.single.$1, endsWith(".ccdg"));
      expect(find.byKey(const ValueKey("diagnostics-outcome")), findsOneWidget);
      expect(find.textContaining("Nothing is sent until you do."), findsOneWidget);
      expect(sent, hasLength(2));
    },
  );

  testWidgets('a PDF that does not open offers to send it as it is', (
    tester,
  ) async {
    reader = FakePdfReader(auroraStatement(), unreadable: true);
    statementPdfReader = reader;
    picks = [auroraFile()];
    await upload(tester);

    expect(
      find.byKey(const ValueKey("statement-send-to-developers")),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const ValueKey("statement-send-to-developers")),
    );
    await settle(tester);
    expect(find.byKey(const ValueKey("diagnostics-warning")), findsOneWidget);
    expect(find.textContaining("exactly as you picked it"), findsWidgets);
    expect(find.text("report.json"), findsOneWidget);
    expect(find.text("text.txt"), findsNothing);
    expect(delivery.mailed, isEmpty);
    expect(sent, isEmpty);
  });
}
