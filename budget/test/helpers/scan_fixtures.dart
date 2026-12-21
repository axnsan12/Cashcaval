import 'package:budget/struct/external/scan/classifier.dart';
import 'package:budget/struct/external/scan/scanSnapshot.dart';

// Invented accessibility trees in the shapes banking apps use. No real app, bank or customer.

ScanNode label(String text, {int top = 0}) =>
    ScanNode(cls: "android.widget.TextView", text: text, bounds: [0, top, 1080, top + 40]);

// A list row: a container with one text node per entry.
ScanNode listRow(List<String> texts, {int top = 0}) => ScanNode(
      cls: "android.view.ViewGroup",
      bounds: [0, top, 1080, top + 160],
      clickable: true,
      children: [for (int i = 0; i < texts.length; i++) label(texts[i], top: top + i * 40)],
    );

// A window with an optional header above a scrollable list of rows.
ScanSnapshot listScreen(
  int sequence,
  List<List<String>> rows, {
  List<String> header = const [],
  String package = "ro.example.meridian",
  String? listId = "list",
  bool scrollable = true,
}) {
  return ScanSnapshot(
    sequence: sequence,
    timeMs: DateTime(2026, 12, 14, 10).millisecondsSinceEpoch + sequence * 1000,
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
          bounds: [0, 400, 1080, 2400],
          children: [for (int i = 0; i < rows.length; i++) listRow(rows[i], top: 400 + i * 160)],
        ),
      ],
    ),
  );
}

// The scan's context: the app runs on 14 December 2026, for an account in lei.
ScanContext testScanContext({String? accountCurrency = "ron"}) =>
    ScanContext(today: DateTime(2026, 12, 14), accountCurrency: accountCurrency);
