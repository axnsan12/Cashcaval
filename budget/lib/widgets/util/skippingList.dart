import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show precisionErrorTolerance;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:sticky_and_expandable_list/sticky_and_expandable_list.dart';

// A list lays out every row between the old and the new offset when its offset jumps, all in one frame. With thousands
// of rows that frame takes seconds. The lists here leave out the rows in between when the page skips to another offset.
//
// A slow phone needs most of a frame to build one row of transactions, so it can't build new rows as fast as a fast
// scroll passes them either. On a flight to one end of the page, a list draws pictures of the rows on the way
// (PassingSections), or else of those that were on the screen, over and over. Meanwhile it builds the rows at that end, a few
// in each frame.

/// The lists of a scroll view that can skip rows.
class ScrollSkips {
  ScrollSkips._();

  static final Expando<ScrollSkips> _ofPosition = Expando();

  static ScrollSkips of(ScrollPosition position) => _ofPosition[position] ??= ScrollSkips._();

  /// Whether the next layout may leave out the rows that the offset passes.
  bool skipping = false;

  final Set<_SkipsRows> _lists = {};
  _SkipsRows? _flier;

  _Flight? get _flight => _flier?._flight;

  /// Returns how much of the way from [start] to [end] has rows that can't be left out.
  double unskippable(double start, double end) {
    double way = end - start;
    for (_SkipsRows list in _lists) {
      (double, double)? range = list._range;
      if (range == null) continue;
      double overlap = range.$2.clamp(start, end) - range.$1.clamp(start, end);
      if (overlap > 0) way -= overlap;
    }
    return way;
  }

  /// Starts a flight to one end of the list on the screen. Returns false when there is no such list.
  bool takeOff({required bool toEnd}) {
    land();
    for (_SkipsRows list in _lists) {
      if (!list._takeOff(toEnd: toEnd)) continue;
      _flier = list;
      return true;
    }
    return false;
  }

  /// Moves the picture by [way], and lets this frame build about [rows] rows at the end of the flight.
  void fly(double way, {required int rows}) {
    _Flight? flight = _flight;
    if (flight == null) return;
    flight
      ..travelled += way
      ..rows = rows
      ..built = 0;
    flight.growing?._grow(rows);
    _flier!.markNeedsLayout();
  }

  bool get flying => _flight != null;

  /// Whether the page around [context] is on a flight.
  static bool flyingAround(BuildContext context) => _skipsOf(context, listen: false)?.flying ?? false;

  /// How many rows the last frame of the flight built.
  int get builtRows => _flight?.built ?? 0;

  /// Whether the rows at the end of the flight are there.
  bool get canApproach => _flight?.ready ?? true;

  /// Shows the rows at the end of the flight where they belong, and the picture only where they don't reach. The flight
  /// ends by itself once they fill the screen.
  void approach() {
    _flight?.approaching = true;
    _flier?.markNeedsLayout();
  }

  /// Whether the rows at one end of the page can be built, or still wait for their data. Asks for it in that case.
  bool isReady({required bool toEnd}) => _lists.every((list) => list._endIsReady(toEnd: toEnd));

  /// Ends the flight where the page stands, and shows the rows that belong there.
  void land() {
    _flier?._land();
    _flier = null;
  }
}

/// A picture of a section that flies by, [height] high.
class PassingSection {
  PassingSection(this.picture, this.height);
  final ui.Picture picture;
  final double height;
}

/// What flies by on the way to an end of a list.
abstract interface class PassingSections {
  /// Returns the next section, or null when none is ready.
  PassingSection? next();

  void dispose();
}

/// The way of a list to one of its ends.
class _Flight {
  _Flight({
    required this.toEnd,
    required this.picture,
    required this.top,
    required this.height,
    required this.whole,
    required this.needed,
    required this.passing,
  });

  final bool toEnd;

  /// The rows that were on the screen, where they started in the list's part of it, and the height that they took.
  final ui.Image picture;
  final double top;
  final double height;

  /// The height of the whole list.
  double whole;

  /// The height of the rows that the end needs: those that stay on the screen, and the last ones that fly by.
  final double needed;

  /// What follows the rows that were on the screen. Without it, or while it has nothing ready, these come again.
  final PassingSections? passing;

  /// The sections that fly by, in the direction of the flight, with the way from the first picture to each. Those that
  /// have left the screen are gone. A null section is the picture of the rows that were on the screen.
  final List<(double, double, PassingSection?)> sections = [];
  double _sectionsEnd = 0;

  /// Gets sections for the way up to [end], and drops those that have left a screen of the height [screen].
  void extend(double end, {required double screen}) {
    double gone = end - screen - max(screen, top + height);
    while (sections.isNotEmpty && sections.first.$1 + sections.first.$2 < gone) {
      sections.removeAt(0).$3?.picture.dispose();
    }
    while (_sectionsEnd < end) {
      PassingSection? next = passing?.next();
      double height = max(1, next?.height ?? this.height);
      sections.add((_sectionsEnd, height, next));
      _sectionsEnd += height;
    }
  }

  void dispose() {
    picture.dispose();
    for (var (_, _, PassingSection? section) in sections) section?.picture.dispose();
    passing?.dispose();
  }

  double travelled = 0;

  /// The offset of the list when it came to its last screens.
  double? approachedAt;
  int count = 0;
  int rows = 1;
  int built = 0;
  bool started = false;
  bool ready = false;
  bool approaching = false;

  /// The section that hasn't built all of its rows yet.
  _GradualRowsState? growing;
}

/// A [SliverList] that can leave out the rows that a skip passes ([ScrollSkips]).
class SkippingSliverList extends SliverList {
  const SkippingSliverList({super.key, required super.delegate});

  @override
  RenderSliverList createRenderObject(BuildContext context) =>
      _RenderSkippingSliverList(childManager: context as SliverMultiBoxAdaptorElement)
        ..skips = _skipsOf(context)
        ..pixelRatio = MediaQuery.devicePixelRatioOf(context);

  @override
  void updateRenderObject(BuildContext context, RenderSliverMultiBoxAdaptor renderObject) =>
      (renderObject as _RenderSkippingSliverList)
        ..skips = _skipsOf(context)
        ..pixelRatio = MediaQuery.devicePixelRatioOf(context);
}

/// A [SliverExpandableList] that can leave out the sections that a skip passes ([ScrollSkips]).
class SkippingExpandableList extends SliverExpandableList {
  SkippingExpandableList({
    super.key,
    required super.builder,
    this.extentOf,
    this.isReady,
    this.passing,
    this.startAt,
  }) {
    builder.sectionBuilder = (context, info) => ExpandableSectionContainer(
          info: info
            ..header = builder.headerBuilder!(
              context,
              info.sectionIndex,
              info.sectionRealIndexes[info.sectionIndex],
            )
            ..content = GradualRows(
              children: [
                for (int i = 0; i < (info.childDelegate!.childCount ?? 0); i++)
                  info.childDelegate!.builder(context, i) ?? const SizedBox.shrink(),
              ],
            ),
        );
  }

  /// Returns about the height of a section that wasn't laid out yet.
  final double Function(int index)? extentOf;

  /// Returns whether the data of a section is there, and asks for it when it isn't.
  final bool Function(int index)? isReady;

  /// Returns the sections to draw on the way from the section [from] to the section [to].
  final PassingSections Function({required int from, required int to})? passing;

  /// The section that stands at the offset of the page when the list is built for the first time. The sections above it come
  /// when the page scrolls to them.
  final int? startAt;

  // The places of the sections, which the headings stick by.
  void _forgetPlaces() => builder.controller?.containerOffsets.clear();

  @override
  RenderSliverList createRenderObject(BuildContext context) =>
      _RenderSkippingExpandableList(childManager: context as SliverMultiBoxAdaptorElement)
        ..expandStateList = [for (ExpandableListSection section in builder.sectionList) section.isSectionExpanded()]
        ..skips = _skipsOf(context)
        ..pixelRatio = MediaQuery.devicePixelRatioOf(context)
        ..startAt = startAt
        ..extentOf = extentOf
        ..isReady = isReady
        ..passing = passing
        ..onMoved = _forgetPlaces;

  @override
  void updateRenderObject(BuildContext context, RenderExpandableSliverList renderObject) {
    super.updateRenderObject(context, renderObject);
    (renderObject as _RenderSkippingExpandableList)
      ..skips = _skipsOf(context)
      ..pixelRatio = MediaQuery.devicePixelRatioOf(context)
      ..extentOf = extentOf
      ..isReady = isReady
      ..passing = passing
      ..onMoved = _forgetPlaces;
  }
}

/// A column with the rows of a section. During a flight they come a few in each frame, because a day can have dozens.
class GradualRows extends StatefulWidget {
  const GradualRows({required this.children, super.key});

  final List<Widget> children;

  @override
  State<GradualRows> createState() => _GradualRowsState();
}

class _GradualRowsState extends State<GradualRows> {
  // How many rows are there, or null for all.
  int? _shown;
  _Flight? _flight;

  @override
  void initState() {
    super.initState();
    _Flight? flight = _skipsOf(context, listen: false)?._flight;
    if (flight == null) return;
    int rows = max(1, flight.rows - flight.built);
    flight.built += min(rows, widget.children.length);
    if (rows >= widget.children.length) return;
    _shown = rows;
    _flight = flight..growing = this;
  }

  void _grow(int rows) {
    _flight?.built += rows;
    setState(() => _shown = _shown! + rows);
    if (_shown! >= widget.children.length) _stopGrowing();
  }

  void _showAll() {
    setState(() => _shown = null);
    _stopGrowing();
  }

  void _stopGrowing() {
    if (_flight?.growing == this) _flight!.growing = null;
    _flight = null;
    _shown = null;
  }

  @override
  void dispose() {
    _stopGrowing();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      Column(children: _shown == null ? widget.children : widget.children.take(_shown!).toList());
}

ScrollSkips? _skipsOf(BuildContext context, {bool listen = true}) {
  ScrollPosition? position =
      (listen ? Scrollable.maybeOf(context) : context.findAncestorStateOfType<ScrollableState>())?.position;
  return position == null ? null : ScrollSkips.of(position);
}

class _RenderSkippingSliverList extends RenderSliverList with _SkipsRows {
  _RenderSkippingSliverList({required super.childManager});
}

class _RenderSkippingExpandableList extends RenderExpandableSliverList with _SkipsRows {
  _RenderSkippingExpandableList({required super.childManager});
}

mixin _SkipsRows on RenderSliverList {
  double Function(int index)? extentOf;
  bool Function(int index)? isReady;
  PassingSections Function({required int from, required int to})? passing;
  VoidCallback? onMoved;
  int? startAt;

  // The heights of the rows that were laid out, by their index. They only say about where a row is, so those of a list
  // whose data has changed since do as well.
  final Map<int, double> _extents = {};
  // The row that the list starts from when it has none.
  int _startIndex = 0;
  double _startOffset = 0;
  // Whether the rows have other offsets than the ones that their headings know.
  bool _moved = false;

  ScrollSkips? _skips;
  set skips(ScrollSkips? skips) {
    if (skips == _skips) return;
    _skips?._lists.remove(this);
    _skips = skips;
    if (attached) _skips?._lists.add(this);
  }

  bool get _skipping => _skips?.skipping ?? false;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _skips?._lists.add(this);
  }

  @override
  void detach() {
    _skips?._lists.remove(this);
    super.detach();
  }

  // Where the list starts and ends in the scroll view, once it is laid out.
  (double, double)? get _range {
    double? extent = geometry?.scrollExtent;
    if (extent == null) return null;
    double start = constraints.precedingScrollExtent;
    return (start, start + extent);
  }

  @override
  bool addInitialChild({int index = 0, double layoutOffset = 0.0}) =>
      super.addInitialChild(index: _startIndex, layoutOffset: _startOffset);

  @override
  SliverConstraints get constraints => _onlyScreen ?? super.constraints;

  // The constraints without the area that a list builds ahead. The frame of a skip has a whole screen of new rows, so it
  // leaves those around the screen to the next frame.
  SliverConstraints? _onlyScreen;

  @override
  void performLayout() {
    _Flight? flight = _flight;
    if (flight != null) {
      if (!flight.approaching || !_fillsScreen(flight)) return _layOutFlight(flight);
      _land(inLayout: true);
    }
    int? start = startAt;
    startAt = null;
    if (start != null && start < childManager.childCount && constraints.scrollOffset > 0) {
      _startIndex = start;
      _startOffset = constraints.scrollOffset;
      _moved = true;
    }
    if ((_skipping || _landed) && _skip()) {
      _onlyScreen = constraints.copyWith(cacheOrigin: 0, remainingCacheExtent: constraints.remainingPaintExtent);
    }
    _landed = false;
    _layOutRows();
    _onlyScreen = null;
  }

  void _layOutRows() {
    if (_moved) {
      onMoved?.call();
      // The headings place themselves in the layout of their section.
      invokeLayoutCallback<SliverConstraints>((_) => visitChildren((child) => child.markNeedsLayout()));
    }
    super.performLayout();
    _startIndex = 0;
    _startOffset = 0;
    _correctStart();
    _moved = geometry!.scrollOffsetCorrection != null;
    for (RenderBox? child = firstChild; child != null; child = childAfter(child)) {
      if (child.hasSize) _extents[indexOf(child)] = paintExtentOf(child);
    }
  }

  // Drops the rows when the offset is far away from them, and starts over from the row that is about there. Returns
  // whether it did.
  bool _skip() {
    RenderBox? first = firstChild;
    RenderBox? last = lastChild;
    int count = childManager.childCount;
    double? start = first == null ? null : childScrollOffset(first);
    double? end = last == null ? null : childScrollOffset(last);
    double? whole = geometry?.scrollExtent;
    if (start == null || end == null || whole == null || !last!.hasSize || count == 0) return false;
    end += paintExtentOf(last);
    double offset = constraints.scrollOffset;
    double screen = constraints.viewportMainAxisExtent;
    bool nearEnd = offset > end + screen;
    if (!nearEnd && offset > start - screen) return false;

    double average = (end - start) / (indexOf(last) - indexOf(first!) + 1);
    double extent(int i) => _extentOf(i, average);
    int index;
    double place;
    if (nearEnd) {
      // The rows are counted from the end, where the page goes.
      index = count - 1;
      place = whole - extent(index);
      while (index > 0 && place > offset) place -= extent(--index);
      if (place > offset) place = offset;
    } else {
      index = 0;
      place = 0;
      while (index < count - 1 && place + extent(index) <= offset) place += extent(index++);
    }
    _startIndex = index;
    _startOffset = place;
    _moved = true;
    collectGarbage(childCount, 0);
    return true;
  }

  // Puts the first row at the start of the list. After a skip, the offsets of the rows come from estimates, so the first
  // row can turn up below the start.
  void _correctStart() {
    RenderBox? first = firstChild;
    if (first == null || indexOf(first) != 0 || !first.hasSize) return;
    SliverGeometry laidOut = geometry!;
    double place;
    if (laidOut.scrollOffsetCorrection == null) {
      place = childScrollOffset(first) ?? 0;
    } else {
      // The list ran out of rows above the offset. It has moved the first row, but not the second one.
      RenderBox? second = childAfter(first);
      double? below = second == null ? null : childScrollOffset(second);
      if (laidOut.scrollOffsetCorrection! > 0 || below == null) return;
      place = below - paintExtentOf(first);
    }
    if (place <= precisionErrorTolerance) return;
    for (RenderBox? child = first; child != null; child = childAfter(child)) {
      SliverMultiBoxAdaptorParentData data = child.parentData! as SliverMultiBoxAdaptorParentData;
      if (child == first) {
        data.layoutOffset = 0;
      } else if (data.layoutOffset != null) {
        data.layoutOffset = data.layoutOffset! - place;
      }
    }
    double most = constraints.scrollOffset + constraints.precedingScrollExtent;
    geometry = SliverGeometry(scrollOffsetCorrection: -(place < most ? place : most));
  }

  double pixelRatio = 1;
  _Flight? _flight;
  // Whether a flight has just ended, so that the list may have rows from far away.
  bool _landed = false;

  // Gives the list a layer of its own, for the picture of its rows.
  @override
  bool get isRepaintBoundary => true;

  // The screens that the rows at the end of a flight fill beyond the last one.
  static const double _screensAhead = 0.8;

  double _extentOf(int index, double average) {
    double? estimate = extentOf?.call(index);
    // A collapsed section has no height, whatever it had before.
    return estimate == 0 ? 0 : _extents[index] ?? estimate ?? average;
  }

  // Whether the rows that fill a screen at one end of the list have their data.
  bool _endIsReady({required bool toEnd}) {
    bool Function(int index)? isReady = this.isReady;
    if (isReady == null || geometry == null) return true;
    int count = childManager.childCount;
    double height = 0;
    bool ready = true;
    for (int i = 0; i < count && height < 1.5 * constraints.viewportMainAxisExtent; i++) {
      int index = toEnd ? count - 1 - i : i;
      if (!isReady(index)) ready = false;
      height += extentOf?.call(index) ?? 50;
    }
    return ready;
  }

  bool _takeOff({required bool toEnd}) {
    SliverGeometry? shown = geometry;
    ContainerLayer? rows = layer;
    double screen = constraints.viewportMainAxisExtent;
    if (!attached || shown == null || rows is! OffsetLayer || firstChild == null) return false;
    // The title bar of the page covers the top of the list.
    double top = max(0, constraints.overlap);
    double height = shown.paintExtent - top;
    if (height < screen * 0.3) return false;
    Rect bounds = Rect.fromLTWH(0, top, constraints.crossAxisExtent, height);
    _flight = _Flight(
      toEnd: toEnd,
      picture: rows.toImageSync(bounds, pixelRatio: pixelRatio),
      top: top,
      height: height,
      whole: shown.scrollExtent,
      needed: screen * (1 + _screensAhead),
      passing: passing?.call(
        from: indexOf(toEnd ? lastChild! : firstChild!),
        to: toEnd ? childManager.childCount - 1 : 0,
      ),
    );
    return true;
  }

  void _land({bool inLayout = false}) {
    _Flight? flight = _flight;
    if (flight == null) return;
    flight.dispose();
    _flight = null;
    _landed = true;
    _moved = true;
    if (!attached || inLayout) return;
    flight.growing?._showAll();
    markNeedsLayout();
  }

  // Whether the rows at the end of the flight fill the screen and the area that a list builds ahead, up to the end of the
  // list. Before that, the list would drop the last rows and build them once more.
  bool _fillsScreen(_Flight flight) {
    RenderBox? first = firstChild;
    RenderBox? last = lastChild;
    if (first == null || last == null || !flight.ready) return false;
    double start = constraints.scrollOffset + constraints.cacheOrigin;
    double end = start + constraints.remainingCacheExtent;
    if (flight.toEnd) return end >= flight.whole && (indexOf(first) == 0 || childScrollOffset(first)! <= start);
    return start <= 0 &&
        (indexOf(last) == childManager.childCount - 1 || childScrollOffset(last)! + paintExtentOf(last) >= end);
  }

  // Lays out the rows at the end of the flight, from that end on, and adds some.
  void _layOutFlight(_Flight flight) {
    childManager.didStartLayout();
    childManager.setDidUnderflow(false);
    BoxConstraints box = constraints.asBoxConstraints();
    int count = childManager.childCount;
    bool fromEnd = firstChild != null &&
        (flight.toEnd ? indexOf(lastChild!) == count - 1 : indexOf(firstChild!) == 0);
    // The data of the list can change during the flight.
    if (!flight.started || !fromEnd) {
      flight.started = true;
      onMoved?.call();
      collectGarbage(childCount, 0);
      if (flight.count != 0 && flight.count != count && extentOf != null) {
        flight.whole = 0;
        for (int i = 0; i < count; i++) flight.whole += _extentOf(i, 0);
      }
      flight.count = count;
      int index = flight.toEnd ? max(0, count - 1) : 0;
      if (count > 0 && isReady?.call(index) == false) {
        flight.started = false;
        flight.ready = false;
        return _endFlightLayout(flight);
      }
      _startIndex = index;
      _startOffset = 0;
      bool any = count > 0 && addInitialChild();
      _startIndex = 0;
      if (!any) {
        flight.ready = true;
        geometry = SliverGeometry.zero;
        childManager.didFinishLayout();
        return;
      }
      flight.built++;
    }
    double height = 0;
    for (RenderBox? child = firstChild; child != null; child = childAfter(child)) {
      child.layout(box, parentUsesSize: true);
      height += paintExtentOf(child);
    }
    bool all = false;
    bool waits = false;
    while (height < flight.needed && flight.growing == null && flight.built < flight.rows) {
      int index = flight.toEnd ? indexOf(firstChild!) - 1 : indexOf(lastChild!) + 1;
      if (index >= 0 && index < count && isReady?.call(index) == false) {
        waits = true;
        break;
      }
      RenderBox? next = flight.toEnd
          ? insertAndLayoutLeadingChild(box, parentUsesSize: true)
          : insertAndLayoutChild(box, after: lastChild, parentUsesSize: true);
      if (next == null) {
        all = true;
        break;
      }
      // A section without a height, such as a collapsed one, has built next to nothing.
      if (paintExtentOf(next) > 0) flight.built++;
      height += paintExtentOf(next);
    }
    flight.ready = !waits && flight.growing == null && (all || height >= flight.needed);

    flight.whole = max(flight.whole, height);
    double place = flight.toEnd ? flight.whole - height : 0;
    for (RenderBox? child = firstChild; child != null; child = childAfter(child)) {
      (child.parentData! as SliverMultiBoxAdaptorParentData).layoutOffset = place;
      place += paintExtentOf(child);
    }
    _endFlightLayout(flight);
  }

  void _endFlightLayout(_Flight flight) {
    geometry = SliverGeometry(
      scrollExtent: flight.whole,
      paintExtent: calculatePaintOffset(constraints, from: 0, to: flight.whole),
      cacheExtent: calculateCacheOffset(constraints, from: 0, to: flight.whole),
      maxPaintExtent: flight.whole,
      hasVisualOverflow: true,
    );
    childManager.didFinishLayout();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    _Flight? flight = _flight;
    if (flight == null) return super.paint(context, offset);
    double top = 0;
    double bottom = geometry!.paintExtent;
    double travelled = flight.travelled;
    if (flight.approaching && firstChild != null) {
      super.paint(context, offset);
      travelled += (constraints.scrollOffset - (flight.approachedAt ??= constraints.scrollOffset)).abs();
      if (flight.toEnd) {
        bottom = min(bottom, childScrollOffset(firstChild!)! - constraints.scrollOffset);
      } else {
        top = max(top, childScrollOffset(lastChild!)! + paintExtentOf(lastChild!) - constraints.scrollOffset);
      }
    }
    if (bottom <= top) return;
    Canvas canvas = context.canvas;
    canvas.save();
    canvas.clipRect(Rect.fromLTRB(0, top, constraints.crossAxisExtent, bottom).shift(offset));
    void drawRows(double y) {
      if (y >= bottom || y + flight.height <= top) return;
      canvas.drawImageRect(
        flight.picture,
        Rect.fromLTWH(0, 0, flight.picture.width.toDouble(), flight.picture.height.toDouble()),
        Rect.fromLTWH(0, y, constraints.crossAxisExtent, flight.height).shift(offset),
        Paint(),
      );
    }

    drawRows(flight.toEnd ? flight.top - travelled : flight.top + travelled);
    flight.extend(travelled + geometry!.paintExtent, screen: geometry!.paintExtent);
    for (var (double way, double height, PassingSection? section) in flight.sections) {
      double y = flight.toEnd
          ? flight.top + flight.height + way - travelled
          : flight.top + travelled - way - height;
      if (section == null) {
        drawRows(y);
      } else if (y < bottom && y + height > top) {
        canvas.save();
        canvas.translate(offset.dx, offset.dy + y);
        canvas.drawPicture(section.picture);
        canvas.restore();
      }
    }
    canvas.restore();
  }
}
