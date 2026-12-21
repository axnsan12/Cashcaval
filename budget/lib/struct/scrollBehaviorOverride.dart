import 'dart:ui';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/styleSettings.dart';
import 'package:flutter/material.dart';

/// Applies the Scroll Behavior setting. Default keeps the platform's
/// behaviour (bouncing when iOS is emulated); Simple stops at the edges with
/// no effect; Stretch stretches the content at the edges; Bounce lets it
/// bounce past them.
class ScrollBehaviorOverride extends MaterialScrollBehavior {
  // The app builds a new behaviour on every global refresh; the style it read
  // tells scrollables whether they must rebuild.
  final ScrollBehaviorStyle style = scrollBehaviorOf(appStateSettings);
  final bool emulatesIOS = appStateSettings["iOSEmulate"] == true;

  @override
  bool shouldNotify(covariant ScrollBehavior oldDelegate) {
    return oldDelegate is! ScrollBehaviorOverride ||
        oldDelegate.style != style ||
        oldDelegate.emulatesIOS != emulatesIOS;
  }

  // Override behavior methods and getters like dragDevices
  @override
  Set<PointerDeviceKind> get dragDevices => {
        PointerDeviceKind.touch,
        PointerDeviceKind.mouse,
      };

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) {
    switch (style) {
      case ScrollBehaviorStyle.simple:
      case ScrollBehaviorStyle.stretch:
        return ClampingScrollPhysics();
      case ScrollBehaviorStyle.bounce:
        return BouncingScrollPhysics();
      case ScrollBehaviorStyle.platform:
        return emulatesIOS
            ? BouncingScrollPhysics()
            : super.getScrollPhysics(context);
    }
  }

  @override
  Widget buildOverscrollIndicator(
      BuildContext context, Widget child, ScrollableDetails details) {
    switch (style) {
      case ScrollBehaviorStyle.simple:
      case ScrollBehaviorStyle.bounce:
        return child;
      case ScrollBehaviorStyle.stretch:
        return StretchingOverscrollIndicator(
          axisDirection: details.direction,
          clipBehavior: details.decorationClipBehavior ?? Clip.hardEdge,
          child: child,
        );
      case ScrollBehaviorStyle.platform:
        return super.buildOverscrollIndicator(context, child, details);
    }
  }
}
