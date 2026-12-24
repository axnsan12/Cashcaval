import 'dart:math';
import 'dart:ui' show FlutterView;

import 'package:flutter/material.dart';

// Height that the system navigation bar has at least when it shows buttons. With gesture navigation it
// holds only a thin handle and is about half as high.
const double _minButtonBarHeight = 40;

// How much the shade covers what scrolls behind the buttons.
const double _shadeOpacity = 0.9;

// Covers what scrolls behind Android's three navigation buttons with the colour of its background, so that
// the buttons can be read over text. Shows nothing with gesture navigation.
//
// It goes at the bottom edge, over the content that scrolls and under everything the app keeps there, such
// as the bottom bar and the full-width buttons. PageFramework, openBottomSheet and NavigationBarScaffold
// place it.
//
// Android has a shade of its own, but it lies over the whole app, and the bottom bar and the full-width
// buttons would need it switched off on each page that has them.
class NavigationButtonsShade extends StatelessWidget {
  const NavigationButtonsShade({required this.color, this.height, super.key});

  final Color color;

  // Null for the part of the system bar that lies over the page or sheet around this widget. That is none
  // on a page above the bottom bar, and none while the keyboard is open.
  final double? height;

  @override
  Widget build(BuildContext context) {
    double height =
        this.height ??
        min(
          MediaQuery.viewPaddingOf(context).bottom,
          MediaQuery.paddingOf(context).bottom,
        );
    // MediaQuery leaves out the part of the bar that something else covers, so the view tells how high the
    // whole bar is.
    FlutterView view = View.of(context);
    double barHeight = view.viewPadding.bottom / view.devicePixelRatio;
    if (height <= 0 || barHeight < _minButtonBarHeight) {
      return const SizedBox.shrink();
    }
    return IgnorePointer(
      child: SizedBox(
        width: double.infinity,
        height: height,
        child: ColoredBox(
          key: const ValueKey("navigation-buttons-shade"),
          color: color.withValues(alpha: _shadeOpacity),
        ),
      ),
    );
  }
}
