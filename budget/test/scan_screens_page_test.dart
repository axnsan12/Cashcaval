import 'package:budget/pages/external/scanScreensPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/scan/classifier.dart';
import 'package:budget/struct/external/scan/scanRows.dart';
import 'package:budget/struct/external/scan/scanRun.dart';
import 'package:budget/struct/external/scan/scanSnapshot.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/scan_fixtures.dart';
import 'helpers/widget_harness.dart';

// The viewer of recorded screens (EA-69) and the sheet of a node (EA-70). Every screen is invented.

const String longId = "ro.example.meridian.banking.transactions.history:id/transaction_history_recycler_view_with_a_long_name";

// Puts the list of a screen under `depth` containers with long view IDs.
ScanSnapshot deepScreen(int sequence, List<List<String>> rows, {int depth = 40}) {
  ScanSnapshot flat = listScreen(sequence, rows, listId: longId);
  ScanNode node = flat.root;
  for (int i = 0; i < depth; i++) {
    node = ScanNode(
      cls: "ro.example.meridian.widgets.NestedCoordinatorContainerLayout$i",
      viewId: "ro.example.meridian:id/container_with_a_long_name_$i",
      bounds: const [0, 0, 1080, 2400],
      children: [node],
    );
  }
  return ScanSnapshot(sequence: sequence, timeMs: flat.timeMs, package: flat.package, root: node, truncated: true);
}

Map<int, ScreenReading> readingsOf(List<ScanSnapshot> snapshots) => {
      for (ScreenReading r in readScanDetailed(snapshots, testScanContext()).readings) r.sequence: r,
    };

const List<List<String>> mixedRows = [
  ["Azi"],
  ["Cafe Luna", "-9,50 RON"],
  ["Sushi Bar", "-61,00 RON"],
  ["Pharmacy", "-20,00 RON"],
  ["Plata Alfa", "numai text 12"],
];

void main() {
  List<String> copied = [];

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await initializeDateFormatting("en");
    await loadAppFonts();
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await loadTestSettings({});
    copied = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == "Clipboard.setData") copied.add((call.arguments as Map)["text"] as String);
        return null;
      },
    );
  });

  tearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(SystemChannels.platform, null));

  Widget viewer(List<ScanSnapshot> snapshots, {int dropped = 0, Map<int, ScreenReading>? readings}) =>
      ScanScreensPage(
        snapshots: snapshots,
        readings: readings ?? readingsOf(snapshots),
        source: "Meridian Pay 5.2.0 · Dec 14, 10:00",
        dropped: dropped,
      );

  testWidgets('shows the rows of a screen, those left out with the reason, and moves between screens', (tester) async {
    phoneScreen(tester, width: 360, height: 1600);
    await pumpExternalApp(
      tester,
      viewer([
        listScreen(1, [["Settings"], ["Notifications"]]),
        listScreen(2, mixedRows, header: ["Account overview"]),
      ], dropped: 3),
    );

    // It opens on the screen with the most rows.
    expect(find.text("Screen 2 of 2"), findsOneWidget);
    expect(find.text("A transaction list · 3 rows read, 1 left out"), findsOneWidget);
    expect(find.text("3 earlier screens not kept"), findsOneWidget);
    expect(find.text("Account overview"), findsOneWidget);
    expect(find.text("−9.50 RON · Dec 14 · Cafe Luna"), findsOneWidget);
    expect(find.text("No amount in the row"), findsOneWidget);
    expect(find.text("Date heading · Dec 14"), findsOneWidget);
    // Containers without a text are left out until the user asks for every node.
    expect(find.text("FrameLayout"), findsNothing);
    await tester.tap(find.text("All nodes"));
    await tester.pumpAndSettle();
    expect(find.text("FrameLayout"), findsOneWidget);

    expect(tester.widget<IconButton>(find.byKey(const ValueKey("scan-screens-next"))).onPressed, isNull);
    await tester.tap(find.byKey(const ValueKey("scan-screens-previous")));
    await tester.pumpAndSettle();
    expect(find.text("Screen 1 of 2"), findsOneWidget);
    expect(find.text("Settings"), findsOneWidget);
    expect(find.text("Cafe Luna"), findsNothing);
    expect(tester.widget<IconButton>(find.byKey(const ValueKey("scan-screens-previous"))).onPressed, isNull);

    // The title opens the list of all screens.
    await tester.tap(find.byKey(const ValueKey("scan-screens-choose")));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey("scan-screen-1")));
    await tester.pumpAndSettle();
    expect(find.text("Screen 2 of 2"), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a row that the edge of the list cuts off says so, also from a recording', (tester) async {
    phoneScreen(tester, width: 360, height: 1600);
    ScanSnapshot screen = listScreen(1, mixedRows.sublist(1), cutFirst: true);
    ScreenReading reading = readingsOf([screen])[1]!;
    for (ScreenReading r in [reading, ScreenReading.fromJson(reading.toJson())!]) {
      await pumpExternalApp(tester, viewer([screen], readings: {1: r}));
      expect(find.text("Cut off by the edge of the list"), findsOneWidget);
      expect(find.textContaining("Cafe Luna"), findsOneWidget);
    }
  });

  testWidgets('a row that changed while it was read says so', (tester) async {
    phoneScreen(tester, width: 360, height: 1600);
    ScanSnapshot screen = listScreen(1, mixedRows, unsteady: {1});
    await pumpExternalApp(tester, viewer([screen], readings: readingsOf([screen])));
    expect(find.text("Changed while it was read"), findsOneWidget);
  });

  testWidgets('closes and opens a node, and searches every node', (tester) async {
    phoneScreen(tester, width: 360, height: 1600);
    await pumpExternalApp(tester, viewer([listScreen(1, mixedRows)]));
    expect(find.text("Sushi Bar"), findsOneWidget);

    // The list is the first line. Its arrow hides the rows.
    await tester.tap(find.byIcon(Icons.expand_more_rounded).first);
    await tester.pumpAndSettle();
    expect(find.text("Sushi Bar"), findsNothing);
    expect(find.text("RecyclerView"), findsOneWidget);
    await tester.tap(find.descendant(of: find.byType(SliverList), matching: find.byIcon(Icons.chevron_right_rounded)));
    await tester.pumpAndSettle();
    expect(find.text("Sushi Bar"), findsOneWidget);

    Finder search = find.descendant(
      of: find.byKey(const ValueKey("scan-screens-search")),
      matching: find.byType(EditableText),
    );
    await tester.enterText(search, "sushi");
    await tester.pumpAndSettle();
    expect(find.text("Sushi Bar"), findsOneWidget);
    expect(find.text("Cafe Luna"), findsNothing);
    expect(find.byKey(const ValueKey("scan-screens-filter")), findsNothing);
    await tester.enterText(search, "nothing like it");
    await tester.pumpAndSettle();
    expect(find.text("No node matches"), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a tap on a node shows its values, and only a tap on a value copies it', (tester) async {
    phoneScreen(tester, width: 360, height: 1600);
    await pumpExternalApp(tester, viewer([listScreen(1, mixedRows, listId: longId)]), textScale: 1.3);

    // The row itself: the text that the patterns read.
    await tester.tap(find.text("−9.50 RON · Dec 14 · Cafe Luna"));
    await tester.pumpAndSettle();
    expect(find.text("Cafe Luna | -9,50 RON"), findsOneWidget);
    expect(find.text("0, 560 · 1080 × 160"), findsOneWidget);
    expect(copied, isEmpty);
    await tester.tap(find.byKey(const ValueKey("scan-node-row")));
    await tester.pump();
    expect(copied, ["Cafe Luna | -9,50 RON"]);
    // A viewer that isn't opened from the editor has no template to fill in.
    expect(find.byKey(const ValueKey("scan-node-use-class")), findsNothing);
    await dismissSnackbars(tester);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    await tester.tap(find.text("RecyclerView"));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey("scan-node-id")));
    await tester.pump();
    expect(copied.last, longId);
    await dismissSnackbars(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('from the editor, a node with children gives its view ID or its class', (tester) async {
    phoneScreen(tester, width: 360, height: 1600);
    List<ScanSnapshot> screens = [listScreen(1, mixedRows)];
    List<ScanListHint?> picked = [];
    Future<void> open(BuildContext context) async => picked.add(await openScanScreens(
          context,
          snapshots: screens,
          readings: readingsOf(screens),
          source: "template as typed",
          pickList: true,
        ));
    await pumpAndOpen(tester, open);

    // A text can't be the list.
    await tester.tap(find.text("Cafe Luna"));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey("scan-node-class")), findsOneWidget);
    expect(find.byKey(const ValueKey("scan-node-use-class")), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    await tester.tap(find.text("RecyclerView"));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey("scan-node-use-id")));
    await tester.pumpAndSettle();
    expect(picked.single!.viewId, "list");
    expect(picked.single!.cls, isNull);
    expect(find.byKey(const ValueKey("scan-screens-bar")), findsNothing);

    await tester.tap(find.text("open"));
    await tester.pumpAndSettle();
    await tester.tap(find.text("RecyclerView"));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey("scan-node-use-class")));
    await tester.pumpAndSettle();
    expect(picked.last!.cls, "androidx.recyclerview.widget.RecyclerView");
    expect(tester.takeException(), isNull);
  });

  for (double scale in [1.0, 1.3]) {
    testWidgets('a deep tree with long view IDs stays within a 360 dp screen at text scale $scale', (tester) async {
      phoneScreen(tester, width: 360, height: 6000);
      await pumpExternalApp(
        tester,
        viewer([
          deepScreen(1, [
            ["Azi"],
            ["A merchant with a very long name that doesn't fit on one line of a phone", "-9,50 RON"],
            ["Sushi Bar", "-61,00 RON"],
          ]),
        ]),
        textScale: scale,
      );
      expect(find.text("Cut off · the screen has more nodes"), findsOneWidget);
      await tester.tap(find.text("All nodes"));
      await tester.pumpAndSettle();
      expect(find.text("NestedCoordinatorContainerLayout0"), findsOneWidget);
      double? before;
      for (String text in ["NestedCoordinatorContainerLayout39", "RecyclerView", "Sushi Bar"]) {
        Rect box = tester.getRect(find.text(text).first);
        // A deeper node starts further in and keeps room for its text.
        expect(box.left, greaterThan(before ?? 0));
        expect(box.left, lessThan(180));
        expect(box.right, lessThanOrEqualTo(360 - 18));
        before = box.left;
      }
      // The arrow of a row with several lines is level with the first one.
      Finder row = find.ancestor(of: find.text("RecyclerView"), matching: find.byType(Stack)).first;
      Rect arrow = tester.getRect(find.descendant(of: row, matching: find.byIcon(Icons.expand_more_rounded)));
      Rect name = tester.getRect(find.text("RecyclerView"));
      expect(tester.getSize(row).height, greaterThan(name.height * 2));
      expect((arrow.center.dy - name.center.dy).abs(), lessThan(2));
      expect(tester.takeException(), isNull);

      await tester.tap(find.text("RecyclerView"));
      await tester.pumpAndSettle();
      Rect value = tester.getRect(find.text(longId));
      expect(value.right, lessThanOrEqualTo(342));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('builds only the lines in view of a screen at the node limit', (tester) async {
    phoneScreen(tester, width: 360, height: 800);
    // The service cuts a tree at 2,500 nodes: 830 rows of three.
    ScanSnapshot large = listScreen(1, [for (int i = 0; i < 830; i++) ["Shop $i", "-${i + 1},00 RON"]]);
    await pumpExternalApp(tester, viewer([large]));
    await tester.tap(find.text("All nodes"));
    await tester.pumpAndSettle();
    expect(find.textContaining("Shop ", findRichText: false).evaluate().length, lessThan(60));
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -3000));
    await tester.pumpAndSettle();
    expect(find.text("Shop 0"), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a long list of screens opens at the current one', (tester) async {
    phoneScreen(tester, width: 360, height: 800);
    List<ScanSnapshot> screens = [
      for (int i = 1; i <= 80; i++) listScreen(i, i == 60 ? mixedRows : [["Settings $i"], ["Notifications"]]),
    ];
    await pumpExternalApp(tester, viewer(screens), textScale: 1.3);
    expect(find.text("Screen 60 of 80"), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey("scan-screens-choose")));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey("scan-screen-59")), findsOneWidget);
    expect(find.byKey(const ValueKey("scan-screen-0")), findsNothing);
    await tester.tap(find.byKey(const ValueKey("scan-screen-60")));
    await tester.pumpAndSettle();
    expect(find.text("Screen 61 of 80"), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('without screens or without readings, the page still opens', (tester) async {
    phoneScreen(tester, width: 360, height: 1200);
    await pumpExternalApp(tester, viewer(const []));
    expect(find.text("This scan recorded no screens."), findsOneWidget);
    expect(find.byKey(const ValueKey("scan-screens-bar")), findsNothing);
    expect(tester.takeException(), isNull);

    await pumpExternalApp(
      tester,
      viewer([ScanSnapshot(sequence: 1, timeMs: 0, package: "", root: ScanNode())], readings: const {}),
    );
    expect(find.text("Not read"), findsOneWidget);
    expect(find.text("No node with text"), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
