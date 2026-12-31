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

// The days of a list above the one that a page opens at. A list lays out all that it scrolls past, which takes seconds
// with the rows of some years. While the value is true, the list has a PassedDay in the place of each of these days.
class DaysAbove extends ValueNotifier<bool> {
  DaysAbove(DateTime date) : _day = date.justDay(), super(true);
  final DateTime _day;

  // Whether `day` is one of them, in a list with the newest day first.
  bool contains(DateTime day) => day.isAfter(_day);
}

// The spaces that one build of a list puts in the place of its days above.
class PassedDays {
  double _extent = 0;

  // Returns the space for the next day, with `rows` rows.
  PassedDay next(int rows) {
    PassedDay day = PassedDay._(this, _extent, dayExtent(rows));
    _extent += day.extent;
    return day;
  }
}

// An empty space of about the height of a day.
class PassedDay extends StatelessWidget {
  const PassedDay._(this._days, this._start, this.extent);
  final PassedDays _days;
  final double _start;
  final double extent;

  // The way from the top of this day to the first day that the list builds.
  double get toFirstBuilt => _days._extent - _start;

  @override
  Widget build(BuildContext context) => SizedBox(height: extent);
}

// About the height of a day: a heading, and rows of two lines.
double dayExtent(int rows) => 35.0 + 60 * rows;

// Scrolls the list under `page` to the first row whose widget key passes `isRow`. The list has a
// DateDivider above each day, the newest day first, and starts at its top. Returns whether the row
// is in the list. Without it, the list stops around `date`. A list with `daysAbove` builds them after that.
Future<bool> scrollToRow({
  required BuildContext page,
  required ScrollController controller,
  required DateTime date,
  required bool Function(Key key) isRow,
  DaysAbove? daysAbove,
}) async {
  bool found = await _findRow(page: page, controller: controller, date: date, isRow: isRow);
  if (daysAbove == null || !page.mounted) return found;
  daysAbove.value = false;
  await WidgetsBinding.instance.endOfFrame;
  // The days that come now are not as high as their spaces were.
  if (found && page.mounted) await _placeRow(page, controller, isRow);
  return found;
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
    loaded = loaded || built.days.isNotEmpty || built.lastPassed != null;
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
    if (goingBack &&
        !passed &&
        (built.lastPassed != null || built.days.any((d) => d.isAfter(day)))) return false;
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
      double way = built.lastPassed?.toFirstBuilt ?? step * position.viewportDimension;
      controller.jumpTo(min(position.pixels + way, position.maxScrollExtent));
      if (built.lastPassed == null) step = min(step * 2, _longestJump);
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
  PassedDay? lastPassed;

  factory _BuiltRows.under(BuildContext page, bool Function(Key key) isRow) {
    _BuiltRows built = _BuiltRows._();
    void visit(Element element) {
      Widget widget = element.widget;
      Key? key = widget.key;
      if (built.row == null && key != null && isRow(key)) built.row = element;
      if (widget is DateDivider) {
        built.days.add(widget.date.justDay());
      } else if (widget is PassedDay) {
        built.lastPassed = widget;
      } else {
        element.visitChildElements(visit);
      }
    }

    page.visitChildElements(visit);
    return built;
  }
}
