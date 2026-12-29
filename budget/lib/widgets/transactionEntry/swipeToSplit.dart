import 'dart:math' as math;

import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionEntry/swipeToSelectTransactions.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:easy_localization/easy_localization.dart' hide TextDirection;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

// The width of the Split action that a row reveals.
const double swipeToSplitActionWidth = 96;

// Lets a row slide towards its start edge to reveal a "Split" action at its end. A tap on the
// action, or a swipe past half the row's width, runs `onSplit`. The row moves only on a mostly
// horizontal drag, so vertical scrolling and swipe-to-select keep working, and not while rows of
// its list are selected.
class SwipeToSplit extends StatefulWidget {
  const SwipeToSplit({
    required this.child,
    required this.onSplit,
    this.enabled = true,
    this.listID,
    this.horizontalPadding = 0,
    super.key,
  });
  final Widget child;
  final VoidCallback onSplit;
  final bool enabled;
  final String? listID;
  // The inset of the row's visible box from the widget's edges, which the action's background keeps.
  final double horizontalPadding;

  @override
  State<SwipeToSplit> createState() => _SwipeToSplitState();
}

class _SwipeToSplitState extends State<SwipeToSplit>
    with SingleTickerProviderStateMixin {
  // How far the row has moved towards its start edge, in logical pixels, as a positive number.
  late AnimationController offset = AnimationController(
    vsync: this,
    lowerBound: 0,
    upperBound: double.infinity,
    value: 0,
  );
  bool dragging = false;
  bool passedHalf = false;

  @override
  void dispose() {
    offset.dispose();
    super.dispose();
  }

  bool get selectionActive =>
      selectingTransactionsActive != 0 ||
      (globalSelectedID.value[widget.listID ?? "0"] ?? []).isNotEmpty;

  void animateTo(double target) {
    offset.animateTo(target,
        duration: const Duration(milliseconds: 250), curve: Curves.easeOutCubic);
  }

  void split() {
    animateTo(0);
    widget.onSplit();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return widget.child;
    bool rtl = Directionality.of(context) == TextDirection.rtl;
    return LayoutBuilder(builder: (context, constraints) {
      double width = constraints.maxWidth;
      return GestureDetector(
        behavior: HitTestBehavior.translucent,
        // A screen reader would take the row for a list that scrolls sideways, and its scroll gesture would split the
        // transaction.
        excludeFromSemantics: true,
        onHorizontalDragStart: (_) {
          dragging = !selectionActive;
          passedHalf = false;
          offset.stop();
        },
        onHorizontalDragUpdate: (details) {
          if (!dragging) return;
          // Towards the start edge: left in left-to-right layouts.
          double delta = rtl ? details.delta.dx : -details.delta.dx;
          double next = math.max(0, offset.value + delta);
          offset.value = math.min(next, width);
          bool half = offset.value > width / 2;
          if (half != passedHalf) {
            passedHalf = half;
            HapticFeedback.selectionClick();
          }
        },
        onHorizontalDragEnd: (details) {
          if (!dragging) return;
          dragging = false;
          if (offset.value > width / 2) {
            split();
          } else if (offset.value > swipeToSplitActionWidth / 2) {
            animateTo(swipeToSplitActionWidth);
          } else {
            animateTo(0);
          }
        },
        onHorizontalDragCancel: () {
          dragging = false;
          animateTo(0);
        },
        child: AnimatedBuilder(
          animation: offset,
          child: widget.child,
          builder: (context, child) {
            double moved = offset.value;
            return Stack(
              children: [
                if (moved > 0)
                  Positioned.fill(
                    child: Padding(
                      padding: EdgeInsetsDirectional.symmetric(
                          horizontal: widget.horizontalPadding, vertical: 2),
                      child: _SplitAction(
                        width: math.max(moved, 0),
                        armed: moved > width / 2,
                        onTap: split,
                      ),
                    ),
                  ),
                Transform.translate(
                  offset: Offset(rtl ? moved : -moved, 0),
                  child: child,
                ),
              ],
            );
          },
        ),
      );
    });
  }
}

// The action behind a swiped row: a "Split" button that fills the space the row leaves at its end.
class _SplitAction extends StatelessWidget {
  const _SplitAction({
    required this.width,
    required this.armed,
    required this.onTap,
  });
  final double width;
  final bool armed;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    Color background = armed
        ? Theme.of(context).colorScheme.tertiary
        : Theme.of(context).colorScheme.tertiaryContainer;
    Color foreground = armed
        ? Theme.of(context).colorScheme.onTertiary
        : Theme.of(context).colorScheme.onTertiaryContainer;
    return Align(
      alignment: AlignmentDirectional.centerEnd,
      child: SizedBox(
        width: width,
        child: Tappable(
          key: const ValueKey("swipe-split-action"),
          color: background,
          borderRadius: 12,
          onTap: onTap,
          child: ClipRect(
            child: OverflowBox(
              alignment: AlignmentDirectional.centerEnd,
              maxWidth: math.max(width, swipeToSplitActionWidth),
              child: SizedBox(
                width: swipeToSplitActionWidth,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      appStateSettings["outlinedIcons"]
                          ? Icons.call_split_outlined
                          : Icons.call_split_rounded,
                      color: foreground,
                    ),
                    SizedBox(height: 2),
                    TextFont(
                      text: "split".tr(),
                      fontSize: 13,
                      textColor: foreground,
                      textAlign: TextAlign.center,
                      maxLines: 1,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
