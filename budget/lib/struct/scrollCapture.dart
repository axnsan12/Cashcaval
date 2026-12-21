import 'dart:async';
import 'dart:math';

import 'package:budget/widgets/util/sliverPinnedOverlapInjector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// The channel that Android's scroll capture callback (`ScrollCapture.kt`) calls
/// while the system takes a scrolling screenshot.
const MethodChannel scrollCaptureChannel = MethodChannel(
  "me.cvjd.cashcaval/scrollCapture",
);

/// True while Android takes a scrolling screenshot. Floating buttons and
/// scrollbar thumbs hide meanwhile, so they don't repeat down the long image.
final ValueNotifier<bool> scrollCaptureActive = ValueNotifier<bool>(false);

/// Answers Android's scrolling screenshot ("Capture more", Android 12 and
/// later) on Android.
void startScrollCapture() {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
  final ScrollCapture capture = ScrollCapture();
  scrollCaptureChannel.setMethodCallHandler(capture.handle);
}

/// Hides [child] while Android takes a scrolling screenshot. It keeps its
/// layout and state.
class HiddenDuringScrollCapture extends StatelessWidget {
  const HiddenDuringScrollCapture({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: scrollCaptureActive,
      builder: (context, capturing, child) {
        return IgnorePointer(
          ignoring: capturing,
          child: Opacity(opacity: capturing ? 0 : 1, child: child),
        );
      },
      child: child,
    );
  }
}

/// Drives the frontmost vertical list for Android's scroll capture.
///
/// Android asks four things, one after another:
/// - `search` returns the list's scroll bounds in the view's physical pixels,
///   as `[left, top, right, bottom]`, or null when nothing on screen scrolls
///   vertically. The system then offers no "Capture more".
/// - `start` remembers the scroll offset and hides floating buttons.
/// - `capture` takes `[top, bottom]`, a band of content in pixels relative to
///   the top of the scroll bounds at the start offset. It scrolls the band into
///   view and returns the part of it that is on screen and not covered by a
///   pinned header: `top` and `bottom` in the same coordinates, `sourceTop`,
///   the view row that shows `top`, and `moved`, 1 when the list scrolled or
///   the page moved since the last answer. It returns null when none of the
///   band can be shown, at either end of the list.
/// - `end` scrolls back to the remembered offset.
///
/// Content scrolls by exactly the change of the scroll offset, so a row of
/// content keeps one coordinate, `offset + y` in logical pixels, wherever it
/// is on screen. Pinned app bars, the month selector and sticky date headers
/// stay put instead and cover the rows under them. Each capture measures where
/// that cover ends from the slivers' layout, and takes rows only below it.
class ScrollCapture {
  ScrollCapture({
    FlutterView? view,
    this.idleTimeout = const Duration(seconds: 10),
  }) : _view = view;

  final FlutterView? _view;

  /// Ends a capture that Android stops calling, for example when the activity
  /// goes away in the middle of one.
  final Duration idleTimeout;

  _Target? _found;
  _Session? _session;
  Timer? _idleTimer;

  FlutterView get view =>
      _view ?? WidgetsBinding.instance.platformDispatcher.implicitView!;

  Future<Object?> handle(MethodCall call) async {
    try {
      switch (call.method) {
        case "search":
          return search();
        case "start":
          return await start();
        case "capture":
          final List<Object?> band = call.arguments as List<Object?>;
          return await capture(
            (band[0] as num).toInt(),
            (band[1] as num).toInt(),
          );
        case "end":
          await end();
          return null;
      }
    } catch (e) {
      print("Scroll capture failed: " + e.toString());
    }
    return null;
  }

  /// Returns the scroll bounds of the frontmost vertical list in physical
  /// pixels, or null when no list on screen can scroll.
  List<int>? search() {
    _found = _findTarget();
    return _found?.boundsInPixels;
  }

  /// Starts a capture of the list that [search] found. Returns false when it
  /// is gone.
  Future<bool> start() async {
    final _Target? target = _found != null && _found!.isAttached
        ? _found
        : _findTarget();
    _found = null;
    if (target == null) return false;
    _session = _Session(target, target.driver.offset);
    scrollCaptureActive.value = true;
    _resetIdleTimer();
    await _nextFrame();
    await _settle();
    _session!.remember();
    return true;
  }

  /// Scrolls the band from [top] to [bottom] into view and returns the part
  /// of it on screen. See [ScrollCapture] for the coordinates.
  Future<Map<String, int>?> capture(int top, int bottom) async {
    final _Session? session = _session;
    if (session == null || !session.target.isAttached) return null;
    _resetIdleTimer();
    final _Target target = session.target;
    final double ratio = target.devicePixelRatio;
    final double topRow = top / ratio;
    final double bottomRow = bottom / ratio;

    // Rows above can change height while the list scrolls, for example when a
    // banner rebuilt on the way back up loads again. The rows of the last band
    // show how far the page moved, and the bands move with it.
    // Android asks for some bands twice. A band that needs no scroll is on
    // screen already, so it needs no wait either.
    bool moved = session.realign(topRow, bottomRow);
    for (int round = 0; round < 3; round++) {
      if (!await _scrollTo(session, session.pageRow(topRow))) break;
      moved = true;
      await _settle();
      if (!session.realign(topRow, bottomRow)) break;
    }

    final double offset = target.driver.offset;
    final double capturedTop = max(
      session.pageRow(topRow),
      offset + target.clearTop(),
    );
    final double capturedBottom = min(
      session.pageRow(bottomRow),
      offset + target.bounds.bottom,
    );
    final int topPixels = (session.bandRow(capturedTop) * ratio).round().clamp(
      top,
      bottom,
    );
    final int bottomPixels = (session.bandRow(capturedBottom) * ratio)
        .round()
        .clamp(topPixels, bottom);
    if (bottomPixels - topPixels < 1) return null;
    final int sourceTop =
        ((session.pageRow(0) - offset - target.bounds.top) * ratio).round() +
        target.boundsInPixels[1] +
        topPixels;
    session.remember();
    return {
      "top": topPixels,
      "bottom": bottomPixels,
      "sourceTop": sourceTop,
      "moved": moved ? 1 : 0,
    };
  }

  /// Moves [wantedTop], a row of the page, to the first row on screen that
  /// scrolls freely. Returns whether the list moved.
  Future<bool> _scrollTo(_Session session, double wantedTop) async {
    final _Target target = session.target;
    final _ScrollDriver driver = target.driver;
    final double ratio = target.devicePixelRatio;
    final double tolerance = 0.5 / ratio;

    // Rounds a scroll offset to whole physical pixels away from the start
    // offset, so that every band lines up with the first one.
    double aligned(double offset) {
      final double pixels = ((offset - session.startOffset) * ratio)
          .floorToDouble();
      return (session.startOffset + pixels / ratio).clamp(
        driver.minOffset,
        driver.maxOffset,
      );
    }

    // The covered rows depend on the offset, so this measures again after
    // each move.
    double coveredMost = target.bounds.top;
    bool moved = false;
    for (int attempt = 0; attempt < 4; attempt++) {
      final double clearTop = target.clearTop();
      coveredMost = max(coveredMost, clearTop);
      final double next = aligned(wantedTop - clearTop);
      if ((next - driver.offset).abs() < tolerance) break;
      driver.jumpTo(next);
      moved = true;
      await _nextFrame();
    }
    if (wantedTop < driver.offset + target.clearTop() - tolerance) {
      // Rows held in place still cover the band's top. At the start of the
      // list nothing is held in place yet.
      final double fallback =
          wantedTop - driver.minOffset < target.bounds.bottom
          ? driver.minOffset
          : aligned(wantedTop - coveredMost);
      driver.jumpTo(fallback);
      moved = true;
      await _nextFrame();
    }
    return moved;
  }

  /// Scrolls back to where the capture started and shows the floating
  /// buttons again.
  Future<void> end() async {
    _idleTimer?.cancel();
    _idleTimer = null;
    final _Session? session = _session;
    _session = null;
    if (session != null && session.target.isAttached) {
      final _ScrollDriver driver = session.target.driver;
      driver.jumpTo(
        session.startOffset.clamp(driver.minOffset, driver.maxOffset),
      );
    }
    scrollCaptureActive.value = false;
    await _nextFrame();
  }

  void _resetIdleTimer() {
    _idleTimer?.cancel();
    _idleTimer = Timer(idleTimeout, () => end());
  }

  _Target? _findTarget() {
    final FlutterView view = this.view;
    final double ratio = view.devicePixelRatio;
    final Size screen = view.physicalSize / ratio;
    if (screen.isEmpty) return null;

    // The lists under the middle of the screen belong to the frontmost page.
    final Set<RenderObject> hit = {};
    for (final double fraction in const [0.5, 0.35, 0.65]) {
      final HitTestResult result = HitTestResult();
      WidgetsBinding.instance.hitTestInView(
        result,
        Offset(screen.width / 2, screen.height * fraction),
        view.viewId,
      );
      for (final HitTestEntry entry in result.path) {
        final HitTestTarget target = entry.target;
        if (target is RenderObject) hit.add(target);
      }
    }

    final List<ScrollableState> scrollables = [];
    void visit(Element element) {
      if (element is StatefulElement) {
        final State state = element.state;
        if (state is ScrollableState &&
            state.position.axisDirection == AxisDirection.down &&
            hit.contains(element.findRenderObject())) {
          scrollables.add(state);
        }
      }
      element.visitChildren(visit);
    }

    WidgetsBinding.instance.rootElement?.visitChildren(visit);

    // Picks the innermost list among the tall ones, which is the page's list
    // inside a NestedScrollView, and skips small lists inside cards.
    final List<_Target> targets = [
      for (final ScrollableState scrollable in scrollables)
        if (_Target.of(scrollable, view) case final _Target target) target,
    ];
    if (targets.isEmpty) return null;
    final double tallest = targets
        .map((target) => target.bounds.height)
        .reduce(max);
    for (final _Target target in targets.reversed) {
      if (target.bounds.height >= tallest / 2 &&
          target.driver.maxOffset - target.driver.minOffset >= 1) {
        return target;
      }
    }
    return null;
  }
}

/// Waits for a frame that lays out the latest scroll offset.
Future<void> _nextFrame() async {
  SchedulerBinding.instance.scheduleForcedFrame();
  await SchedulerBinding.instance.endOfFrame;
}

/// Waits until the raster thread has drawn the latest frame that was built.
/// The engine starts a frame only while fewer than two earlier frames wait for
/// the raster thread, so the second frame after it starts only once it is on
/// screen.
Future<void> _settle() async {
  for (int frame = 0; frame < 2; frame++) {
    await _nextFrame();
  }
}

/// A capture in progress.
///
/// Bands are measured in rows: logical pixels below the top of the scroll
/// bounds at the start offset. A row of the page is `offset + y`, its place
/// at offset 0. The two differ by the start offset and by [shift], how far the
/// page moved under the bands during the capture.
class _Session {
  _Session(this.target, this.startOffset);

  final _Target target;
  final double startOffset;
  double shift = 0;

  /// Rows on screen after the last band, with their rows in the bands.
  List<(RenderBox, double)> _anchors = const [];

  /// Returns the row of the page that [bandRow] shows.
  double pageRow(double bandRow) =>
      startOffset + target.bounds.top + shift + bandRow;

  /// Returns the row of the bands that [pageRow] falls on.
  double bandRow(double pageRow) =>
      pageRow - startOffset - target.bounds.top - shift;

  /// Notes where the rows on screen fall in the bands.
  void remember() {
    final double offset = target.driver.offset;
    _anchors = [
      for (final RenderBox box in target.rowsOnScreen())
        (box, bandRow(offset + _globalTop(box))),
    ];
  }

  /// Moves the bands with the page when the remembered row on screen closest
  /// to the band from [topRow] to [bottomRow] is no longer where it was.
  /// Returns whether they moved.
  bool realign(double topRow, double bottomRow) {
    final double offset = target.driver.offset;
    final Set<RenderBox> onScreen = target.rowsOnScreen().toSet();
    double? drift;
    double closest = double.infinity;
    for (final (RenderBox box, double row) in _anchors) {
      if (!onScreen.contains(box)) continue;
      final double distance = row < topRow
          ? topRow - row
          : row > bottomRow
          ? row - bottomRow
          : 0;
      if (distance < closest) {
        closest = distance;
        drift = bandRow(offset + _globalTop(box)) - row;
      }
    }
    if (drift == null || drift.abs() < 0.5 / target.devicePixelRatio) {
      return false;
    }
    shift += drift;
    return true;
  }
}

double _globalTop(RenderBox box) => box.localToGlobal(Offset.zero).dy;

/// A vertical list that the capture scrolls, with the area of the screen it
/// captures from.
class _Target {
  _Target._({
    required this.scrollable,
    required this.driver,
    required this.viewports,
    required this.bounds,
    required this.boundsInPixels,
    required this.devicePixelRatio,
  });

  final ScrollableState scrollable;
  final _ScrollDriver driver;

  /// The list's viewport, and for a NestedScrollView also the outer viewport
  /// that holds the headers.
  final List<RenderObject> viewports;

  /// The captured area in logical pixels from the top left of the view. It
  /// leaves out the status bar and whatever covers the bottom of the list,
  /// such as the navigation bar.
  final Rect bounds;
  final List<int> boundsInPixels;
  final double devicePixelRatio;

  bool get isAttached =>
      scrollable.mounted &&
      scrollable.position.hasContentDimensions &&
      viewports.every((viewport) => viewport.attached);

  static _Target? of(ScrollableState scrollable, FlutterView view) {
    final RenderObject? box = scrollable.context.findRenderObject();
    if (box is! RenderBox || !box.hasSize || !box.attached) return null;
    final ScrollPosition position = scrollable.position;
    if (!position.hasContentDimensions || !position.hasPixels) return null;
    final RenderObject? viewport = _viewportBelow(box);
    if (viewport == null) return null;

    final List<RenderObject> viewports = [viewport];
    _ScrollDriver driver = _PositionDriver(position);
    final NestedScrollViewState? nested = scrollable.context
        .findAncestorStateOfType<NestedScrollViewState>();
    if (nested != null &&
        nested.innerController.positions.contains(position) &&
        nested.outerController.hasClients) {
      driver = _NestedDriver(nested.outerController.position, position);
      RenderObject? parent = viewport.parent;
      while (parent != null &&
          !(parent is RenderViewportBase && parent.axis == Axis.vertical)) {
        parent = parent.parent;
      }
      if (parent != null) viewports.add(parent);
    }

    final double ratio = view.devicePixelRatio;
    final Size screen = view.physicalSize / ratio;
    Rect area = Rect.zero;
    for (final RenderObject each in viewports) {
      if (each is! RenderBox) continue;
      final Rect rect = MatrixUtils.transformRect(
        each.getTransformTo(null),
        Offset.zero & each.size,
      );
      area = area.isEmpty ? rect : area.expandToInclude(rect);
    }
    final double statusBar = view.viewPadding.top / ratio;
    final EdgeInsets padding =
        MediaQuery.maybePaddingOf(scrollable.context) ?? EdgeInsets.zero;
    final double bottomCover = max(
      view.viewPadding.bottom / ratio,
      padding.bottom,
    );
    final Rect clipped = Rect.fromLTRB(
      max(area.left, 0),
      max(area.top, statusBar),
      min(area.right, screen.width),
      min(area.bottom, screen.height - bottomCover),
    );
    final List<int> pixels = [
      (clipped.left * ratio).round(),
      (clipped.top * ratio).round(),
      (clipped.right * ratio).round(),
      (clipped.bottom * ratio).round(),
    ];
    if (pixels[2] - pixels[0] < 1 || pixels[3] - pixels[1] < 1) return null;
    return _Target._(
      scrollable: scrollable,
      driver: driver,
      viewports: viewports,
      bounds: Rect.fromLTRB(
        pixels[0] / ratio,
        pixels[1] / ratio,
        pixels[2] / ratio,
        pixels[3] / ratio,
      ),
      boundsInPixels: pixels,
      devicePixelRatio: ratio,
    );
  }

  /// Returns the rows of the lists that show between the first row that
  /// scrolls freely and the bottom of the bounds. Rows laid out off screen are
  /// left out: a sticky header lays out the rows of a section below the
  /// viewport one header too high.
  List<RenderBox> rowsOnScreen() {
    final double top = clearTop();
    final List<RenderBox> rows = [];
    void visit(RenderObject child) {
      if (child is RenderSliverMultiBoxAdaptor) {
        child.visitChildren((row) {
          final ParentData? data = row.parentData;
          if (row is! RenderBox ||
              !row.hasSize ||
              data is! SliverMultiBoxAdaptorParentData ||
              data.keptAlive) {
            return;
          }
          final double y = _globalTop(row);
          if (y >= top && y < bounds.bottom) rows.add(row);
        });
      } else if (child is RenderSliver || child is RenderViewportBase) {
        child.visitChildren(visit);
      }
    }

    for (final RenderObject viewport in viewports) {
      viewport.visitChildren(visit);
    }
    return rows;
  }

  /// Returns the first row on screen, in logical pixels from the top of the
  /// view, below which the content scrolls freely. Pinned and sticky headers
  /// end above it.
  double clearTop() {
    // At the start of the list every header sits where it was laid out.
    if (driver.offset <= driver.minOffset + 0.01) return bounds.top;
    double top = bounds.top;
    for (final RenderObject viewport in viewports) {
      final double? clear = _clearTopOf(viewport);
      if (clear != null) top = max(top, clear);
    }
    return top;
  }
}

/// Returns the viewport that the Scrollable at [box] builds.
RenderObject? _viewportBelow(RenderObject box) {
  RenderObject? found;
  void visit(RenderObject child) {
    if (found != null) return;
    if (child is RenderAbstractViewport) {
      found = child;
      return;
    }
    child.visitChildren(visit);
  }

  visit(box);
  return found;
}

/// Returns where the freely scrolling content of [viewport] starts on screen,
/// or null for a viewport without slivers.
///
/// The first visible sliver that is neither pinned nor a spacer shows content
/// that scrolls. Its constraints carry the overlap: how far the slivers before
/// it, and a sticky header around it, paint over its start.
double? _clearTopOf(RenderObject viewport) {
  if (viewport is! RenderViewportBase) return null;
  RenderSliver? first;
  void visit(RenderObject child) {
    if (first != null || child is! RenderSliver) return;
    final SliverGeometry? geometry = child.geometry;
    if (geometry == null || geometry.paintExtent <= 0) return;
    bool holdsSlivers = false;
    child.visitChildren((grandchild) {
      if (grandchild is RenderSliver) holdsSlivers = true;
    });
    if (holdsSlivers) {
      child.visitChildren(visit);
    } else if (!_isHeldInPlace(child)) {
      first = child;
    }
  }

  viewport.visitChildren(visit);
  final RenderSliver? sliver = first;
  if (sliver == null) return null;
  final double origin = MatrixUtils.transformPoint(
    sliver.getTransformTo(null),
    Offset.zero,
  ).dy;
  return origin -
      sliver.geometry!.paintOrigin +
      max(0.0, sliver.constraints.overlap);
}

/// Whether [sliver] stays on screen while the content under it scrolls, or
/// shows nothing of its own.
bool _isHeldInPlace(RenderSliver sliver) {
  // Overlap injectors only reserve the space that the NestedScrollView's
  // pinned headers cover.
  if (sliver is RenderSliverOverlapInjector ||
      sliver is RenderSliverPinnedOverlapInjector) {
    return true;
  }
  final double scrolled = sliver.constraints.scrollOffset;
  if (scrolled <= 0) return false;
  // A header shrinks as it scrolls, so it no longer looks as it was laid out.
  if (sliver is RenderSliverPersistentHeader) return true;
  final SliverGeometry geometry = sliver.geometry!;
  return geometry.paintExtent > geometry.scrollExtent - scrolled + 0.5;
}

/// Reads and sets the offset of the captured list.
abstract class _ScrollDriver {
  double get offset;
  double get minOffset;
  double get maxOffset;
  void jumpTo(double offset);
}

class _PositionDriver implements _ScrollDriver {
  _PositionDriver(this.position);

  final ScrollPosition position;

  @override
  double get offset => position.pixels;
  @override
  double get minOffset => position.minScrollExtent;
  @override
  double get maxOffset => position.maxScrollExtent;
  @override
  void jumpTo(double offset) => position.jumpTo(offset);
}

/// Scrolls a NestedScrollView as one list: the outer position collapses the
/// headers first, then the inner position scrolls the body. The offset is the
/// NestedScrollView's own, the outer offset plus the inner one.
class _NestedDriver implements _ScrollDriver {
  _NestedDriver(this.outer, this.inner);

  final ScrollPosition outer;
  final ScrollPosition inner;

  @override
  double get offset => inner.pixels > inner.minScrollExtent
      ? outer.maxScrollExtent + inner.pixels - inner.minScrollExtent
      : outer.pixels;
  @override
  double get minOffset => outer.minScrollExtent;
  @override
  double get maxOffset =>
      outer.maxScrollExtent + inner.maxScrollExtent - inner.minScrollExtent;
  @override
  void jumpTo(double offset) {
    // A jump of either position moves both. The outer one reaches only the
    // headers, and the inner one only the body.
    if (offset <= outer.maxScrollExtent) {
      outer.jumpTo(offset);
    } else {
      inner.jumpTo(offset - outer.maxScrollExtent + inner.minScrollExtent);
    }
  }
}
