import 'package:budget/colors.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/editBudgetPage.dart';
import 'package:budget/pages/editHomePage.dart';
import 'package:budget/pages/editObjectivesPage.dart';
import 'package:budget/pages/editWalletsPage.dart';
import 'package:budget/pages/morePageTiles.dart';
import 'package:budget/pages/settingsPage.dart';
import 'package:budget/pages/settingsSearch/settingsEntries.dart';
import 'package:budget/pages/transactionsListPage.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/privateModeSheet.dart';
import 'package:budget/widgets/transactionLinksSection.dart';
import 'package:budget/widgets/accountAndBackup.dart';
import 'package:budget/widgets/androidAppOnly.dart';
import 'package:budget/widgets/bottomNavBar.dart';
import 'package:budget/widgets/exportCSV.dart';
import 'package:budget/widgets/exportDB.dart';
import 'package:budget/widgets/exportToCashew.dart';
import 'package:budget/widgets/cashewAttachmentsAccess.dart';
import 'package:budget/widgets/exportExternalTools.dart';
import 'package:budget/widgets/formatSettings.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/importCSV.dart';
import 'package:budget/widgets/importDB.dart';
import 'package:budget/widgets/localBackupsSettings.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/recognizedLanguagesSetting.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/themeStyleSettings.dart';
import 'package:budget/widgets/transactionsListLayoutSheet.dart';
import 'package:budget/widgets/util/longColumn.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

/// Returns the background of a settings card.
Color settingsCardColor(BuildContext context) {
  return appStateSettings["materialYou"]
      ? dynamicPastel(
          context,
          Theme.of(context).colorScheme.secondaryContainer,
          amountLight: 0.2,
          amountDark: 0.6,
        )
      : getColor(context, "lightDarkAccent");
}

/// Groups settings rows on a rounded card, with a thin line between rows.
class SettingsCard extends StatelessWidget {
  const SettingsCard({
    required this.children,
    this.margin = 13,
    this.isLong = false,
    super.key,
  });
  final List<Widget> children;

  /// The space at the left and the right of the card.
  final double margin;

  /// Whether the card can hold many rows. It builds them as they come near the
  /// screen then ([LongColumn]).
  final bool isLong;

  @override
  Widget build(BuildContext context) {
    List<Widget> rows = [
      for (Widget row in children)
        identical(row, children.last)
            ? row
            : Column(
                key: row.key,
                children: [
                  row,
                  Divider(
                    height: 1,
                    thickness: 1,
                    color: Theme.of(context).colorScheme.secondary
                        .withValues(alpha: 0.1),
                  ),
                ],
              ),
    ];
    return Padding(
      padding: EdgeInsetsDirectional.symmetric(
        horizontal: margin,
        vertical: 5,
      ),
      child: ClipRRect(
        borderRadius: BorderRadiusDirectional.circular(
          getPlatform() == PlatformOS.isIOS ? 10 : 18,
        ),
        child: Container(
          color: settingsCardColor(context),
          child: isLong ? LongColumn(children: rows) : Column(children: rows),
        ),
      ),
    );
  }
}

/// A row of a settings card that opens [page].
class SettingsCardRow extends StatelessWidget {
  const SettingsCardRow({
    required this.title,
    required this.icon,
    required this.page,
    this.description,
    super.key,
  });
  final String title;
  final String? description;
  final IconData icon;
  final Widget page;

  @override
  Widget build(BuildContext context) {
    return SettingsContainerOpenPage(
      openPage: page,
      title: title,
      description: description,
      icon: icon,
      backgroundColor: settingsCardColor(context),
    );
  }
}

/// Shows a setting's current value on a tonal chip at the end of its row.
class SettingsValueChip extends StatelessWidget {
  const SettingsValueChip({required this.text, super.key});
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 10),
      child: Container(
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.secondaryContainer,
          borderRadius: BorderRadiusDirectional.circular(10),
        ),
        padding: const EdgeInsetsDirectional.symmetric(
          horizontal: 16,
          vertical: 10,
        ),
        child: TextFont(text: text, fontSize: 14),
      ),
    );
  }
}

IconData _icon(IconData outlined, IconData rounded) =>
    appStateSettings["outlinedIcons"] == true ? outlined : rounded;

/// Returns the rows of the settings root, one per section page.
List<Widget> settingsSectionRows(BuildContext context) => [
  for (SettingsPageEntry section in settingsSections())
    // The sidebar already opens Notifications with side navigation.
    if (!(section.titleKey == "notifications" && getIsFullScreen(context)))
      if (section.titleKey == "notifications" && isWebApp)
        AndroidAppOnlySetting(
          title: section.title,
          icon: section.icon!(),
          backgroundColor: settingsCardColor(context),
        )
      else if (section.isAvailable(context))
        _pageRow(section),
];

/// Returns the rows under Tools & Extras.
List<Widget> toolsAndExtrasRows(BuildContext context) => [
  for (SettingsPageEntry tool in settingsTools()) _pageRow(tool),
];

Widget _pageRow(SettingsPageEntry entry) => SettingsCardRow(
  title: entry.title,
  description: entry.description?.tr(),
  icon: entry.icon!(),
  page: entry.page(),
);

/// A settings section: a page of rows under headers.
class SettingsSectionPage extends StatelessWidget {
  const SettingsSectionPage({
    required this.title,
    required this.child,
    super.key,
  });
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return PageFramework(
      title: title,
      dragDownToDismiss: true,
      horizontalPaddingConstrained: true,
      listWidgets: [child],
    );
  }
}

class GeneralSettingsPage extends StatelessWidget {
  const GeneralSettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsSectionPage(title: "general".tr(), child: GeneralSettings());
  }
}

/// Lock, home page and navigation bar, widgets and the data editors.
class GeneralSettings extends StatelessWidget {
  const GeneralSettings({super.key});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        BiometricLockSetting(),
        const PrivateModeSetting(),
        HapticFeedbackSetting(),
        SettingsContainerOpenPage(
          openPage: EditHomePage(),
          title: "edit-home-page".tr(),
          icon: _icon(Icons.home_outlined, Icons.home_rounded),
        ),
        // The sidebar replaces the navigation bar with side navigation.
        if (getIsFullScreen(context) == false)
          SettingsContainer(
            title: "navigation-bar".tr(),
            icon: _icon(
              Icons.space_dashboard_outlined,
              Icons.space_dashboard_rounded,
            ),
            onTap: () => openNavigationBarSettings(context),
          ),
        if (getPlatform(ignoreEmulation: true) == PlatformOS.isAndroid) ...[
          SettingsHeader(title: "widgets".tr()),
          WidgetSettings(),
        ],
        if (isWebApp)
          AndroidAppOnlySetting(
            title: "widgets".tr(),
            icon: _icon(Icons.widgets_outlined, Icons.widgets_rounded),
          ),
        SettingsHeader(title: "edit-data".tr()),
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 9),
          child: EditDataGrid(),
        ),
      ],
    );
  }
}

class ThemeSettingsPage extends StatelessWidget {
  const ThemeSettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsSectionPage(
      title: "theme-and-style".tr(),
      child: ThemeSettings(),
    );
  }
}

/// Colours, icon and list style, animations, layout and text.
class ThemeSettings extends StatelessWidget {
  const ThemeSettings({super.key});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SettingsHeader(title: "theme".tr()),
        AccentColorSetting(),
        MaterialYouSetting(),
        ThemeSettingsDropdown(),
        SettingsHeader(title: "style".tr()),
        OutlinedIconsSetting(),
        TransactionsListLayoutSetting(),
        NetTotalStyleSetting(),
        ProgressBarStyleSetting(),
        SettingsHeader(title: "animations".tr()),
        AppAnimationSetting(),
        CountingNumberAnimationSetting(),
        AnimatedBudgetBackgroundSetting(),
        SettingsHeader(title: "layout".tr()),
        HeaderHeightSetting(),
        ScrollBehaviorSetting(),
        LeftHandedAccessSetting(),
        SettingsHeader(title: "text".tr()),
        FontPickerSetting(),
        IncreaseTextContrastSetting(),
        FontScaleSetting(),
      ],
    );
  }
}

class TransactionsSettingsPage extends StatelessWidget {
  const TransactionsSettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsSectionPage(
      title: "transactions".tr(),
      child: TransactionsSectionSettings(),
    );
  }
}

/// The transaction groups, then how budget and goal totals read.
class TransactionsSectionSettings extends StatelessWidget {
  const TransactionsSectionSettings({super.key});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TransactionsSettings(),
        SettingsHeader(title: "refunds".tr()),
        LinkedTransactionsSettings(),
        SettingsHeader(title: "budgets-and-goals".tr()),
        BudgetSettings(),
        ObjectiveSettings(),
      ],
    );
  }
}

class LocalizationSettingsPage extends StatelessWidget {
  const LocalizationSettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsSectionPage(
      title: "language-and-formats".tr(),
      child: LocalizationSettings(),
    );
  }
}

/// Language, currency, date and number formats.
class LocalizationSettings extends StatelessWidget {
  const LocalizationSettings({super.key});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SettingsHeader(title: "language".tr()),
        LanguageSetting(),
        RecognizedLanguagesSetting(),
        SettingsHeader(title: "currency".tr()),
        ExchangeRateSettingPage(),
        PrimaryCurrencySetting(),
        SettingsHeader(title: "dates-and-times".tr()),
        DateTimePickerStyleSetting(),
        Time24HourFormatSetting(),
        DateFormatSetting(),
        FirstDayOfWeekSetting(updateHomePage: true),
        SettingsHeader(title: "number-format".tr()),
        NumberPadFormatSetting(),
        NumberFormattingSetting(),
        DecimalPrecisionSetting(),
        PercentagePrecisionSetting(),
      ],
    );
  }
}

class ImportExportSettingsPage extends StatelessWidget {
  const ImportExportSettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsSectionPage(
      title: "import-and-export".tr(),
      child: ImportExportSettings(),
    );
  }
}

/// Spreadsheets, backups, then exports for other apps.
class ImportExportSettings extends StatelessWidget {
  const ImportExportSettings({super.key});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SettingsHeader(title: "spreadsheets".tr()),
        ExportCSV(),
        ImportCSV(),
        SettingsHeader(title: "backups".tr()),
        ExportDB(),
        ExportToCashew(),
        ImportDB(),
        CashewAttachmentsAccess(),
        if (isWebApp)
          AndroidAppOnlySetting(
            title: "data-recovery".tr(),
            icon: _icon(Icons.restore_page_outlined, Icons.restore_page_rounded),
          )
        else
          LocalBackupsSettings(),
        GoogleAccountLoginButton(
          isOutlinedButton: false,
          namesStorage: true,
        ),
        SettingsHeader(title: "external-integrations".tr()),
        ExportExternalToolsSetting(),
      ],
    );
  }
}
