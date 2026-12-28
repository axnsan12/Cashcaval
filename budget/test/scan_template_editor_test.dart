import 'dart:convert';
import 'dart:io';

import 'package:budget/pages/external/scanTemplateEditorPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/scan/classifier.dart';
import 'package:budget/struct/external/scan/scanDiagnostics.dart';
import 'package:budget/struct/external/scan/scanRun.dart';
import 'package:budget/struct/external/scan/scanSession.dart';
import 'package:budget/struct/external/scan/scanSnapshot.dart';
import 'package:budget/struct/external/scan/scanTemplateSession.dart';
import 'package:budget/struct/external/scan/templateInterpreter.dart';
import 'package:budget/struct/ai/geminiClient.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/widgets/radioItems.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/scan_fixtures.dart';
import 'helpers/settle_io.dart';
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
      String outline = scanStructureOutline(twoLists(), testDateWords, mask: true, seed: 3);
      expect(outline, contains("FrameLayout"));
      expect(outline, contains("RecyclerView #history [scrollable]"));
      expect(outline, contains('TextView "Cafe Luna"'));
      expect(outline, isNot(contains("9,50")));
      expect(outline, isNot(contains("61,00")));
      expect(scanStructureOutline(twoLists(), testDateWords, mask: false, seed: 3), contains("9,50 RON"));
      expect(scanStructureOutline(twoLists(), testDateWords, mask: true, seed: 3), outline);
    });

    test("stops at the line limit and says how many nodes it left out", () {
      String outline = scanStructureOutline(twoLists(), testDateWords, mask: true, seed: 3, limit: 5);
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

    test("is a part of the request, after the sample rows and what the rules read from them", () {
      AiRequest request = session().buildRequest(model: "m");
      expect(request.dataLabels, ["Sample rows", "Built-in reading", "Screen structure"]);
      expect(request.data[2], contains("RecyclerView #history"));
      String body = jsonEncode(GeminiClient.encodeBody(request));
      expect(body, isNot(contains("9,50")));
    });

    test("is left out when the user turns it off", () {
      AiRequest request = session(withStructure: false).buildRequest(model: "m");
      expect(request.dataLabels, ["Sample rows", "Built-in reading"]);
      expect(request.data, hasLength(2));
    });

    test("stays in the repair round, ahead of the previous template", () {
      ScanTemplateSession s = session();
      s.evaluate(answerFor(s.samples, wrongAmountRow: 1));
      expect(s.repairing, true);
      AiRequest repair = s.buildRequest(model: "m");
      expect(
        repair.dataLabels,
        ["Sample rows", "Built-in reading", "Screen structure", "Previous template", "What was wrong"],
      );
    });

    test("an answer that names a list the screen doesn't have is used without it", () {
      ScanTemplateSession s = session();
      Map<String, Object?> template = templateJson()..["list_view_id"] = "nothing";
      ScanTemplateAttempt attempt = s.evaluate(answerFor(s.samples, template: template));
      expect(attempt.accepted, true);
      expect(attempt.template!.listViewId, isNull);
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
      phoneScreen(tester, width: 360, height: 4000);
      EditedScanTemplate? saved;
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

      // Nothing is set: every field is automatic, the built-in rules read the scan, and Save is off.
      expect(find.text("This template can't be used yet"), findsNothing);
      expect(find.text("3 rows read, 0 left out"), findsOneWidget);
      expect(find.text("Cafe Luna"), findsOneWidget);
      expect(find.text("Automatic"), findsNWidgets(11));
      await tester.ensureVisible(find.byKey(const ValueKey("scan-editor-save")));
      await tester.tap(find.byKey(const ValueKey("scan-editor-save")));
      await tester.pumpAndSettle();
      expect(saved, isNull);
      expect(find.byType(ScanTemplateEditorPage), findsOneWidget);

      // A pattern for one field leaves the others to the rules.
      await typeInto(tester, "scan-editor-scan-editor-merchant", r"^(?<merchant>\w+)");
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text("3 rows read, 0 left out"), findsOneWidget);
      expect(find.text("Cafe Luna"), findsNothing);
      expect(find.text("Cafe"), findsOneWidget);
      await typeInto(tester, "scan-editor-scan-editor-merchant", "");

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
      expect(saved!.template.fields["amount"], contains("(?<amount>"));
      expect(tester.takeException(), isNull);
    });

    for (double scale in [1.0, 1.5]) {
      testWidgets('every filled field shows its label above it, at text scale $scale', (tester) async {
        phoneScreen(tester, width: 360, height: 5000);
        await pumpExternalApp(
          tester,
          ScanTemplateEditorPage(
            scanContext: testScanContext(),
            template: ScanTemplate(
              fields: {
                for (String field in scanTemplateFields.keys) field: "(?<${scanTemplateFields[field]!.first}>$field)",
              },
              headingPattern: "(?<date>heading)",
              ignorePatterns: const ["ignored"],
              listViewId: "list",
              listClass: "ListView",
              debitWords: const ["out"],
              creditWords: const ["in"],
              pendingWords: const ["pending"],
              voidWords: const ["void"],
            ),
          ),
          textScale: scale,
        );
        await tester.pumpAndSettle();
        double above = 0;
        for (String key in [
          for (String name in ["amount", "original-amount", "date", "merchant", "note", "status", "mcc", "balance-after"])
            name,
          ...["heading", "ignore", "list-id", "list-class", "debit-words", "credit-words", "pending-words", "void-words"],
        ]) {
          Rect label = tester.getRect(find.text("scan-editor-$key".tr()));
          Rect field = tester.getRect(find.byKey(ValueKey("scan-editor-scan-editor-$key")));
          expect(label.top, greaterThanOrEqualTo(above), reason: key);
          expect(label.bottom, lessThanOrEqualTo(field.top), reason: key);
          expect(label.right, lessThanOrEqualTo(360), reason: key);
          above = field.bottom;
        }
        expect(tester.takeException(), isNull);
      });
    }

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

    // Saves a scan of `rows` that ran on `at`, and returns what the list shows of it.
    Future<ScanSessionMeta> saveScan(
      ScanDiagnosticsStore store,
      String id,
      DateTime at,
      List<List<String>>? rows, {
      String appVersion = "5.2.0",
    }) async {
      List<ScanSnapshot> screens = rows == null ? const [] : [listScreen(1, rows)];
      ScanDiagnosticsRecorder recorder = ScanDiagnosticsRecorder(
        id: id,
        package: "ro.example.meridian",
        appVersion: appVersion,
        startedAt: at,
      );
      for (ScanSnapshot screen in screens) {
        recorder.snapshot(screen);
      }
      ScanOutcome outcome = readScanSnapshots(screens, testScanContext().on(at));
      await store.save(recorder, outcome);
      return recorder.meta(outcome);
    }

    for (double scale in [1.0, 1.3]) {
      testWidgets('tries the template on another saved scan and keeps what was typed, at text scale $scale', (
        tester,
      ) async {
        phoneScreen(tester, width: 360, height: 3200);
        Directory dir = Directory.systemTemp.createTempSync("scan_editor");
        addTearDown(() => dir.deleteSync(recursive: true));
        ScanDiagnosticsStore store = ScanDiagnosticsStore(dir, now: () => DateTime(2026, 12, 14, 12));
        List<ScanSessionMeta> sessions = (await tester.runAsync(
          () async => [
            await saveScan(store, "new", DateTime(2026, 12, 14, 10), [
              ["Azi"],
              ["Cafe Luna", "-9,50 RON"],
              ["Sushi Bar", "-61,00 RON"],
            ]),
            await saveScan(store, "old", DateTime(2026, 12, 11, 9), [
              ["Azi"],
              ["Kaufland", "-140,00 RON"],
              ["Pharmacy", "-20,00 RON"],
              ["Bolt", "-18,00 RON"],
              ["Plata Alfa", "numai text 12"],
            ], appVersion: "5.1.0"),
            await saveScan(store, "empty", DateTime(2026, 12, 11, 8), null),
            await saveScan(store, "cut", DateTime(2026, 12, 11, 7), [
              ["Azi"],
            ]),
          ],
        ))!;
        // The list keeps the latest three, so the cut-off recording is written after it was pruned.
        await tester.runAsync(() => File("${dir.path}/cut.json").writeAsString('{"format":1,"events":[{"t":0,'));

        EditedScanTemplate? saved;
        await pumpAndOpen(
          tester,
          (context) async => saved = await openScanTemplateEditor(
            context,
            scanContext: testScanContext(),
            snapshots: [
              listScreen(1, [
                ["Azi"],
                ["Cafe Luna", "-9,50 RON"],
                ["Sushi Bar", "-61,00 RON"],
              ]),
            ],
            session: sessions.first,
            sessions: sessions,
            store: store,
          ),
          textScale: scale,
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey("scan-editor-scan")),
            matching: find.textContaining("2 rows read"),
          ),
          findsOneWidget,
        );
        await typeInto(
          tester,
          "scan-editor-scan-editor-amount",
          r"(?<sign>[-+])?(?<amount>[\d.,]+) (?<currency>[A-Z]{3})",
        );
        await typeInto(tester, "scan-editor-scan-editor-heading", r"^(?<date>Azi)$");
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.text("2 rows read, 0 left out"), findsOneWidget);

        Future<void> choose(int index, Future<bool> Function() until) async {
          await tester.ensureVisible(find.byKey(const ValueKey("scan-editor-scan")));
          await tester.tap(find.byKey(const ValueKey("scan-editor-scan")));
          await tester.pumpAndSettle();
          Finder items = find.descendant(
            of: find.byKey(const ValueKey("scan-editor-scans")),
            matching: find.byType(RadioMark),
          );
          expect(items, findsNWidgets(4));
          await tester.tap(items.at(index));
          await settleIo(tester, until: until);
        }

        // The other scan is read at once, and its "Azi" is the day it ran on.
        await choose(1, appears(find.text("3 rows read, 1 left out")));
        expect(find.text("3 rows read, 1 left out"), findsOneWidget);
        expect(find.text("Kaufland"), findsOneWidget);
        expect(find.text("Cafe Luna"), findsNothing);
        expect(find.text("Dec 11"), findsWidgets);
        expect(find.text(r"^(?<date>Azi)$"), findsOneWidget);
        expect(tester.takeException(), isNull);

        await choose(2, appears(find.text("This scan recorded no screens.")));
        expect(find.text("This scan recorded no screens."), findsOneWidget);
        expect(find.byKey(const ValueKey("scan-editor-screens")), findsNothing);
        await choose(3, appears(find.text("This recording can't be read.")));
        expect(find.text("This recording can't be read."), findsOneWidget);
        expect(find.text(r"^(?<date>Azi)$"), findsOneWidget);
        expect(tester.takeException(), isNull);

        await choose(1, appears(find.text("3 rows read, 1 left out")));
        await tester.ensureVisible(find.byKey(const ValueKey("scan-editor-save")));
        await tester.tap(find.byKey(const ValueKey("scan-editor-save")));
        await tester.pumpAndSettle();
        // The template is for the app version of the newest scan it was tried on, not of the last one.
        expect(saved!.session!.appVersion, "5.2.0");
        expect(saved!.template.headingPattern, r"^(?<date>Azi)$");
      });
    }

    testWidgets('leaving with unsaved patterns asks first, by Back and by the swipe down', (tester) async {
      phoneScreen(tester, width: 360, height: 1500);
      int closed = 0;
      EditedScanTemplate? saved;
      Future<void> open(BuildContext context) async {
        saved = await openScanTemplateEditor(
          context,
          scanContext: testScanContext(),
          snapshots: recorded(),
          template: ScanTemplate(fields: {"amount": r"(?<amount>[\d.,]+) RON"}, debitWords: ["paid", "sent"]),
        );
        closed++;
      }

      Finder popup = find.text("Discard Changes?");
      await pumpAndOpen(tester, open, textScale: 1.3);

      // Nothing was changed: Back closes the editor at once.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(popup, findsNothing);
      expect(closed, 1);

      // Back right after a keystroke, before the scan is read again.
      await tester.tap(find.text("open"));
      await tester.pumpAndSettle();
      await typeInto(tester, "scan-editor-scan-editor-merchant", r"^(?<merchant>[^|]+)");
      await tester.pump();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(popup, findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text("Cancel"));
      await tester.pumpAndSettle();
      expect(closed, 1);
      expect(find.text(r"^(?<merchant>[^|]+)"), findsOneWidget);

      // The swipe down asks too, and Discard closes the editor without a template.
      await tester.drag(find.byType(CustomScrollView).last, const Offset(0, 1500));
      await tester.pumpAndSettle();
      await tester.dragFrom(const Offset(180, 300), const Offset(0, 400));
      await tester.pumpAndSettle();
      expect(popup, findsOneWidget);
      await tester.tap(find.text("Discard"));
      await tester.pumpAndSettle();
      expect(closed, 2);
      expect(saved, isNull);

      // Typing the old text back leaves nothing to discard.
      await tester.tap(find.text("open"));
      await tester.pumpAndSettle();
      await typeInto(tester, "scan-editor-scan-editor-merchant", "x");
      await typeInto(tester, "scan-editor-scan-editor-merchant", "");
      await tester.pump(const Duration(milliseconds: 500));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(popup, findsNothing);
      expect(closed, 3);

      // Save doesn't ask.
      await tester.tap(find.text("open"));
      await tester.pumpAndSettle();
      await typeInto(tester, "scan-editor-scan-editor-merchant", r"^(?<merchant>[^|]+)");
      await tester.pump(const Duration(milliseconds: 500));
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey("scan-editor-save")),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(find.byKey(const ValueKey("scan-editor-save")));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey("scan-editor-save")));
      await tester.pumpAndSettle();
      expect(popup, findsNothing);
      expect(saved!.template.fields["merchant"], r"^(?<merchant>[^|]+)");
      expect(tester.takeException(), isNull);
    });

    testWidgets('a template tried only on an older scan is for the version of that scan', (tester) async {
      phoneScreen(tester, width: 360, height: 3200);
      ScanSessionMeta meta(String id, DateTime at, String version) =>
          ScanSessionMeta(id: id, startedAt: at, package: "ro.example.meridian", appVersion: version);
      ScanSessionMeta old = meta("old", DateTime(2026, 12, 11), "5.1.0");
      EditedScanTemplate? saved;
      await pumpAndOpen(
        tester,
        (context) async => saved = await openScanTemplateEditor(
          context,
          scanContext: testScanContext(),
          snapshots: recorded(),
          session: old,
          sessions: [meta("new", DateTime(2026, 12, 14), "5.2.0"), old],
          template: ScanTemplate(fields: {"amount": r"(?<amount>[\d.,]+) RON"}),
        ),
      );
      await tester.ensureVisible(find.byKey(const ValueKey("scan-editor-save")));
      await tester.tap(find.byKey(const ValueKey("scan-editor-save")));
      await tester.pumpAndSettle();
      expect(saved!.session!.appVersion, "5.1.0");
    });

    testWidgets('the recorded screens show what the template makes of them and fill in the list', (tester) async {
      phoneScreen(tester, width: 360, height: 3200);
      await pumpExternalApp(
        tester,
        ScanTemplateEditorPage(scanContext: testScanContext(), snapshots: [twoLists()]),
      );
      Future<void> openScreens() async {
        await tester.ensureVisible(find.byKey(const ValueKey("scan-editor-screens")));
        await tester.tap(find.byKey(const ValueKey("scan-editor-screens")));
        await tester.pumpAndSettle();
      }

      // With nothing set, the screens show what the built-in rules read. They take the offers for the list.
      await openScreens();
      expect(find.text("built-in rules"), findsOneWidget);
      expect(find.text("No amount in the row"), findsNWidgets(8));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      await typeInto(
        tester,
        "scan-editor-scan-editor-amount",
        r"(?<sign>[-+])?(?<amount>[\d.,]+) (?<currency>[A-Z]{3})",
      );
      await typeInto(tester, "scan-editor-scan-editor-heading", r"^(?<date>Azi)$");
      await openScreens();
      expect(find.text("template as typed"), findsOneWidget);
      expect(find.text("The template's patterns didn't match"), findsNWidgets(8));

      await tester.tap(find.text("All nodes"));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining("#history"));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey("scan-node-use-id")));
      await tester.pumpAndSettle();
      await dismissSnackbars(tester);
      expect(find.text("ro.example.meridian:id/history"), findsOneWidget);
      expect(find.text("2 rows read, 0 left out"), findsOneWidget);
      expect(find.text(r"^(?<date>Azi)$"), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    for (double scale in [1.0, 1.5]) {
      testWidgets('removing a stored template asks first, at text scale $scale', (tester) async {
        phoneScreen(tester, width: 360, height: 4600);
        int removed = 0;
        await pumpAndOpen(
          tester,
          (context) => openScanTemplateEditor(
            context,
            scanContext: testScanContext(),
            snapshots: recorded(),
            template: ScanTemplate(fields: {"amount": r"(?<amount>[\d.,]+) RON"}),
            onRemove: () async => removed++,
          ),
          textScale: scale,
        );
        Finder remove = find.byKey(const ValueKey("scan-editor-remove"));
        Finder question = find.text("Remove this template?");
        await tester.ensureVisible(remove);
        await tester.pumpAndSettle();
        expect(tester.getRect(remove).left, greaterThanOrEqualTo(16));
        await tester.tap(remove);
        await tester.pumpAndSettle();
        expect(question, findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.tap(find.text("Cancel"));
        await tester.pumpAndSettle();
        expect(removed, 0);
        expect(question, findsNothing);
        expect(remove, findsOneWidget);

        await tester.tap(remove);
        await tester.pumpAndSettle();
        await tester.tap(find.text("Remove"));
        await tester.pumpAndSettle();
        expect(removed, 1);
        expect(find.byType(ScanTemplateEditorPage), findsNothing);
        expect(tester.takeException(), isNull);
      });
    }
  });
}
