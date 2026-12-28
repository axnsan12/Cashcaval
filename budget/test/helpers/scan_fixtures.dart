import 'package:budget/struct/dateWords.dart';
import 'package:budget/struct/external/scan/classifier.dart';
import 'package:budget/struct/external/scan/scanSnapshot.dart';

// Invented accessibility trees in the shapes banking apps use. No real app, bank or customer.

ScanNode label(String text, {int top = 0}) =>
    ScanNode(cls: "android.widget.TextView", text: text, bounds: [0, top, 1080, top + 40]);

// A list row: a container with one text node per entry.
ScanNode listRow(List<String> texts, {int top = 0, int? index, bool unsteady = false, int? moved}) => ScanNode(
      cls: "android.view.ViewGroup",
      bounds: [0, top, 1080, top + 160],
      clickable: true,
      index: index,
      unsteady: unsteady,
      movedTo: moved == null ? null : (top + moved, top + 160 + moved),
      children: [for (int i = 0; i < texts.length; i++) label(texts[i], top: top + i * 40)],
    );

// A row whose top is above the list, which starts at `listTop`: only its last text is visible. Android gives the
// texts past the edge the edge as their top and leaves their bottom above it. With `listBottom`, the bottom of the
// row is below the list instead, and only its first text is visible.
ScanNode cutRow(List<String> texts, {required int listTop, int? listBottom}) => ScanNode(
      cls: "android.view.ViewGroup",
      bounds: listBottom == null ? [0, listTop, 1080, listTop + 40] : [0, listBottom - 40, 1080, listBottom],
      clickable: true,
      children: [
        for (int i = 0; i < texts.length; i++)
          if (listBottom != null)
            i == 0
                ? label(texts[i], top: listBottom - 40)
                : ScanNode(
                    cls: "android.widget.TextView",
                    text: texts[i],
                    bounds: [0, listBottom + 40 * (i - 1), 1080, listBottom],
                    visible: false,
                  )
          else
          i == texts.length - 1
              ? label(texts[i], top: listTop)
              : ScanNode(
                  cls: "android.widget.TextView",
                  text: texts[i],
                  bounds: [0, listTop, 1080, listTop - 40 * (texts.length - 1 - i)],
                  visible: false,
                ),
      ],
    );

// A window with an optional header above a scrollable list of rows. With `cutFirst`, the edge of the list
// hides all but the last text of its first row, and with `cutLast` all but the first text of its last one. `indexes` gives each row's place in the list, and the views of
// the rows at `unsteady` changed while the service read them. With `atTop`, the list says that it can't scroll
// back. `moved` says how far the rows at these places had moved when the service read them again. The scan reads the
// screen at `at`, by default on 14 December 2026, `sequence` seconds after 10:00.
ScanSnapshot listScreen(
  int sequence,
  List<List<String>> rows, {
  List<String> header = const [],
  String package = "ro.example.meridian",
  String? listId = "list",
  bool scrollable = true,
  bool cutFirst = false,
  bool cutLast = false,
  Map<int, int> moved = const {},
  List<int?>? indexes,
  Set<int> unsteady = const {},
  bool atTop = false,
  DateTime? at,
}) {
  return ScanSnapshot(
    sequence: sequence,
    timeMs: (at ?? DateTime(2026, 12, 14, 10)).millisecondsSinceEpoch + sequence * 1000,
    package: package,
    root: ScanNode(
      cls: "android.widget.FrameLayout",
      bounds: [0, 0, 1080, 2400],
      children: [
        for (int i = 0; i < header.length; i++) label(header[i], top: i * 40),
        ScanNode(
          cls: "androidx.recyclerview.widget.RecyclerView",
          viewId: listId,
          scrollable: scrollable,
          atTop: atTop,
          bounds: [0, 400, 1080, 2400],
          children: [
            for (int i = 0; i < rows.length; i++)
              i == 0 && cutFirst
                  ? cutRow(rows[i], listTop: 400)
                  : i == rows.length - 1 && cutLast
                      ? cutRow(rows[i], listTop: 400, listBottom: 2400)
                      : listRow(rows[i],
                          top: 400 + i * 160, index: indexes?[i], unsteady: unsteady.contains(i), moved: moved[i]),
          ],
        ),
      ],
    ),
  );
}

// A PIN pad: ten digits and two keys with a description, as buttons of one container that doesn't scroll.
ScanSnapshot pinPadScreen(int sequence, {String package = "ro.example.meridian"}) => ScanSnapshot(
      sequence: sequence,
      timeMs: DateTime(2026, 12, 14, 10).millisecondsSinceEpoch + sequence * 1000,
      package: package,
      root: ScanNode(children: [
        for (String key in ["1", "2", "3", "4", "5", "6", "7", "8", "9", "Fingerprint", "0", "Delete"])
          ScanNode(cls: "android.view.View", children: [label(key), ScanNode(cls: "android.widget.Button")]),
      ]),
    );

// A scrollable list whose rows are buttons with one content description each, as a Compose app builds
// them. The list has no view id.
ScanSnapshot describedScreen(int sequence, List<String> rows, {String package = "ro.example.meridian"}) =>
    ScanSnapshot(
      sequence: sequence,
      timeMs: DateTime(2026, 12, 14, 10).millisecondsSinceEpoch + sequence * 1000,
      package: package,
      root: ScanNode(children: [
        ScanNode(cls: "android.view.View", scrollable: true, children: [
          for (String row in rows) ScanNode(cls: "android.widget.Button", description: row),
        ]),
      ]),
    );

// The scan's context: the app runs on 14 December 2026, for an account in lei.
// English and Romanian, which most fixtures print.
final DateWords testDateWords = DateWords.of(const ["en", "ro"]);

ScanContext testScanContext({String? accountCurrency = "ron", DateTime? today}) =>
    ScanContext(today: today ?? DateTime(2026, 12, 14), words: testDateWords, accountCurrency: accountCurrency);
