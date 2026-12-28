// What the accessibility scan reads: the accessibility tree of the chosen app's window, as the
// Android service sends it (docs/features/external-accounts.md §5.4). Pure Dart, so the classifier,
// the aligner and the diagnostics run in tests without a device.

// One node of the accessibility tree.
class ScanNode {
  ScanNode({
    this.cls,
    this.text,
    this.description,
    this.viewId,
    this.bounds = const [0, 0, 0, 0],
    this.scrollable = false,
    this.clickable = false,
    this.visible = true,
    this.index,
    this.unsteady = false,
    this.movedTo,
    this.atTop = false,
    this.scrollX,
    this.scrollY,
    this.collectionRows,
    this.children = const [],
  });

  // The view class name, such as android.widget.TextView.
  final String? cls;
  final String? text;
  // The content description, which Compose and custom views use instead of text.
  final String? description;
  final String? viewId;
  // Left, top, right and bottom on the screen.
  final List<int> bounds;
  final bool scrollable;
  final bool clickable;
  final bool visible;
  // The place of a row in its list, counted over the whole list. Null when the app doesn't say.
  final int? index;
  // Whether the view of this row changed while the service was reading it. A list gives the view of a row that
  // scrolls out to another row, so the texts below can belong to two payments.
  final bool unsteady;
  // Where this row was when the service read it again, its top and bottom: it still had its texts, but its list
  // gives no index. Null when it hadn't moved.
  final (int, int)? movedTo;
  // Whether a list showed its first row while the service read it. False when the app doesn't say.
  final bool atTop;
  // The scroll position of a scrollable node, when the view reports one.
  final int? scrollX;
  final int? scrollY;
  // The number of rows a list reports in its collection info, which can exceed the rows on screen.
  final int? collectionRows;
  final List<ScanNode> children;

  int get top => bounds[1];
  int get bottom => bounds[3];
  int get left => bounds[0];
  int get right => bounds[2];

  // The node's own text, else its content description, trimmed. Null when both are empty.
  String? get label {
    for (String? value in [text, description]) {
      String? trimmed = value?.replaceAll(RegExp(r'[\u00A0\u202F]'), " ").trim();
      if (trimmed != null && trimmed.isNotEmpty) return trimmed;
    }
    return null;
  }

  bool get isLeaf => children.isEmpty;

  Map<String, Object?> toJson() => {
        if (cls != null) "cls": cls,
        if (text != null) "text": text,
        if (description != null) "desc": description,
        if (viewId != null) "id": viewId,
        "bounds": bounds,
        if (scrollable) "scrollable": true,
        if (clickable) "clickable": true,
        if (!visible) "visible": false,
        if (index != null) "index": index,
        if (unsteady) "unsteady": true,
        if (movedTo != null) "movedTo": [movedTo!.$1, movedTo!.$2],
        if (atTop) "atTop": true,
        if (scrollX != null) "scrollX": scrollX,
        if (scrollY != null) "scrollY": scrollY,
        if (collectionRows != null) "collectionRows": collectionRows,
        if (children.isNotEmpty) "children": [for (ScanNode c in children) c.toJson()],
      };

  static ScanNode fromJson(Map json) {
    Object? bounds = json["bounds"];
    Object? moved = json["movedTo"];
    return ScanNode(
      cls: json["cls"] as String?,
      text: json["text"] as String?,
      description: json["desc"] as String?,
      viewId: json["id"] as String?,
      bounds: bounds is List && bounds.length == 4
          ? [for (Object? b in bounds) (b as num).toInt()]
          : const [0, 0, 0, 0],
      scrollable: json["scrollable"] == true,
      clickable: json["clickable"] == true,
      visible: json["visible"] != false,
      index: (json["index"] as num?)?.toInt(),
      unsteady: json["unsteady"] == true,
      movedTo: moved is List && moved.length == 2 ? ((moved[0] as num).toInt(), (moved[1] as num).toInt()) : null,
      atTop: json["atTop"] == true,
      scrollX: (json["scrollX"] as num?)?.toInt(),
      scrollY: (json["scrollY"] as num?)?.toInt(),
      collectionRows: (json["collectionRows"] as num?)?.toInt(),
      children: [
        for (Object? c in (json["children"] as List?) ?? const [])
          if (c is Map) ScanNode.fromJson(c),
      ],
    );
  }

  // Returns every node of this subtree in reading order, this node first.
  Iterable<ScanNode> walk() sync* {
    yield this;
    for (ScanNode child in children) {
      yield* child.walk();
    }
  }
}

// The tree of one window at one moment.
class ScanSnapshot {
  ScanSnapshot({
    required this.sequence,
    required this.timeMs,
    required this.package,
    this.activity,
    this.scroll,
    this.truncated = false,
    required this.root,
  });

  // The order the service took snapshots in, from 1.
  final int sequence;
  // Milliseconds since the epoch.
  final int timeMs;
  final String package;
  // The window's activity class, when the service knows it.
  final String? activity;
  // The last scroll event before the snapshot: scroll offsets, item indexes and the item count.
  final Map<String, Object?>? scroll;
  // True when the tree was cut at the node limit.
  final bool truncated;
  final ScanNode root;

  Map<String, Object?> toJson() => {
        "seq": sequence,
        "timeMs": timeMs,
        "package": package,
        if (activity != null) "activity": activity,
        if (scroll != null) "scroll": scroll,
        if (truncated) "truncated": true,
        "root": root.toJson(),
      };

  static ScanSnapshot fromJson(Map json) => ScanSnapshot(
        sequence: (json["seq"] as num?)?.toInt() ?? 0,
        timeMs: (json["timeMs"] as num?)?.toInt() ?? 0,
        package: json["package"] as String? ?? "",
        activity: json["activity"] as String?,
        scroll: (json["scroll"] as Map?)?.cast<String, Object?>(),
        truncated: json["truncated"] == true,
        root: ScanNode.fromJson((json["root"] as Map?) ?? const {}),
      );
}
