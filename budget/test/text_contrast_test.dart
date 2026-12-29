import 'dart:io';
import 'dart:math';

import 'package:budget/colors.dart';
import 'package:budget/pages/external/externalAccountCards.dart';
import 'package:budget/pages/external/externalWidgets.dart' show externalCardFill;
import 'package:budget/pages/promptPreviewPage.dart' show aiSecondaryText;
import 'package:budget/widgets/openBottomSheet.dart' show getPopupBackgroundColor;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/widget_harness.dart';

// Returns the WCAG contrast of `text` on `surface`, which is opaque.
double contrast(Color text, Color surface) {
  double a = Color.alphaBlend(text, surface).computeLuminance();
  double b = surface.computeLuminance();
  return (max(a, b) + 0.05) / (min(a, b) + 0.05);
}

// Returns every background and card that secondary text stands on, by name.
Map<String, Color> surfacesOf(BuildContext context) {
  ColorScheme scheme = Theme.of(context).colorScheme;
  Color page = scheme.background;
  Color popup = getPopupBackgroundColor(context);
  return {
    "page": page,
    "popup": popup,
    "external card": Color.alphaBlend(externalCardFill(context), page),
    "external card in a popup": Color.alphaBlend(externalCardFill(context), popup),
    "selected category":
        Color.alphaBlend(dynamicPastel(context, scheme.primary, amount: 0.3).withAlpha(80), page),
    "budget card": dynamicPastel(context, scheme.primary, amountDark: 0.85, amountLight: 0.96),
    "colored budget card":
        dynamicPastel(context, scheme.secondaryContainer, amountDark: 0.6, amountLight: 0.75),
    "About card": dynamicPastel(context, scheme.secondaryContainer, amountLight: 0.2, amountDark: 0.6),
    for (String name in [
      "lightDarkAccent",
      "lightDarkAccentHeavyLight",
      "lightDarkAccentHeavy",
      "standardContainerColor",
      "canvasContainer",
    ])
      name: getColor(context, name),
  };
}

void main() {
  // The default accent, system accents as Android gives them, the lightest and the darkest accents of the
  // color picker, and greys, which get a color scheme of their own.
  const List<Color> accents = [
    defaultAccentColor,
    Color(0xFF4A5C92),
    Color(0xFF6750A4),
    Color(0xFF006A60),
    Color(0xFF8F4C38),
    Color(0xFF66BB6A),
    Color(0xFFFFEE58),
    Color(0xFF26C6DA),
    Color(0xFF3F51B5),
    Color(0xFFEF5350),
    Color(0xFFFFFFFF),
    Color(0xFF808080),
    Color(0xFF000000),
  ];

  // Calls `check` in each brightness and accent, with every setting that changes a background.
  Future<void> forEachTheme(
    WidgetTester tester, {
    required bool materialYou,
    required bool moreContrast,
    required void Function(BuildContext context, String theme) check,
  }) async {
    for (Color accent in accents) {
      for (bool systemAccent in [false, true]) {
        for (bool batterySaver in [false, true]) {
          for (bool fullDark in [false, true]) {
            await loadTestSettings({
              "accentColor": toHexString(accent),
              "accentSystemColor": systemAccent,
              "materialYou": materialYou,
              "batterySaver": batterySaver,
              "forceFullDarkBackground": fullDark,
              "increaseTextContrast": moreContrast,
            });
            for (ThemeData theme in [getLightTheme(), getDarkTheme()]) {
              late BuildContext context;
              await tester.pumpWidget(
                Theme(
                  data: theme,
                  child: Builder(
                    builder: (c) {
                      context = c;
                      return const SizedBox();
                    },
                  ),
                ),
              );
              check(
                context,
                "${theme.brightness.name}, accent ${toHexString(accent)}, system accent $systemAccent, "
                "battery saver $batterySaver, full dark $fullDark",
              );
            }
          }
        }
      }
    }
  }

  for (bool materialYou in [true, false]) {
    for (bool moreContrast in [false, true]) {
      String name = "${materialYou ? "with" : "without"} Material You"
          "${moreContrast ? " and more contrast" : ""}";

      testWidgets('secondary text is readable on every surface $name', (tester) async {
        await forEachTheme(
          tester,
          materialYou: materialYou,
          moreContrast: moreContrast,
          check: (context, theme) {
            surfacesOf(context).forEach((surface, color) {
              double main = contrast(getColor(context, "black"), color);
              double secondary = contrast(getColor(context, "textLight"), color);
              double inactive = contrast(getColor(context, "textInactive"), color);
              String at = "$surface: $theme";
              expect(secondary, greaterThanOrEqualTo(4.5), reason: at);
              expect(secondary, lessThan(main * 0.9), reason: "below the main text on $at");
              expect(inactive, lessThan(secondary * 0.8), reason: "apart from secondary text on $at");
            });
            expect(externalSecondaryText(context), getColor(context, "textLight"));
            expect(aiSecondaryText(context), getColor(context, "textLight"));
          },
        );
      });
    }
  }

  testWidgets('Increase Text Contrast is a clear step above the default', (tester) async {
    for (bool materialYou in [true, false]) {
      Map<String, double> normal = {};
      for (bool moreContrast in [false, true]) {
        await forEachTheme(
          tester,
          materialYou: materialYou,
          moreContrast: moreContrast,
          check: (context, theme) => surfacesOf(context).forEach((surface, color) {
            String at = "$surface: $theme";
            double value = contrast(getColor(context, "textLight"), color);
            if (moreContrast) {
              expect(value, greaterThan(normal[at]! * 1.2), reason: at);
            } else {
              normal[at] = value;
            }
          }),
        );
      }
    }
  });

  test('no text sets a faint color of its own', () {
    // Matches the main color, a tint or a scheme color below 60 % opacity, given directly to a text.
    RegExp faintText = RegExp(
      r'textColor:\s*(?:textColor\s*\?\?\s*)?'
      r'(?:getColor\(context, "(?:black|textLight)"\)|dynamicPastel\([^;]*?\)|Theme\.of\(context\)\s*\.colorScheme\s*\.\w+)'
      r'\s*\.with(?:Opacity|Values)\(\s*(?:alpha:\s*)?0?\.[0-5]\d*\s*,?\s*\)',
    );
    List<String> found = [];
    for (FileSystemEntity file in Directory("lib").listSync(recursive: true)) {
      if (file is! File || !file.path.endsWith(".dart")) continue;
      String code = file.readAsStringSync();
      for (RegExpMatch match in faintText.allMatches(code)) {
        int line = "\n".allMatches(code.substring(0, match.start)).length + 1;
        found.add("${file.path}:$line");
      }
    }
    expect(found, isEmpty, reason: 'use getColor(context, "textLight")');
  });
}
