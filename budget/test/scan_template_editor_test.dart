import 'dart:convert';

import 'package:budget/pages/external/scanTemplateEditorPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/scan/classifier.dart';
import 'package:budget/struct/external/scan/scanDiagnostics.dart';
import 'package:budget/struct/external/scan/scanRun.dart';
import 'package:budget/struct/external/scan/scanSession.dart';
import 'package:budget/struct/external/scan/scanSnapshot.dart';
import 'package:budget/struct/external/scan/scanTemplateSession.dart';
import 'package:budget/struct/external/scan/templateInterpreter.dart';
import 'package:budget/struct/gemini/geminiClient.dart';
import 'package:budget/struct/gemini/geminiRequest.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/scan_fixtures.dart';
import 'helpers/widget_harness.dart';
import 'scan_template_session_test.dart' show answerFor, invented, templateJson;

// What a scan template can say about the tree itself (the list's view id and class), the screen
// structure a request can carry, and the editor that tries a template on a recorded scan. Every
// screen is invented.

// A window with a long list of offers above the list of transactions. The generic search takes the
// offers, which have more rows.
ScanSnapshot twoLists() => ScanSnapshot(
  sequence: 1,
  timeMs: DateTime(2026, 12, 14, 10).millisecondsSinceEpoch,
  package: "ro.example.meridian",
  root: ScanNode(
    cls: "android.widget.FrameLayout",
    children: [
      ScanNode(
        cls: "androidx.recyclerview.widget.RecyclerView",
        viewId: "ro.example.meridian:id/offers",
        scrollable: true,
        children: [
          for (int i = 0; i < 8; i++) listRow(["Offer $i", "Save ${i + 1}0%"]),
        ],
      ),
      ScanNode(
        cls: "androidx.recyclerview.widget.RecyclerView",
        viewId: "ro.example.meridian:id/history",
        scrollable: true,
        children: [
          listRow(["Azi"]),
          listRow(["Cafe Luna", "-9,50 RON"]),
          listRow(["Sushi Bar", "-61,00 RON"]),
        ],
      ),
    ],
  ),
);

void main() {
  group("the list hint", () {
    test("picks the node a view id names, and falls back when none matches", () {
      ScanNode root = twoLists().root;
      expect(findScanList(root)!.viewId, endsWith("offers"));
      expect(findScanList(root, hint: const ScanListHint(viewId: "history"))!.viewId, endsWith("history"));
      expect(
        findScanList(root, hint: const ScanListHint(viewId: "ro.example.meridian:id/history"))!.viewId,
        endsWith("history"),
      );
      expect(findScanList(root, hint: const ScanListHint(viewId: "missing"))!.viewId, endsWith("offers"));
      expect(findScanList(root, hint: const ScanListHint())!.viewId, endsWith("offers"));
    });

    test("matches a class by its last part", () {
      ScanListHint hint = const ScanListHint(cls: "RecyclerView", viewId: "history");
      expect(hint.matches(findScanList(twoLists().root, hint: hint)!), true);
      expect(
        const ScanListHint(cls: "ListView").matches(ScanNode(cls: "androidx.recyclerview.widget.RecyclerView")),
        false,
      );
    });

    test("a template with a hint reads the list the generic search would skip", () {
      ScanTemplate template = ScanTemplate(
        fields: {"amount": r"(?<sign>[-+])?(?<amount>[\d.,]+) (?<currency>[A-Z]{3})"},
        headingPattern: r"^(?<date>Azi)$",
        decimalSeparator: ",",
        listViewId: "history",
      );
      ScanOutcome generic = readScanSnapshots([twoLists()], testScanContext(), const GenericScanRowReader());
      ScanOutcome hinted = readScanSnapshots([twoLists()], testScanContext(), template);
      expect(generic.transactions, isEmpty);
      expect(hinted.transactions.length, 2);
    });

    test("is kept in the stored template and left out when empty", () {
      ScanTemplate template = ScanTemplate(
        fields: {"amount": r"(?<amount>\d+)"},
        listViewId: "history",
        listClass: "RecyclerView",
      );
      ScanTemplate back = ScanTemplate.fromJson(jsonDecode(jsonEncode(template.toJson())))!;
      expect(back.listViewId, "history");
      expect(back.listClass, "RecyclerView");
      expect(back.listHint, isNotNull);
      Map<String, Object?> plain = ScanTemplate(fields: {"amount": r"(?<amount>\d+)"}).toJson();
      expect(plain.containsKey("listViewId"), false);
      expect(ScanTemplate.fromJson(plain)!.listHint, isNull);
    });
  });

  group("the screen structure in a request", () {
    test("is an indented outline with ids, flags and masked texts", () {
      String outline = scanStructureOutline(twoLists(), mask: true, seed: 3);
      expect(outline, contains("FrameLayout"));
      expect(outline, contains("RecyclerView #history [scrollable]"));
      expect(outline, contains('TextView "Cafe Luna"'));
      expect(outline, isNot(contains("9,50")));
      expect(outline, isNot(contains("61,00")));
      expect(scanStructureOutline(twoLists(), mask: false, seed: 3), contains("9,50 RON"));
      expect(scanStructureOutline(twoLists(), mask: true, seed: 3), outline);
    });

    test("stops at the line limit and says how many nodes it left out", () {
      String outline = scanStructureOutline(twoLists(), mask: true, seed: 3, limit: 5);
      List<String> lines = outline.split("\n");
      expect(lines.length, 6);
      expect(lines.last, matches(RegExp(r"^\.\.\. \d+ more nodes$")));
    });

    ScanTemplateSession session({bool withStructure = true, bool mask = true}) => ScanTemplateSession(
      samples: invented,
      context: testScanContext(),
      accountCurrency: "ron",
      maskSeed: 5,
      mask: mask,
      structure: withStructure ? twoLists() : null,
    );

    test("is a second part of the request, after the sample rows", () {
      GeminiRequest request = session().buildRequest(model: "m");
      expect(request.dataLabels, ["Sample rows", "Screen structure"]);
      expect(request.data[1], contains("RecyclerView #history"));
      String body = jsonEncode(GeminiClient.encodeBody(request));
      expect(body, isNot(contains("9,50")));
    });

    test("is left out when the user turns it off", () {
      GeminiRequest request = session(withStructure: false).buildRequest(model: "m");
      expect(request.dataLabels, ["Sample rows"]);
      expect(request.data, hasLength(1));
    });

    test("stays in the repair round, ahead of the previous template", () {
      ScanTemplateSession s = session();
      s.evaluate(answerFor(s.samples, wrongAmountRow: 1));
      expect(s.repairing, true);
      GeminiRequest repair = s.buildRequest(model: "m");
      expect(repair.dataLabels, ["Sample rows", "Screen structure", "Previous template", "What was wrong"]);
    });

    test("an answer that names a list the screen doesn't have is rejected", () {
      ScanTemplateSession s = session();
      Map<String, Object?> template = templateJson()..["list_view_id"] = "nothing";
      ScanTemplateAttempt attempt = s.evaluate(answerFor(s.samples, template: template));
      expect(attempt.accepted, false);
      expect(attempt.rejection!.kind, ScanTemplateRejectionKind.format);
    });

    test("an answer that names the list the screen has is accepted and keeps the hint", () {
      ScanTemplateSession s = session();
      Map<String, Object?> template = templateJson()..["list_view_id"] = "history";
      ScanTemplateAttempt attempt = s.evaluate(answerFor(s.samples, template: template));
      expect(attempt.accepted, true);
      expect(attempt.template!.listViewId, "history");
    });
  });

  test("a stored session gives back its snapshots in order", () {
    ScanDiagnosticsRecorder recorder = ScanDiagnosticsRecorder(id: "s1", package: "ro.example.meridian");
    recorder.snapshot(
      listScreen(2, [
        ["Cafe Luna", "-9,50 RON"],
      ]),
    );
    recorder.snapshot(
      listScreen(1, [
        ["Sushi Bar", "-61,00 RON"],
      ]),
    );
    ScanOutcome outcome = readScanSnapshots([], testScanContext());
    Map<String, Object?> json = jsonDecode(jsonEncode(recorder.toJson(outcome))) as Map<String, Object?>;
    List<ScanSnapshot> back = scanSnapshotsOfSession(json);
    expect(back.map((s) => s.sequence), [1, 2]);
    expect(back.first.root.walk().any((n) => n.label == "Sushi Bar"), true);
  });

  group("the editor", () {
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
      await loadTestSettings({});
    });

    List<ScanSnapshot> recorded() => [
      listScreen(1, [
        ["Azi"],
        ["Cafe Luna", "-9,50 RON"],
        ["Sushi Bar", "-61,00 RON"],
        ["Salary", "+4.250,00 RON"],
      ]),
    ];

    Future<void> typeInto(WidgetTester tester, String key, String text) async {
      Finder field = find.descendant(of: find.byKey(ValueKey(key)), matching: find.byType(EditableText));
      await tester.ensureVisible(field);
      await tester.enterText(field, text);
    }

    testWidgets('shows the scan read with the typed patterns, row by row, and saves the template', (tester) async {
      phoneScreen(tester, width: 360, height: 2600);
      ScanTemplate? saved;
      await pumpExternalApp(
        tester,
        Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () async => saved = await openScanTemplateEditor(
                  context,
                  scanContext: testScanContext(),
                  snapshots: recorded(),
                ),
                child: Text("open"),
              ),
            ),
          ),
        ),
        textScale: 1.5,
      );
      await tester.tap(find.text("open"));
      await tester.pumpAndSettle();

      // No amount pattern yet: the template can't be used and Save is off.
      expect(find.text("This template can't be used yet"), findsOneWidget);
      expect(find.byKey(const ValueKey("scan-editor-counts")), findsNothing);

      await typeInto(
        tester,
        "scan-editor-scan-editor-amount",
        r"(?<sign>[-+])?(?<amount>[\d.,]+) (?<currency>[A-Z]{3})",
      );
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text("This template can't be used yet"), findsNothing);

      // Rows without a date make no list: the editor says what the closest screen reads as.
      expect(find.text("0 rows read, 0 left out"), findsOneWidget);
      expect(find.byKey(const ValueKey("scan-editor-nothing")), findsOneWidget);
      expect(find.textContaining("a list with amounts but no dates"), findsOneWidget);

      await typeInto(tester, "scan-editor-scan-editor-heading", r"^(?<date>Azi)$");
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byKey(const ValueKey("scan-editor-nothing")), findsNothing);
      expect(find.text("3 rows read, 0 left out"), findsOneWidget);
      expect(find.text("Cafe Luna | -9,50 RON"), findsWidgets);

      // A pattern that matches one row leaves the others out, with their texts.
      await typeInto(tester, "scan-editor-scan-editor-amount", r"(?<amount>61,00) RON");
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byKey(const ValueKey("scan-editor-nothing")), findsOneWidget);
      expect(find.text("Cafe Luna | -9,50 RON"), findsOneWidget);

      await typeInto(
        tester,
        "scan-editor-scan-editor-amount",
        r"(?<sign>[-+])?(?<amount>[\d.,]+) (?<currency>[A-Z]{3})",
      );
      await tester.pump(const Duration(milliseconds: 500));

      // Save checks what was typed a moment ago: a pattern that could freeze the app stays out.
      await typeInto(tester, "scan-editor-scan-editor-heading", r"^(?<date>(\w+\s*)+)$");
      await tester.ensureVisible(find.byKey(const ValueKey("scan-editor-save")));
      await tester.tap(find.byKey(const ValueKey("scan-editor-save")));
      await tester.pumpAndSettle();
      expect(saved, isNull);
      expect(find.textContaining("another unbounded repeat"), findsOneWidget);
      await typeInto(tester, "scan-editor-scan-editor-heading", r"^(?<date>Azi)$");
      await tester.pump(const Duration(milliseconds: 500));

      await tester.ensureVisible(find.byKey(const ValueKey("scan-editor-save")));
      await tester.tap(find.byKey(const ValueKey("scan-editor-save")));
      await tester.pumpAndSettle();
      expect(saved, isNotNull);
      expect(saved!.fields["amount"], contains("(?<amount>"));
      expect(tester.takeException(), isNull);
    });

    testWidgets('tells the user to run a scan when there is nothing to test on', (tester) async {
      phoneScreen(tester, width: 360, height: 2600);
      await pumpExternalApp(
        tester,
        ScanTemplateEditorPage(
          scanContext: testScanContext(),
          template: ScanTemplate(fields: {"amount": r"(?<amount>\d+)"}),
        ),
      );
      expect(find.byKey(const ValueKey("scan-editor-no-scan")), findsOneWidget);
      expect(
        tester
            .widget<EditableText>(
              find.descendant(
                of: find.byKey(const ValueKey("scan-editor-scan-editor-amount")),
                matching: find.byType(EditableText),
              ),
            )
            .controller
            .text,
        r"(?<amount>\d+)",
      );
    });

    testWidgets('a stored template can be removed from the editor', (tester) async {
      phoneScreen(tester, width: 360, height: 2600);
      int removed = 0;
      await pumpExternalApp(
        tester,
        ScanTemplateEditorPage(
          scanContext: testScanContext(),
          snapshots: recorded(),
          template: ScanTemplate(fields: {"amount": r"(?<amount>[\d.,]+) RON"}),
          onRemove: () async => removed++,
        ),
      );
      await tester.ensureVisible(find.byKey(const ValueKey("scan-editor-remove")));
      await tester.tap(find.byKey(const ValueKey("scan-editor-remove")));
      await tester.pump();
      expect(removed, 1);
      Rect box = tester.getRect(find.byKey(const ValueKey("scan-editor-remove")));
      expect(box.left, greaterThanOrEqualTo(16));
    });
  });
}
