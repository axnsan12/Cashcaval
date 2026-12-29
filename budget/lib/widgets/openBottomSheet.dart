import 'package:budget/functions.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/amountUnlock.dart';
import 'package:budget/widgets/navigationButtonsShade.dart';
import 'package:budget/widgets/navigationSidebar.dart';
import 'package:budget/widgets/systemBarStyle.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:flutter/material.dart';
import 'package:budget/colors.dart';
import 'package:flutter/services.dart';
import 'package:sliding_sheet/sliding_sheet.dart';
import 'package:budget/widgets/scrollbarWrap.dart';

bool getIsFullScreen(context) {
  return getWidthNavigationSidebar(context) > 0;
  double maxWidth = 700;
  return MediaQuery.sizeOf(context).width > maxWidth;
}

double getWidthBottomSheet(context) {
  double maxWidth = 650;
  return MediaQuery.sizeOf(context).width - getWidthNavigationSidebar(context) >
          maxWidth
      ? maxWidth
      : MediaQuery.sizeOf(context).width - getWidthNavigationSidebar(context);
}

double getHorizontalPaddingConstrained(BuildContext context,
    {bool enabled = true, double? customWidthToCalculateOn}) {
  if (enabled == false) return 0;
  double fullWidth =
      customWidthToCalculateOn ?? MediaQuery.sizeOf(context).width;
  if (fullWidth >= 550 &&
      fullWidth <= 1000 &&
      getIsFullScreen(context) == false) {
    double returnedPadding = 0;
    returnedPadding = fullWidth / 3 - 140;
    return returnedPadding < 0 ? 0 : returnedPadding;
  } else if (fullWidth <= 1000 &&
      getIsFullScreen(context) &&
      appStateSettings["expandedNavigationSidebar"] == true) {
    double returnedPadding = 0;
    returnedPadding = fullWidth / 5 - 125;
    return returnedPadding < 0 ? 0 : returnedPadding;
  }
  // When the navigation bar is closed
  else if (fullWidth <= 1000 &&
      getIsFullScreen(context) &&
      appStateSettings["expandedNavigationSidebar"] == false) {
    double returnedPadding = 0;
    returnedPadding = fullWidth / 3.5 - 125;
    return returnedPadding < 0 ? 0 : returnedPadding;
  } else if (getIsFullScreen(context) &&
      appStateSettings["expandedNavigationSidebar"] == false) {
    double returnedPadding = 0;
    returnedPadding = (fullWidth - 500) / 3;
    return returnedPadding < 0 ? 0 : returnedPadding;
  }

  return (fullWidth - getWidthBottomSheet(context)) / 3;
}

Color getPopupBackgroundColor(BuildContext context) {
  return appStateSettings["materialYou"]
      ? dynamicPastel(context, Theme.of(context).colorScheme.secondaryContainer,
          amountDark: 0.3, amountLight: 0.6)
      : getColor(context, "lightDarkAccent");
}

SheetController? bottomSheetControllerGlobalCustomAssigned;

late SheetController bottomSheetControllerGlobal;
// Set snap to false if there is a keyboard
Future openBottomSheet(
  context,
  child, {
  bool maxHeight = true,
  bool snap = true,
  bool resizeForKeyboard = true,
  bool showScrollbar = false,
  // Opens the sheet at the full height of its content, up to nearly the whole screen. On a tall phone it
  // otherwise opens at 60 % of the screen at most. A sheet that ends in buttons needs it, so that they
  // are not below the edge of the screen.
  bool fullSnap = false,
  bool popupWithKeyboard =
      false, // If the popup is shown and an on screen keyboard focus is immediately required
  bool isDismissable = true,
  bool useCustomController = false,
  bool reAssignBottomSheetControllerGlobal = true,
  Widget Function(BuildContext context, ScrollController scrollController,
          SheetState sheetState)?
      customBuilder,
  bool useParentContextForTheme = true,
  // Builds a footer that stays at the bottom of the sheet while its content scrolls above it, such as the
  // sheet's buttons under a long list. The footer clears the system navigation bar itself, and the content
  // doesn't have to.
  Widget Function(BuildContext context)? footer,
  // Tells whether Back, a swipe or a tap outside may close the sheet now. While it returns false, they
  // call onDismissPrevented instead. Call updateBottomSheet when its answer changes.
  bool Function()? canDismiss,
  void Function({required bool backButton})? onDismissPrevented,
}) async {
  //minimize keyboard when open
  minimizeKeyboard(context);
  if (reAssignBottomSheetControllerGlobal)
    bottomSheetControllerGlobal = new SheetController();
  if (useCustomController == true)
    bottomSheetControllerGlobalCustomAssigned = new SheetController();

  // Fix over-scroll stretch when keyboard pops up quickly
  if (popupWithKeyboard) {
    Future.delayed(Duration(milliseconds: 100), () {
      (useCustomController
              ? bottomSheetControllerGlobalCustomAssigned
              : bottomSheetControllerGlobal)
          ?.scrollTo(0, duration: Duration(milliseconds: 100));
    });
  }

  // Cashcaval: the sheet shows hidden amounts together with the page below it.
  AmountUnlock unlock = AmountUnlock.of(context) ?? AmountUnlock();
  Widget unlockable(Widget child) =>
      AmountUnlockScope(shared: unlock, child: child);

  BuildContext? themeContext =
      useParentContextForTheme && isContextValidForTheme(context)
          ? context
          : null;

  return await showSlidingBottomSheet(
    context,
    useRootNavigator: false,
    resizeToAvoidBottomInset: resizeForKeyboard,
    // getOSInsideWeb() == "iOS" ? false : resizeForKeyboard,
    // The navigation icons otherwise keep the colour that fits a shaded button under the sheet.
    parentBuilder: (context, sheet) => PageSystemBarStyle(child: sheet),
    builder: (context) {
      if (checkIfDefaultThemeData(themeContext)) themeContext = null;

      double deviceAspectRatio =
          MediaQuery.sizeOf(context).height / MediaQuery.sizeOf(context).width;
      Color bottomPaddingColor =
          getPopupBackgroundColor(themeContext ?? context);

      return SlidingSheetDialog(
        isDismissable: isDismissable && (canDismiss?.call() ?? true),
        onDismissPrevented: (backButton, backDrop) =>
            onDismissPrevented?.call(backButton: backButton),
        maxWidth: getWidthBottomSheet(context),
        scrollSpec: ScrollSpec(
          overscroll: false,
          overscrollColor: Colors.transparent,
          showScrollbar: showScrollbar,
          scrollbar: ((child) => ScrollbarWrap(child: child)),
        ),
        controller: useCustomController
            ? bottomSheetControllerGlobalCustomAssigned
            : bottomSheetControllerGlobal,
        elevation: 0,
        isBackdropInteractable: true,
        dismissOnBackdropTap: true,
        cornerRadiusOnFullscreen: 0,
        avoidStatusBar: true,
        // Without a footer, the content reaches under the shade of the navigation buttons.
        extendBody: footer == null,
        // Add a header builder so that we get proper extension when full screen sliding sheets
        // extend properly past that notification bar
        headerBuilder: (context, state) {
          return SizedBox(height: 0);
        },
        // headerBuilder: (context, _) {
        //   if (handle) {
        //     return Padding(
        //       padding: const EdgeInsetsDirectional.only(bottom: 5.0),
        //       child: Container(
        //         width: 40,
        //         height: 5,
        //         decoration: BoxDecoration(
        //           shape: BoxShape.circle,
        //           color: Colors.red,
        //         ),
        //       ),
        //     );
        //   } else {
        //     return SizedBox();
        //   }
        // },
        snapSpec: SnapSpec(
          snap: snap,
          // Max snapping when on-screen keyboard because the keyboard takes up screen space!
          snappings: popupWithKeyboard == false &&
                  fullSnap == false &&
                  getIsFullScreen(context) == false &&
                  deviceAspectRatio > 2
              ? [0.6, 1]
              : [SnapSpec.fitting, 1],
          positioning: SnapPositioning.relativeToAvailableSpace,
        ),
        footerBuilder: footer == null
            // Takes no height of its own, so it lies over the end of the content.
            ? (context, state) => SizedBox(
                  height: 0,
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: NavigationButtonsShade(
                          color: bottomPaddingColor,
                        ),
                      ),
                    ],
                  ),
                )
            : (context, state) => Material(
                  color: bottomPaddingColor,
                  child: Theme(
                    data: Theme.of(themeContext ?? context),
                    child: unlockable(footer(context)),
                  ),
                ),
        customBuilder: customBuilder != null
            ? (context, controller, state) {
                if (checkIfDefaultThemeData(themeContext)) themeContext = null;

                return Material(
                  child: Theme(
                    data: Theme.of(themeContext ?? context),
                    child: Container(
                      color: bottomPaddingColor,
                      child: unlockable(customBuilder(context, controller, state)),
                    ),
                  ),
                );
              }
            : null,
        listener: (SheetState state) {
          if (state.maxExtent == 1 &&
              state.isExpanded &&
              state.isAtTop &&
              state.currentScrollOffset == 0 &&
              state.progress == 1 &&
              ScrollConfiguration.of(context)
                      .getScrollPhysics(context)
                      .toString() !=
                  "BouncingScrollPhysics" &&
              getPlatform() != PlatformOS.isIOS) {
            HapticFeedback.heavyImpact();
          }
        },
        color: bottomPaddingColor,
        cornerRadius: getPlatform() == PlatformOS.isIOS ? 10 : 20,
        duration: Duration(milliseconds: 300),
        builder: customBuilder != null
            ? null
            : (context, state) {
                if (checkIfDefaultThemeData(themeContext)) themeContext = null;

                return Material(
                  child: Theme(
                    data: Theme.of(themeContext ?? context),
                    child: SingleChildScrollView(
                      child: unlockable(footer == null
                          ? child
                          // The Builder reads the MediaQuery in place of the sheet, so the frames of
                          // the keyboard's animation don't rebuild the sheet.
                          : Builder(
                              builder: (context) => MediaQuery.removePadding(
                                context: context,
                                removeBottom: true,
                                child: child,
                              ),
                            )),
                    ),
                  ),
                );
              },
      );
    },
  );
}

// Lets the sheet around `context` take up the new height of its content and whether it can close. A sheet
// keeps its old height otherwise, which leaves the end of longer content below the screen. The sheet scrolls to
// its top, where a change such as an error shows. `keepScroll` leaves it where the user has scrolled it.
void updateBottomSheet(BuildContext context, {bool keepScroll = false}) {
  SheetController? sheet = SheetController.of(context);
  if (sheet == null) return;
  sheet.rebuild();
  // The sheet measures the content after the first frame that shows it.
  WidgetsBinding.instance.addPostFrameCallback((_) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!context.mounted) return;
      if (keepScroll) {
        sheet.reMeasure(duration: const Duration(milliseconds: 300));
      } else {
        sheet.expand();
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  });
}

bool isContextValidForTheme(context) {
  try {
    Theme.of(context);
    return true;
  } catch (e) {
    return false;
  }
}

bool checkIfDefaultThemeData(BuildContext? context) {
  try {
    return context != null &&
        Theme.of(context).primaryColor == ThemeData().primaryColor &&
        Theme.of(context).secondaryHeaderColor ==
            ThemeData().secondaryHeaderColor &&
        Theme.of(context).colorScheme.background ==
            ThemeData().colorScheme.background &&
        Theme.of(context).cardColor == ThemeData().cardColor;
  } catch (e) {
    return true;
  }
}

// openBottomSheetWithKeyboard(context, child,
//     {bool maxHeight: true, bool handle: true}) {
//   //minimize keyboard when open
//   FocusScope.of(context).unfocus();
//   showModalBottomSheet(
//     shape: RoundedRectangleBorder(
//       borderRadius: BorderRadiusDirectional.circular(16),
//     ),
//     isScrollControlled: true,
//     isDismissible: false,
//     context: context,
//     backgroundColor: Colors.transparent,
//     builder: (contextBuilder) {
//       return Padding(
//         padding: EdgeInsetsDirectional.only(top: MediaQuery.paddingOf(context).top),
//         child: GestureDetector(
//           onTap: () {
//             popRoute(context);
//           },
//           child: Align(
//             alignment: AlignmentDirectional.bottomCenter,
//             child: Container(
//               padding: EdgeInsetsDirectional.only(
//                 bottom: MediaQuery.of(contextBuilder).viewInsets.bottom,
//               ),
//               decoration: BoxDecoration(
//                 color: getColor(context, "lightDarkAccent"),
//                 borderRadius: BorderRadiusDirectional.only(
//                   topend: Radius.circular(20),
//                   topstart: Radius.circular(20),
//                 ),
//               ),
//               child: child,
//             ),
//           ),
//         ),
//       );
//     },
//   );
// }
