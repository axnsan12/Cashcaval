import 'dart:ui' as ui;

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/settingsPage.dart';
import 'package:budget/pages/settingsSections.dart';
import 'package:budget/struct/navBarIconsData.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/styleSettings.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/outlinedButtonStacked.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/sliderSelector.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionEntry/incomeAmountArrow.dart';
import 'package:budget/widgets/wavyProgress.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

bool get _outlined => appStateSettings["outlinedIcons"] == true;

/// A card in a style sheet: a preview under a label, filled when selected.
class StyleOptionCard extends StatelessWidget {
  const StyleOptionCard({
    required this.label,
    required this.preview,
    required this.selected,
    required this.onTap,
    super.key,
  });
  final String label;
  final Widget preview;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return AnimatedOpacity(
      duration: Duration(milliseconds: 300),
      opacity: selected ? 1 : 0.6,
      child: OutlinedButtonStacked(
        filled: selected,
        alignStart: true,
        text: label,
        iconData: null,
        onTap: onTap,
        padding: EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 15),
        afterWidget: preview,
      ),
    );
  }
}

String netTotalStyleLabel(NetTotalStyle style) =>
    style == NetTotalStyle.colorful ? "colorful".tr() : "simple".tr();

/// Shows the Net Total Style and opens a sheet with a preview of each style.
class NetTotalStyleSetting extends StatefulWidget {
  const NetTotalStyleSetting({super.key});

  @override
  State<NetTotalStyleSetting> createState() => _NetTotalStyleSettingState();
}

class _NetTotalStyleSettingState extends State<NetTotalStyleSetting> {
  Widget preview(BuildContext context, NetTotalStyle style) {
    AllWallets allWallets = Provider.of<AllWallets>(context);
    Widget amount(double value) {
      bool colorful = style == NetTotalStyle.colorful;
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (colorful)
            IncomeOutcomeArrow(
              isIncome: value > 0,
              iconSize: 20,
              width: 12,
              height: 9,
            ),
          TextFont(
            text: convertToMoney(allWallets.unhidden, colorful ? value.abs() : value),
            fontSize: 18,
            fontWeight: FontWeight.bold,
            textColor: colorful
                ? value > 0
                      ? getColor(context, "incomeAmount")
                      : getColor(context, "expenseAmount")
                : getColor(context, "black"),
          ),
        ],
      );
    }

    return Padding(
      padding: const EdgeInsetsDirectional.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [amount(123), amount(-456)],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    NetTotalStyle current = netTotalStyleOf(appStateSettings);
    return SettingsContainer(
      title: "net-total-style".tr(),
      icon: _outlined ? Icons.scoreboard_outlined : Icons.scoreboard_rounded,
      afterWidget: SettingsValueChip(text: netTotalStyleLabel(current)),
      onTap: () async {
        await openBottomSheet(
          context,
          PopupFramework(
            title: "net-total-style".tr(),
            subtitle: "net-total-style-description".tr(),
            child: Builder(
              builder: (sheetContext) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (NetTotalStyle style in [NetTotalStyle.colorful, NetTotalStyle.simple])
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsetsDirectional.symmetric(
                            horizontal: 4,
                          ),
                          child: StyleOptionCard(
                            label: netTotalStyleLabel(style),
                            preview: preview(sheetContext, style),
                            selected: style == current,
                            onTap: () async {
                              await updateSettings(
                                "amountTotalsStyle",
                                style.index,
                                updateGlobalState: true,
                              );
                              popRoute(sheetContext);
                            },
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        );
        if (mounted) setState(() {});
      },
    );
  }
}

String progressBarStyleLabel(ProgressBarStyle style) =>
    style == ProgressBarStyle.simple ? "simple".tr() : "wavy".tr();

/// Draws a sample progress bar in [style].
class ProgressBarPreview extends StatelessWidget {
  const ProgressBarPreview({required this.style, super.key});
  final ProgressBarStyle style;

  @override
  Widget build(BuildContext context) {
    Color color = Theme.of(context).colorScheme.primary;
    return Padding(
      padding: const EdgeInsetsDirectional.only(top: 10),
      child: ClipRRect(
        borderRadius: BorderRadiusDirectional.circular(50),
        child: SizedBox(
          height: 16,
          child: Stack(
            children: [
              Container(color: getColor(context, "lightDarkAccentHeavy")),
              FractionallySizedBox(
                widthFactor: 0.7,
                heightFactor: 1,
                child: ProgressStyleClip(
                  style: style,
                  child: Container(color: color),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Shows the Progress Bar Style and opens a sheet with a sample of each.
class ProgressBarStyleSetting extends StatefulWidget {
  const ProgressBarStyleSetting({super.key});

  @override
  State<ProgressBarStyleSetting> createState() =>
      _ProgressBarStyleSettingState();
}

class _ProgressBarStyleSettingState extends State<ProgressBarStyleSetting> {
  @override
  Widget build(BuildContext context) {
    ProgressBarStyle current = progressBarStyleOf(appStateSettings);
    return SettingsContainer(
      title: "progress-bar-style".tr(),
      icon: _outlined ? Icons.linear_scale_outlined : Icons.linear_scale,
      afterWidget: SettingsValueChip(text: progressBarStyleLabel(current)),
      onTap: () async {
        await openBottomSheet(
          context,
          PopupFramework(
            title: "progress-bar-style".tr(),
            child: Builder(
              builder: (sheetContext) {
                return Column(
                  children: [
                    for (ProgressBarStyle style in ProgressBarStyle.values)
                      Padding(
                        padding: const EdgeInsetsDirectional.only(bottom: 10),
                        child: StyleOptionCard(
                          label: progressBarStyleLabel(style),
                          preview: ProgressBarPreview(style: style),
                          selected: style == current,
                          onTap: () async {
                            await updateSettings(
                              "linearProgressBarStyle",
                              style.index,
                              updateGlobalState: true,
                            );
                            popRoute(sheetContext);
                          },
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        );
        if (mounted) setState(() {});
      },
    );
  }
}

class AnimatedBudgetBackgroundSetting extends StatelessWidget {
  const AnimatedBudgetBackgroundSetting({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsContainerSwitch(
      title: "animated-budget-background".tr(),
      description: "animated-budget-background-description".tr(),
      icon: _outlined ? Icons.wallpaper_outlined : Icons.wallpaper_rounded,
      initialValue: appStateSettings["animatedBudgetBackground"] != false,
      onSwitched: (value) {
        updateSettings(
          "animatedBudgetBackground",
          value,
          updateGlobalState: false,
          pagesNeedingRefresh: [0, 2],
        );
      },
    );
  }
}

String scrollBehaviorLabel(ScrollBehaviorStyle style) {
  switch (style) {
    case ScrollBehaviorStyle.platform:
      return "default".tr().capitalizeFirst;
    case ScrollBehaviorStyle.simple:
      return "simple".tr();
    case ScrollBehaviorStyle.stretch:
      return "stretch".tr();
    case ScrollBehaviorStyle.bounce:
      return "bounce".tr();
  }
}

class ScrollBehaviorSetting extends StatelessWidget {
  const ScrollBehaviorSetting({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsContainerDropdown(
      title: "scroll-behavior".tr(),
      icon: _outlined ? Icons.swipe_vertical_outlined : Icons.swipe_vertical,
      initial: scrollBehaviorValue(scrollBehaviorOf(appStateSettings)),
      items: [
        for (ScrollBehaviorStyle style in ScrollBehaviorStyle.values)
          scrollBehaviorValue(style),
      ],
      onChanged: (value) async {
        await updateSettings("scrollBehavior", value, updateGlobalState: true);
      },
      getLabel: (value) {
        return scrollBehaviorLabel(scrollBehaviorOf({"scrollBehavior": value}));
      },
    );
  }
}

/// Opens the Left-Handed Access sheet.
class LeftHandedAccessSetting extends StatelessWidget {
  const LeftHandedAccessSetting({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsContainer(
      title: "left-handed-access".tr(),
      description: "left-handed-access-description".tr(),
      icon: _outlined ? Icons.back_hand_outlined : Icons.back_hand_rounded,
      onTap: () {
        openBottomSheet(
          context,
          PopupFramework(
            title: "left-handed-access".tr(),
            hasPadding: false,
            child: LeftHandedAccessSettings(),
          ),
        );
      },
    );
  }
}

/// The two left-handed switches above a preview of the bar and the add
/// button.
class LeftHandedAccessSettings extends StatefulWidget {
  const LeftHandedAccessSettings({super.key});

  @override
  State<LeftHandedAccessSettings> createState() =>
      _LeftHandedAccessSettingsState();
}

class _LeftHandedAccessSettingsState extends State<LeftHandedAccessSettings> {
  Widget preview(BuildContext context) {
    bool flipped = flippedNavigationBar(appStateSettings);
    bool leftButton = leftHandedActionButton(appStateSettings);
    List<IconData> icons = [
      for (String key in [
        "customNavBarShortcut0",
        "customNavBarShortcut1",
        "customNavBarShortcut2",
      ])
        navBarIconsData[appStateSettings[key]]?.iconData ?? Icons.circle,
      navBarIconsData["more"]!.iconData,
    ];
    if (flipped) icons = icons.reversed.toList();
    Color color = Theme.of(context).colorScheme.secondary;
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
      child: Column(
        crossAxisAlignment: leftButton
            ? CrossAxisAlignment.start
            : CrossAxisAlignment.end,
        children: [
          Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.primaryContainer,
              borderRadius: BorderRadiusDirectional.circular(15),
            ),
            child: Icon(
              Icons.add_rounded,
              color: Theme.of(context).colorScheme.onPrimaryContainer,
            ),
          ),
          SizedBox(height: 12),
          Container(
            padding: const EdgeInsetsDirectional.symmetric(vertical: 14),
            decoration: BoxDecoration(
              border: Border.all(color: color.withValues(alpha: 0.4)),
              borderRadius: BorderRadiusDirectional.circular(15),
            ),
            child: Directionality(
              textDirection: ui.TextDirection.ltr,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceAround,
                children: [
                  for (IconData icon in icons) Icon(icon, color: color),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        SettingsContainerSwitch(
          title: "main-action-button".tr(),
          description: "main-action-button-description".tr(),
          icon: _outlined ? Icons.add_box_outlined : Icons.add_box_rounded,
          initialValue: leftHandedActionButton(appStateSettings),
          onSwitched: (value) async {
            await updateSettings(
              "leftHandedFAB",
              value,
              updateGlobalState: true,
            );
            setState(() {});
          },
        ),
        SettingsContainerSwitch(
          title: "flip-navigation-bar".tr(),
          description: "flip-navigation-bar-description".tr(),
          icon: _outlined ? Icons.flip_outlined : Icons.flip_rounded,
          initialValue: flippedNavigationBar(appStateSettings),
          onSwitched: (value) async {
            await updateSettings(
              "leftHandedNavbar",
              value,
              updateGlobalState: false,
            );
            await updateSettings(
              "leftHandedTabBar",
              value,
              updateGlobalState: true,
            );
            setState(() {});
          },
        ),
        SizedBox(height: 15),
        preview(context),
        SizedBox(height: 10),
      ],
    );
  }
}

/// A slider for the text size, from 60% to 150% in steps of 5%, as in Cashew.
/// The size beside the title follows the slider. The setting changes on release.
class FontScaleSetting extends StatefulWidget {
  const FontScaleSetting({super.key});

  @override
  State<FontScaleSetting> createState() => _FontScaleSettingState();
}

class _FontScaleSettingState extends State<FontScaleSetting> {
  late double _value =
      fontScaleOf(appStateSettings).clamp(minFontScale, maxFontScale);

  String _percent(double value) =>
      convertToPercent(value * 100, numberDecimals: 0);

  @override
  Widget build(BuildContext context) {
    return SettingsContainer(
      title: "font-scale".tr(),
      titleWidget: _TitleWithValue(
        title: "font-scale".tr(),
        value: _percent(_value),
        widestValue: _percent(8.88),
      ),
      icon: _outlined ? Icons.format_size_outlined : Icons.format_size_rounded,
      descriptionWidget: Container(
        height: 28,
        padding: EdgeInsetsDirectional.only(end: 10),
        child: SliderTheme(
          data: SliderThemeData(
            trackShape: CustomTrackShape(),
            thumbShape: RoundSliderThumbShape(enabledThumbRadius: 9),
          ),
          child: SliderSelector(
            min: minFontScale,
            max: maxFontScale,
            divisions: ((maxFontScale - minFontScale) / 0.05).round(),
            initialValue: _value,
            onChange: (double value) => setState(() => _value = value),
            onFinished: (double value) {
              updateSettings(
                "fontScale",
                double.parse(value.toStringAsFixed(2)),
                updateGlobalState: true,
              );
            },
            displayFilter: _percent,
          ),
        ),
      ),
    );
  }
}

/// The title of a slider's row with the slider's value after it. The value moves
/// below a title that leaves it no room. It always takes the width of
/// [widestValue], so the row keeps its height while the value changes.
class _TitleWithValue extends StatelessWidget {
  const _TitleWithValue({
    required this.title,
    required this.value,
    required this.widestValue,
  });
  final String title;
  final String value;
  final String widestValue;

  @override
  Widget build(BuildContext context) {
    Widget valueText(String text) => TextFont(
          fixParagraphMargin: true,
          text: text,
          fontSize: 14,
          maxLines: 1,
          textColor: getColor(context, "textLight"),
        );
    Widget titleText(String text) => TextFont(
          fixParagraphMargin: true,
          text: text,
          fontSize: 16,
          fontWeight: FontWeight.bold,
          maxLines: 5,
        );
    return Wrap(
      spacing: 8,
      crossAxisAlignment: WrapCrossAlignment.end,
      children: [
        titleText(title),
        // A screen reader reads the value from the slider.
        ExcludeSemantics(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              // Gives the value the title's line, so both stand on one baseline.
              titleText(""),
              Stack(
                children: [
                  Opacity(opacity: 0, child: valueText(widestValue)),
                  valueText(value),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}
