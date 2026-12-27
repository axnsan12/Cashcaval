import 'package:budget/colors.dart';
import 'package:budget/widgets/animatedExpanded.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/saveBottomButton.dart';
import 'package:budget/widgets/systemBarStyle.dart';
import 'package:flutter/material.dart';

// Corners of a button that fills the bottom edge of the screen.
const BorderRadius bottomBarBorderRadius = BorderRadius.only(
  topLeft: Radius.circular(20),
  topRight: Radius.circular(20),
);

// Space between two buttons at the bottom edge of the screen, above the system navigation bar.
const double bottomButtonGap = 5;

// Text scale above which the two buttons of a BottomButtonPair stand on top of each other.
const double _stackedTextScale = 1.35;

// How much black covers the part of a button under the system navigation bar, at least.
const double _systemBarShade = 0.2;

// Luminance limits that keep the system's icons at a contrast of 3 or more on that part.
const double _minLuminanceForDarkIcons = 0.3;
const double _maxLuminanceForLightIcons = 0.25;

// Returns the brightness of the system's navigation icons over buttons with `colors`. The icons have
// one brightness for the whole system bar, so buttons side by side share it. Dark theme always takes
// light icons. Light theme takes dark ones, unless one of the buttons is too dark for them.
Brightness systemBarIconBrightness(
  Iterable<Color> colors, {
  required Brightness theme,
}) {
  if (theme == Brightness.dark) return Brightness.light;
  bool tooDark = colors.any(
    (color) =>
        darkenPastel(color, amount: _systemBarShade).computeLuminance() <
        _minLuminanceForDarkIcons,
  );
  return tooDark ? Brightness.light : Brightness.dark;
}

// Returns the opacity of the black that a button of `color` shows under the system navigation bar.
// Light icons need a dark background, so a light button takes more of it.
double systemBarShadeOpacity(Color color, {required Brightness icons}) {
  double opacity = _systemBarShade;
  if (icons == Brightness.dark) return opacity;
  while (opacity < 1 &&
      darkenPastel(color, amount: opacity).computeLuminance() >
          _maxLuminanceForLightIcons) {
    opacity += 0.05;
  }
  return opacity.clamp(0, 1);
}

// What a button at the bottom edge of a page shows and does. The bar that takes it sets its shape.
class BottomButton {
  const BottomButton({
    this.key,
    required this.label,
    required this.onTap,
    this.color,
    this.textColor,
    this.disabled = false,
    this.loading = false,
  });

  final Key? key;
  final String label;
  final VoidCallback onTap;
  final Color? color;
  final Color? textColor;
  final bool disabled;
  // Shows a spinner before the label.
  final bool loading;

  Color backgroundColor(BuildContext context) =>
      buttonColor(context, color: color, disabled: disabled);

  Widget build({required Brightness icons, bool fillsBottom = true}) {
    return Button(
      key: key,
      label: label,
      onTap: onTap,
      color: color,
      textColor: textColor,
      disabled: disabled,
      loading: loading,
      flexibleLayout: true,
      fullSizeLabel: true,
      expandToFillBottomExtraSafeArea: fillsBottom,
      systemBarIcons: icons,
      customBorderRadius: fillsBottom ? bottomBarBorderRadius : null,
    );
  }
}

// The button at the bottom edge of a page, for PageFramework.staticOverlay. It continues in a darker
// shade under the system navigation bar.
//
// `side` is a second, smaller button after `main`, such as Pay in the transaction editor. It takes the
// width of its label, up to half of the bar, and slides in and out when it appears and disappears.
class BottomButtonBar extends StatelessWidget {
  const BottomButtonBar({required this.main, this.side, super.key});

  final BottomButton main;
  final BottomButton? side;

  @override
  Widget build(BuildContext context) {
    return AddGradientOnTop(
      child: _SystemBarIcons(
        buttons: [main, if (side != null) side!],
        builder: (icons) => LayoutBuilder(
          builder: (context, constraints) => IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: main.build(icons: icons)),
                AnimatedSizeSwitcher(
                  clipBehavior: Clip.none,
                  child: side == null
                      ? const SizedBox.shrink(key: ValueKey(false))
                      : ConstrainedBox(
                          key: const ValueKey(true),
                          constraints: BoxConstraints(
                            maxWidth: constraints.maxWidth / 2,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              _BottomButtonGap(after: main, icons: icons),
                              Flexible(
                                child: IntrinsicWidth(
                                  child: side!.build(icons: icons),
                                ),
                              ),
                            ],
                          ),
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// Two buttons of the same width at the bottom edge of a page, for PageFramework.staticOverlay. Both
// continue in a darker shade under the system navigation bar. With large text they stand on top of
// each other, `main` first, so that their labels fit.
class BottomButtonPair extends StatelessWidget {
  const BottomButtonPair({required this.other, required this.main, super.key});

  final BottomButton other;
  final BottomButton main;

  @override
  Widget build(BuildContext context) {
    bool stacked =
        MediaQuery.textScalerOf(context).scale(14) / 14 > _stackedTextScale;
    return AddGradientOnTop(
      child: _SystemBarIcons(
        buttons: [other, if (!stacked) main],
        builder: (icons) => stacked
            ? Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  main.build(icons: icons, fillsBottom: false),
                  const SizedBox(height: bottomButtonGap),
                  other.build(icons: icons),
                ],
              )
            : IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: other.build(icons: icons)),
                    _BottomButtonGap(after: other, icons: icons),
                    Expanded(child: main.build(icons: icons)),
                  ],
                ),
              ),
      ),
    );
  }
}

// The space between two buttons side by side. It ends at the top of the system navigation bar: below
// that it takes the shade of the button before it, so that no gap runs behind the system's icons.
class _BottomButtonGap extends StatelessWidget {
  const _BottomButtonGap({required this.after, required this.icons});

  final BottomButton after;
  final Brightness icons;

  @override
  Widget build(BuildContext context) {
    double systemBarHeight = MediaQuery.viewPaddingOf(context).bottom;
    Color color = after.backgroundColor(context);
    return SizedBox(
      width: bottomButtonGap,
      child: systemBarHeight <= 0
          ? null
          : Stack(
              clipBehavior: Clip.none,
              children: [
                // Reaches under the edges of both buttons, which leaves no hairline when an edge falls
                // between two pixels.
                PositionedDirectional(
                  start: -1,
                  end: -1,
                  bottom: 0,
                  height: systemBarHeight,
                  child: ColoredBox(
                    key: const ValueKey("bottom-button-gap-shade"),
                    color: darkenPastel(
                      color,
                      amount: systemBarShadeOpacity(color, icons: icons),
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}

// Picks the brightness of the system's navigation icons over `buttons`, and sets it while the buttons are
// behind the system bar.
class _SystemBarIcons extends StatelessWidget {
  const _SystemBarIcons({required this.buttons, required this.builder});

  final List<BottomButton> buttons;
  final Widget Function(Brightness icons) builder;

  @override
  Widget build(BuildContext context) {
    Brightness icons = systemBarIconBrightness(
      [for (BottomButton button in buttons) button.backgroundColor(context)],
      theme: Theme.of(context).brightness,
    );
    return BottomSystemBarStyle(icons: icons, child: builder(icons));
  }
}
