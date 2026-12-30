import 'dart:async';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/struct/defaultPreferences.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/bottomButtonBar.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:flutter/material.dart';
import 'package:budget/colors.dart';

// Returns the background of a Button with `color`, or with none of its own.
Color buttonColor(BuildContext context, {Color? color, bool disabled = false}) {
  if (disabled)
    return appStateSettings["materialYou"]
        ? Colors.grey
        : getColor(context, "lightDarkAccentHeavy");
  if (color != null) return color;
  return appStateSettings["materialYou"]
      ? dynamicPastel(context, Theme.of(context).colorScheme.primary,
          amount: 0.15)
      : Theme.of(context).colorScheme.secondaryContainer;
}

// Returns the color of the label of a Button without a color of its own.
Color buttonTextColor(BuildContext context) => appStateSettings["materialYou"]
    ? dynamicPastel(context, Theme.of(context).colorScheme.onPrimary, amount: 0.2)
    : Theme.of(context).colorScheme.onSecondaryContainer;

class Button extends StatefulWidget {
  Button({
    Key? key,
    required this.label,
    this.width,
    // this.height,
    this.fontSize = 15,
    required this.onTap,
    this.onLongPress,
    this.color,
    this.textColor,
    this.padding =
        const EdgeInsetsDirectional.symmetric(horizontal: 20, vertical: 15),
    this.expandToFillBottomExtraSafeArea = false,
    this.systemBarIcons,
    this.icon,
    this.iconColor,
    this.borderRadius,
    this.customBorderRadius,
    this.changeScale = true,
    this.expandedLayout = false,
    this.flexibleLayout = false,
    this.disabled = false,
    this.onDisabled,
    this.loading = false,
    this.fullSizeLabel,
  }) : super(key: key);
  final String label;
  final double? width;
  // final double? height;
  final double fontSize;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final Color? color;
  final Color? textColor;
  final EdgeInsetsDirectional padding;
  // Continues the button under the system navigation bar, in a darker shade. The label stays above the
  // bar. Pages use it through BottomButtonBar and BottomButtonPair.
  final bool expandToFillBottomExtraSafeArea;
  // The brightness of the system's navigation icons, which the shade under them has to fit. Without
  // one, the button's own colour decides.
  final Brightness? systemBarIcons;
  final IconData? icon;
  final Color? iconColor;
  final double? borderRadius;
  // Replaces borderRadius when the corners differ, such as a bottom bar rounded at the top only.
  final BorderRadius? customBorderRadius;
  final bool changeScale;
  final bool expandedLayout;
  final bool flexibleLayout;
  final bool disabled;
  final VoidCallback? onDisabled;
  // Shows a spinner before the label, in place of the icon, while the work the button started runs.
  final bool loading;
  // Whether the label stays at its full size when the text scale is below 1. Without a value, it does so in
  // a button that is as wide as the space around it, and follows the text scale in one that is as wide as
  // its label.
  final bool? fullSizeLabel;

  @override
  _ButtonState createState() => _ButtonState();
}

class _ButtonState extends State<Button> with TickerProviderStateMixin {
  bool isTapped = false;
  Timer? timer;
  void _shrink() {
    setState(() {
      isTapped = true;
    });
    timer = Timer(Duration(milliseconds: 200), () {
      setState(() {
        isTapped = false;
      });
    });
  }

  @override
  void dispose() {
    if (timer != null) timer!.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    Color textColor = widget.textColor ?? buttonTextColor(context);
    Widget text = TextFont(
      text: widget.label,
      fontSize: widget.fontSize,
      textColor: textColor,
      maxLines: 5,
      textAlign: widget.icon != null ? TextAlign.start : TextAlign.center,
    );
    if (widget.fullSizeLabel ?? !_isAsWideAsLabel(context))
      text = FullSizeLabel(fontSize: widget.fontSize, child: text);
    Color color = buttonColor(context,
        color: widget.color, disabled: widget.disabled);
    double systemBarHeight = widget.expandToFillBottomExtraSafeArea
        ? MediaQuery.viewPaddingOf(context).bottom
        : 0;
    Widget content = Container(
      width: widget.width,
      // height: widget.height,
      padding: widget.padding,
      child: Center(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (widget.loading)
              Padding(
                padding: const EdgeInsetsDirectional.only(end: 10),
                child: SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.2,
                    color: textColor,
                  ),
                ),
              )
            else if (widget.icon != null)
              Padding(
                padding: const EdgeInsetsDirectional.only(end: 8),
                child: Icon(
                  widget.icon,
                  size: 21,
                  color: widget.iconColor == null
                      ? Theme.of(context).colorScheme.onSecondaryContainer
                      : widget.iconColor,
                ),
              ),
            widget.flexibleLayout
                ? Flexible(child: text)
                : widget.expandedLayout
                    ? Expanded(child: text)
                    : text,
          ],
        ),
      ),
    );
    return AnimatedScale(
      duration: Duration(milliseconds: 200),
      curve: Curves.easeOutCubic,
      scale: widget.changeScale ? (isTapped ? 0.95 : 1) : 1,
      alignment: widget.expandToFillBottomExtraSafeArea
          ? Alignment.bottomCenter
          : Alignment.center,
      child: Tappable(
        color: color,
        onHighlightChanged: (value) {
          if (appStateSettings["appAnimations"] == AppAnimations.all.index)
            setState(() {
              isTapped = value;
            });
        },
        onTap: () {
          if (appStateSettings["appAnimations"] == AppAnimations.all.index)
            _shrink();
          if (widget.disabled == false) widget.onTap();
          if (widget.disabled == true && widget.onDisabled != null)
            widget.onDisabled!();
        },
        onLongPress: widget.onLongPress,
        customBorderRadius: widget.customBorderRadius,
        borderRadius:
            getPlatform() == PlatformOS.isIOS && widget.borderRadius == null
                ? 10
                : widget.borderRadius ?? 20,
        child: systemBarHeight <= 0
            ? content
            : Stack(
                fit: StackFit.passthrough,
                children: [
                  Padding(
                    padding:
                        EdgeInsetsDirectional.only(bottom: systemBarHeight),
                    child: content,
                  ),
                  // Translucent, so the press ripple shows through it.
                  PositionedDirectional(
                    start: 0,
                    end: 0,
                    bottom: 0,
                    height: systemBarHeight,
                    child: ColoredBox(
                      key: const ValueKey("button-system-bar-shade"),
                      color: Colors.black.withValues(
                        alpha: systemBarShadeOpacity(
                          color,
                          icons: widget.systemBarIcons ??
                              systemBarIconBrightness([color],
                                  theme: Theme.of(context).brightness),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}

// Returns whether a widget at `context` takes its width from its content: directly in a Row, or in an
// IntrinsicWidth. The nearest ancestor that sets widths decides.
bool _isAsWideAsLabel(BuildContext context) {
  bool result = false;
  context.visitAncestorElements((element) {
    Widget widget = element.widget;
    if (widget is IntrinsicWidth ||
        (widget is Flex && widget.direction == Axis.horizontal)) {
      result = true;
      return false;
    }
    return widget is! Flexible && widget is! Flex && widget is! Scrollable;
  });
  return result;
}

// Keeps text of `fontSize` in a button at its full size when the text scale makes it smaller. Small text
// makes room for more on the screen. A button that is as wide as the screen gains no room from it, only a
// small label between large paddings. Larger text scales apply as usual.
class FullSizeLabel extends StatelessWidget {
  const FullSizeLabel({
    required this.fontSize,
    required this.child,
    super.key,
  });

  final double fontSize;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    TextScaler scaler = MediaQuery.textScalerOf(context);
    if (scaler.scale(fontSize) >= fontSize) return child;
    return MediaQuery(
      data: MediaQuery.of(context)
          .copyWith(textScaler: scaler.clamp(minScaleFactor: 1)),
      child: child,
    );
  }
}

class TappableOpacityButtonBreak extends StatelessWidget {
  const TappableOpacityButtonBreak({this.color, super.key});
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return HorizontalBreak(
      padding: EdgeInsetsDirectional.zero,
      color: color ??
          (appStateSettings["materialYou"]
              ? Theme.of(context).colorScheme.secondary.withOpacity(0.5)
              : getColor(context, "lightDarkAccentHeavy")),
    );
  }
}

class TappableOpacityButton extends StatelessWidget {
  const TappableOpacityButton({
    required this.label,
    this.width,
    this.fontSize = 15,
    required this.onTap,
    this.color,
    this.textColor,
    required this.expandedLayout,
    super.key,
  });

  final String label;
  final double? width;
  final double fontSize;
  final VoidCallback onTap;
  final Color? color;
  final Color? textColor;
  final bool expandedLayout;

  @override
  Widget build(BuildContext context) {
    Widget child = Tappable(
      color: color,
      onTap: onTap,
      child: Padding(
        padding:
            const EdgeInsetsDirectional.symmetric(horizontal: 10, vertical: 17),
        child: TextFont(
          text: label,
          fontSize: fontSize,
          textColor: textColor ??
              (appStateSettings["materialYou"]
                  ? dynamicPastel(
                      context, Theme.of(context).colorScheme.onPrimary,
                      amount: 0.3)
                  : Theme.of(context).colorScheme.onSecondaryContainer),
          maxLines: 5,
          textAlign: TextAlign.center,
        ),
      ),
    );
    if (expandedLayout)
      return Row(
        children: [
          Expanded(
            child: child,
          ),
        ],
      );
    return child;
  }
}

class ButtonIcon extends StatelessWidget {
  const ButtonIcon({
    Key? key,
    required this.onTap,
    required this.icon,
    this.size = 44,
    this.color,
    this.iconColor,
    this.padding,
    this.iconPadding = 20,
  }) : super(key: key);
  final VoidCallback onTap;
  final IconData icon;
  final double size;
  final Color? color;
  final Color? iconColor;
  final EdgeInsetsDirectional? padding;
  final double iconPadding;
  @override
  Widget build(BuildContext context) {
    return Tappable(
      child: Container(
        height: size,
        width: size,
        margin: padding,
        child: Icon(
          icon,
          color: iconColor == null
              ? Theme.of(context).colorScheme.onSecondaryContainer
              : iconColor,
          size: size - iconPadding,
        ),
      ),
      color: color == null
          ? Theme.of(context).colorScheme.secondaryContainer
          : color,
      borderRadius: getPlatform() == PlatformOS.isIOS ? 10 : 15,
      onTap: onTap,
    );
  }
}

// If using, subtract 8 from the padding of the parent IconButton
class SelectedIconForIconButton extends StatelessWidget {
  const SelectedIconForIconButton(
      {required this.isSelected, required this.iconData, super.key});
  final bool isSelected;
  final IconData iconData;

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: Duration(milliseconds: 500),
      decoration: BoxDecoration(
        color: isSelected
            ? Theme.of(context).colorScheme.tertiary.withOpacity(0.1)
            : Colors.transparent,
        borderRadius: BorderRadiusDirectional.circular(100),
      ),
      padding: EdgeInsetsDirectional.all(8),
      child: Icon(
        iconData,
        color: isSelected ? Theme.of(context).colorScheme.tertiary : null,
      ),
    );
  }
}
