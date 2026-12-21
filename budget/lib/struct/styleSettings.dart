import 'dart:math';

import 'package:budget/struct/settings.dart';
import 'package:flutter/widgets.dart';

/// The Net Total Style options. The index is the value Cashew stores in
/// `amountTotalsStyle`: 0 for Simple, 1 for Colorful.
enum NetTotalStyle { simple, colorful }

/// The Progress Bar Style options, in the sheet's order. The index is stored
/// in `linearProgressBarStyle`.
enum ProgressBarStyle { simple, wavy }

/// The Scroll Behavior options, in the menu's order. [scrollBehaviorValue]
/// gives the string stored in `scrollBehavior`.
enum ScrollBehaviorStyle { platform, simple, stretch, bounce }

NetTotalStyle netTotalStyleOf(Map<String, dynamic> settings) {
  return settings["amountTotalsStyle"] == NetTotalStyle.simple.index
      ? NetTotalStyle.simple
      : NetTotalStyle.colorful;
}

/// Returns whether totals and account balances show in colour, with arrows
/// on account balances.
bool colorfulTotals([Map<String, dynamic>? settings]) {
  return netTotalStyleOf(settings ?? appStateSettings) ==
      NetTotalStyle.colorful;
}

/// Fills `amountTotalsStyle` from the two switches that came before it
/// (`netTotalsColorful` and `accountColorfulAmountsWithArrows`) when the
/// settings hold either switch but not the style, so older settings keep
/// their look. Settings without any of the three keys get the default.
Map<String, dynamic> migrateAmountTotalsStyle(Map<String, dynamic> settings) {
  if (settings["amountTotalsStyle"] != null) return settings;
  if (!settings.containsKey("netTotalsColorful") &&
      !settings.containsKey("accountColorfulAmountsWithArrows")) {
    return settings;
  }
  bool colorful =
      settings["netTotalsColorful"] == true ||
      settings["accountColorfulAmountsWithArrows"] == true;
  settings["amountTotalsStyle"] = colorful
      ? NetTotalStyle.colorful.index
      : NetTotalStyle.simple.index;
  return settings;
}

ProgressBarStyle progressBarStyleOf(Map<String, dynamic> settings) {
  return settings["linearProgressBarStyle"] == ProgressBarStyle.wavy.index
      ? ProgressBarStyle.wavy
      : ProgressBarStyle.simple;
}

String scrollBehaviorValue(ScrollBehaviorStyle style) {
  switch (style) {
    case ScrollBehaviorStyle.platform:
      return "default";
    case ScrollBehaviorStyle.simple:
      return "simple";
    case ScrollBehaviorStyle.stretch:
      return "stretch";
    case ScrollBehaviorStyle.bounce:
      return "bounce";
  }
}

ScrollBehaviorStyle scrollBehaviorOf(Map<String, dynamic> settings) {
  for (ScrollBehaviorStyle style in ScrollBehaviorStyle.values) {
    if (scrollBehaviorValue(style) == settings["scrollBehavior"]) return style;
  }
  return ScrollBehaviorStyle.platform;
}

/// Returns whether the main action button sits at the start edge.
bool leftHandedActionButton(Map<String, dynamic> settings) {
  return settings["leftHandedFAB"] == true;
}

/// Returns whether the navigation bar is mirrored, with More at the start.
/// Either of Cashew's two keys turns it on.
bool flippedNavigationBar(Map<String, dynamic> settings) {
  return settings["leftHandedNavbar"] == true ||
      settings["leftHandedTabBar"] == true;
}

const double minFontScale = 0.6;
const double maxFontScale = 1.5;

/// Returns the text size factor in `fontScale`, kept between 0.5 and 2 so an
/// imported value can never make text unreadable.
double fontScaleOf(Map<String, dynamic> settings) {
  dynamic value = settings["fontScale"];
  if (value is! num || value.isNaN) return 1;
  return min(2.0, max(0.5, value.toDouble()));
}

/// Scales text as [system] does, then multiplies the result by Cashcaval's Text
/// Size [factor]. The system's own curve stays as it is: on Android 14 and
/// later, large text such as titles grows less than body text.
class TextSizeScaler extends TextScaler {
  const TextSizeScaler(this.system, this.factor);

  final TextScaler system;
  final double factor;

  @override
  double scale(double fontSize) => system.scale(fontSize) * factor;

  @override
  // ignore: deprecated_member_use
  double get textScaleFactor => system.textScaleFactor * factor;

  @override
  bool operator ==(Object other) =>
      other is TextSizeScaler &&
      other.system == system &&
      other.factor == factor;

  @override
  int get hashCode => Object.hash(system, factor);
}

/// Returns [data] with its text scaler multiplied by Cashcaval's Text Size
/// [fontScale], or [data] itself at 100%.
MediaQueryData withTextSize(MediaQueryData data, double fontScale) {
  if (fontScale == 1) return data;
  return data.copyWith(textScaler: TextSizeScaler(data.textScaler, fontScale));
}
