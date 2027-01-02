import 'dart:async';
import 'dart:math';

import 'package:budget/functions.dart';
import 'package:budget/struct/defaultPreferences.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/util/skippingList.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

// Scrolls a page to its start or end at a speed that the frames can follow, whatever its length. On a long way the rows
// fly by as a picture while the page builds the ones at the end (skippingList.dart). The last screens slow down into the
// end.

/// Scrolls the lists of [controller] to their start, also both lists of a [NestedScrollView].
///
/// Ends once nothing moves the lists any more, or when the user scrolls them.
Future<void> scrollToVeryTop(ScrollController controller) async {
  if (!controller.hasClients) return;
  ScrollPosition position = controller.position;
  if (position is ScrollPositionWithSingleContext) return _scrollToEdge(position, toEnd: false);
  return _scrollNestedToTop(controller);
}

/// Scrolls the list of [controller] to its end. Ends once it stands there, or when the user scrolls it.
///
/// Leaves a [NestedScrollView] alone. No page with one has a button for it.
Future<void> scrollToVeryBottom(ScrollController controller) async {
  if (!controller.hasClients) return;
  ScrollPosition position = controller.position;
  if (position is ScrollPositionWithSingleContext) return _scrollToEdge(position, toEnd: true);
}

bool get _animates => appStateSettings["appAnimations"] == AppAnimations.all.index;

Future<void> _scrollToEdge(ScrollPositionWithSingleContext position, {required bool toEnd}) {
  // A second tap on the same button lets the scroll go on.
  FastScrollActivity? running = FastScrollActivity._running[position];
  if (running != null && running.toEnd == toEnd) return running.done;
  FastScrollActivity scroll = FastScrollActivity(position, position: position, toEnd: toEnd, animate: _animates);
  position.beginActivity(scroll);
  FastScrollActivity._running[position] = scroll;
  return scroll.done;
}

/// Takes a scroll view to its start or end.
///
/// The speed is limited in screens per second, and the way in one frame in screens, so that a frame builds only a few
/// rows. The end of a list is an estimate until its last row is laid out, and the offset moves when rows turn out higher
/// than thought. So each frame goes by the way that is left at that moment.
class FastScrollActivity extends ScrollActivity {
  FastScrollActivity(
    super.delegate, {
    required this.position,
    required this.toEnd,
    required this.animate,
  }) : _skips = ScrollSkips.of(position) {
    _ticker = position.context.vsync.createTicker(_tick)..start();
  }

  static final Expando<FastScrollActivity> _running = Expando();

  ScrollPosition position;
  final bool toEnd;

  /// Whether the page scrolls. Without it, the page goes straight to its end.
  final bool animate;

  /// The highest speed, in screens per second.
  static const double fullSpeed = 18;

  /// The longest way of one frame, in screens. A page whose rows can't be skipped may go further.
  static const double longestStep = 0.36;

  /// The last screens, over which the page slows down.
  static const double brakingScreens = 2.7;

  // The seconds until the full speed, those that a flight takes at least, and those at full speed before and after a skip
  // without a flight.
  static const double _speedUp = 0.1;
  static const double _shortestFlight = 0.3;
  // The seconds after which a flight builds the rows that are still missing in one frame, such as when the data of the list
  // keeps changing.
  static const double _longestFlight = 1.5;
  // The seconds after which the page goes to its end without its rows, when the database doesn't answer.
  static const double _longestWait = 10;
  static const double _beforeSkip = 0.15;
  static const double _afterSkip = 0.1;
  // The seconds in which a page whose rows can't be skipped covers the way before the last screens.
  static const double _longestWay = 1.5;
  // The screens that it isn't worth to skip, and to fly.
  static const double _shortestSkip = 2;
  static const double _shortestFlightWay = 1;
  // The milliseconds of a frame that a flight spends on building rows.
  static const double _buildTime = 9;

  final ScrollSkips _skips;
  bool _replaced = false;
  bool? _flying;
  int _rows = 1;
  late final Ticker _ticker;
  final Completer<void> _done = Completer<void>();
  Duration? _last;
  double _time = 0;
  // In screens per second.
  double _speed = fullSpeed / 3;
  double? _speedWithoutSkip;
  double _velocity = 0;
  int _jumps = 0;

  /// Completes when the page stands at its end, or when something else scrolls it.
  Future<void> get done => _done.future;

  double get _left => toEnd ? position.maxScrollExtent - position.pixels : position.pixels - position.minScrollExtent;

  void _tick(Duration elapsed) {
    double seconds = (elapsed - (_last ?? Duration.zero)).inMicroseconds / Duration.microsecondsPerSecond;
    _last = elapsed;
    _skips.skipping = false;
    if (_replaced) return delegate.goIdle();
    double left = _left;
    // The last frame has laid out the rows at the end, so nothing moves it any more.
    if (left.abs() < 0.5) {
      // A list that changed on the way may have another end, which shows once the flight is over.
      if (_skips.flying) return _skips.land();
      _moveBy(left);
      delegate.goIdle();
      return;
    }
    if (!animate || left < 0) {
      // Without an animation, the page stays where it is until the rows at its end are read.
      if (!animate && !_skips.isReady(toEnd: toEnd) && _time < _longestWait) {
        _time += max(seconds, 1 / 120);
        return;
      }
      // Each round shows at least one more row.
      if (++_jumps > 100) return delegate.goIdle();
      _moveBy(left, skip: true);
      return;
    }
    double screen = position.viewportDimension;
    if (screen <= 0) return delegate.goIdle();
    // The first frame moves as far as one at 60 frames per second.
    if (seconds == 0) seconds = 1 / 60;
    _time += seconds;
    double screens = left / screen;

    if (_flying == null && screens > brakingScreens + _shortestFlightWay) {
      double way = (screens - brakingScreens) * screen;
      double from = toEnd ? position.pixels : position.pixels - way;
      _flying = _skips.unskippable(from, from + way) < brakingScreens * screen && _skips.takeOff(toEnd: toEnd);
    }
    if (_flying == true) return _fly(seconds, screens, screen);

    double full = _speedWithoutSkip ?? fullSpeed;
    double afterSkip = brakingScreens + fullSpeed * _afterSkip;
    double skip = screens - afterSkip;
    if (_speedWithoutSkip == null && skip > _shortestSkip) {
      double from = toEnd ? position.pixels : position.pixels - skip * screen;
      if (_skips.unskippable(from, from + skip * screen) > afterSkip * screen) {
        full = _speedWithoutSkip = max(fullSpeed, screens / _longestWay);
      } else if (_time > _speedUp + _beforeSkip) {
        _moveBy(skip * screen, skip: true);
        return;
      }
    }

    _speed = min(full, _speed + full / _speedUp * seconds);
    double step = min(_speed * seconds, longestStep * full / fullSpeed);
    step = min(step, screens - _afterBraking(screens, seconds));
    _velocity = step / seconds * screen * (toEnd ? 1 : -1);
    _moveBy(step * screen);
  }

  void _fly(double seconds, double screens, double screen) {
    if (_time > _longestWait) {
      _flying = false;
      _skips.land();
      _moveBy((screens - brakingScreens) * screen, skip: true);
      return;
    }
    if (_time > _shortestFlight && _skips.canApproach) {
      _flying = false;
      _speed = fullSpeed;
      _skips.approach();
      _moveBy((screens - brakingScreens) * screen);
      return;
    }
    Stopwatch clock = Stopwatch()..start();
    _speed = min(fullSpeed, _speed + fullSpeed / _speedUp * seconds);
    double step = min(_speed * seconds, longestStep);
    _velocity = step / seconds * screen * (toEnd ? 1 : -1);
    _skips.fly(step * screen, rows: _time > _longestFlight ? 1000 : _rows);
    // The flight goes on when the page has already come to its last screens.
    _moveBy(max(0, min(step, screens - brakingScreens)) * screen);
    SchedulerBinding.instance.addPostFrameCallback((_) {
      int built = _skips.builtRows;
      if (built > 0) _rows = (_buildTime * 1000 * built / max(1, clock.elapsedMicroseconds)).floor().clamp(1, 8);
    });
  }

  // Returns how many of the last screens are left after the next seconds. The way left falls with the third power of the
  // time, as with Curves.easeOutCubic, from the full speed down to rest.
  double _afterBraking(double screens, double seconds) {
    if (screens > brakingScreens + fullSpeed * seconds) return 0;
    double root(double x) => pow(x, 1 / 3).toDouble();
    double next = root(screens) - fullSpeed * seconds / (3 * pow(brakingScreens, 2 / 3));
    return next <= 0 ? 0 : next * next * next;
  }

  void _moveBy(double way, {bool skip = false}) {
    _skips.skipping = skip;
    delegate.setPixels(position.pixels + (toEnd ? way : -way));
  }

  // The scroll view has a new position, such as after a change of its physics.
  @override
  void updateDelegate(ScrollActivityDelegate value) {
    super.updateDelegate(value);
    if (value is ScrollPosition) position = value as ScrollPosition;
    _replaced = true;
  }

  @override
  bool get shouldIgnorePointer => true;

  @override
  bool get isScrolling => true;

  @override
  double get velocity => _velocity;

  @override
  void dispose() {
    _skips.skipping = false;
    _skips.land();
    if (_running[position] == this) _running[position] = null;
    _ticker.dispose();
    _done.complete();
    super.dispose();
  }
}

// The lists of a NestedScrollView scroll together, so they take their animation from it.
//
// A list assumes the height of the rows it left behind. On the way up it lays them out again, and moves its offset when
// they are higher than that. When this happens in the last frame of the animation, the list stands a few rows below its
// start. So it goes on until nothing moves it any more, or until the user scrolls it. The curve doesn't pass the end,
// because a list stops its animation there.
Future<void> _scrollNestedToTop(ScrollController controller) async {
  List<ScrollPosition> positions() => [
        ...controller.positions,
        ...?controller.position.context.notificationContext
            ?.findAncestorStateOfType<NestedScrollViewState>()
            ?.innerController
            .positions,
      ];

  if (_animates) {
    bool iOS = getPlatform() == PlatformOS.isIOS;
    double way = positions().fold(0, (sum, position) => sum + max(0, position.pixels));
    double screens = way / controller.position.viewportDimension;
    // A longer way takes longer, so that the animation starts with about the full speed of other pages.
    double milliseconds = 3000 * screens / FastScrollActivity.fullSpeed;
    await controller.animateTo(
      0,
      duration: Duration(milliseconds: milliseconds.clamp(iOS ? 240 : 350, 900).round()),
      curve: iOS ? Curves.easeInOut : Curves.easeOutCubic,
    );
  } else {
    controller.jumpTo(0);
  }
  // Each round shows at least one more row.
  for (int i = 0; i < 100; i++) {
    await WidgetsBinding.instance.endOfFrame;
    if (!controller.hasClients) return;
    if (positions().any((position) => position.isScrollingNotifier.value) ||
        positions().every((position) => position.pixels <= 0)) return;
    controller.jumpTo(0);
  }
}
