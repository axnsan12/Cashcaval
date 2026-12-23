import 'dart:math';
import 'dart:ui' show FlutterView;

import 'package:budget/colors.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

// Decides the style of the system's status and navigation bars, so that their icons can be read on
// every page. A page sets nothing itself:
//
// - AppSystemBarStyle, at the root of the app, gives every page the style of the theme. An app bar sets
//   the same style again, with the accent colour of its page.
// - BottomSystemBarStyle, a part of the shaded buttons at the bottom edge of a page, sets the icons that
//   fit the shade. While the keyboard covers the buttons, it goes back to the style of the theme.
// - PageSystemBarStyle, a part of openBottomSheet, sets the style of the theme over such buttons. A
//   dialog needs nothing, because the buttons stay visible around it.

// Returns the system bar style of the theme around `context`.
SystemUiOverlayStyle pageSystemUiOverlayStyle(BuildContext context) {
  return Theme.of(context).appBarTheme.systemOverlayStyle ??
      getSystemUiOverlayStyle(
        Theme.of(context).extension<AppColors>(),
        Theme.of(context).brightness,
      );
}

// Sets the style of the theme for pages that set none, such as Home, which has no app bar. MaterialApp's
// own style asks for light navigation icons in every theme. A browser takes the colour of its bar from
// index.html.
class AppSystemBarStyle extends StatelessWidget {
  const AppSystemBarStyle({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (kIsWeb) return child;
    return Stack(
      alignment: Alignment.topLeft,
      fit: StackFit.passthrough,
      children: [
        // Lies under the status bar only. Flutter then uses the style of a page's app bar for both bars,
        // and this one when the page has no app bar.
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          height: max(MediaQuery.viewPaddingOf(context).top, 1),
          child: const PageSystemBarStyle(child: SizedBox.expand()),
        ),
        child,
      ],
    );
  }
}

// Sets the style of the theme over `child`.
class PageSystemBarStyle extends StatelessWidget {
  const PageSystemBarStyle({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: pageSystemUiOverlayStyle(context),
      child: child,
    );
  }
}

// Sets the system's navigation icons to `icons` over `child`, which reaches the bottom edge of the
// screen. Keeps the style of the theme where there is no system bar at the bottom, and while the keyboard
// covers `child`: the icons are then on the keyboard.
class BottomSystemBarStyle extends StatefulWidget {
  const BottomSystemBarStyle({
    required this.icons,
    required this.child,
    super.key,
  });

  final Brightness icons;
  final Widget child;

  @override
  State<BottomSystemBarStyle> createState() => _BottomSystemBarStyleState();
}

class _BottomSystemBarStyleState extends State<BottomSystemBarStyle>
    with WidgetsBindingObserver {
  bool visible = false;

  // Tells whether `child` shows under the system bar. The keyboard's height counts from the bottom of the
  // screen, so a keyboard as high as the bar covers all of it.
  bool isVisible() {
    FlutterView view = View.of(context);
    return view.viewInsets.bottom < view.viewPadding.bottom;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    visible = isVisible();
  }

  // Runs on every frame of the keyboard's animation, unlike the build: that runs once when the keyboard
  // opens and once when it closes. Reading the insets from MediaQuery would build on every frame.
  @override
  void didChangeMetrics() {
    if (isVisible() != visible) setState(() => visible = !visible);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    SystemUiOverlayStyle style = pageSystemUiOverlayStyle(context);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: visible
          ? style.copyWith(
              systemNavigationBarColor: Colors.transparent,
              systemNavigationBarIconBrightness: widget.icons,
            )
          : style,
      child: widget.child,
    );
  }
}
