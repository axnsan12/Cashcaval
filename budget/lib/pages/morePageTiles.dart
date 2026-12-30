import 'package:budget/struct/languageMap.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/aboutPage.dart';
import 'package:budget/pages/activityPage.dart';
import 'package:budget/pages/billSplitter.dart';
import 'package:budget/pages/budgetsListPage.dart';
import 'package:budget/pages/calendarPage.dart';
import 'package:budget/pages/creditDebtTransactionsPage.dart';
import 'package:budget/pages/editAssociatedTitlesPage.dart';
import 'package:budget/pages/editBudgetPage.dart';
import 'package:budget/pages/editCategoriesPage.dart';
import 'package:budget/pages/editObjectivesPage.dart';
import 'package:budget/pages/editPeoplePage.dart';
import 'package:budget/pages/editTagsPage.dart';
import 'package:budget/pages/editWalletsPage.dart';
import 'package:budget/pages/external/externalAccountsPage.dart';
import 'package:budget/pages/notificationsPage.dart';
import 'package:budget/pages/objectivesListPage.dart';
import 'package:budget/pages/renameRules/itemRenameRulesPage.dart';
import 'package:budget/pages/renameRules/renameRulesPage.dart';
import 'package:budget/pages/settingsPage.dart';
import 'package:budget/pages/subscriptionsPage.dart';
import 'package:budget/pages/transactionsSearchPage.dart';
import 'package:budget/pages/upcomingOverdueTransactionsPage.dart';
import 'package:budget/pages/walletDetailsPage.dart';
import 'package:budget/struct/morePageEntries.dart';
import 'package:budget/struct/navBarIconsData.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/accountAndBackup.dart';
import 'package:budget/widgets/androidAppOnly.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/feedbackSheet.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/notificationsSettings.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

/// Returns whether the entry [key] can show in this layout. Entries the
/// sidebar already offers drop out with side navigation. Calendar stays in
/// both layouts, since the sidebar has no Calendar entry.
bool isMorePageEntryAvailable(BuildContext context, String key) {
  bool hasSideNavigation = getIsFullScreen(context);
  switch (key) {
    case "morePageTransactions":
      return false;
    case "morePageNotifications":
      return notificationsGlobalEnabled || isWebApp;
    case "morePageSettings":
    case "morePageAllSpending":
    case "morePageGoogleAccountLogin":
    case "morePageSubscriptions":
    case "morePageScheduledTransactions":
    case "morePageGoals":
    case "morePageLoans":
    case "morePageAccountDetails":
    case "morePageBudgetDetails":
    case "morePageExternalAccounts":
    case "morePageBillSplitter":
    case "morePageEditDeleteAndReorderData":
      return hasSideNavigation == false;
  }
  return true;
}

String morePageEntryLabel(String key) =>
    morePageEntryTitleKey(key).tr(namedArgs: {"app": globalAppName});

/// Returns the translation key of the title of the entry [key].
String morePageEntryTitleKey(String key) {
  switch (key) {
    case "morePageSettings":
      return navBarIconsData["settings"]!.labelLong;
    case "morePageAllSpending":
      return navBarIconsData["allSpending"]!.labelLong;
    case "morePageAboutApp":
      return "about-app";
    case "morePageFeedback":
      return "feedback";
    case "morePageFAQ":
      return "faq";
    case "morePageGoogleAccountLogin":
      return "sync-and-backup";
    case "morePageNotifications":
      return navBarIconsData["notifications"]!.label;
    case "morePageCalendar":
      return "calendar";
    case "morePageActivityLog":
      return "activity-log";
    case "morePageSubscriptions":
      return navBarIconsData["subscriptions"]!.label;
    case "morePageScheduledTransactions":
      return navBarIconsData["scheduled"]!.label;
    case "morePageGoals":
      return navBarIconsData["goals"]!.label;
    case "morePageLoans":
      return navBarIconsData["loans"]!.label;
    case "morePageAccountDetails":
      return navBarIconsData["accountDetails"]!.label;
    case "morePageBudgetDetails":
      return navBarIconsData["budgetDetails"]!.label;
    case "morePageTransactions":
      return navBarIconsData["transactions"]!.label;
    case "morePageTransactionSearch":
      return "search";
    case "morePageExternalAccounts":
      return "external-accounts";
    case "morePageBillSplitter":
      return "bill-splitter";
    case "morePageEditDeleteAndReorderData":
      return "edit-data";
    case "morePageTags":
      return "tags";
    case "morePagePeople":
      return "people";
  }
  return key;
}

IconData morePageEntryIcon(String key) {
  bool outlined = appStateSettings["outlinedIcons"] == true;
  switch (key) {
    case "morePageSettings":
      return navBarIconsData["settings"]!.iconData;
    case "morePageAllSpending":
      return navBarIconsData["allSpending"]!.iconData;
    case "morePageAboutApp":
      return navBarIconsData["about"]!.iconData;
    case "morePageFeedback":
      return outlined ? Icons.rate_review_outlined : Icons.rate_review_rounded;
    case "morePageFAQ":
      return outlined ? Icons.live_help_outlined : Icons.live_help_rounded;
    case "morePageGoogleAccountLogin":
      return outlined ? Icons.cloud_sync_outlined : Icons.cloud_sync_rounded;
    case "morePageNotifications":
      return navBarIconsData["notifications"]!.iconData;
    case "morePageCalendar":
      return outlined
          ? Icons.calendar_month_outlined
          : Icons.calendar_month_rounded;
    case "morePageActivityLog":
      return outlined ? Icons.list_alt_outlined : Icons.list_alt_rounded;
    case "morePageSubscriptions":
      return navBarIconsData["subscriptions"]!.iconData;
    case "morePageScheduledTransactions":
      return navBarIconsData["scheduled"]!.iconData;
    case "morePageGoals":
      return navBarIconsData["goals"]!.iconData;
    case "morePageLoans":
      return navBarIconsData["loans"]!.iconData;
    case "morePageAccountDetails":
      return navBarIconsData["accountDetails"]!.iconData;
    case "morePageBudgetDetails":
      return navBarIconsData["budgetDetails"]!.iconData;
    case "morePageTransactions":
      return navBarIconsData["transactions"]!.iconData;
    case "morePageTransactionSearch":
      return outlined ? Icons.search_outlined : Icons.search_rounded;
    case "morePageExternalAccounts":
      return outlined
          ? Icons.account_balance_outlined
          : Icons.account_balance_rounded;
    case "morePageBillSplitter":
      return outlined ? Icons.summarize_outlined : Icons.summarize_rounded;
    case "morePageEditDeleteAndReorderData":
      return outlined ? Icons.edit_note_outlined : Icons.edit_note_rounded;
    case "morePageTags":
      return outlined ? Icons.label_outlined : Icons.label_rounded;
    case "morePagePeople":
      return outlined ? Icons.people_outlined : Icons.people_rounded;
  }
  return Icons.circle_outlined;
}

Widget? morePageEntryPage(String key) {
  switch (key) {
    case "morePageSettings":
      return SettingsPageFramework(key: settingsPageFrameworkStateKey);
    case "morePageAllSpending":
      return WalletDetailsPage(wallet: null);
    case "morePageAboutApp":
      return AboutPage();
    case "morePageNotifications":
      return NotificationsPage();
    case "morePageCalendar":
      return CalendarPage();
    case "morePageActivityLog":
      return ActivityPage();
    case "morePageSubscriptions":
      return SubscriptionsPage();
    case "morePageScheduledTransactions":
      return UpcomingOverdueTransactions(overdueTransactions: null);
    case "morePageGoals":
      return ObjectivesListPage(backButton: true);
    case "morePageLoans":
      return CreditDebtTransactions(isCredit: null);
    case "morePageAccountDetails":
      return EditWalletsPage();
    case "morePageBudgetDetails":
      // Opens the budget list unless budgets are already a tab.
      return appStateSettings["customNavBarShortcut0"] != "budgets" &&
              appStateSettings["customNavBarShortcut1"] != "budgets" &&
              appStateSettings["customNavBarShortcut2"] != "budgets"
          ? BudgetsListPage(enableBackButton: true)
          : EditBudgetPage();
    case "morePageTransactionSearch":
      return TransactionsSearchPage();
    case "morePageExternalAccounts":
      return ExternalAccountsPage();
    case "morePageBillSplitter":
      return BillSplitter();
    case "morePageTags":
      return EditTagsPage();
    case "morePagePeople":
      return EditPeoplePage();
  }
  return null;
}

/// Opens the sheet with the data editors.
void openEditDataSheet(BuildContext context) {
  openBottomSheet(
    context,
    fullSnap: true,
    PopupFramework(
      title: "edit-data".tr(),
      subtitle: "edit-data-description".tr(),
      child: EditDataGrid(),
    ),
  );
}

/// The data editors that are no page of the navigation: merchant names, receipt
/// items, tags and people.
List<({String label, IconData icon, Widget page})> otherDataEditors() {
  bool outlined = appStateSettings["outlinedIcons"] == true;
  return [
    (
      label: "rename-rules-title".tr(),
      icon: outlined ? Icons.storefront_outlined : Icons.storefront_rounded,
      page: RenameRulesPage(),
    ),
    (
      label: "item-rename-rules-title".tr(),
      icon: outlined ? Icons.receipt_long_outlined : Icons.receipt_long_rounded,
      page: ItemRenameRulesPage(),
    ),
    for (String key in const ["morePageTags", "morePagePeople"])
      (
        label: morePageEntryLabel(key),
        icon: morePageEntryIcon(key),
        page: morePageEntryPage(key)!,
      ),
  ];
}

/// Shows the data editors as a grid of tiles: accounts, categories, titles,
/// budgets, goals and long-term loans, three per row, then merchant names,
/// receipt items, tags and people, two per row for their longer names.
class EditDataGrid extends StatelessWidget {
  const EditDataGrid({super.key});

  @override
  Widget build(BuildContext context) {
    Widget tile(String label, IconData icon, Widget page) => Expanded(
          child: SettingsContainerOpenPage(
            isOutlinedColumn: true,
            openPage: page,
            title: label,
            icon: icon,
            isOutlined: true,
          ),
        );
    var others = otherDataEditors();
    Widget navBarTile(String key, Widget page) => tile(
        navBarIconsData[key]!.label.tr(), navBarIconsData[key]!.iconData, page);
    return Column(
      children: [
        Row(children: [
          navBarTile("accountDetails", EditWalletsPage()),
          navBarTile("categoriesDetails", EditCategoriesPage()),
          navBarTile("titlesDetails", EditAssociatedTitlesPage()),
        ]),
        Row(children: [
          navBarTile("budgetDetails", EditBudgetPage()),
          navBarTile("goals", EditObjectivesPage(objectiveType: ObjectiveType.goal)),
          tile("long-term-loans".tr(), navBarIconsData["loans"]!.iconData,
              EditObjectivesPage(objectiveType: ObjectiveType.loan)),
        ]),
        for (int i = 0; i < others.length; i += 2)
          Row(children: [
            for (var editor in others.skip(i).take(2))
              tile(editor.label, editor.icon, editor.page),
          ]),
      ],
    );
  }
}

/// Builds the tile of the entry [key] in the More page's normal mode.
Widget morePageEntryTile(BuildContext context, String key) {
  bool wide = wideMorePageEntries.contains(key);
  String? description;
  if (appStateSettings["showExtraInfoText"] != false) {
    if (key == "morePageSettings")
      description = "settings-and-customization-description".tr();
    if (key == "morePageAllSpending")
      description = "all-spending-description".tr();
    if (key == "morePageEditDeleteAndReorderData")
      description = "edit-data-description".tr();
  }
  if (key == "morePageGoogleAccountLogin")
    return GoogleAccountLoginButton(key: settingsGoogleAccountLoginButtonKey);
  if (key == "morePageNotifications" && isWebApp)
    return Padding(
      padding: EdgeInsetsDirectional.symmetric(vertical: 5, horizontal: 4),
      child: AndroidAppOnlySetting(
        title: morePageEntryLabel(key),
        icon: morePageEntryIcon(key),
        isOutlined: true,
      ),
    );
  Widget? page = morePageEntryPage(key);
  if (page != null)
    return SettingsContainerOpenPage(
      openPage: page,
      title: morePageEntryLabel(key),
      icon: morePageEntryIcon(key),
      description: description,
      isOutlined: true,
      isWideOutlined: wide,
    );
  return Padding(
    padding: EdgeInsetsDirectional.symmetric(vertical: 5, horizontal: 4),
    child: SettingsContainer(
      onTap: () => openMorePageEntry(context, key),
      title: morePageEntryLabel(key),
      icon: morePageEntryIcon(key),
      description: description,
      isOutlined: true,
      isWideOutlined: wide,
    ),
  );
}

/// Opens an entry of the More page that has no page ([morePageEntryPage]).
void openMorePageEntry(BuildContext context, String key) {
  switch (key) {
    case "morePageFeedback":
      openBottomSheet(context, const FeedbackSheet(), fullSnap: true);
      break;
    case "morePageFAQ":
      openUrl("https://cashcaval.cvjd.me/faq.html");
      break;
    case "morePageEditDeleteAndReorderData":
      openEditDataSheet(context);
      break;
  }
}
