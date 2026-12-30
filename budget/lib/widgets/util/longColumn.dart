import 'dart:math';

import 'package:flutter/material.dart';

/// A column of rows that builds them as they come near the screen, for a list that grows with the user's data and stands
/// inside a box: in a sheet, or in a section of a page.
///
/// A sheet scrolls one column, and a section of a page is one child of its list. A plain [Column] there builds every row
/// when it opens, builds every row again when the data changes, and paints them all on each frame that scrolls. The first
/// rows of this one fill the screen, and the others follow a few in each frame, so that no frame builds many.
///
/// A list that a page can scroll by itself is better off as a sliver, such as `SliverList.builder`.
class LongColumn extends StatefulWidget {
  const LongColumn({required this.children, this.end, super.key});

  final List<Widget> children;

  /// Stands below the last row, and shows once every row is there.
  final Widget? end;

  @override
  State<LongColumn> createState() => _LongColumnState();
}

class _LongColumnState extends State<LongColumn> {
  static const double _lowestRow = 48;
  static const int _step = 4;

  double screenHeight = 0;
  int first = 0;
  int built = 0;
  // The average height of the rows after the last frame.
  double rowHeight = 0;
  // Whether the end of the frame looks for missing rows already.
  bool asked = false;
  // The scroll views around the rows. A sheet has two of them, one in the other, and so has a page whose header scrolls
  // away. Either can move the rows.
  List<ScrollPosition> positions = const [];

  bool get complete => built >= widget.children.length;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    screenHeight = MediaQuery.sizeOf(context).height;
    first = (screenHeight / _lowestRow).ceil();
    built = max(built, first);
    unlisten();
    positions = [
      for (ScrollableState? view = Scrollable.maybeOf(context, axis: Axis.vertical);
          view != null;
          view = Scrollable.maybeOf(view.context, axis: Axis.vertical))
        view.position,
    ];
    for (ScrollPosition position in positions) {
      position.addListener(extendAfterFrame);
    }
    extendAfterFrame();
  }

  @override
  void didUpdateWidget(LongColumn oldWidget) {
    super.didUpdateWidget(oldWidget);
    dropFarRows();
    extendAfterFrame();
  }

  @override
  void dispose() {
    unlisten();
    super.dispose();
  }

  void unlisten() {
    for (ScrollPosition position in positions) {
      position.removeListener(extendAfterFrame);
    }
  }

  // Returns how far the end of the rows is below the screen, as the last frame placed it.
  double? endBelowScreen() {
    RenderObject? box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    return box.localToGlobal(Offset(0, box.size.height)).dy - screenHeight;
  }

  // Drops the rows far below the screen when the data changes, so that they aren't built again. They come back when the
  // list scrolls to them.
  void dropFarRows() {
    double? below = endBelowScreen();
    if (below == null || rowHeight <= 0) return;
    int far = ((below - screenHeight) / rowHeight).floor();
    if (far > 0) built = max(first, min(built, widget.children.length) - far);
  }

  // Adds rows until they reach one screen below the visible part. Asks again after each frame, because the new rows have
  // no place before.
  void extendAfterFrame() {
    if (asked || complete) return;
    asked = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      asked = false;
      if (!mounted || widget.children.isEmpty) return;
      double? below = endBelowScreen();
      if (below == null) return;
      // Not context.size: a page doesn't lay out its rows while it is scrolled
      // past them, and the last size will do.
      double height = (context.findRenderObject() as RenderBox).size.height;
      rowHeight = height / min(built, widget.children.length);
      if (complete || below > screenHeight) return;
      setState(() => built += _step);
      extendAfterFrame();
    });
  }

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (Widget row in widget.children.take(built))
            // A key of its own, which follows that of the row.
            RepaintBoundary(key: row.key == null ? null : ValueKey((row.key,)), child: row),
          if (complete && widget.end != null) widget.end!,
        ],
      );
}
