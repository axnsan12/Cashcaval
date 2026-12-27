import 'dart:math';
import 'dart:ui' as ui;
import 'package:budget/functions.dart';
import 'package:budget/pages/editBudgetPage.dart';
import 'package:budget/pages/editHomePage.dart';
import 'package:budget/pages/editObjectivesPage.dart';
import 'package:budget/pages/subscriptionsPage.dart';
import 'package:budget/pages/transactionsListPage.dart';
import 'package:budget/pages/upcomingOverdueTransactionsPage.dart';
import 'package:budget/struct/navBarIconsData.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/styleSettings.dart';
import 'package:budget/widgets/fadeIn.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/navigationButtonsShade.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/outlinedButtonStacked.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/framework/navigation_bar/navigation_bar.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart'
    hide NavigationDestination, NavigationBar;
import 'package:budget/colors.dart';
import 'package:flutter/services.dart';

/// Returns the tab label of [iconData]: its short label when it has one.
String navBarTabLabel(NavBarIconData iconData) {
  return (iconData.labelShort ?? iconData.label).tr();
}

/// Height of the Android navigation bar, without the system's bottom inset.
const double navigationBarHeight = 80;

/// Corner radius of the floating navigation bar and of its preview.
const double floatingNavigationBarRadius = 20;

/// Returns whether the navigation bar floats. `androidFloatingTabBar` turns
/// it on; the iOS bar and side navigation never float.
bool floatingNavigationBarEnabled(
  Map<String, dynamic> settings, {
  required bool iOS,
  required bool sideNavigation,
}) {
  return settings["androidFloatingTabBar"] == true && !iOS && !sideNavigation;
}

/// Returns whether the navigation bar floats on this screen.
bool isFloatingNavigationBar(BuildContext context) {
  return floatingNavigationBarEnabled(
    appStateSettings,
    iOS: getPlatform() == PlatformOS.isIOS,
    sideNavigation: getIsFullScreen(context),
  );
}

/// Returns the space around the floating navigation bar. The bottom margin
/// keeps the bar 6 pixels above the system's gesture or button area, and at
/// least as far from the screen edge as the sides.
EdgeInsetsDirectional floatingNavigationBarMargin(double systemBottomInset) {
  return EdgeInsetsDirectional.only(
    start: 15,
    end: 15,
    bottom: max(15, systemBottomInset + 6),
  );
}

/// Returns the height at the bottom of the screen that the floating
/// navigation bar covers: the bar and its bottom margin. Returns 0 when the
/// bar does not float. Pages add it below their last item, so the item can
/// scroll above the bar.
double floatingNavigationBarInset({
  required bool floating,
  required double systemBottomInset,
}) {
  if (!floating) return 0;
  return navigationBarHeight +
      floatingNavigationBarMargin(systemBottomInset).bottom;
}

/// Gives the pages under the navigation bar the height that the floating bar
/// covers. The Scaffold extends its body behind a floating bar, so
/// PageFramework lists and list views already get this height as MediaQuery
/// bottom padding, and other scroll views end in a PageBottomPadding. Action
/// buttons read it with [floatingNavigationBarInsetOf].
class FloatingNavigationBarInset extends InheritedWidget {
  const FloatingNavigationBarInset({
    required this.height,
    required super.child,
    super.key,
  });

  final double height;

  @override
  bool updateShouldNotify(FloatingNavigationBarInset oldWidget) {
    return oldWidget.height != height;
  }
}

/// Returns the height that the floating navigation bar covers below this
/// page. Returns 0 when no floating bar covers the page, for example on a
/// pushed route.
double floatingNavigationBarInsetOf(BuildContext context) {
  return context
          .dependOnInheritedWidgetOfExactType<FloatingNavigationBarInset>()
          ?.height ??
      0;
}

/// Hosts the navigation framework's [body] above [bottomNavigationBar]. The
/// body scrolls under a floating bar: the Scaffold adds the bar's height to
/// the body's MediaQuery bottom padding, and [FloatingNavigationBarInset]
/// passes the same height down. The keyboard opens over the bar and never
/// pushes it up.
class NavigationBarScaffold extends StatelessWidget {
  const NavigationBarScaffold({
    required this.body,
    required this.bottomNavigationBar,
    super.key,
  });
  final Widget body;
  final Widget bottomNavigationBar;

  @override
  Widget build(BuildContext context) {
    bool floating = isFloatingNavigationBar(context);
    double systemBottomInset = MediaQuery.viewPaddingOf(context).bottom;
    return Scaffold(
      resizeToAvoidBottomInset: false,
      extendBody: floating,
      body: Stack(
        fit: StackFit.passthrough,
        children: [
          FloatingNavigationBarInset(
            height: floatingNavigationBarInset(
              floating: floating,
              systemBottomInset: systemBottomInset,
            ),
            child: body,
          ),
          // The page reaches the bottom edge under a floating bar, and next to the side navigation.
          if (floating || getIsFullScreen(context))
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: NavigationButtonsShade(
                color: Theme.of(context).scaffoldBackgroundColor,
                height: systemBottomInset,
              ),
            ),
        ],
      ),
      bottomNavigationBar: bottomNavigationBar,
    );
  }
}

/// Returns the hairline border of the floating navigation bar.
Border floatingNavigationBarBorder(BuildContext context) {
  return Border.all(
    color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.08),
  );
}

/// Draws [child] as the floating navigation bar: a rounded card with a
/// hairline border and a soft shadow, inset from the screen edges. The bar
/// inside keeps its own height, because the margin already clears the
/// system's bottom inset.
class FloatingNavigationBarCard extends StatelessWidget {
  const FloatingNavigationBarCard({required this.child, super.key});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    BorderRadius borderRadius = BorderRadius.circular(
      floatingNavigationBarRadius,
    );
    return Padding(
      padding: floatingNavigationBarMargin(
        MediaQuery.viewPaddingOf(context).bottom,
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: borderRadius,
          boxShadow: boxShadowCheck(boxShadowGeneral(context)),
        ),
        position: DecorationPosition.background,
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: borderRadius,
            border: floatingNavigationBarBorder(context),
          ),
          position: DecorationPosition.foreground,
          child: ClipRRect(
            borderRadius: borderRadius,
            child: MediaQuery.removePadding(
              context: context,
              removeBottom: true,
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}

class BottomNavBar extends StatefulWidget {
  const BottomNavBar(
      {required this.onChanged,
      required this.currentNavigationStackedIndex,
      Key? key})
      : super(key: key);
  final Function(int) onChanged;

  // current
  final int currentNavigationStackedIndex;

  @override
  State<BottomNavBar> createState() => BottomNavBarState();
}

class BottomNavBarState extends State<BottomNavBar> {
  void onItemTapped(int indexOfNavigationBar, {bool allowReApply = false}) {
    int navigationStackedIndex =
        getNavigationStackedIndexFromBarIndex(indexOfNavigationBar);

    if (navigationStackedIndex == widget.currentNavigationStackedIndex &&
        allowReApply == false) {
      if (navigationStackedIndex == 0)
        homePageStateKey.currentState?.scrollToTop();
      if (navigationStackedIndex == 1)
        transactionsListPageStateKey.currentState?.scrollToTop();
      if (navigationStackedIndex == 2)
        budgetsListPageStateKey.currentState?.scrollToTop();
      if (navigationStackedIndex == 3)
        settingsPageStateKey.currentState?.scrollToTop();
      if (navigationStackedIndex == 5)
        subscriptionsPageStateKey.currentState?.scrollToTop();
      if (navigationStackedIndex == 7)
        walletDetailsAllSpendingPageStateKey.currentState?.scrollToTop();
      if (navigationStackedIndex == 14)
        objectivesListPageStateKey.currentState?.scrollToTop();
      if (navigationStackedIndex == 16)
        upcomingOverdueTransactionsStateKey.currentState?.scrollToTop();
      if (navigationStackedIndex == 17)
        creditDebtTransactionsKey.currentState?.scrollToTop();
    } else {
      // We need to change to the navigation index
      widget.onChanged(navigationStackedIndex);
    }
    FocusScope.of(context).unfocus(); //remove keyboard focus on any input boxes
  }

  int getNavigationStackedIndexFromBarIndex(int barIndex) {
    if (barIndex == 0) {
      return navBarIconsData[appStateSettings["customNavBarShortcut0"]]
              ?.navigationIndexedStackIndex ??
          0;
    } else if (barIndex == 1) {
      return navBarIconsData[appStateSettings["customNavBarShortcut1"]]
              ?.navigationIndexedStackIndex ??
          1;
    } else if (barIndex == 2) {
      return navBarIconsData[appStateSettings["customNavBarShortcut2"]]
              ?.navigationIndexedStackIndex ??
          2;
    } else {
      return 3;
    }
  }

  int getNavigationBarIndexFromStackedIndex(int stackedIndex) {
    if (stackedIndex ==
        (navBarIconsData[appStateSettings["customNavBarShortcut0"]]
                ?.navigationIndexedStackIndex ??
            0))
      return 0;
    else if (stackedIndex ==
        (navBarIconsData[appStateSettings["customNavBarShortcut1"]]
                ?.navigationIndexedStackIndex ??
            1))
      return 1;
    else if (stackedIndex ==
        (navBarIconsData[appStateSettings["customNavBarShortcut2"]]
                ?.navigationIndexedStackIndex ??
            2))
      return 2;
    else
      return 3;
  }

  // Left-handed access mirrors the bar, which puts More at the start edge.
  @override
  Widget build(BuildContext context) {
    Widget bar = buildBar(context);
    if (!flippedNavigationBar(appStateSettings)) return bar;
    return Directionality(
      textDirection: Directionality.of(context) == ui.TextDirection.ltr
          ? ui.TextDirection.rtl
          : ui.TextDirection.ltr,
      child: bar,
    );
  }

  Widget buildBar(BuildContext context) {
    // The index of the actual navigation bar, this is not the navigation stack index
    int navigationBarIndex = getNavigationBarIndexFromStackedIndex(
        widget.currentNavigationStackedIndex);

    if (getIsFullScreen(context)) return SizedBox.shrink();
    if (getPlatform() == PlatformOS.isIOS) {
      return IntrinsicHeight(
        child: Container(
          decoration: BoxDecoration(
            color: getBottomNavbarBackgroundColor(
              colorScheme: Theme.of(context).colorScheme,
              brightness: Theme.of(context).brightness,
              lightDarkAccent: getColor(context, "lightDarkAccent"),
            ),
            boxShadow: boxShadowSharp(context),
          ),
          padding: EdgeInsetsDirectional.only(
              top: 2,
              bottom: max(2, MediaQuery.paddingOf(context).bottom - 5.5)),
          child: Row(
            children: [
              NavBarSpaceButton(
                onPress: () => onItemTapped(0),
                flex: 9,
                child: Container(),
              ),
              NavBarSpaceButton(
                onPress: () => onItemTapped(0),
                flex: 20,
                child: CustomizableNavigationBarIcon(
                  shortcutAppSettingKey: "customNavBarShortcut0",
                  afterSet: () {
                    onItemTapped(0, allowReApply: true);
                  },
                  navigationBarIconBuilder: (NavBarIconData iconData) {
                    return NavBarIcon(
                      icon: iconData.iconData,
                      customIconScale: iconData.iconScale,
                      onItemTapped: onItemTapped,
                      navigationBarIndex: 0,
                      currentNavigationBarIndex: navigationBarIndex,
                    );
                  },
                ),
              ),
              NavBarSpaceButton(
                onPress: () => onItemTapped(1),
                flex: 20,
                child: CustomizableNavigationBarIcon(
                  shortcutAppSettingKey: "customNavBarShortcut1",
                  afterSet: () {
                    onItemTapped(1, allowReApply: true);
                  },
                  navigationBarIconBuilder: (NavBarIconData iconData) {
                    return NavBarIcon(
                      icon: iconData.iconData,
                      customIconScale: iconData.iconScale,
                      onItemTapped: onItemTapped,
                      navigationBarIndex: 1,
                      currentNavigationBarIndex: navigationBarIndex,
                    );
                  },
                ),
              ),
              NavBarSpaceButton(
                onPress: () => onItemTapped(2),
                flex: 20,
                child: CustomizableNavigationBarIcon(
                  shortcutAppSettingKey: "customNavBarShortcut2",
                  afterSet: () {
                    onItemTapped(2, allowReApply: true);
                  },
                  navigationBarIconBuilder: (NavBarIconData iconData) {
                    return NavBarIcon(
                      icon: iconData.iconData,
                      customIconScale: iconData.iconScale,
                      onItemTapped: onItemTapped,
                      navigationBarIndex: 2,
                      currentNavigationBarIndex: navigationBarIndex,
                    );
                  },
                ),
              ),
              NavBarSpaceButton(
                onPress: () => onItemTapped(3),
                flex: 20,
                child: NavBarIcon(
                  onItemTapped: onItemTapped,
                  icon: navBarIconsData["more"]!.iconData,
                  navigationBarIndex: 3,
                  currentNavigationBarIndex: navigationBarIndex,
                ),
              ),
              NavBarSpaceButton(
                onPress: () => onItemTapped(3),
                flex: 9,
                child: Container(),
              ),
            ],
          ),
        ),
      );
    }
    // Android navbar
    Widget bar = NavigationBarTheme(
      data: NavigationBarThemeData(
        height: navigationBarHeight,
        backgroundColor: getBottomNavbarBackgroundColor(
          colorScheme: Theme.of(context).colorScheme,
          brightness: Theme.of(context).brightness,
          lightDarkAccent: getColor(context, "lightDarkAccent"),
        ),
        surfaceTintColor: Colors.transparent,
        indicatorColor: appStateSettings["materialYou"]
            ? dynamicPastel(context, Theme.of(context).colorScheme.primary,
                amount: 0.6)
            : null,
        labelTextStyle: MaterialStateProperty.resolveWith((states) {
          if (states.contains(MaterialState.selected)) {
            return TextStyle(
              fontFamily: textFontFamily(),
              fontFamilyFallback: ['Inter'],
              fontSize: 13,
              fontWeight: FontWeight.bold,
              overflow: TextOverflow.clip,
            );
          } else {
            return TextStyle(
              fontFamily: textFontFamily(),
              fontFamilyFallback: ['Inter'],
              fontSize: 13,
              overflow: TextOverflow.clip,
            );
          }
        }),
        labelBehavior: appStateSettings["tabBarLabels"] == false
            ? NavigationDestinationLabelBehavior.alwaysHide
            : NavigationDestinationLabelBehavior.alwaysShow,
      ),
      child: NavigationBar(
        animationDuration: Duration(milliseconds: 1000),
        destinations: [
          CustomizableNavigationBarIcon(
            shortcutAppSettingKey: "customNavBarShortcut0",
            afterSet: () {
              onItemTapped(0, allowReApply: true);
            },
            navigationBarIconBuilder: (NavBarIconData iconData) {
              return NavigationDestination(
                icon: Icon(iconData.iconData, size: iconData.iconSize),
                label: navBarTabLabel(iconData),
                tooltip: "",
              );
            },
          ),
          CustomizableNavigationBarIcon(
            shortcutAppSettingKey: "customNavBarShortcut1",
            afterSet: () {
              onItemTapped(1, allowReApply: true);
            },
            navigationBarIconBuilder: (NavBarIconData iconData) {
              return NavigationDestination(
                icon: Icon(iconData.iconData, size: iconData.iconSize),
                label: navBarTabLabel(iconData),
                tooltip: "",
              );
            },
          ),
          CustomizableNavigationBarIcon(
            shortcutAppSettingKey: "customNavBarShortcut2",
            afterSet: () {
              onItemTapped(2, allowReApply: true);
            },
            navigationBarIconBuilder: (NavBarIconData iconData) {
              return NavigationDestination(
                icon: Icon(iconData.iconData, size: iconData.iconSize),
                label: navBarTabLabel(iconData),
                tooltip: "",
              );
            },
          ),
          NavigationDestination(
            icon: Icon(navBarIconsData["more"]!.iconData),
            label: navBarIconsData["more"]!.label.tr(),
            tooltip: "",
          ),
        ],
        selectedIndex: navigationBarIndex,
        onDestinationSelected: (value) {
          onItemTapped(value);
        },
      ),
    );
    if (isFloatingNavigationBar(context)) {
      return FloatingNavigationBarCard(child: bar);
    }
    return Container(
      decoration: BoxDecoration(
        boxShadow: boxShadowSharp(context),
      ),
      child: bar,
    );
  }
}

class NavBarSpaceButton extends StatelessWidget {
  const NavBarSpaceButton(
      {required this.onPress,
      required this.flex,
      required this.child,
      super.key});
  final VoidCallback onPress;
  final int flex;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      flex: flex,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTap: () {
          Feedback.forTap(context);
          onPress();
        },
        child: child,
      ),
    );
  }
}

class CustomizableNavigationBarIcon extends StatelessWidget {
  const CustomizableNavigationBarIcon({
    required this.navigationBarIconBuilder,
    required this.shortcutAppSettingKey,
    required this.afterSet,
    super.key,
  });
  final Widget Function(NavBarIconData) navigationBarIconBuilder;
  final String shortcutAppSettingKey;
  final VoidCallback afterSet;
  @override
  Widget build(BuildContext context) {
    NavBarIconData navBarIconData;
    if (navBarIconsData.containsKey(appStateSettings[shortcutAppSettingKey])) {
      navBarIconData =
          navBarIconsData[appStateSettings[shortcutAppSettingKey]]!;
    } else {
      navBarIconData = navBarIconsData["home"]!;
    }

    return GestureDetector(
      onLongPress: () async {
        HapticFeedback.heavyImpact();
        dynamic result = await openBottomSheet(
          context,
          PopupFramework(
            title: "select-shortcut".tr(),
            child: SelectNavBarShortcutPopup(
              shortcutAppSettingKey: shortcutAppSettingKey,
            ),
          ),
        );
        if (result == true) {
          // Refresh this because we want to open up the budgets detail page
          // When the budgets icon is tapped on the more page
          // If budgets were removed
          settingsPageStateKey.currentState?.refreshState();
          // User did choose one
          afterSet();
        }
      },
      child: navigationBarIconBuilder(navBarIconData),
    );
  }
}

class SelectNavBarShortcutPopup extends StatelessWidget {
  const SelectNavBarShortcutPopup(
      {required this.shortcutAppSettingKey, super.key});
  final String shortcutAppSettingKey;
  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        NavBarShortcutSelection(
          shortcutAppSettingKey: shortcutAppSettingKey,
          navBarIconDataKey: "home",
          onSettings: () {
            pushRoute(context, EditHomePage());
          },
        ),
        NavBarShortcutSelection(
          shortcutAppSettingKey: shortcutAppSettingKey,
          navBarIconDataKey: "transactions",
          onSettings: () {
            openBottomSheet(
              context,
              PopupFramework(
                hasPadding: false,
                child: TransactionsSettings(),
              ),
            );
          },
        ),
        NavBarShortcutSelection(
          shortcutAppSettingKey: shortcutAppSettingKey,
          navBarIconDataKey: "budgets",
          onSettings: () {
            openBottomSheet(
              context,
              PopupFramework(
                hasPadding: false,
                child: BudgetSettings(),
              ),
            );
          },
        ),
        NavBarShortcutSelection(
          shortcutAppSettingKey: shortcutAppSettingKey,
          navBarIconDataKey: "goals",
          onSettings: () {
            openBottomSheet(
              context,
              PopupFramework(
                hasPadding: false,
                child: ObjectiveSettings(),
              ),
            );
          },
        ),
        NavBarShortcutSelection(
          shortcutAppSettingKey: shortcutAppSettingKey,
          navBarIconDataKey: "allSpending",
        ),
        NavBarShortcutSelection(
          shortcutAppSettingKey: shortcutAppSettingKey,
          navBarIconDataKey: "subscriptions",
          onSettings: () {
            openBottomSheet(
              context,
              PopupFramework(
                hasPadding: false,
                child: SubscriptionSettings(),
              ),
            );
          },
        ),
        NavBarShortcutSelection(
          shortcutAppSettingKey: shortcutAppSettingKey,
          navBarIconDataKey: "scheduled",
          onSettings: () {
            openBottomSheet(
              context,
              PopupFramework(
                hasPadding: false,
                child: UpcomingOverdueSettings(),
              ),
            );
          },
        ),
        NavBarShortcutSelection(
          shortcutAppSettingKey: shortcutAppSettingKey,
          navBarIconDataKey: "loans",
        ),
      ],
    );
  }
}

class NavBarShortcutSelection extends StatelessWidget {
  const NavBarShortcutSelection({
    required this.shortcutAppSettingKey,
    required this.navBarIconDataKey,
    this.onSettings,
    super.key,
  });

  final String shortcutAppSettingKey;
  final String navBarIconDataKey;
  final VoidCallback? onSettings;

  @override
  Widget build(BuildContext context) {
    NavBarIconData iconData = navBarIconsData[navBarIconDataKey]!;
    return Padding(
      padding: const EdgeInsetsDirectional.only(
        bottom: 5,
        top: 5,
      ),
      child: Row(
        children: [
          Expanded(
            child: OutlinedButtonStacked(
              filled:
                  appStateSettings[shortcutAppSettingKey] == navBarIconDataKey,
              alignStart: true,
              alignBeside: true,
              padding: onSettings == null
                  ? EdgeInsetsDirectional.symmetric(
                      horizontal: 20, vertical: 15)
                  : EdgeInsetsDirectional.only(
                      start: 20,
                      end: 5,
                      top: 3,
                      bottom: 3,
                    ),
              text: iconData.label.tr().capitalizeFirst,
              iconData: iconData.iconData,
              iconScale: iconData.iconScale,
              onTap: () async {
                await updateSettings(shortcutAppSettingKey, navBarIconDataKey,
                    updateGlobalState: false);
                popRoute(context, true);
              },
              infoButton: onSettings == null
                  ? null
                  : IconButton(
                      padding: EdgeInsetsDirectional.all(15),
                      onPressed: onSettings,
                      icon: Icon(
                        appStateSettings["outlinedIcons"]
                            ? Icons.settings_outlined
                            : Icons.settings_rounded,
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

class NavBarIcon extends StatelessWidget {
  const NavBarIcon({
    required this.onItemTapped,
    required this.icon,
    required this.navigationBarIndex,
    required this.currentNavigationBarIndex,
    this.customIconScale = 1,
    super.key,
  });
  final Function(int index) onItemTapped;
  final IconData icon;
  final int navigationBarIndex;
  final int currentNavigationBarIndex;
  final double customIconScale;

  @override
  Widget build(BuildContext context) {
    bool selected = navigationBarIndex == currentNavigationBarIndex;
    return Stack(
      alignment: AlignmentDirectional.center,
      children: [
        selected
            ? ScaleIn(
                duration: Duration(milliseconds: 200),
                curve: Curves.fastOutSlowIn,
                child: Container(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: Theme.of(context).brightness == Brightness.dark
                        ? Theme.of(context).colorScheme.secondaryContainer
                        : Theme.of(context)
                            .colorScheme
                            .secondary
                            .withOpacity(0.3),
                  ),
                  height: 52,
                  width: 52,
                  margin: EdgeInsetsDirectional.all(5),
                ),
              )
            : Container(
                color: Colors.transparent,
                height: 52,
                width: 52,
                margin: EdgeInsetsDirectional.all(5),
              ),
        IconButton(
          padding: EdgeInsetsDirectional.all(15),
          color: selected
              ? Theme.of(context).colorScheme.onSecondaryContainer
              : null,
          icon: Transform.scale(
            scale: customIconScale,
            child: Icon(
              icon,
              size: 27,
            ),
          ),
          onPressed: () {
            onItemTapped(navigationBarIndex);
          },
        ),
      ],
    );
  }
}

/// Opens the sheet that sets the navigation bar's tabs, style and labels.
Future<void> openNavigationBarSettings(BuildContext context) async {
  await openBottomSheet(
    context,
    PopupFramework(
      title: "navigation-bar".tr(),
      subtitle: "navigation-bar-hint".tr(),
      hasPadding: false,
      child: NavigationBarSettings(),
    ),
  );
}

/// Shows the four tabs, the floating bar switch and the labels switch.
/// Tapping one of the first three tabs opens the shortcut picker for it; More
/// stays fixed.
class NavigationBarSettings extends StatefulWidget {
  const NavigationBarSettings({super.key});

  @override
  State<NavigationBarSettings> createState() => _NavigationBarSettingsState();
}

class _NavigationBarSettingsState extends State<NavigationBarSettings> {
  Future<void> selectShortcut(String shortcutAppSettingKey) async {
    dynamic result = await openBottomSheet(
      context,
      PopupFramework(
        title: "select-shortcut".tr(),
        child: SelectNavBarShortcutPopup(
          shortcutAppSettingKey: shortcutAppSettingKey,
        ),
      ),
    );
    if (result == true) {
      settingsPageStateKey.currentState?.refreshState();
      // Rebuilds the app so the bar shows the new tab.
      await updateSettings(
        shortcutAppSettingKey,
        appStateSettings[shortcutAppSettingKey],
        updateGlobalState: true,
        forceGlobalStateUpdate: true,
      );
      setState(() {});
    }
  }

  Widget tab({
    required NavBarIconData iconData,
    VoidCallback? onTap,
  }) {
    Color color = onTap == null
        ? Theme.of(context).colorScheme.onSurface.withOpacity(0.4)
        : Theme.of(context).colorScheme.onSurface;
    return Expanded(
      child: Tappable(
        onTap: onTap,
        borderRadius: 15,
        color: onTap == null
            ? Colors.transparent
            : Theme.of(context).colorScheme.secondaryContainer,
        child: Padding(
          padding: const EdgeInsetsDirectional.symmetric(
              vertical: 14, horizontal: 4),
          child: Column(
            children: [
              Icon(iconData.iconData, color: color),
              SizedBox(height: 6),
              TextFont(
                text: navBarTabLabel(iconData),
                fontSize: 13,
                textColor: color,
                textAlign: TextAlign.center,
                maxLines: 1,
              ),
            ],
          ),
        ),
      ),
    );
  }

  NavBarIconData shortcutIconData(String shortcutAppSettingKey) {
    return navBarIconsData[appStateSettings[shortcutAppSettingKey]] ??
        navBarIconsData["home"]!;
  }

  /// Returns the look of the tab preview: a rounded card in the bar's colour
  /// while the bar floats, nothing otherwise.
  BoxDecoration? previewDecoration(bool floating) {
    if (!floating) return null;
    return BoxDecoration(
      color: getBottomNavbarBackgroundColor(
        colorScheme: Theme.of(context).colorScheme,
        brightness: Theme.of(context).brightness,
        lightDarkAccent: getColor(context, "lightDarkAccent"),
      ),
      borderRadius: BorderRadius.circular(floatingNavigationBarRadius),
      border: floatingNavigationBarBorder(context),
      boxShadow: boxShadowCheck(boxShadowGeneral(context)),
    );
  }

  @override
  Widget build(BuildContext context) {
    bool floating = appStateSettings["androidFloatingTabBar"] == true;
    return Column(
      children: [
        AnimatedContainer(
          key: ValueKey("navigation-bar-preview"),
          margin: EdgeInsetsDirectional.symmetric(horizontal: 18),
          duration: Duration(milliseconds: 250),
          curve: Curves.easeInOutCubic,
          padding: EdgeInsetsDirectional.all(floating ? 6 : 0),
          decoration: previewDecoration(floating),
          child: Row(
            children: [
              for (String key in [
                "customNavBarShortcut0",
                "customNavBarShortcut1",
                "customNavBarShortcut2",
              ]) ...[
                tab(
                  iconData: shortcutIconData(key),
                  onTap: () => selectShortcut(key),
                ),
                SizedBox(width: 6),
              ],
              tab(iconData: navBarIconsData["more"]!),
            ],
          ),
        ),
        SizedBox(height: 10),
        // The iOS bar has no floating style and no labels.
        if (getPlatform() != PlatformOS.isIOS)
          SettingsContainerSwitch(
            title: "floating-navigation-bar".tr(),
            description: "floating-navigation-bar-description".tr(),
            onSwitched: (value) async {
              await updateSettings(
                "androidFloatingTabBar",
                value,
                updateGlobalState: true,
              );
              setState(() {});
            },
            initialValue: floating,
            icon: appStateSettings["outlinedIcons"]
                ? Icons.call_to_action_outlined
                : Icons.call_to_action_rounded,
          ),
        if (getPlatform() != PlatformOS.isIOS)
          SettingsContainerSwitch(
            title: "navigation-bar-labels".tr(),
            description: "navigation-bar-labels-description".tr(),
            onSwitched: (value) async {
              await updateSettings("tabBarLabels", value,
                  updateGlobalState: true);
            },
            initialValue: appStateSettings["tabBarLabels"] != false,
            icon: appStateSettings["outlinedIcons"]
                ? Icons.short_text_outlined
                : Icons.short_text_rounded,
          ),
      ],
    );
  }
}
