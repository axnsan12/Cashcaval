import 'dart:convert';
import 'dart:io';

import 'package:budget/struct/external/scan/classifier.dart';
import 'package:budget/struct/external/scan/scanDiagnostics.dart';
import 'package:budget/struct/external/scan/scanRows.dart';
import 'package:budget/struct/external/scan/scanRun.dart';
import 'package:budget/struct/external/scan/scanScreenTree.dart';
import 'package:budget/struct/external/scan/scanSession.dart';
import 'package:budget/struct/external/scan/scanSnapshot.dart';
import 'package:budget/struct/external/scan/templateInterpreter.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/scan_fixtures.dart';

// The tree of a recorded screen: which nodes became rows, which nodes are lines, and what a stored session
// gives back. Every screen is invented.

// A list with a payment, a row without an amount, a divider without a text and a heading.
ScanSnapshot mixedScreen(int sequence) => ScanSnapshot(
      sequence: sequence,
      timeMs: DateTime(2026, 12, 14, 10).millisecondsSinceEpoch,
      package: "ro.example.meridian",
      root: ScanNode(cls: "android.widget.FrameLayout", children: [
        label("Account overview"),
        ScanNode(
          cls: "androidx.recyclerview.widget.RecyclerView",
          viewId: "ro.example.meridian:id/list",
          scrollable: true,
          children: [
            listRow(["Azi"]),
            listRow(["Cafe Luna", "-9,50 RON"]),
            ScanNode(cls: "android.view.View"),
            listRow(["Plata Alfa", "numai text 12"]),
            listRow(["Sushi Bar", "-61,00 RON"]),
          ],
        ),
      ]),
    );

Map<String, Object?> stored(ScanDiagnosticsRecorder recorder, ScanOutcome outcome) =>
    jsonDecode(jsonEncode(recorder.toJson(outcome))) as Map<String, Object?>;

// Records a scan of `snapshots` as a finished run does.
Map<String, Object?> recordedSession(
  List<ScanSnapshot> snapshots, {
  ScanRowReader reader = const GenericScanRowReader(),
  ScanDiagnosticsLimits limits = const ScanDiagnosticsLimits(),
}) {
  ScanDiagnosticsRecorder recorder = ScanDiagnosticsRecorder(id: "s1", package: "ro.example.meridian", limits: limits);
  ScanSession session = ScanSession(context: testScanContext(), reader: reader, trace: recorder);
  for (ScanSnapshot snapshot in snapshots) {
    session.add(snapshot);
  }
  return stored(recorder, session.outcome);
}

List<String?> textsOf(List<ScanTreeLine> lines) => [for (ScanTreeLine l in lines) l.node.label ?? scanShortClass(l.node)];

void main() {
  group("the nodes that a reading used", () {
    test("are the list and its rows, each with what became of it", () {
      ScanSnapshot screen = mixedScreen(1);
      ScreenReading reading = readScanDetailed([screen], testScanContext()).readings.single;
      ScanScreenMarks marks = markScanScreen(screen, reading);
      expect(marks.list!.viewId, endsWith("list"));
      List<ScanNode> children = marks.list!.children;
      expect(marks.rows[children[0]]!.kind, ScanRowKind.heading);
      expect(marks.rows[children[1]]!.fields!.merchant, "Cafe Luna");
      expect(marks.rows.containsKey(children[2]), false);
      expect(marks.rows[children[3]]!.reason, ScanRejectReason.noAmount);
      expect(marks.rows[children[4]]!.fields!.amount, -61);
    });

    test("come back from a stored session as the scan read them", () {
      Map<String, Object?> session = recordedSession([mixedScreen(1)]);
      ScanSnapshot screen = scanSnapshotsOfSession(session).single;
      ScreenReading reading = scanReadingsOfSession(session)[1]!;
      expect(reading.verdict, ScanScreenVerdict.transactionList);
      ScanScreenMarks marks = markScanScreen(screen, reading);
      ScanRow row = marks.rows[marks.list!.children[1]]!;
      expect(row.kind, ScanRowKind.transaction);
      expect(row.fields!.amount, -9.5);
      expect(row.fields!.currency, "ron");
      expect(row.date, DateTime(2026, 12, 14));
      expect(marks.rows[marks.list!.children[3]]!.reason, ScanRejectReason.noAmount);
    });

    test("are those of the list with the texts of the reading when two lists share a class and an ID", () {
      ScanNode listOf(List<List<String>> rows) => ScanNode(
            cls: "ListView",
            viewId: "list",
            scrollable: true,
            children: [for (List<String> row in rows) listRow(row)],
          );
      ScanSnapshot screen = ScanSnapshot(
        sequence: 1,
        timeMs: 0,
        package: "ro.example.meridian",
        root: ScanNode(children: [
          listOf([["Offer", "1"], ["Offer", "2"], ["Offer", "3"]]),
          listOf([["Azi"], ["Cafe Luna", "-9,50 RON"], ["Sushi Bar", "-61,00 RON"], ["Bolt", "-18,00 RON"]]),
        ]),
      );
      ScreenReading reading = readScanDetailed([screen], testScanContext()).readings.single;
      expect(markScanScreen(screen, reading).list, same(screen.root.children[1]));
    });

    test("are the list alone when the app hides its rows, and none without a list or a match", () {
      ScanSnapshot hidden = ScanSnapshot(
        sequence: 1,
        timeMs: 0,
        package: "ro.example.meridian",
        root: ScanNode(children: [
          ScanNode(cls: "ListView", scrollable: true, children: [for (int i = 0; i < 4; i++) ScanNode(cls: "View")]),
        ]),
      );
      ScreenReading reading = readScanDetailed([hidden], testScanContext()).readings.single;
      expect(reading.verdict, ScanScreenVerdict.hidden);
      ScanScreenMarks marks = markScanScreen(hidden, reading);
      expect(marks.list, same(hidden.root.children.single));
      expect(marks.rows, isEmpty);

      expect(markScanScreen(hidden, null).list, isNull);
      ScreenReading other = readScanDetailed([mixedScreen(1)], testScanContext()).readings.single;
      expect(markScanScreen(hidden, other).list, isNull);
      expect(markScanScreen(hidden, ScreenReading(sequence: 1, verdict: ScanScreenVerdict.noList)).list, isNull);
    });
  });

  group("the lines of a tree", () {
    ScanSnapshot screen = mixedScreen(1);
    ScanScreenMarks marks =
        markScanScreen(screen, readScanDetailed([screen], testScanContext()).readings.single);

    test("hold every node in reading order with its depth", () {
      List<ScanTreeLine> lines = scanTreeLines(screen.root);
      expect(lines.length, screen.root.walk().length);
      expect(textsOf(lines).take(5), ["FrameLayout", "Account overview", "RecyclerView", "ViewGroup", "Azi"]);
      expect([for (ScanTreeLine l in lines.take(5)) l.depth], [0, 1, 1, 2, 3]);
      expect(lines.first.hasMore, true);
      expect(lines[1].hasMore, false);
    });

    test("with text only keep the list and its rows as their parents", () {
      List<ScanTreeLine> lines = scanTreeLines(screen.root, marks: marks, textOnly: true);
      expect(textsOf(lines), [
        "Account overview",
        "RecyclerView",
        "ViewGroup", "Azi",
        "ViewGroup", "Cafe Luna", "-9,50 RON",
        "ViewGroup", "Plata Alfa", "numai text 12",
        "ViewGroup", "Sushi Bar", "-61,00 RON",
      ]);
      expect([for (ScanTreeLine l in lines.take(4)) l.depth], [0, 0, 1, 2]);
    });

    test("leave out what hangs below a closed node", () {
      Set<ScanNode> closed = {marks.list!.children[1]};
      List<ScanTreeLine> lines = scanTreeLines(screen.root, marks: marks, textOnly: true, closed: closed);
      expect(textsOf(lines), isNot(contains("Cafe Luna")));
      expect(textsOf(lines), contains("Sushi Bar"));
      ScanTreeLine line = lines.firstWhere((l) => l.node == marks.list!.children[1]);
      expect(line.hasMore, true);
      expect(line.open, false);
    });

    test("of a search are the matches in texts, IDs and classes, under their list and row", () {
      expect(textsOf(scanTreeLines(screen.root, marks: marks, query: "luna")),
          ["RecyclerView", "ViewGroup", "Cafe Luna"]);
      expect(textsOf(scanTreeLines(screen.root, marks: marks, textOnly: true, query: "ID/LIST")), ["RecyclerView"]);
      expect(textsOf(scanTreeLines(screen.root, query: "framelayout")), ["FrameLayout"]);
      expect(scanTreeLines(screen.root, marks: marks, query: "missing"), isEmpty);
      ScanNode plata = ScanNode(text: "Plată la Meridian");
      expect(scanTreeLines(plata, query: "plata"), hasLength(1));
    });
  });

  test("the first screen shown is the one with the most rows", () {
    List<ScanSnapshot> screens = [
      listScreen(1, [["Settings"], ["Notifications"]]),
      mixedScreen(2),
      listScreen(3, [["Azi"], ["Cafe Luna", "-9,50 RON"], ["Sushi Bar", "-61,00 RON"]]),
    ];
    Map<int, ScreenReading> readings = {
      for (ScreenReading r in readScanDetailed(screens, testScanContext()).readings) r.sequence: r,
    };
    expect(closestScanScreen(screens, readings), 1);
    expect(closestScanScreen(screens, const {}), 0);
  });

  test("a session counts the screens it kept and those it dropped", () {
    Map<String, Object?> session = recordedSession(
      [for (int i = 1; i <= 5; i++) mixedScreen(i)],
      limits: const ScanDiagnosticsLimits(maxSnapshotsPerSession: 3),
    );
    expect(scanScreenCounts(session), (kept: 3, dropped: 2));
    expect(scanReadingsOfSession(session), hasLength(5));
    expect(scanSnapshotsOfSession(session).map((s) => s.sequence), [3, 4, 5]);
    expect(scanScreenCounts(recordedSession(const [])), (kept: 0, dropped: 0));
    expect(scanScreenCounts(const {}), (kept: 0, dropped: 0));
    expect(scanReadingsOfSession(const {}), isEmpty);
  });

  test("a reading with a verdict or a row kind of another version doesn't break the session", () {
    Map<String, Object?> session = {
      "events": [
        {"type": "reading", "data": {"seq": 1, "verdict": "somethingNew"}},
        {"type": "reading", "data": {"seq": 2, "verdict": "noDates", "rows": [{"kind": "newKind", "texts": ["a"]}]}},
        {"type": "reading"},
      ],
    };
    Map<int, ScreenReading> readings = scanReadingsOfSession(session);
    expect(readings.keys, [2]);
    expect(readings[2]!.rows.single.kind, ScanRowKind.noise);
  });

  test("a template with a list hint marks the list it names", () {
    ScanTemplate template = ScanTemplate(
      fields: {"amount": r"(?<sign>[-+])?(?<amount>[\d.,]+) (?<currency>[A-Z]{3})"},
      headingPattern: r"^(?<date>Azi)$",
      listViewId: "list",
    );
    Map<String, Object?> session = recordedSession([mixedScreen(1)], reader: template);
    ScanScreenMarks marks =
        markScanScreen(scanSnapshotsOfSession(session).single, scanReadingsOfSession(session)[1]);
    expect(marks.list!.viewId, endsWith("list"));
    expect(marks.rows[marks.list!.children[3]]!.reason, ScanRejectReason.templateMismatch);
  });

  test("the context of a scan's day reads Today as that day", () {
    ScanOutcome outcome = readScanSnapshots([mixedScreen(1)], testScanContext().on(DateTime(2026, 12, 11, 9)));
    expect(outcome.firstDay, DateTime(2026, 12, 11));
    expect(testScanContext().on(DateTime(2026)).accountCurrency, "ron");
  });

  group("a recording whose file is cut off", () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync("scan_cut"));
    tearDown(() => dir.deleteSync(recursive: true));

    test("reads as gone and stays in the list", () async {
      ScanDiagnosticsStore store = ScanDiagnosticsStore(dir);
      ScanDiagnosticsRecorder recorder = ScanDiagnosticsRecorder(id: "s1", package: "ro.example.meridian")
        ..snapshot(mixedScreen(1));
      await store.save(recorder, readScanSnapshots([mixedScreen(1)], testScanContext()));
      expect(await store.read("s1"), isNotNull);
      File file = File("${dir.path}/s1.json");
      // The cut falls inside the two bytes of a letter with a diacritic.
      List<int> bytes = utf8.encode(await file.readAsString());
      await file.writeAsBytes([...bytes.take(200), ...utf8.encode("ă").take(1)]);
      expect(await store.read("s1"), isNull);
      expect((await store.list()).single.id, "s1");
      await store.flag("s1", true);
      expect(await store.read("missing"), isNull);
    });
  });
}
