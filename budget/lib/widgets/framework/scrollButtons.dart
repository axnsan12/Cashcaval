import 'dart:math';

import 'package:budget/functions.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:flutter/material.dart';

/// The two arrows beside the action button of a page, which scroll to its start and its end.
///
/// It only shows on a page that is scrolled, so the arrow up always has a way to go. The arrow down is greyed at the end
/// and keeps its place, so that a finger that taps again never hits something else.
class ScrollToEdgesButton extends StatelessWidget {
  const ScrollToEdgesButton({
    required this.canScrollDown,
    required this.onUp,
    required this.onDown,
    super.key,
  });

  final bool canScrollDown;
  final VoidCallback onUp;
  final VoidCallback onDown;

  static const double _width = 44;
  static const double _iconSize = 20;
  static const double _iconInset = 7;

  @override
  Widget build(BuildContext context) {
    // The height of the action button.
    double height = getIsFullScreen(context) == false ? 60 : 70;
    double borderRadius = getPlatform() == PlatformOS.isIOS ? 10 : 15;
    ColorScheme colors = Theme.of(context).colorScheme;

    Widget arrow({required bool up}) {
      bool enabled = up || canScrollDown;
      return SizedBox(
        width: _width,
        height: height / 2,
        child: Tappable(
          color: colors.secondaryContainer,
          borderRadius: borderRadius,
          onTap: enabled ? (up ? onUp : onDown) : null,
          child: Padding(
            padding: EdgeInsetsDirectional.only(
              top: up ? _iconInset : 0,
              bottom: up ? 0 : _iconInset,
            ),
            child: Transform.rotate(
              angle: directionalityReverse(context) * (up ? pi : -pi) / 2,
              child: AnimatedOpacity(
                opacity: enabled ? 1 : 0.3,
                duration: const Duration(milliseconds: 150),
                child: Icon(
                  appStateSettings["outlinedIcons"] ? Icons.chevron_left_outlined : Icons.chevron_left_rounded,
                  color: colors.onSecondaryContainer,
                  size: _iconSize,
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Material(
      elevation: 10,
      shadowColor: colors.shadow.withValues(alpha: 0.8),
      borderRadius: BorderRadiusDirectional.circular(borderRadius),
      child: Container(
        height: height,
        width: _width,
        decoration: BoxDecoration(
          borderRadius: BorderRadiusDirectional.circular(borderRadius),
          color: colors.secondaryContainer,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [arrow(up: true), arrow(up: false)],
        ),
      ),
    );
  }
}
