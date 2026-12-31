import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/scanDiagnosticsPage.dart';
import 'package:budget/struct/ai/aiSettings.dart';
import 'package:budget/struct/ai/geminiClient.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/scan/classifier.dart';
import 'package:budget/struct/external/scan/scanBridge.dart';
import 'package:budget/struct/external/scan/scanDiagnostics.dart';
import 'package:budget/struct/external/scan/scanRun.dart';
import 'package:budget/struct/external/scan/scanSource.dart';
import 'package:budget/struct/external/scan/templateInterpreter.dart';
import 'package:budget/struct/recognizedLanguages.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/fake_scan_bridge.dart';
import 'helpers/scan_fixtures.dart';
import 'helpers/scan_template_answers.dart';
import 'helpers/settle_io.dart';
import 'helpers/widget_harness.dart';

// Asking AI for a template on the page of a recorded scan (docs/features/external-accounts.md §5.4): when the
// option shows, that the answer opens in the editor, and that nothing is stored before Save. All rows and
// answers are invented.

const String _package = "ro.example.meridian";
const String _amountPattern = r"(?<sign>[-+])?(?<amount>[\d.,]+) (?<currency>[A-Z]{3})";

const List<List<String>> _someUnread = [
  ["Azi"],
  ["Cafe Luna", "-9,50 RON"],
  ["Sushi Bar", "-61,00 RON"],
  ["Pharmacy", "-20,00 RON"],
  ["Plata Alfa", "numai text 12"],
  ["Plata Beta", "ceva 7"],
];

const List<List<String>> _allRead = [
  ["Azi"],
  ["Cafe Luna", "-9,50 RON"],
  ["Sushi Bar", "-61,00 RON"],
  ["Pharmacy", "-20,00 RON"],
];

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory dir;
  late ScanDiagnosticsStore store;
  late List<http.Request> sent;
  late Map<String, Object?> Function(String body) answer;
  late FinanceDatabase db;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await initializeDateFormatting("en");
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await loadTestSettings({"selectedWalletPk": "card", recognizedLanguagesKey: ["en", "ro"]});
    dir = Directory.systemTemp.createTempSync("scan_recording");
    store = ScanDiagnosticsStore(Directory("${dir.path}/d"));
    openScanDiagnosticsStore = () async => store;
    secretStore = FakeSecretStore()..values[geminiApiKeySecret] = "fake-gemini-key-1234";
    sent = [];
    answer = answerFromRequest;
    geminiClient = fakeTemplateClient(sent, (body) => answer(body));
  });

  tearDown(() {
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {
      // Windows can hold a file of the store for a moment longer; the system cleans the temp folder.
    }
  });

  Future<(ExternalAccount, ExternalSource)> addSource(WidgetTester tester, String name, {String wallet = "card"}) =>
      dbRun(tester, () async {
        ExternalAccount account = await db.externalAccountsDao.createAccount(
          walletPk: wallet,
          currency: "ron",
          name: name,
          kind: ExternalAccountKind.card,
          matchFrom: DateTime(2026, 10, 1),
        );
        ExternalSource source = await db.externalAccountsDao.sourceOfKind(
          account.externalAccountPk,
          ExternalSourceKind.scan,
          label: "Scan",
          config: {"package": _package, "appLabel": "Meridian Pay"},
        );
        return (account, source);
      });

  // Records a scan for `source` of one screen with `rows`, and opens its page. Without a source, the recording is
  // one that names none.
  Future<void> openRecording(
    WidgetTester tester,
    ExternalSource? source,
    List<List<String>> rows, {
    double textScale = 1,
  }) async {
    FakeScanBridge bridge = FakeScanBridge()
      ..serviceStatus =
          const ScanServiceStatus(supported: true, enabled: true, sdk: 34, installer: "com.android.vending");
    ScanRun run = ScanRun(
      package: _package,
      sourcePk: source?.externalSourcePk,
      appLabel: "Meridian Pay",
      context: ScanContext(today: DateTime(2026, 12, 14), words: testDateWords, accountCurrency: "ron"),
      labels: const ScanOverlayLabels(reading: "reading", rows: "rows", done: "Done"),
      bridge: bridge,
      newId: () => "s1",
    );
    ScanRunResult result = (await tester.runAsync(() async {
      await run.start();
      bridge.push(listScreen(1, rows));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      return run.finish();
    }))!;
    await dbRun(tester, () => store.save(result.recorder, result.outcome));
    ScanSessionMeta meta = (await dbRun(tester, store.list)).single;
    await pumpExternalApp(tester, ScanSessionPage(store: store, meta: meta), textScale: textScale);
    await settleIo(tester, until: appears(find.byKey(const ValueKey("scan-session-screens"))));
  }

  Finder askRow = find.byKey(const ValueKey("scan-session-ask-ai"));
  Finder templateRow = find.byKey(const ValueKey("scan-session-template"));
  Finder editor = find.byKey(const ValueKey("scan-editor-result"));
  Finder editorSave = find.byKey(const ValueKey("scan-editor-save"));
  Finder sheet = find.text("Agree and Send");

  Future<void> ask(WidgetTester tester) async {
    await tester.ensureVisible(askRow);
    await tester.tap(askRow);
    await settleIo(tester, until: appears(sheet));
  }

  // Waits until the page has read the recording again after a question. It uses the database and the store until
  // then, and only goes on when the test pumps a frame, so a test that reads them before would wait forever.
  Future<void> questionDone(WidgetTester tester) => settleIo(
        tester,
        until: () async =>
            askRow.evaluate().isNotEmpty && tester.widget<SettingsContainer>(askRow).onTap != null,
      );

  Future<ExternalSource> current(WidgetTester tester, ExternalSource source) async {
    ExternalSource? found =
        await dbRun<ExternalSource?>(tester, () => db.externalAccountsDao.getSource(source.externalSourcePk));
    return found!;
  }

  Future<StoredScanTemplate?> templateOf(WidgetTester tester, ExternalSource source) async {
    ExternalSource now = await current(tester, source);
    return dbRun<StoredScanTemplate?>(tester, () => scanTemplateOfSource(db, now));
  }

  EditableText field(WidgetTester tester, String key) => tester.widget<EditableText>(
        find.descendant(of: find.byKey(ValueKey("scan-editor-$key")), matching: find.byType(EditableText)),
      );

  for (double scale in [1.0, 1.5]) {
    testWidgets('the answer opens in the editor and is stored on Save, at text scale $scale', (tester) async {
      phoneScreen(tester, width: 360, height: 6000);
      await tester.runAsync(loadAppFonts);
      db = await openTestDatabase(tester);
      var (_, source) = await addSource(tester, "Meridian Card");
      await openRecording(tester, source, _someUnread, textScale: scale);

      expect(find.descendant(of: askRow, matching: find.text("Ask AI for a template")), findsOneWidget);
      // In the order of the scan preview.
      expect(tester.getBottomLeft(askRow).dy, tester.getTopLeft(templateRow).dy);
      expect(tester.takeException(), isNull);

      await ask(tester);
      expect(sent, isEmpty);
      await tester.tap(sheet);
      await settleIo(tester, until: appears(editor));
      expect(sent, hasLength(1));
      expect(sent.single.body, contains("Plata Alfa"));
      expect(sent.single.body, isNot(contains("numai text 12")));
      expect(sent.single.body, contains("RecyclerView #list [scrollable]"));

      expect(find.byKey(const ValueKey("scan-editor-drafted")), findsOneWidget);
      expect(find.text("Passed the check on the sample rows"), findsOneWidget);
      // The source has no saved template to go on with, and none to remove.
      expect(find.textContaining("Scans are read with the saved template"), findsNothing);
      expect(find.byKey(const ValueKey("scan-editor-remove")), findsNothing);
      expect(field(tester, "scan-editor-amount").controller.text, _amountPattern);
      expect(find.text("Cafe Luna"), findsWidgets);
      expect(await templateOf(tester, source), isNull);
      expect(tester.takeException(), isNull);

      await tester.ensureVisible(editorSave);
      await tester.tap(editorSave);
      await settleIo(tester, until: disappears(editor));
      await questionDone(tester);
      StoredScanTemplate stored = (await templateOf(tester, source))!;
      expect(stored.origin, ExternalTemplateOrigin.gemini);
      expect(stored.appVersion, "5.2.0");
      ExternalParseTemplate row =
          (await dbRun<ExternalParseTemplate?>(tester, () => db.externalAccountsDao.getTemplate(stored.pk)))!;
      expect(row.samples, contains("Plata Alfa"));
      // The page lists the attempt.
      await settleIo(tester, until: appears(find.textContaining("Attempt 1")));
      expect(tester.takeException(), isNull);
    });

    testWidgets('a template that failed the check is marked in the editor, at text scale $scale', (tester) async {
      phoneScreen(tester, width: 360, height: 6000);
      await tester.runAsync(loadAppFonts);
      db = await openTestDatabase(tester);
      var (_, source) = await addSource(tester, "Meridian Card");
      answer = (body) {
        Map<String, Object?> wrong = answerFromRequest(body);
        Map row = (wrong["rows"] as List).cast<Map>().firstWhere((r) => r["kind"] == "transaction");
        row["amount"] = (row["amount"] as double) + 1;
        return wrong;
      };
      await openRecording(tester, source, _someUnread, textScale: scale);
      await ask(tester);
      await tester.tap(sheet);
      await settleIo(tester, until: appears(find.text("The template didn't match")));
      await tester.tap(find.text("Try again"));
      await settleIo(tester, until: appears(find.textContaining("Previous template")));
      await tester.tap(find.text("Send"));
      await settleIo(tester, until: appears(editor));

      expect(sent, hasLength(2));
      expect(find.byKey(const ValueKey("scan-editor-drafted-failed")), findsOneWidget);
      expect(find.text("Failed the check on the sample rows"), findsOneWidget);
      expect(field(tester, "scan-editor-amount").controller.text, _amountPattern);
      expect(tester.takeException(), isNull);

      // Leaving stores nothing.
      await tester.binding.handlePopRoute();
      await settleIo(tester, until: disappears(editor));
      await questionDone(tester);
      expect(await templateOf(tester, source), isNull);
      // The verdict on the page is the one of the recording now.
      ScanSessionMeta meta = (await dbRun(tester, store.list)).single;
      expect(meta.verdict, ScanSessionVerdict.templateFailed);
      await settleIo(tester, until: appears(find.text(scanVerdictLine(meta))));
      expect(tester.takeException(), isNull);

      // The recording keeps both attempts, and each opens again without another request.
      Finder second = find.byKey(const ValueKey("scan-session-attempt-1"));
      await settleIo(tester, until: appears(second));
      expect(find.byKey(const ValueKey("scan-session-attempt-0")), findsOneWidget);
      await tester.ensureVisible(second);
      await tester.tap(second);
      await settleIo(tester, until: appears(editor));
      expect(find.byKey(const ValueKey("scan-editor-drafted-failed")), findsOneWidget);
      expect(field(tester, "scan-editor-amount").controller.text, _amountPattern);
      expect(sent, hasLength(2));
      expect(tester.takeException(), isNull);
      await tester.binding.handlePopRoute();
      await settleIo(tester, until: disappears(editor));

      // Without a saved template, the editor starts from the latest attempt.
      await tester.ensureVisible(templateRow);
      await tester.tap(templateRow);
      await settleIo(tester, until: appears(editor));
      expect(find.byKey(const ValueKey("scan-editor-drafted-failed")), findsOneWidget);
      expect(field(tester, "scan-editor-amount").controller.text, _amountPattern);
    });
  }

  testWidgets('a saved template stays until the answer is saved, and an edited answer is the user\'s', (tester) async {
    phoneScreen(tester, width: 360, height: 6000);
    db = await openTestDatabase(tester);
    var (_, source) = await addSource(tester, "Meridian Card");
    final ScanTemplate own = ScanTemplate(fields: {"amount": r"(?<amount>none)"});
    await dbRun(
      tester,
      () => useScanTemplate(db, source,
          template: own, appVersion: "5.1.0", samples: const [], origin: ExternalTemplateOrigin.user),
    );
    await openRecording(tester, source, _someUnread);
    await ask(tester);
    await tester.tap(sheet);
    await settleIo(tester, until: appears(editor));

    expect(find.textContaining("Scans are read with the saved template"), findsOneWidget);
    expect(find.byKey(const ValueKey("scan-editor-remove")), findsNothing);
    expect((await templateOf(tester, source))!.template.fields, own.fields);

    await tester.enterText(
      find.descendant(
          of: find.byKey(const ValueKey("scan-editor-scan-editor-pending-words")), matching: find.byType(EditableText)),
      "blocat",
    );
    await tester.pump(const Duration(milliseconds: 500));
    await tester.ensureVisible(editorSave);
    await tester.tap(editorSave);
    await settleIo(tester, until: disappears(editor));
    await questionDone(tester);
    StoredScanTemplate stored = (await templateOf(tester, source))!;
    expect(stored.template.fields["amount"], _amountPattern);
    expect(stored.origin, ExternalTemplateOrigin.user);

    // The editor opens with the saved template, not with the attempt.
    await tester.ensureVisible(templateRow);
    await tester.tap(templateRow);
    await settleIo(tester, until: appears(editor));
    expect(find.byKey(const ValueKey("scan-editor-drafted")), findsNothing);
    expect(field(tester, "scan-editor-pending-words").controller.text, "blocat");
    expect(find.byKey(const ValueKey("scan-editor-remove")), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an attempt recorded without its template opens the one of its answer, and a failed request opens nothing',
      (tester) async {
    phoneScreen(tester, width: 360, height: 6000);
    db = await openTestDatabase(tester);
    var (_, source) = await addSource(tester, "Meridian Card");
    await openRecording(tester, source, _someUnread);
    await dbRun(tester, () async {
      await store.appendEvent("s1", "gemini", {"attempt": 1, "passed": false, "problem": "no connection"});
      await store.appendEvent("s1", "gemini", {
        "attempt": 1,
        "passed": false,
        "answer": answerFromRequest('{"contents": [{"parts": [{"text": ""}]}]}'),
      });
    });
    // The page reads the recording again after a question.
    await ask(tester);
    await tester.tap(find.text("Cancel"));
    Finder older = find.byKey(const ValueKey("scan-session-attempt-1"));
    await settleIo(tester, until: appears(older));
    expect(find.byKey(const ValueKey("scan-session-attempt-0")), findsNothing);
    expect(find.text("Attempt 1: failed the check"), findsNWidgets(2));
    await tester.ensureVisible(older);
    await tester.tap(older);
    await settleIo(tester, until: appears(editor));
    expect(field(tester, "scan-editor-amount").controller.text, _amountPattern);
    expect(await templateOf(tester, source), isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a cancelled question opens nothing and stores nothing', (tester) async {
    phoneScreen(tester, width: 360, height: 6000);
    db = await openTestDatabase(tester);
    var (_, source) = await addSource(tester, "Meridian Card");
    await openRecording(tester, source, _someUnread);
    await ask(tester);
    await tester.tap(find.text("Cancel"));
    await settleIo(tester, until: disappears(sheet));
    await questionDone(tester);
    expect(sent, isEmpty);
    expect(editor, findsNothing);
    expect(await templateOf(tester, source), isNull);

    // It can be asked again.
    await ask(tester);
    expect(sheet, findsOneWidget);
  });

  testWidgets('a recording without unread rows says that there is nothing to ask about', (tester) async {
    phoneScreen(tester, width: 360, height: 6000);
    db = await openTestDatabase(tester);
    var (_, source) = await addSource(tester, "Meridian Card");
    await openRecording(tester, source, _allRead);
    await tester.tap(askRow);
    await settleIo(tester, until: appears(find.text("There are no unparsed rows to show the model.")));
    expect(sheet, findsNothing);
    expect(sent, isEmpty);
    await dismissSnackbars(tester);
  });

  testWidgets('dates in a language that is not on come before the question', (tester) async {
    phoneScreen(tester, width: 360, height: 6000);
    await loadTestSettings({"selectedWalletPk": "card", recognizedLanguagesKey: ["en"]});
    db = await openTestDatabase(tester);
    var (_, source) = await addSource(tester, "Meridian Card");
    await openRecording(tester, source, _someUnread);
    await tester.tap(askRow);
    await settleIo(tester, until: appears(find.text("Dates in Another Language")));
    expect(sheet, findsNothing);
    expect(sent, isEmpty);
    await dismissSnackbars(tester);
  });

  testWidgets('with two accounts on one app, the template is for the one that was scanned', (tester) async {
    phoneScreen(tester, width: 360, height: 6000);
    db = await openTestDatabase(tester);
    var (_, first) = await addSource(tester, "Meridian Card");
    var (_, source) = await addSource(tester, "Meridian Savings", wallet: "cash");
    await openRecording(tester, source, _someUnread);
    expect(find.descendant(of: askRow, matching: find.text("Cash")), findsOneWidget);
    expect(find.descendant(of: templateRow, matching: find.text("Cash")), findsOneWidget);

    await ask(tester);
    await tester.tap(sheet);
    await settleIo(tester, until: appears(editor));
    await tester.ensureVisible(editorSave);
    await tester.tap(editorSave);
    await settleIo(tester, until: disappears(editor));
    String? pkOf(ExternalSource source) => ScanSourceConfig.of(db.externalAccountsDao.configOf(source)).templatePk;
    await questionDone(tester);
    expect(pkOf(await current(tester, source)), isNotNull);
    expect(pkOf(await current(tester, first)), isNull);
  });

  testWidgets('a recording that names no source offers no template', (tester) async {
    phoneScreen(tester, width: 360, height: 6000);
    db = await openTestDatabase(tester);
    await addSource(tester, "Meridian Card");
    await openRecording(tester, null, _someUnread);
    expect(askRow, findsNothing);
    expect(templateRow, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the option follows the switch of the AI feature', (tester) async {
    phoneScreen(tester, width: 360, height: 6000);
    await loadTestSettings({
      "selectedWalletPk": "card",
      recognizedLanguagesKey: ["en", "ro"],
      aiFeaturesSetting: {},
    });
    db = await openTestDatabase(tester);
    var (_, source) = await addSource(tester, "Meridian Card");
    await openRecording(tester, source, _someUnread);

    // Before the user decides, the option explains the feature.
    await tester.tap(askRow);
    await settleIo(tester, until: appears(find.text("Open AI Settings")));
    expect(sheet, findsNothing);
    await tester.tap(find.text("Don't show again"));
    await settleIo(tester, until: disappears(askRow));
    expect(templateRow, findsOneWidget);
    expect(sent, isEmpty);

    await tester.runAsync(() => setAiFeature(AiFeature.appScan, true));
    await questionDone(tester);
    await ask(tester);
    expect(sheet, findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
