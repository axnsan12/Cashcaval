import 'package:budget/struct/external/scan/classifier.dart';
import 'package:budget/struct/external/scan/scanRows.dart';
import 'package:budget/struct/external/scan/scanSnapshot.dart';
import 'package:budget/struct/merchantNames.dart';

// The tree of a recorded screen as the viewer shows it (docs/features/external-accounts.md §5.4, EA-69):
// which node is the list and which nodes became its rows, and the nodes as lines to list.

// The nodes of one screen that a reading used.
class ScanScreenMarks {
  const ScanScreenMarks({this.list, this.rows = const {}});

  // The node whose children are the rows.
  final ScanNode? list;
  // The children of the list that hold a text, with what the reading made of each.
  final Map<ScanNode, ScanRow> rows;

  bool holds(ScanNode node) => node == list || rows.containsKey(node);
}

// Finds the nodes that `reading` read on the screen. A reading names its list by class and view ID and holds
// the texts of its rows. Several nodes can share a class and a view ID, so the list is the one whose children
// hold exactly those texts. Returns no marks when none does, as for a recording that an older version read by
// other rules.
ScanScreenMarks markScanScreen(ScanSnapshot snapshot, ScreenReading? reading) {
  if (reading == null || reading.verdict == ScanScreenVerdict.noList) return const ScanScreenMarks();
  for (ScanNode node in snapshot.root.walk()) {
    if (node.children.isEmpty || node.cls != reading.listClass || node.viewId != reading.listViewId) continue;
    List<ScanNode> visible = [for (ScanNode child in node.children) if (child.visible) child];
    if (visible.length != reading.listChildren) continue;
    List<ScanNode> nodes = [];
    bool same = true;
    for (ScanNode child in visible) {
      List<String> texts = scanRowTexts(child);
      if (texts.isEmpty) continue;
      if (nodes.length >= reading.rows.length || !_sameTexts(texts, reading.rows[nodes.length].texts)) {
        same = false;
        break;
      }
      nodes.add(child);
    }
    if (!same || nodes.length != reading.rows.length) continue;
    return ScanScreenMarks(
      list: node,
      rows: {for (int i = 0; i < nodes.length; i++) nodes[i]: reading.rows[i]},
    );
  }
  return const ScanScreenMarks();
}

bool _sameTexts(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (int i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

// One node of the tree as a line of the viewer.
class ScanTreeLine {
  const ScanTreeLine({required this.node, required this.depth, required this.hasMore, required this.open});

  final ScanNode node;
  // How many of the nodes above it are lines too.
  final int depth;
  // Whether lines hang below this one, which show while it is open.
  final bool hasMore;
  final bool open;
}

// Returns the last part of a class name: "TextView" for android.widget.TextView. Null when the node has none.
String? scanShortClass(ScanNode node) {
  String? cls = node.cls;
  if (cls == null || cls.isEmpty) return null;
  return cls.substring(cls.lastIndexOf(RegExp(r'[.$]')) + 1);
}

// Returns the last part of a view ID: "list" for ro.example:id/list. Null when the node has none.
String? scanShortViewId(ScanNode node) {
  String? id = node.viewId;
  if (id == null || id.isEmpty) return null;
  return id.substring(id.lastIndexOf("/") + 1);
}

String _folded(String text) => foldDiacritics(text).toLowerCase();

// Lists the nodes of a screen in reading order, each with how deep it hangs.
//
// `textOnly` keeps the nodes with a text or a content description, and the list and its rows from `marks`.
// A `query` looks at every node instead. It keeps those whose text, content description, view ID or class
// holds it, and the list and the rows that lead to one. The lines below a node in `closed` are left out.
List<ScanTreeLine> scanTreeLines(
  ScanNode root, {
  ScanScreenMarks marks = const ScanScreenMarks(),
  bool textOnly = false,
  String query = "",
  Set<ScanNode> closed = const {},
}) {
  String needle = _folded(query.trim());
  bool wanted(ScanNode node) => needle.isEmpty
      ? !textOnly || node.label != null || marks.holds(node)
      : [node.text, node.description, node.viewId, node.cls].any((v) => v != null && _folded(v).contains(needle));

  // The nodes that are lines, and those of them with a line below. A node comes after its children here.
  Set<ScanNode> shown = Set.identity();
  Set<ScanNode> parents = Set.identity();
  bool collect(ScanNode node) {
    bool below = false;
    for (ScanNode child in node.children) {
      if (collect(child)) below = true;
    }
    if (wanted(node) || (below && marks.holds(node))) {
      shown.add(node);
      if (below) parents.add(node);
      return true;
    }
    return below;
  }

  collect(root);
  List<ScanTreeLine> out = [];
  void list(ScanNode node, int depth) {
    bool line = shown.contains(node);
    if (line) {
      bool open = !closed.contains(node);
      out.add(ScanTreeLine(node: node, depth: depth, hasMore: parents.contains(node), open: open));
      if (!open) return;
    }
    for (ScanNode child in node.children) {
      list(child, line ? depth + 1 : depth);
    }
  }

  list(root, 0);
  return out;
}

// Returns the index of the screen to show first: the one with the most rows that were read or left out, and
// the first screen when none has any.
int closestScanScreen(List<ScanSnapshot> snapshots, Map<int, ScreenReading> readings) {
  int best = 0;
  int most = 0;
  for (int i = 0; i < snapshots.length; i++) {
    ScreenReading? reading = readings[snapshots[i].sequence];
    int count = reading == null ? 0 : reading.transactions.length + reading.rejected.length;
    if (count > most) {
      best = i;
      most = count;
    }
  }
  return best;
}
