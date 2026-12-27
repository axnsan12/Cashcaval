import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/homePage/homePageAllSpendingSummary.dart';
import 'package:budget/pages/homePage/homePageNetWorth.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/homeScreenWidgets.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/radioItems.dart';
import 'package:budget/widgets/selectColor.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/sliderSelector.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/checkWidgetLaunch.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Settings rows and sheets for Cashcaval's Android home-screen widgets. Each row is its own widget so
// the settings pages can place them where they belong.

/// The Widget Theme row: opens the sheet with the theme, accent colour and background opacity of
/// every widget.
class WidgetThemeSetting extends StatelessWidget {
  const WidgetThemeSetting({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsContainer(
      title: "widget-theme".tr(),
      icon: appStateSettings["outlinedIcons"]
          ? Icons.format_paint_outlined
          : Icons.format_paint_rounded,
      onTap: () => openWidgetThemeSettings(context),
    );
  }
}

Future openWidgetThemeSettings(BuildContext context) {
  return openBottomSheet(
    context,
    PopupFramework(
      title: "widget-theme".tr(),
      hasPadding: false,
      child: WidgetThemeSettings(),
    ),
  );
}

/// The Widget Theme sheet's content.
class WidgetThemeSettings extends StatefulWidget {
  const WidgetThemeSettings({super.key});

  @override
  State<WidgetThemeSettings> createState() => _WidgetThemeSettingsState();
}

class _WidgetThemeSettingsState extends State<WidgetThemeSettings> {
  @override
  Widget build(BuildContext context) {
    String widgetTheme = appStateSettings["widgetTheme"].toString();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SettingsContainerDropdown(
          title: "theme".tr(),
          icon: appStateSettings["outlinedIcons"]
              ? Icons.contrast_outlined
              : Icons.contrast_rounded,
          initial: widgetTheme == "light" || widgetTheme == "dark"
              ? widgetTheme
              : "app",
          items: ["app", "light", "dark"],
          onChanged: (value) async {
            // "system" is the stored value of App, as in Cashew's backups.
            await updateSettings(
              "widgetTheme",
              value == "app" ? "system" : value,
              updateGlobalState: false,
            );
            requestHomeScreenWidgetsUpdate();
            setState(() {});
          },
          getLabel: (item) => item.tr(),
        ),
        SettingsContainer(
          title: "accent-color".tr(),
          description: widgetAccentOverride() == null ? "app-color".tr() : null,
          icon: appStateSettings["outlinedIcons"]
              ? Icons.invert_colors_outlined
              : Icons.invert_colors_rounded,
          afterWidget: WidgetAccentColorCircle(
            color:
                widgetAccentOverride() ??
                widgetColorScheme(Theme.of(context).brightness).primary,
          ),
          onTap: () async {
            await openWidgetAccentColorPicker(context);
            setState(() {});
          },
        ),
        SettingsContainer(
          title: "widget-background-opacity".tr(),
          icon: appStateSettings["outlinedIcons"]
              ? Icons.blur_on_outlined
              : Icons.blur_on_rounded,
          descriptionWidget: Container(
            height: 28,
            padding: EdgeInsetsDirectional.only(end: 10),
            child: SliderTheme(
              data: SliderThemeData(
                trackShape: _FullWidthTrackShape(),
                thumbShape: RoundSliderThumbShape(enabledThumbRadius: 9),
              ),
              child: SliderSelector(
                min: 0,
                max: 1,
                initialValue:
                    (double.tryParse(
                              (appStateSettings["widgetOpacity"] ?? 1)
                                  .toString(),
                            ) ??
                            1)
                        .clamp(0.0, 1.0),
                onChange: (value) {},
                divisions: 20,
                onFinished: (value) async {
                  await updateSettings(
                    "widgetOpacity",
                    value,
                    updateGlobalState: false,
                  );
                  requestHomeScreenWidgetsUpdate();
                },
                displayFilter: (double number) {
                  return convertToPercent(number * 100, numberDecimals: 0);
                },
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// The accent colour circle at the end of the Accent Color row.
class WidgetAccentColorCircle extends StatelessWidget {
  const WidgetAccentColorCircle({required this.color, super.key});
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(end: 5),
      child: Container(
        width: 28,
        height: 28,
        decoration: BoxDecoration(
          color: color,
          shape: BoxShape.circle,
          border: Border.all(
            color: Theme.of(context).colorScheme.onSurface,
            width: 2,
          ),
        ),
      ),
    );
  }
}

/// Opens the colour picker for the widgets' accent. The theme colour entry makes the widgets
/// follow the app's accent again.
Future openWidgetAccentColorPicker(BuildContext context) {
  return openBottomSheet(
    context,
    PopupFramework(
      title: "accent-color".tr(),
      subtitle: "widget-theme".tr(),
      child: SelectColor(
        includeThemeColor: true,
        selectedColor: widgetAccentOverride(),
        setSelectedColor: (Color? color) async {
          await setWidgetAccentColor(color);
        },
      ),
    ),
  );
}

/// Stores the widgets' accent colour. Null makes them follow the app's accent.
Future<void> setWidgetAccentColor(Color? color) async {
  if (color == null) {
    await updateSettings("widgetAppColor", true, updateGlobalState: false);
  } else {
    await updateSettings(
      "widgetAccentColor",
      toHexString(color),
      updateGlobalState: false,
    );
    await updateSettings("widgetAppColor", false, updateGlobalState: false);
  }
  requestHomeScreenWidgetsUpdate();
}

/// The Budget Widget row: opens the sheet that explains how to pick each widget's budget.
class BudgetWidgetSetting extends StatelessWidget {
  const BudgetWidgetSetting({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsContainer(
      title: "budget-widget".tr(),
      icon: appStateSettings["outlinedIcons"]
          ? Icons.pie_chart_outline
          : Icons.pie_chart_rounded,
      onTap: () => openBudgetWidgetSettings(context),
    );
  }
}

Future openBudgetWidgetSettings(BuildContext context) {
  return openBottomSheet(
    context,
    PopupFramework(title: "budget-widget".tr(), child: BudgetWidgetSettings()),
  );
}

/// The Budget Widget sheet's content: the configure hint, the default budget and a preview.
class BudgetWidgetSettings extends StatelessWidget {
  const BudgetWidgetSettings({super.key});

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        WidgetInfoCard(
          title: "configure-budget-widget".tr(),
          description: "configure-budget-widget-description".tr(),
        ),
        SizedBox(height: 15),
        Button(
          label: "default-budget".tr(),
          icon: appStateSettings["outlinedIcons"]
              ? Icons.settings_outlined
              : Icons.settings_rounded,
          onTap: () => openDefaultBudgetPicker(context),
        ),
        SizedBox(height: 15),
        BudgetWidgetPreview(),
        SizedBox(height: 10),
      ],
    );
  }
}

/// An outlined card with an info icon, a title and a description.
class WidgetInfoCard extends StatelessWidget {
  const WidgetInfoCard({
    required this.title,
    required this.description,
    super.key,
  });
  final String title;
  final String description;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: EdgeInsetsDirectional.symmetric(horizontal: 15, vertical: 12),
      decoration: BoxDecoration(
        borderRadius: BorderRadiusDirectional.circular(15),
        border: Border.all(
          color: getColor(context, "lightDarkAccentHeavy"),
          width: 2,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                appStateSettings["outlinedIcons"]
                    ? Icons.info_outlined
                    : Icons.info_outline_rounded,
                size: 22,
              ),
              SizedBox(width: 8),
              Expanded(
                child: TextFont(
                  text: title,
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  maxLines: 2,
                ),
              ),
            ],
          ),
          SizedBox(height: 5),
          TextFont(text: description, fontSize: 14, maxLines: 5),
        ],
      ),
    );
  }
}

/// A sketch of the budget widget in the current widget colours: a title, two placeholder lines and
/// a progress bar.
class BudgetWidgetPreview extends StatelessWidget {
  const BudgetWidgetPreview({super.key});

  @override
  Widget build(BuildContext context) {
    WidgetColors colors = currentWidgetColors(Theme.of(context).brightness);
    Widget placeholder(double width) => Container(
      width: width,
      height: 13,
      decoration: BoxDecoration(
        color: colors.track,
        borderRadius: BorderRadiusDirectional.circular(4),
      ),
    );
    return Container(
      key: ValueKey("budget-widget-preview"),
      width: 280,
      padding: EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 16),
      decoration: BoxDecoration(
        color: colors.background.withAlpha(colors.alpha),
        borderRadius: BorderRadiusDirectional.circular(20),
        border: Border.all(
          color: getColor(context, "lightDarkAccentHeavy"),
          width: 2,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextFont(
            text: "budget-widget".tr(),
            fontSize: 16,
            fontWeight: FontWeight.bold,
            textColor: colors.text,
          ),
          SizedBox(height: 10),
          placeholder(120),
          SizedBox(height: 8),
          placeholder(90),
          SizedBox(height: 14),
          ClipRRect(
            borderRadius: BorderRadiusDirectional.circular(100),
            child: SizedBox(
              height: 16,
              child: Stack(
                children: [
                  Container(color: colors.track),
                  FractionallySizedBox(
                    widthFactor: 0.75,
                    child: Container(color: colors.primary),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Opens the list of budgets for the default budget, which budget widgets without a budget of their
/// own show.
Future openDefaultBudgetPicker(BuildContext context) {
  return openBottomSheet(
    context,
    PopupFramework(
      title: "default-budget".tr(),
      subtitle: "default-budget-description".tr(),
      child: DefaultBudgetPicker(),
    ),
  );
}

/// The unarchived budgets as a radio list. Picking one stores it as the default budget and closes
/// the route.
class DefaultBudgetPicker extends StatelessWidget {
  const DefaultBudgetPicker({super.key});

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<Budget>>(
      stream: database.watchAllBudgets(hideArchived: true),
      builder: (context, snapshot) {
        if (snapshot.hasData == false) return SizedBox(height: 50);
        List<Budget> budgets = snapshot.data!;
        if (budgets.isEmpty) {
          return Padding(
            padding: const EdgeInsetsDirectional.symmetric(vertical: 15),
            child: TextFont(
              text: "no-budgets-found".tr(),
              fontSize: 16,
              textAlign: TextAlign.center,
            ),
          );
        }
        Map<String, Budget> byPk = {
          for (Budget budget in budgets) budget.budgetPk: budget,
        };
        return RadioItems<String>(
          items: byPk.keys.toList(),
          initial: (appStateSettings["widgetBudgetPk"] ?? "").toString(),
          displayFilter: (budgetPk) => byPk[budgetPk]?.name ?? "",
          colorFilter: (budgetPk) => HexColor(
            byPk[budgetPk]?.colour,
            defaultColor: Theme.of(context).colorScheme.primary,
          ),
          onChanged: (budgetPk) async {
            await updateSettings(
              "widgetBudgetPk",
              budgetPk,
              updateGlobalState: false,
            );
            requestHomeScreenWidgetsUpdate();
            popRoute(context);
          },
        );
      },
    );
  }
}

/// The Net Worth row: opens the Net Worth sheet, shared with the home section.
class NetTotalWidgetSetting extends StatelessWidget {
  const NetTotalWidgetSetting({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsContainer(
      title: "net-worth".tr(),
      description: "select-accounts-and-time-period".tr(),
      icon: appStateSettings["outlinedIcons"]
          ? Icons.trending_up_outlined
          : Icons.trending_up_rounded,
      onTap: () async {
        await openNetWorthSettings(context);
        homePageStateKey.currentState?.refreshState();
        requestHomeScreenWidgetsUpdate();
      },
    );
  }
}

/// The Income/Expense Widget row: opens the Income & Expenses sheet, shared with the home section.
class IncomeExpenseWidgetSetting extends StatelessWidget {
  const IncomeExpenseWidgetSetting({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsContainer(
      title: "income-expense-widget".tr(),
      description: "select-accounts-and-time-period".tr(),
      icon: appStateSettings["outlinedIcons"]
          ? Icons.swap_vert_outlined
          : Icons.swap_vert_rounded,
      onTap: () async {
        await openAllSpendingSettings(context);
        homePageStateKey.currentState?.refreshState();
        requestHomeScreenWidgetsUpdate();
      },
    );
  }
}

// Stretches the slider's track to the full width of its box.
class _FullWidthTrackShape extends RoundedRectSliderTrackShape {
  @override
  Rect getPreferredRect({
    required RenderBox parentBox,
    Offset offset = Offset.zero,
    required SliderThemeData sliderTheme,
    bool isEnabled = false,
    bool isDiscrete = false,
  }) {
    final double trackHeight = sliderTheme.trackHeight ?? 0;
    final double trackTop =
        offset.dy + (parentBox.size.height - trackHeight) / 2;
    return Rect.fromLTWH(
      offset.dx,
      trackTop,
      parentBox.size.width,
      trackHeight,
    );
  }
}
