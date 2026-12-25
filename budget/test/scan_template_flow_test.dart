import 'dart:convert';
import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/scanPreviewPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/scan/classifier.dart';
import 'package:budget/struct/external/scan/scanBridge.dart';
import 'package:budget/struct/external/scan/scanDiagnostics.dart';
import 'package:budget/struct/external/scan/scanRun.dart';
import 'package:budget/struct/gemini/geminiClient.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/fake_scan_bridge.dart';
import 'helpers/scan_fixtures.dart';
import 'helpers/scan_preview.dart';
import 'helpers/settle_io.dart';
import 'helpers/widget_harness.dart';

// Asking Gemini for a scan template from the preview (EA-44, EA-45): nothing is sent before the user
// presses Send on the sheet, the sheet shows the masked rows, and a template that passes the
// self-check is offered for confirmation. All rows and answers are invented.

class _Secrets implements SecretStore {
  final Map<String, String> values = {};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String? value) async {
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }
}

// Answers as Gemini would for rows of the form "Name | -9,50 RON": from the rows in the request.
Map<String, Object?> answerFromRequest(String body) {
  Map request = jsonDecode(body) as Map;
  String data = (((request["contents"] as List).first as Map)["parts"] as List).first["text"] as String;
  List<Map<String, Object?>> rows = [];
  for (String line in data.split("\n")) {
    RegExpMatch? m = RegExp(r"^\[(\d+)\] (.*)$").firstMatch(line);
    if (m == null) continue;
    int number = int.parse(m.group(1)!);
    String text = m.group(2)!;
    RegExpMatch? amount = RegExp(r"(?<sign>[-+])?(?<amount>[\d.,]+) (?<currency>[A-Z]{3})").firstMatch(text);
    if (text == "Azi" || text == "Ieri") {
      rows.add({"row": number, "kind": "heading", "date_text": text});
    } else if (amount == null) {
      rows.add({"row": number, "kind": "noise"});
    } else {
      double value = double.parse(amount.namedGroup("amount")!.replaceAll(".", "").replaceAll(",", "."));
      rows.add({
        "row": number,
        "kind": "transaction",
        "amount": amount.namedGroup("sign") == "+" ? value : -value,
        "currency": amount.namedGroup("currency"),
        "merchant": text.split(" | ").first,
        "status": "booked",
      });
    }
  }
  return {
    "template": {
      "amount_pattern": r"(?<sign>[-+])?(?<amount>[\d.,]+) (?<currency>[A-Z]{3})",
      "original_amount_pattern": null,
      "date_pattern": null,
      "merchant_pattern": r"^(?<merchant>[^|]+?) \|",
      "note_pattern": null,
      "status_pattern": null,
      "mcc_pattern": null,
      "balance_after_pattern": null,
      "heading_pattern": r"^(?<date>Azi|Ieri)$",
      "ignore_patterns": [r"^Plata "],
      "decimal_separator": ",",
      "debit_words": <String>[],
      "credit_words": <String>[],
      "pending_words": <String>[],
      "void_words": <String>[],
      "unsigned_is_credit": false,
    },
    "rows": rows,
  };
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FakeScanBridge bridge;
  late Directory dir;
  late ScanDiagnosticsStore store;
  late _Secrets secrets;
  late List<http.Request> sent;
  late Map<String, Object?> Function(String body) answer;
  // The HTTP status Gemini answers with.
  late int status;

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
    await loadTestSettings({"selectedWalletPk": "card"});
    bridge = FakeScanBridge()
      ..serviceStatus = const ScanServiceStatus(supported: true, enabled: true, sdk: 34, installer: "com.android.vending");
    scanBridge = bridge;
    dir = Directory.systemTemp.createTempSync("scan_flow");
    store = ScanDiagnosticsStore(Directory("${dir.path}/d"));
    openScanDiagnosticsStore = () async => store;
    secrets = _Secrets()..values[geminiApiKeySecret] = "fake-gemini-key-1234";
    secretStore = secrets;
    sent = [];
    answer = answerFromRequest;
    status = 200;
    geminiClient = GeminiClient(
      httpClient: () => MockClient((request) async {
        sent.add(request);
        if (status != 200) return http.Response("{}", status);
        return http.Response(
          jsonEncode({
            "candidates": [
              {
                "content": {
                  "parts": [
                    {"text": jsonEncode(answer(request.body))}
                  ]
                },
                "finishReason": "STOP",
              }
            ]
          }),
          200,
        );
      }),
    );
  });

  tearDown(() {
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<void> openPreview(WidgetTester tester) async {
    phoneScreen(tester, width: 360, height: 3000);
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount account = await dbRun(
      tester,
      () => db.externalAccountsDao.createAccount(
        walletPk: "card",
        currency: "ron",
        name: "Meridian Card",
        kind: ExternalAccountKind.card,
        matchFrom: DateTime(2026, 10, 1),
      ),
    );
    ExternalSource source = await dbRun(
      tester,
      () => db.externalAccountsDao.sourceOfKind(account.externalAccountPk, ExternalSourceKind.scan,
          label: "Scan", config: {"package": "ro.example.meridian", "appLabel": "Meridian Pay"}),
    );
    ScanContext context = ScanContext(today: DateTime(2026, 12, 14), accountCurrency: "ron");
    ScanRun run = ScanRun(
      package: "ro.example.meridian",
      appLabel: "Meridian Pay",
      context: context,
      labels: const ScanOverlayLabels(reading: "reading", rows: "rows", done: "Done"),
      bridge: bridge,
      newId: () => "s1",
    );
    ScanRunResult result = (await tester.runAsync(() async {
      await run.start();
      bridge.push(listScreen(1, [
        ["Azi"],
        ["Cafe Luna", "-9,50 RON"],
        ["Sushi Bar", "-61,00 RON"],
        ["Pharmacy", "-20,00 RON"],
        ["Kaufland", "-140,00 RON"],
        ["Bolt", "-18,00 RON"],
        ["Plata Alfa", "numai text 12"],
        ["Plata Beta", "ceva 7"],
      ]));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      return run.finish();
    }))!;
    await dbRun(tester, () => store.save(result.recorder, result.outcome));
    await pumpExternalApp(
      tester,
      ScanPreviewPage(
        account: account,
        source: source,
        result: result,
        scanContext: context,
        store: store,
        appVersion: "5.2.0",
      ),
    );
    await settleIo(tester, until: appears(find.byKey(const ValueKey("scan-preview-ask-gemini"))));
    await settleScanPreview(tester);
  }

  Finder sheetShown() => find.text("Agree and Send");

  testWidgets('nothing is sent until Send is pressed on the sheet, which shows the masked rows', (tester) async {
    await openPreview(tester);
    expect(sent, isEmpty);

    await tester.ensureVisible(find.byKey(const ValueKey("scan-preview-ask-gemini")));
    await tester.tap(find.byKey(const ValueKey("scan-preview-ask-gemini")));
    await settleIo(tester, until: appears(find.text("Mask Digits")));
    expect(find.text("Mask Digits"), findsOneWidget);
    Finder rows = find.descendant(of: find.byKey(const ValueKey("scan-template-sample-rows")), matching: find.byType(Text));
    expect(rows, findsWidgets);
    String shown = [for (Text t in tester.widgetList<Text>(rows)) t.data].join("\n");
    expect(shown, contains("Plata Alfa | numai text"));
    expect(shown, isNot(contains("numai text 12")));
    expect(shown, contains("digits masked"));
    expect(sent, isEmpty);

    await tester.tap(find.text("Cancel"));
    await settleIo(tester, until: disappears(find.text("Mask Digits")));
    expect(sent, isEmpty);
    expect(find.byKey(const ValueKey("scan-preview-candidate")), findsNothing);
  });

  testWidgets('turning the screen structure off sends the rows alone', (tester) async {
    await openPreview(tester);
    await tester.ensureVisible(find.byKey(const ValueKey("scan-preview-ask-gemini")));
    await tester.tap(find.byKey(const ValueKey("scan-preview-ask-gemini")));
    await settleIo(tester, until: appears(find.text("Include the screen's structure")));
    expect(find.text("Include the screen's structure"), findsOneWidget);
    await tester.tap(find.text("Include the screen's structure"));
    await settleIo(tester, rounds: 5);
    await tester.tap(find.text("Agree and Send"));
    await settleIo(tester, until: () async => sent.isNotEmpty);

    expect(sent, hasLength(1));
    expect(sent.single.body, contains("Plata Alfa"));
    expect(sent.single.body, isNot(contains("RecyclerView")));
  });

  testWidgets('a template that passes the check is offered, and Use this template stores it', (tester) async {
    await openPreview(tester);
    await tester.ensureVisible(find.byKey(const ValueKey("scan-preview-ask-gemini")));
    await tester.tap(find.byKey(const ValueKey("scan-preview-ask-gemini")));
    await settleIo(tester, until: appears(sheetShown()));
    await tester.tap(find.text("Agree and Send"));
    await settleIo(tester, until: appears(find.byKey(const ValueKey("scan-preview-candidate"))));
    await settleScanPreview(tester);

    expect(sent, hasLength(1));
    String body = sent.single.body;
    expect(body, isNot(contains("numai text 12")));
    expect(body, contains("Plata Alfa"));
    // The tree of the screen goes along by default, with its own digits masked.
    expect(body, contains("RecyclerView #list [scrollable]"));
    expect(body, isNot(contains("-140,00")));
    expect(find.byKey(const ValueKey("scan-preview-candidate")), findsOneWidget);

    await tester.ensureVisible(find.byKey(const ValueKey("scan-preview-use-template")));
    await tester.tap(find.byKey(const ValueKey("scan-preview-use-template")));
    FinanceDatabase db = global.database;
    // The candidate card closes once the template is stored.
    await settleIo(tester, until: disappears(find.byKey(const ValueKey("scan-preview-candidate"))));
    await settleScanPreview(tester);
    List<ExternalParseTemplate> stored = await dbRun(tester, () => db.externalAccountsDao.scanTemplatesOf("ro.example.meridian"));
    expect(stored, hasLength(1));
    expect(find.byKey(const ValueKey("scan-preview-candidate")), findsNothing);
    Map<String, Object?>? session = await dbRun(tester, () => store.read("s1"));
    expect((session!["events"] as List).where((e) => (e as Map)["type"] == "gemini"), hasLength(1));
  });

  testWidgets('a failed request stays on the sheet, is noted for the diagnostics, and Send tries again',
      (tester) async {
    status = 503;
    await openPreview(tester);
    await tester.ensureVisible(find.byKey(const ValueKey("scan-preview-ask-gemini")));
    await tester.tap(find.byKey(const ValueKey("scan-preview-ask-gemini")));
    await settleIo(tester, until: appears(sheetShown()));
    await tester.tap(find.text("Agree and Send"));
    await settleIo(tester, until: appears(find.byKey(const ValueKey("gemini-error"))));
    expect(find.text("Couldn't get a template"), findsOneWidget);
    expect(find.byKey(const ValueKey("scan-template-sample-rows")), findsOneWidget);
    expect(find.text("Mask Digits"), findsOneWidget);

    status = 200;
    // The sheet slides back up to its full height.
    await settleIo(tester, rounds: 5);
    await tester.tap(find.text("Send"));
    await settleIo(tester, until: appears(find.byKey(const ValueKey("scan-preview-candidate"))));
    await settleScanPreview(tester);
    expect(sent, hasLength(2));
    expect(sent.last.body, sent.first.body);
    Map<String, Object?>? session = await dbRun(tester, () => store.read("s1"));
    List<Map> events =
        (session!["events"] as List).cast<Map>().where((e) => e["type"] == "gemini").toList();
    expect(events.map((e) => (e["data"] as Map)["passed"]), [false, true]);
  });

  testWidgets('a template that fails the check is offered a repair, and a second failure is final', (tester) async {
    answer = (body) {
      Map<String, Object?> good = answerFromRequest(body);
      for (Object? row in good["rows"] as List) {
        Map r = row as Map;
        if (r["kind"] == "transaction") {
          r["amount"] = (r["amount"] as double) + 1;
          break;
        }
      }
      return good;
    };
    await openPreview(tester);
    await tester.ensureVisible(find.byKey(const ValueKey("scan-preview-ask-gemini")));
    await tester.tap(find.byKey(const ValueKey("scan-preview-ask-gemini")));
    await settleIo(tester, until: appears(sheetShown()));
    await tester.tap(find.text("Agree and Send"));
    await settleIo(tester, until: appears(find.text("The template didn't match")));
    expect(sent, hasLength(1));
    expect(find.text("The template didn't match"), findsOneWidget);

    // The repair goes through the sheet again: nothing is sent until Send.
    await tester.tap(find.text("Try again"));
    await settleIo(tester, until: appears(find.textContaining("Previous template")));
    expect(sent, hasLength(1));
    expect(find.textContaining("Previous template"), findsWidgets);
    await tester.tap(find.text("Send"));
    await settleIo(tester, until: appears(find.byKey(const ValueKey("scan-preview-template-failed"))));
    expect(sent, hasLength(2));
    expect(find.byKey(const ValueKey("scan-preview-template-failed")), findsOneWidget);
    expect(find.byKey(const ValueKey("scan-preview-send-diagnostics")), findsOneWidget);
    expect(find.byKey(const ValueKey("scan-preview-candidate")), findsNothing);
    ScanSessionMeta meta = (await dbRun(tester, store.list)).single;
    expect(meta.verdict, ScanSessionVerdict.templateFailed);
  });
}
