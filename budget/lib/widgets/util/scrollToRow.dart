import 'dart:async';
import 'dart:math';

import 'package:budget/functions.dart';
import 'package:budget/widgets/dateDivider.dart';
import 'package:flutter/material.dart';

// Scrolls a list of transactions to one of its rows. The rows build only once they come near the
// viewport and have no fixed height, so the offset of a row isn't known before it builds. The search
// reads the dates of the date dividers that are built and moves towards the row's day.

// The longest forward jump, in viewports. A list lays out every row a jump passes, so longer jumps
// save few frames.
const int _longestJump = 16;
// The frames to wait for the list to load its rows, about 10 seconds.
const int _framesToLoad = 600;
// Where the row ends up, as a share of the viewport's height from its top.
const double _rowPosition = 0.3;

/// The day at which a page opens its list of transactions. The list reads only the transactions around that day, and starts
/// there (PagedTransactions).
class ListOpening {
  ListOpening(DateTime date) : day = date.justDay();

  final DateTime day;
  final Completer<bool> _shown = Completer();

  /// Completes when the list stands there, with whether it has the day. Otherwise it stands at the next older one.
  Future<bool> get shown => _shown.future;
  bool get isOver => _shown.isCompleted;

  void end({required bool hasDay}) {
    if (!_shown.isCompleted) _shown.complete(hasDay);
  }

  /// The page closes.
  void dispose() => end(hasDay: false);
}

// About the height of a day: a heading, and rows of two lines.
double dayExtent(int rows) => 35.0 + 60 * rows;

// Scrolls the list under `page` to the first row whose widget key passes `isRow`. The list has a
// DateDivider above each day, the newest day first, and starts at its top, or at the day of `opening`. Returns
// whether the row is in the list. Without it, the list stops around `date`.
Future<bool> scrollToRow({
  required BuildContext page,
  required ScrollController controller,
  required DateTime date,
  required bool Function(Key key) isRow,
  ListOpening? opening,
}) async {
  if (opening == null) return _findRow(page: page, controller: controller, date: date, isRow: isRow);
  if (!await opening.shown || !page.mounted || !controller.hasClients) return false;
  if (_BuiltRows.under(page, isRow).row == null) return false;
  await _placeRow(page, controller, isRow);
  return true;
}

Future<bool> _findRow({
  required BuildContext page,
  required ScrollController controller,
  required DateTime date,
  required bool Function(Key key) isRow,
}) async {
  DateTime day = date.justDay();
  int step = 1;
  int framesWaited = 0;
  int framesAtEnd = 0;
  bool loaded = false;
  bool goingBack = false;
  while (true) {
    await WidgetsBinding.instance.endOfFrame;
    if (!page.mounted) return false;
    _BuiltRows built = _BuiltRows.under(page, isRow);
    loaded = loaded || built.days.isNotEmpty;
    if (!controller.hasClients || !loaded) {
      if (++framesWaited > _framesToLoad) return false;
      continue;
    }
    if (built.row != null) {
      await _placeRow(page, controller, isRow);
      return true;
    }
    ScrollPosition position = controller.position;
    bool passed = built.days.any((d) => d.isBefore(day));
    // The days on both sides of the row are built, and it isn't between them.
    if (goingBack && !passed && built.days.any((d) => d.isAfter(day))) return false;
    goingBack = goingBack || passed;
    if (goingBack) {
      if (position.pixels <= position.minScrollExtent) return false;
      controller.jumpTo(
        max(position.pixels - position.viewportDimension, position.minScrollExtent),
      );
    } else if (position.pixels >= position.maxScrollExtent) {
      // The extent is an estimate until the last row is laid out, so it may still grow.
      if (++framesAtEnd > 3) return false;
    } else {
      framesAtEnd = 0;
      controller.jumpTo(
        min(position.pixels + step * position.viewportDimension, position.maxScrollExtent),
      );
      step = min(step * 2, _longestJump);
    }
  }
}

// Moves the built row to its place in the viewport. Repeats, because the list corrects its offsets
// as it lays out more rows.
Future<void> _placeRow(
  BuildContext page,
  ScrollController controller,
  bool Function(Key key) isRow,
) async {
  for (int i = 0; i < 3; i++) {
    RenderObject? row = _BuiltRows.under(page, isRow).row?.findRenderObject();
    ScrollPosition position = controller.position;
    RenderObject? viewport = position.context.notificationContext?.findRenderObject();
    if (row is! RenderBox || viewport is! RenderBox || !row.attached) return;
    double top = row.localToGlobal(Offset.zero, ancestor: viewport).dy;
    double target = (position.pixels + top - viewport.size.height * _rowPosition)
        .clamp(position.minScrollExtent, position.maxScrollExtent);
    if ((target - position.pixels).abs() < 1) return;
    controller.jumpTo(target);
    await WidgetsBinding.instance.endOfFrame;
    if (!page.mounted || !controller.hasClients) return;
  }
}

// The row and the days that are built under a page at the moment.
class _BuiltRows {
  _BuiltRows._();

  Element? row;
  final Set<DateTime> days = {};

  factory _BuiltRows.under(BuildContext page, bool Function(Key key) isRow) {
    _BuiltRows built = _BuiltRows._();
    void visit(Element element) {
      Widget widget = element.widget;
      Key? key = widget.key;
      if (built.row == null && key != null && isRow(key)) built.row = element;
      if (widget is DateDivider) {
        built.days.add(widget.date.justDay());
      } else {
        element.visitChildElements(visit);
      }
    }

    page.visitChildElements(visit);
    return built;
  }
}
