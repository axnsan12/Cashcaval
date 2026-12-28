import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// Stands for a section of a page, such as a day of a list, and builds it once the scroll view comes near.
///
/// A sliver list always lays out its first row, also when it is far below the screen. A page with a list for each day
/// therefore builds a heading and a row for every day when it opens. A section that wasn't near yet is an empty space of
/// about its height, [extent]. The sections that wait are built one by one while nothing moves, so that a long fling
/// finds them ready. After that a section stays built.
class SliverWhenNear extends StatefulWidget {
  const SliverWhenNear({required this.extent, required this.sliver, super.key});

  final double extent;
  final Widget sliver;

  @override
  State<SliverWhenNear> createState() => _SliverWhenNearState();
}

class _SliverWhenNearState extends State<SliverWhenNear> {
  bool built = false;

  bool get canBuildNow =>
      SchedulerBinding.instance.transientCallbackCount == 0 &&
      Scrollable.maybeOf(context)?.position.isScrollingNotifier.value != true;

  @override
  void initState() {
    super.initState();
    _WaitingSections.add(this);
  }

  @override
  void dispose() {
    _WaitingSections.remove(this);
    super.dispose();
  }

  void buildAhead() => setState(() => built = true);

  // Builds the section in the layout that reaches it. Its rows then come one after the other, as the scroll view goes on.
  // A frame later, all rows that the scroll view builds ahead would come at once.
  @override
  Widget build(BuildContext context) => SliverLayoutBuilder(
        builder: (context, constraints) {
          // Nothing is left for a section below the area that the scroll view builds ahead.
          if (!built && constraints.remainingCacheExtent > 0) {
            built = true;
            _WaitingSections.remove(this);
          }
          return built ? widget.sliver : SliverToBoxAdapter(child: SizedBox(height: widget.extent));
        },
      );
}

/// The sections of all pages that aren't built yet, in their order.
abstract final class _WaitingSections {
  static final Set<_SliverWhenNearState> _sections = {};
  static Timer? _timer;

  static void add(_SliverWhenNearState section) {
    _sections.add(section);
    _timer ??= Timer(_whileMoving, _buildNext);
  }

  static void remove(_SliverWhenNearState section) {
    _sections.remove(section);
    if (_sections.isNotEmpty) return;
    _timer?.cancel();
    _timer = null;
  }

  static const Duration _whileMoving = Duration(milliseconds: 100);
  // Leaves a frame between two sections.
  static const Duration _whileAtRest = Duration(milliseconds: 20);

  static void _buildNext() {
    _SliverWhenNearState next = _sections.first;
    bool atRest = next.canBuildNow;
    if (atRest) {
      _sections.remove(next);
      next.buildAhead();
    }
    _timer = _sections.isEmpty ? null : Timer(atRest ? _whileAtRest : _whileMoving, _buildNext);
  }
}
