import 'dart:math';

import 'package:budget/functions.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:flutter/material.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/colors.dart';

class PopupFramework extends StatelessWidget {
  PopupFramework({
    Key? key,
    required this.child,
    this.title,
    this.subtitle,
    this.customSubtitleWidget,
    this.hasPadding = true,
    this.underTitleSpace = true,
    this.aboveTitleSpace = true,
    this.bottomSafeAreaExtraPadding = true,
    this.showCloseButton = false,
    this.hideCloseButton = false,
    this.icon,
    this.outsideExtraWidget,
    this.titleAction,
    this.heading,
  }) : super(key: key);
  final Widget child;
  final String? title;
  final String? subtitle;
  final Widget? customSubtitleWidget;
  // False for a sheet with `SettingsContainer` rows. They have the padding of the title themselves, and
  // their highlight reaches the edges of the sheet. What stands between them goes in a `PopupPadding`.
  final bool hasPadding;
  final bool underTitleSpace;
  final bool aboveTitleSpace;
  final bool bottomSafeAreaExtraPadding;
  final bool showCloseButton;
  // Leaves out the close button that a sheet has on a wide screen, for a sheet that must not be closed yet.
  final bool hideCloseButton;
  // Stands beside the title, at the end of its line, or on iOS at the start.
  final Widget? icon;
  final Widget? outsideExtraWidget;
  // A button at the end of the title's line, such as a `PopupTitleButton`. The close button joins it
  // there.
  final Widget? titleAction;
  // Takes the place of the title, the subtitle and the icon, across the full width of the sheet.
  final Widget? heading;

  static const double _closeIconSize = 25;
  static const double _closeIconPadding = 20;
  static const double sidePadding = 18;

  bool hasCloseButton(BuildContext context) =>
      !hideCloseButton && (getIsFullScreen(context) || showCloseButton);

  // The buttons at the end of the title's line.
  Widget titleButtons(BuildContext context) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          titleAction!,
          if (hasCloseButton(context))
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 5),
              child: PopupTitleButton(
                iconData: appStateSettings["outlinedIcons"]
                    ? Icons.close_outlined
                    : Icons.close_rounded,
                tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                onPressed: () => popRoute(context),
              ),
            ),
        ],
      );

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Container(
          color: getPopupBackgroundColor(context),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (heading == null && title != null) SizedBox(height: 14),
              if (heading != null)
                heading!
              else
                getPlatform() == PlatformOS.isIOS
                  ? Stack(
                      alignment: AlignmentDirectional.topStart,
                      children: [
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          mainAxisAlignment: MainAxisAlignment.center,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (title != null)
                              Padding(
                                padding: EdgeInsetsDirectional.symmetric(
                                    horizontal: 18),
                                child: TextFont(
                                  text: (title ?? "").capitalizeFirstofEach,
                                  fontSize: 23,
                                  fontWeight: FontWeight.bold,
                                  maxLines: 5,
                                  textAlign: TextAlign.center,
                                ),
                              ),
                            if (subtitle != null ||
                                customSubtitleWidget != null)
                              Padding(
                                padding: EdgeInsetsDirectional.symmetric(
                                    horizontal: 18),
                                child: customSubtitleWidget ??
                                    TextFont(
                                      text: subtitle ?? "",
                                      fontSize: 14,
                                      maxLines: 5,
                                      textAlign: TextAlign.center,
                                    ),
                              ),
                            if (title != null || subtitle != null)
                              Container(
                                height: 1.5,
                                color: appStateSettings["materialYou"] == true
                                    ? Theme.of(context)
                                        .colorScheme
                                        .secondaryContainer
                                    : getColor(context, "canvasContainer"),
                                margin: EdgeInsetsDirectional.only(
                                    top: 10, bottom: 5),
                              )
                            else
                              SizedBox(height: 5),
                          ],
                        ),
                        Padding(
                          padding: const EdgeInsetsDirectional.only(
                            start: 10,
                          ),
                          child: icon ?? SizedBox.shrink(),
                        ),
                        if (titleAction != null)
                          PositionedDirectional(
                            top: 0,
                            end: 10,
                            child: titleButtons(context),
                          ),
                      ],
                    )
                  : Padding(
                      padding: EdgeInsetsDirectional.only(
                          start: sidePadding,
                          // The icon of the button lines up with the content below it.
                          end: titleAction == null ? sidePadding : 10,
                          top: 5),
                      child: Row(
                        crossAxisAlignment: titleAction == null
                            ? CrossAxisAlignment.start
                            : CrossAxisAlignment.center,
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisAlignment: MainAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (title != null)
                                  TextFont(
                                    text: (title ?? "").capitalizeFirstofEach,
                                    fontSize: title!.length > 16 ? 23 : 29,
                                    fontWeight: FontWeight.bold,
                                    maxLines: 5,
                                  ),
                                if (subtitle != null ||
                                    customSubtitleWidget != null)
                                  Padding(
                                    padding: EdgeInsetsDirectional.only(
                                        start: 2, bottom: 4),
                                    child: customSubtitleWidget ??
                                        TextFont(
                                          text: subtitle ?? "",
                                          fontSize: 15,
                                          maxLines: 5,
                                        ),
                                  ),
                              ],
                            ),
                          ),
                          if (icon != null)
                            Padding(
                              // The close button lies over the corner of the sheet.
                              padding: EdgeInsetsDirectional.only(
                                end: hasCloseButton(context) && titleAction == null
                                    ? _closeIconSize + 2 * _closeIconPadding - sidePadding
                                    : 0,
                              ),
                              child: icon!,
                            ),
                          if (titleAction != null) titleButtons(context),
                        ],
                      ),
                    ),
              if (title != null || underTitleSpace == true)
                SizedBox(height: 13),
              Padding(
                padding: hasPadding
                    ? EdgeInsetsDirectional.symmetric(horizontal: sidePadding)
                    : EdgeInsetsDirectional.zero,
                child: child,
              ),
              if (bottomSafeAreaExtraPadding == true)
                // Bottom safe area extra padding
                // Clears the system navigation bar, whose three buttons take the whole inset, and
                // leaves at least 10 below the content where there is no bar.
                Builder(
                  builder: (context) => SizedBox(
                    height: max(MediaQuery.paddingOf(context).bottom, 10),
                  ),
                ),
              SizedBox(height: 8),
            ],
          ),
        ),
        Align(
          alignment: AlignmentDirectional.topEnd,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (outsideExtraWidget != null)
                Transform.translate(
                  offset: Offset(hasCloseButton(context) ? 20 : 0, 0),
                  child: outsideExtraWidget!,
                ),
              if (hasCloseButton(context) && titleAction == null)
                IconButton(
                  iconSize: _closeIconSize,
                  padding: EdgeInsetsDirectional.all(
                      getPlatform() == PlatformOS.isIOS ? 15 : _closeIconPadding),
                  icon: Icon(
                    appStateSettings["outlinedIcons"]
                        ? Icons.close_outlined
                        : Icons.close_rounded,
                  ),
                  onPressed: () {
                    popRoute(context);
                  },
                ),
            ],
          ),
        ),
      ],
    );
  }
}

// Lines its child up with the title, in a sheet with `hasPadding: false`.
class PopupPadding extends StatelessWidget {
  const PopupPadding({required this.child, super.key});
  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsetsDirectional.symmetric(
            horizontal: PopupFramework.sidePadding),
        child: child,
      );
}

// A button for `PopupFramework.titleAction`. Its icon is as tall as the letters of the title.
class PopupTitleButton extends StatelessWidget {
  const PopupTitleButton({
    required this.iconData,
    required this.tooltip,
    required this.onPressed,
    super.key,
  });
  final IconData iconData;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
        iconSize: 30,
        padding: const EdgeInsetsDirectional.all(5),
        constraints: const BoxConstraints(),
        style: const ButtonStyle(
            tapTargetSize: MaterialTapTargetSize.shrinkWrap),
        icon: Icon(iconData),
        tooltip: tooltip,
        onPressed: onPressed,
      );
}

class OutsideExtraWidgetIconButton extends StatelessWidget {
  const OutsideExtraWidgetIconButton({
    required this.iconData,
    this.customIconWidget,
    required this.onPressed,
    super.key,
  });
  final IconData? iconData;
  final Widget? customIconWidget;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      iconSize: 25,
      padding: EdgeInsetsDirectional.all(
          getPlatform() == PlatformOS.isIOS ? 15 : 20),
      icon: customIconWidget ?? Icon(iconData),
      onPressed: onPressed,
    );
  }
}
