import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/addBudgetPage.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/editBudgetPage.dart';
import 'package:budget/pages/homePage/homeExternalSettings.dart';
import 'package:budget/pages/homePage/homePageAllSpendingSummary.dart';
import 'package:budget/pages/homePage/homePageBudgets.dart';
import 'package:budget/pages/homePage/homePageCreditDebts.dart';
import 'package:budget/pages/homePage/homePageHeatmap.dart';
import 'package:budget/pages/homePage/homePageLineGraph.dart';
import 'package:budget/pages/homePage/homePageNetWorth.dart';
import 'package:budget/pages/homePage/homePageObjectives.dart';
import 'package:budget/pages/homePage/homePageUpcomingTransactions.dart';
import 'package:budget/pages/homePage/homePageWalletSwitcher.dart';
import 'package:budget/pages/pinnedTransactionsPage.dart';
import 'package:budget/pages/settingsPage.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/modified/reorderable_list.dart';
import 'package:budget/struct/navBarIconsData.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/editRowEntry.dart';
import 'package:budget/widgets/incomeExpenseTabSelector.dart';
import 'package:budget/widgets/listItem.dart';
import 'package:budget/widgets/moreIcons.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/navigationSidebar.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/outlinedButtonStacked.dart';
import 'package:budget/widgets/radioItems.dart';
import 'package:budget/widgets/settingHighlight.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/cupertino.dart' hide SliverReorderableList;
import 'package:flutter/material.dart' hide SliverReorderableList;
import 'package:flutter/services.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/functions.dart';
import 'package:material_symbols_icons/material_symbols_icons.dart';

// We need to refresh the home page when this route is popped

class EditHomePageItem {
  final IconData icon;
  final String name;
  bool isEnabled;
  // Writes the section's show setting.
  final Function(bool value) onSwitched;
  final Function()? onTap;
  List<Widget>? extraWidgetsBelow;

  EditHomePageItem({
    required this.icon,
    required this.name,
    required this.isEnabled,
    required this.onSwitched,
    this.onTap,
    this.extraWidgetsBelow,
  });
}

class EditHomePage extends StatefulWidget {
  const EditHomePage({super.key});

  @override
  State<EditHomePage> createState() => _EditHomePageState();
}

class _EditHomePageState extends State<EditHomePage> {
  bool dragDownToDismissEnabled = true;
  int currentReorder = -1;

  Map<String, EditHomePageItem> editHomePageItems = {};
  // The stored order: enabled and disabled sections, and the panel markers.
  List<String> keyOrder = [];

  @override
  void initState() {
    Future.delayed(Duration.zero, () async {
      setState(() {
        editHomePageItems = {
          "wallets": EditHomePageItem(
            icon: appStateSettings["outlinedIcons"]
                ? Icons.account_balance_wallet_outlined
                : Icons.account_balance_wallet_rounded,
            name: "accounts".tr(),
            isEnabled:
                isHomeScreenSectionEnabled(context, "showWalletSwitcher"),
            onSwitched: (value) {
              switchHomeScreenSection(context, "showWalletSwitcher", value);
            },
            onTap: () {
              openBottomSheet(
                context,
                EditHomePagePinnedWalletsPopup(
                  homePageWidgetDisplay: HomePageWidgetDisplay.WalletSwitcher,
                  showCyclePicker: true,
                ),
                useCustomController: true,
              );
            },
          ),
          "reviewQueue": EditHomePageItem(
            icon: appStateSettings["outlinedIcons"]
                ? Icons.fact_check_outlined
                : Icons.fact_check_rounded,
            name: "review-queue".tr(),
            isEnabled: isHomeScreenSectionEnabled(context, "showReviewQueue"),
            onSwitched: (value) {
              switchHomeScreenSection(context, "showReviewQueue", value);
            },
            onTap: () => openReviewQueueHomeSettings(context),
          ),
          "pinnedTransactions": EditHomePageItem(
            icon: pinIcon(),
            name: "pinned-transactions".tr(),
            isEnabled:
                isHomeScreenSectionEnabled(context, "showPinnedTransactions"),
            onSwitched: (value) {
              switchHomeScreenSection(context, "showPinnedTransactions", value);
            },
            onTap: () {
              pushRoute(context, PinnedTransactionsPage());
            },
          ),
          "walletsList": EditHomePageItem(
            icon: appStateSettings["outlinedIcons"]
                ? Icons.format_list_bulleted_outlined
                : Icons.format_list_bulleted_rounded,
            name: "accounts-list".tr(),
            isEnabled: isHomeScreenSectionEnabled(context, "showWalletList"),
            onSwitched: (value) {
              switchHomeScreenSection(context, "showWalletList", value);
            },
            onTap: () {
              openBottomSheet(
                context,
                EditHomePagePinnedWalletsPopup(
                  homePageWidgetDisplay: HomePageWidgetDisplay.WalletList,
                  showCyclePicker: true,
                ),
                useCustomController: true,
              );
            },
          ),
          "externalAccounts": EditHomePageItem(
            icon: appStateSettings["outlinedIcons"]
                ? Icons.account_balance_outlined
                : Icons.account_balance_rounded,
            name: "external-accounts".tr(),
            isEnabled:
                isHomeScreenSectionEnabled(context, "showExternalAccounts"),
            onSwitched: (value) {
              switchHomeScreenSection(context, "showExternalAccounts", value);
            },
            onTap: () => openShadowAccountsHomeSettings(context),
          ),
          "budgets": EditHomePageItem(
            icon: appStateSettings["outlinedIcons"]
                ? Icons.donut_small_outlined
                : MoreIcons.chart_pie,
            name: "budgets".tr(),
            isEnabled: isHomeScreenSectionEnabled(context, "showPinnedBudgets"),
            onSwitched: (value) {
              switchHomeScreenSection(context, "showPinnedBudgets", value);
            },
            onTap: () {
              openBottomSheet(
                context,
                EditHomePagePinnedBudgetsPopup(
                  showBudgetsTotalLabelSetting: true,
                ),
                useCustomController: true,
              );
            },
          ),
          "objectives": EditHomePageItem(
            icon: appStateSettings["outlinedIcons"]
                ? Icons.savings_outlined
                : Icons.savings_rounded,
            name: "goals".tr(),
            isEnabled: isHomeScreenSectionEnabled(context, "showObjectives"),
            onSwitched: (value) {
              switchHomeScreenSection(context, "showObjectives", value);
            },
            onTap: () async {
              openBottomSheet(
                context,
                EditHomePagePinnedGoalsPopup(
                    showGoalsTotalLabelSetting: true,
                    objectiveType: ObjectiveType.goal),
                useCustomController: true,
              );
            },
          ),
          "overdueUpcoming": EditHomePageItem(
            icon: getTransactionTypeIcon(TransactionSpecialType.subscription),
            name: "overdue-and-upcoming".tr(),
            isEnabled:
                isHomeScreenSectionEnabled(context, "showOverdueUpcoming"),
            onSwitched: (value) {
              switchHomeScreenSection(context, "showOverdueUpcoming", value);
            },
            onTap: () async {
              openOverdueUpcomingSettings(context);
            },
          ),
          "creditDebts": EditHomePageItem(
            icon: getTransactionTypeIcon(TransactionSpecialType.credit),
            // name: "lent-and-borrowed".tr(),
            name: "loans".tr(),
            isEnabled: isHomeScreenSectionEnabled(context, "showCreditDebt"),
            onSwitched: (value) {
              switchHomeScreenSection(context, "showCreditDebt", value);
            },
            onTap: () async {
              openCreditDebtsSettings(context);
            },
          ),
          "objectiveLoans": EditHomePageItem(
            icon: appStateSettings["outlinedIcons"]
                ? Icons.av_timer_outlined
                : Icons.av_timer_rounded,
            name: "long-term-loans".tr(),
            isEnabled:
                isHomeScreenSectionEnabled(context, "showObjectiveLoans"),
            onSwitched: (value) {
              switchHomeScreenSection(context, "showObjectiveLoans", value);
            },
            onTap: () async {
              openBottomSheet(
                context,
                EditHomePagePinnedGoalsPopup(
                  showGoalsTotalLabelSetting: true,
                  objectiveType: ObjectiveType.loan,
                ),
                useCustomController: true,
              );
            },
          ),
          "allSpendingSummary": EditHomePageItem(
            icon: appStateSettings["outlinedIcons"]
                ? Icons.swap_vert_outlined
                : Icons.swap_vert_rounded,
            name: "income-and-expenses".tr(),
            isEnabled:
                isHomeScreenSectionEnabled(context, "showAllSpendingSummary"),
            onSwitched: (value) {
              switchHomeScreenSection(context, "showAllSpendingSummary", value);
            },
            onTap: () async {
              await openAllSpendingSettings(context);
            },
          ),
          "netWorth": EditHomePageItem(
            icon: appStateSettings["outlinedIcons"]
                ? Icons.area_chart_outlined
                : Icons.area_chart_rounded,
            name: "net-worth".tr(),
            isEnabled: isHomeScreenSectionEnabled(context, "showNetWorth"),
            onSwitched: (value) {
              switchHomeScreenSection(context, "showNetWorth", value);
            },
            extraWidgetsBelow: [],
            onTap: () async {
              await openNetWorthSettings(context);
            },
          ),
          "spendingGraph": EditHomePageItem(
            icon: appStateSettings["outlinedIcons"]
                ? Icons.insights_outlined
                : Icons.insights_rounded,
            name: "spending-graph".tr(),
            isEnabled: isHomeScreenSectionEnabled(context, "showSpendingGraph"),
            onSwitched: (value) {
              switchHomeScreenSection(context, "showSpendingGraph", value);
            },
            extraWidgetsBelow: [],
            onTap: () async {
              await openLineGraphHomePageBottomSheetSettings(context);
            },
          ),
          "pieChart": EditHomePageItem(
            icon: appStateSettings["outlinedIcons"]
                ? Icons.pie_chart_outline
                : Icons.pie_chart_rounded,
            name: "pie-chart".tr(),
            isEnabled: isHomeScreenSectionEnabled(context, "showPieChart"),
            onSwitched: (value) {
              switchHomeScreenSection(context, "showPieChart", value);
            },
            extraWidgetsBelow: [],
            onTap: () {
              openPieChartHomePageBottomSheetSettings(context);
            },
          ),
          "stackedBarGraph": EditHomePageItem(
            icon: appStateSettings["outlinedIcons"]
                ? Icons.align_horizontal_left_outlined
                : Icons.align_horizontal_left_rounded,
            name: "stacked-bar-graph".tr(),
            isEnabled:
                isHomeScreenSectionEnabled(context, "showStackedBarGraph"),
            onSwitched: (value) {
              switchHomeScreenSection(context, "showStackedBarGraph", value);
            },
            extraWidgetsBelow: [],
            onTap: () {
              openStackedBarGraphHomePageBottomSheetSettings(context);
            },
          ),
          "heatMap": EditHomePageItem(
            icon: appStateSettings["outlinedIcons"]
                ? Icons.grid_on_outlined
                : Icons.grid_on_rounded,
            name: "heat-map".tr(),
            isEnabled: isHomeScreenSectionEnabled(context, "showHeatMap"),
            onSwitched: (value) {
              switchHomeScreenSection(context, "showHeatMap", value);
            },
            extraWidgetsBelow: [],
            onTap: () {
              openHeatMapHomePageBottomSheetSettings(context);
            },
          ),
          "transactionsList": EditHomePageItem(
            icon: navBarIconsData["transactions"]!.iconData,
            name: "transactions-list".tr(),
            isEnabled:
                isHomeScreenSectionEnabled(context, "showTransactionsList"),
            onSwitched: (value) {
              switchHomeScreenSection(context, "showTransactionsList", value);
            },
            extraWidgetsBelow: [],
            onTap: () {
              openTransactionsListHomePageBottomSheetSettings(context);
            },
          ),
        };
        keyOrder = List<String>.from(
            appStateSettings[getHomePageOrderSettingsKey(context)]
                .map((element) => element.toString()));
      });
    });
    super.initState();
  }

  // Flips the section's show setting. The section keeps its place in the stored order, so it moves
  // between the two lists and comes back where it was.
  void toggleSection(String key) {
    EditHomePageItem? item = editHomePageItems[key];
    if (item == null) return;
    item.onSwitched(!item.isEnabled);
    setState(() {
      item.isEnabled = !item.isEnabled;
    });
  }

  @override
  Widget build(BuildContext context) {
    ({List<String> enabled, List<String> disabled}) sections =
        splitHomePageOrder(
            keyOrder, (key) => editHomePageItems[key]?.isEnabled ?? false);
    List<String> enabledKeys = sections.enabled;
    List<String> disabledKeys = [
      for (String key in sections.disabled)
        if (editHomePageItems[key] != null) key
    ];
    return WillPopScope(
      onWillPop: () async {
        // We need to refresh the home page when this route is popped
        homePageStateKey.currentState?.refreshState();
        return true;
      },
      child: PageFramework(
        horizontalPaddingConstrained: true,
        dragDownToDismiss: true,
        dragDownToDismissEnabled: dragDownToDismissEnabled,
        title: "edit-home".tr(),
        subtitle: appStateSettings["showExtraInfoText"] == false
            ? null
            : Padding(
                padding: const EdgeInsetsDirectional.only(bottom: 5),
                child: TextFont(
                  text: "tap-each-section-to-customize".tr(),
                  fontSize: 17,
                  maxLines: 2,
                ),
              ),
        addExtraPaddingAfterCenteredSubtitle:
            appStateSettings["showExtraInfoText"] == false ? null : 5,
        subtitleAlignment: AlignmentDirectional.bottomStart,
        subtitleSize:
            appStateSettings["showExtraInfoText"] == false ? null : 10,
        slivers: [
          if (enableDoubleColumn(context))
            SliverToBoxAdapter(
              child: PanelSectionSeparator(
                orderKey: "ORDER:CENTER",
              ),
            ),
          // The banner row is always first: it has options but no add or remove button, and it
          // does not move.
          SliverToBoxAdapter(
            child: HomePageEditRowEntry(
              canReorder: false,
              text: "homepage-banner".tr(),
              iconData: appStateSettings["outlinedIcons"]
                  ? Icons.web_asset_outlined
                  : Icons.web_asset_rounded,
              currentReorder: false,
              onTap: () => openHomePageBannerSettings(context),
              extraWidgetsBelow: null,
              index: 0,
            ),
          ),
          SliverReorderableList(
            onReorderStart: (index) {
              HapticFeedback.heavyImpact();
              setState(() {
                dragDownToDismissEnabled = false;
                currentReorder = index;
              });
            },
            onReorderEnd: (_) {
              setState(() {
                dragDownToDismissEnabled = true;
                currentReorder = -1;
              });
            },
            itemBuilder: (context, index) {
              if (enabledKeys.length <= index)
                return Container(
                  key: ValueKey(index),
                );
              String key = enabledKeys[index];

              if (["ORDER:LEFT", "ORDER:RIGHT"].contains(key)) {
                return PanelSectionSeparator(
                  orderKey: key,
                  key: ValueKey(key),
                );
              }

              if (editHomePageItems[key] == null)
                return Container(
                  key: ValueKey(index),
                );

              return HomePageEditRowEntry(
                key: ValueKey(key),
                text: editHomePageItems[key]!.name,
                iconData: editHomePageItems[key]!.icon,
                isEnabled: true,
                onToggle: () => toggleSection(key),
                canReorder: true,
                currentReorder: currentReorder != -1 && currentReorder != index,
                onTap: editHomePageItems[key]?.onTap,
                extraWidgetsBelow: editHomePageItems[key]?.extraWidgetsBelow,
                index: index,
              );
            },
            itemCount: enabledKeys.length,
            onReorder: (oldIndex, newIndex) async {
              List<String> reorderedKeys = [...enabledKeys];
              if (oldIndex < newIndex) {
                newIndex -= 1;
              }
              final String item = reorderedKeys.removeAt(oldIndex);
              reorderedKeys.insert(newIndex, item);
              setState(() {
                keyOrder = mergeHomePageOrder(keyOrder, reorderedKeys);
              });
              updateSettings(getHomePageOrderSettingsKey(context), keyOrder,
                  pagesNeedingRefresh: [], updateGlobalState: false);
              return true;
            },
          ),
          // The sections removed from Home, in their stored order. A plus brings one back to its
          // place in the list above.
          if (disabledKeys.isNotEmpty)
            SliverToBoxAdapter(
              child: Column(
                children: [
                  HorizontalBreak(
                    padding: EdgeInsetsDirectional.symmetric(
                        horizontal: 20, vertical: 15),
                  ),
                  for (String key in disabledKeys)
                    HomePageEditRowEntry(
                      key: ValueKey(key),
                      text: editHomePageItems[key]!.name,
                      iconData: editHomePageItems[key]!.icon,
                      isEnabled: false,
                      onToggle: () => toggleSection(key),
                      canReorder: false,
                      currentReorder: currentReorder != -1,
                      onTap: editHomePageItems[key]?.onTap,
                      extraWidgetsBelow:
                          editHomePageItems[key]?.extraWidgetsBelow,
                      index: 0,
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class HomePageEditRowEntry extends StatelessWidget {
  const HomePageEditRowEntry({
    super.key,
    required this.currentReorder,
    required this.canReorder,
    required this.iconData,
    required this.text,
    required this.extraWidgetsBelow,
    required this.index,
    required this.onTap,
    this.isEnabled,
    this.onToggle,
  });
  final bool currentReorder;
  final bool canReorder;
  // Shows a remove button while true, and an add button without a drag handle while false. Null
  // shows neither button.
  final bool? isEnabled;
  final VoidCallback? onToggle;
  final IconData iconData;
  final String text;
  final List<Widget>? extraWidgetsBelow;
  final int index;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) {
    return SettingHighlightTarget(title: text, child: buildRow(context));
  }

  Widget buildRow(BuildContext context) {
    return EditRowEntry(
      canReorder: canReorder,
      hideReorder: isEnabled == false,
      key: ValueKey(key),
      currentReorder: currentReorder,
      padding:
          EdgeInsetsDirectional.only(start: 18, end: 0, top: 16, bottom: 16),
      extraWidget: isEnabled == null
          ? null
          : Padding(
              padding: EdgeInsetsDirectional.only(
                  start: 2, end: isEnabled == false ? 8 : 0),
              child: HomePageSectionToggleButton(
                isEnabled: isEnabled!,
                onPressed: onToggle,
              ),
            ),
      content: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(
            iconData,
            color: Theme.of(context).colorScheme.primary,
          ),
          SizedBox(width: 13),
          Expanded(
            child: TextFont(
              text: text,
              fontWeight: FontWeight.bold,
              fontSize: 17,
              maxLines: 5,
            ),
          ),
        ],
      ),
      hasMoreOptionsIcon: onTap != null,
      extraWidgetsBelow: extraWidgetsBelow,
      canDelete: false,
      index: index,
      onTap: onTap ?? onToggle,
      openPage: Container(),
    );
  }
}

// The round button that removes a section from Home (red minus) or adds it back (green plus).
class HomePageSectionToggleButton extends StatelessWidget {
  const HomePageSectionToggleButton(
      {required this.isEnabled, required this.onPressed, super.key});
  final bool isEnabled;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: isEnabled ? "hide-from-home".tr() : "show-on-home".tr(),
      onPressed: onPressed,
      visualDensity: VisualDensity.compact,
      icon: Icon(
        isEnabled ? Icons.remove_circle_rounded : Icons.add_circle_rounded,
        color: isEnabled
            ? getColor(context, "expenseAmount")
            : getColor(context, "incomeAmount"),
        size: 27,
      ),
    );
  }
}

class PanelSectionSeparator extends StatelessWidget {
  const PanelSectionSeparator({required this.orderKey, super.key});
  final String orderKey;
  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(
          start: 15, end: 15, top: 20, bottom: 10),
      child: Row(
        children: [
          if (orderKey == "ORDER:LEFT")
            TextFont(
              text: "left-panel".tr(),
              fontSize: 16,
              textAlign: TextAlign.start,
            ),
          Expanded(
              child: HorizontalBreak(
            padding: const EdgeInsetsDirectional.all(15),
          )),
          if (orderKey == "ORDER:CENTER")
            TextFont(
              text: "top-center".tr(),
              fontSize: 16,
              textAlign: TextAlign.end,
            ),
          if (orderKey == "ORDER:CENTER")
            Expanded(
                child: HorizontalBreak(
              padding: const EdgeInsetsDirectional.all(15),
            )),
          if (orderKey == "ORDER:RIGHT")
            TextFont(
              text: "right-panel".tr(),
              fontSize: 16,
              textAlign: TextAlign.end,
            ),
        ],
      ),
    );
  }
}

Future openTransactionsListHomePageBottomSheetSettings(
    BuildContext context) async {
  await openBottomSheet(
    context,
    TransactionsListHomePageBottomSheetSettings(),
  );
}

class TransactionsListHomePageBottomSheetSettings extends StatefulWidget {
  const TransactionsListHomePageBottomSheetSettings({super.key});

  @override
  State<TransactionsListHomePageBottomSheetSettings> createState() =>
      _TransactionsListHomePageBottomSheetSettingsState();
}

class _TransactionsListHomePageBottomSheetSettingsState
    extends State<TransactionsListHomePageBottomSheetSettings> {
  int futureTransactionDaysHomePage =
      appStateSettings["futureTransactionDaysHomePage"];
  @override
  Widget build(BuildContext context) {
    return PopupFramework(
      title: "transaction-list".tr(),
      subtitle: "transaction-list-home-description".tr() +
          " " +
          "and-any-transactions".tr() +
          " " +
          futureTransactionDaysHomePage.toString() +
          " " +
          (futureTransactionDaysHomePage == 1
              ? "day-ahead".tr()
              : "days-ahead".tr()),
      hasPadding: false,
      child: Column(
        children: [
          SettingsContainerDropdown(
            items: ["0", "1", "4", "7", "14"],
            onChanged: (value) {
              updateSettings("futureTransactionDaysHomePage", int.parse(value),
                  pagesNeedingRefresh: [], updateGlobalState: false);
              setState(() {
                futureTransactionDaysHomePage = int.parse(value);
              });
            },
            initial:
                appStateSettings["futureTransactionDaysHomePage"].toString(),
            title: "future-transaction-days".tr(),
            description: "future-transaction-days-description".tr(),
            icon: appStateSettings["outlinedIcons"]
                ? Symbols.event_upcoming_sharp
                : Symbols.event_upcoming_rounded,
          ),
          SizedBox(height: 10),
        ],
      ),
    );
  }
}

/// Opens the Stacked Bar Graph sheet: the accounts and period of the home
/// section, and whether it counts only expenses and income.
Future openStackedBarGraphHomePageBottomSheetSettings(
    BuildContext context) async {
  await openBottomSheet(
    context,
    PopupFramework(
      title: "stacked-bar-graph".tr(),
      subtitle: "applies-to-homepage".tr(),
      child: Column(
        children: [
          WalletPickerPeriodCycle(
            allWalletsSettingKey: "stackedBarGraphAllWallets",
            cycleSettingsExtension: "StackedBarGraph",
            homePageWidgetDisplay: HomePageWidgetDisplay.StackedBarGraph,
          ),
          HorizontalBreakAbove(
            padding: EdgeInsetsDirectional.symmetric(vertical: 15),
            child: IncomeAndExpenseOnlyPicker(
              initialValue:
                  appStateSettings["stackedBarGraphIncomeAndExpenseOnly"] ==
                      true,
              onChanged: (value) {
                updateSettings("stackedBarGraphIncomeAndExpenseOnly", value,
                    updateGlobalState: false);
              },
            ),
          ),
          SizedBox(height: 10),
        ],
      ),
    ),
  );
}

Future openPieChartHomePageBottomSheetSettings(BuildContext context) async {
  await openBottomSheet(
    context,
    PopupFramework(
      title: "pie-chart".tr(),
      subtitle: "applies-to-homepage".tr(),
      child: Column(
        children: [
          WalletPickerPeriodCycle(
            allWalletsSettingKey: "pieChartAllWallets",
            cycleSettingsExtension: "PieChart",
            homePageWidgetDisplay: HomePageWidgetDisplay.PieChart,
          ),
          HorizontalBreakAbove(
            padding: EdgeInsetsDirectional.symmetric(vertical: 15),
            child: IncomeAndExpenseOnlyPicker(
              initialValue:
                  appStateSettings["pieChartIncomeAndExpenseOnly"] == true,
              onChanged: (value) {
                updateSettings("pieChartIncomeAndExpenseOnly", value,
                    updateGlobalState: false);
              },
            ),
          ),
          SizedBox(height: 10),
        ],
      ),
      // Column(
      //   children: [
      //     RadioItems(
      //       items: <String>[
      //         "outgoing",
      //         "incoming",
      //       ],
      //       displayFilter: (type) {
      //         return type.toString().tr();
      //       },
      //       initial: appStateSettings["pieChartTotal"],
      //       onChanged: (type) async {
      //         updateSettings("pieChartTotal", type, updateGlobalState: false);
      //         popRoute(context, );
      //       },
      //     ),
      //     Padding(
      //       padding: const EdgeInsetsDirectional.only(top: 5),
      //       child: HorizontalBreakAbove(
      //         enabled: true,
      //         child: PeriodCyclePicker(
      //           cycleSettingsExtension: "PieChart",
      //         ),
      //       ),
      //     ),
      //   ],
      // ),
    ),
  );
}

Future openLineGraphHomePageBottomSheetSettings(BuildContext context) async {
  List<Budget> allBudgets = await database.getAllBudgets();
  await openBottomSheet(
    context,
    PopupFramework(
      title: "spending-graph".tr(),
      child: HomePageLineGraphSettings(allBudgets: allBudgets),
    ),
  );
}

// Switches the home line graph between all transactions, over a period and a choice of accounts,
// and the line graph of one budget.
class HomePageLineGraphSettings extends StatefulWidget {
  const HomePageLineGraphSettings({required this.allBudgets, super.key});
  final List<Budget> allBudgets;

  @override
  State<HomePageLineGraphSettings> createState() =>
      _HomePageLineGraphSettingsState();
}

class _HomePageLineGraphSettingsState extends State<HomePageLineGraphSettings> {
  late bool budgetTab = lineGraphShowsBudget(appStateSettings);

  bool referenceBudgetExists() => widget.allBudgets.any((budget) =>
      budget.budgetPk == appStateSettings["lineGraphReferenceBudgetPk"]);

  void selectTab(bool selectedBudgetTab) {
    setState(() {
      budgetTab = selectedBudgetTab;
    });
    // The budget tab takes effect at once only when its budget still exists; otherwise the graph
    // changes when a budget is picked.
    if (selectedBudgetTab == false) {
      updateSettings(
          "lineGraphDisplayType", LineGraphDisplay.Default30Days.index,
          updateGlobalState: false);
    } else if (referenceBudgetExists()) {
      updateSettings("lineGraphDisplayType", LineGraphDisplay.Budget.index,
          updateGlobalState: false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        IncomeExpenseTabSelector(
          hasBorderRadius: true,
          onTabChanged: selectTab,
          initialTabIsIncome: budgetTab,
          showIcons: false,
          expenseLabel: "all-transactions".tr(),
          incomeLabel: "budget".tr(),
          expenseCustomIcon: Icon(
            appStateSettings["outlinedIcons"]
                ? Icons.receipt_long_outlined
                : Icons.receipt_long_rounded,
          ),
          incomeCustomIcon: Icon(
            appStateSettings["outlinedIcons"]
                ? Icons.donut_small_outlined
                : MoreIcons.chart_pie,
          ),
        ),
        HorizontalBreak(padding: EdgeInsetsDirectional.symmetric(vertical: 15)),
        if (budgetTab == false)
          WalletPickerPeriodCycle(
            allWalletsSettingKey: "lineGraphAllWallets",
            cycleSettingsExtension: "LineGraph",
            homePageWidgetDisplay: HomePageWidgetDisplay.LineGraph,
          ),
        if (budgetTab && widget.allBudgets.isEmpty)
          NoResultsCreate(
            message: "no-budgets-found".tr(),
            buttonLabel: "create-budget".tr(),
            route: AddBudgetPage(
              routesToPopAfterDelete: RoutesToPopAfterDelete.None,
            ),
          ),
        if (budgetTab && widget.allBudgets.isNotEmpty)
          RadioItems<String?>(
            ifNullSelectNone: true,
            items: [
              for (Budget budget in widget.allBudgets) budget.budgetPk
            ],
            initial: lineGraphShowsBudget(appStateSettings) &&
                    referenceBudgetExists()
                ? appStateSettings["lineGraphReferenceBudgetPk"].toString()
                : null,
            colorFilter: (budgetPk) {
              for (Budget budget in widget.allBudgets)
                if (budget.budgetPk == budgetPk) {
                  return dynamicPastel(
                    context,
                    lightenPastel(
                      HexColor(
                        budget.colour,
                        defaultColor: Theme.of(context).colorScheme.primary,
                      ),
                      amount: 0.2,
                    ),
                    amount: 0.1,
                  );
                }
              return null;
            },
            displayFilter: (budgetPk) {
              for (Budget budget in widget.allBudgets)
                if (budget.budgetPk == budgetPk) return budget.name;
              return "";
            },
            onChanged: (budgetPk) {
              updateSettings("lineGraphReferenceBudgetPk", budgetPk,
                  updateGlobalState: false);
              updateSettings(
                  "lineGraphDisplayType", LineGraphDisplay.Budget.index,
                  updateGlobalState: false);
              popRoute(context);
            },
          ),
        SizedBox(height: 10),
      ],
    );
  }
}

Future openHeatMapHomePageBottomSheetSettings(BuildContext context) async {
  await openBottomSheet(
    context,
    HomePageHeatMapSettings(),
  );
}

class IncomeAndExpenseOnlyPicker extends StatefulWidget {
  const IncomeAndExpenseOnlyPicker(
      {required this.initialValue, required this.onChanged, super.key});
  final bool initialValue;
  final Function(bool) onChanged;
  @override
  State<IncomeAndExpenseOnlyPicker> createState() =>
      _IncomeAndExpenseOnlyPickerState();
}

class _IncomeAndExpenseOnlyPickerState
    extends State<IncomeAndExpenseOnlyPicker> {
  late bool pieChartIncomeAndExpenseOnly = widget.initialValue;
  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Row(
          children: [
            Expanded(
              child: AnimatedOpacity(
                duration: Duration(milliseconds: 500),
                opacity: pieChartIncomeAndExpenseOnly ? 1 : 0.5,
                child: OutlinedButtonStacked(
                  filled: pieChartIncomeAndExpenseOnly,
                  alignStart: true,
                  alignBeside: true,
                  afterWidget: Column(
                    mainAxisAlignment: MainAxisAlignment.start,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ListItem(
                        "only-expense-income-description-1".tr(),
                      ),
                      ListItem(
                        "only-expense-income-description-2".tr(),
                      ),
                    ],
                  ),
                  text: "only-expense-income".tr(),
                  padding: EdgeInsetsDirectional.only(
                      start: 20, end: 15, top: 15, bottom: 15),
                  iconData: null,
                  onTap: () {
                    widget.onChanged(!pieChartIncomeAndExpenseOnly);
                    setState(() {
                      pieChartIncomeAndExpenseOnly =
                          !pieChartIncomeAndExpenseOnly;
                    });
                  },
                ),
              ),
            ),
          ],
        ),
        SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: AnimatedOpacity(
                duration: Duration(milliseconds: 500),
                opacity: !pieChartIncomeAndExpenseOnly ? 1 : 0.5,
                child: OutlinedButtonStacked(
                  filled: !pieChartIncomeAndExpenseOnly,
                  alignStart: true,
                  alignBeside: true,
                  afterWidget: Column(
                    mainAxisAlignment: MainAxisAlignment.start,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ListItem(
                        "all-outgoing-incoming-description-1".tr(),
                      ),
                      ListItem(
                        "all-outgoing-incoming-description-2".tr(),
                      ),
                    ],
                  ),
                  text: "all-outgoing-incoming".tr(),
                  padding: EdgeInsetsDirectional.only(
                      start: 20, end: 15, top: 15, bottom: 15),
                  iconData: null,
                  onTap: () {
                    widget.onChanged(!pieChartIncomeAndExpenseOnly);
                    setState(() {
                      pieChartIncomeAndExpenseOnly =
                          !pieChartIncomeAndExpenseOnly;
                    });
                  },
                ),
              ),
            )
          ],
        )
      ],
    );
  }
}

Future openHomePageBannerSettings(BuildContext context) {
  return openBottomSheet(
    context,
    PopupFramework(
      title: "homepage-banner".tr(),
      hasPadding: false,
      child: HomePageBannerSettings(),
    ),
  );
}

// The options above Home's sections: the overdue banner (H3), the one of the balance checks, the
// space above the title, the greeting and the name.
class HomePageBannerSettings extends StatelessWidget {
  const HomePageBannerSettings({super.key});

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        SettingsContainerSwitch(
          title: "overdue-banner-setting".tr(),
          description: "overdue-banner-setting-description".tr(),
          icon: appStateSettings["outlinedIcons"]
              ? Icons.event_busy_outlined
              : Icons.event_busy_rounded,
          onSwitched: (value) {
            updateSettings("showOverdueTransactionsWarning", value,
                updateGlobalState: false, pagesNeedingRefresh: [0]);
          },
          initialValue: appStateSettings["showOverdueTransactionsWarning"],
        ),
        SettingsContainerSwitch(
          title: "balance-checks-banner-setting".tr(),
          description: "balance-checks-banner-setting-description".tr(),
          icon: appStateSettings["outlinedIcons"]
              ? Icons.account_balance_outlined
              : Icons.account_balance_rounded,
          onSwitched: (value) {
            updateSettings("showBalanceChecksBanner", value,
                updateGlobalState: false, pagesNeedingRefresh: [0]);
          },
          initialValue: appStateSettings["showBalanceChecksBanner"],
        ),
        PopupPadding(
          child: HorizontalBreak(padding: EdgeInsetsDirectional.symmetric(vertical: 8)),
        ),
        // Cashew's Empty Vertical Spacing. The tall banner moves the title and the sections down.
        SettingsContainerSwitch(
          title: "extra-top-space".tr(),
          description: "extra-top-space-description".tr(),
          icon: appStateSettings["outlinedIcons"]
              ? Icons.height_outlined
              : Icons.height_rounded,
          onSwitched: (value) {
            switchHomeScreenSection(
                context, "showUsernameWelcomeBanner", value);
          },
          initialValue:
              isHomeScreenSectionEnabled(context, "showUsernameWelcomeBanner"),
        ),
        SettingsContainerSwitch(
          title: "greeting-message".tr(),
          icon: appStateSettings["outlinedIcons"]
              ? Icons.waving_hand_outlined
              : Icons.waving_hand_rounded,
          onSwitched: (value) {
            updateSettings("enableGreetingMessage", value,
                updateGlobalState: false);
          },
          initialValue: appStateSettings["enableGreetingMessage"],
        ),
        SettingsContainer(
          afterWidget:
              MoreChevron(color: Theme.of(context).colorScheme.secondary),
          icon: appStateSettings["outlinedIcons"]
              ? Icons.edit_outlined
              : Icons.edit_rounded,
          title: "username".tr(),
          onTap: () async {
            await enterNameBottomSheet(context, updatePageWhenSet: false);
          },
        ),
      ],
    );
  }
}

void switchHomeScreenSection(
    BuildContext context, String sectionSetting, bool value) {
  if (enableDoubleColumn(context)) {
    updateSettings(sectionSetting + "FullScreen", value,
        pagesNeedingRefresh: [], updateGlobalState: false);
  } else {
    updateSettings(sectionSetting, value,
        pagesNeedingRefresh: [], updateGlobalState: false);
  }
}

bool isHomeScreenSectionEnabled(BuildContext context, String sectionSetting) {
  if (enableDoubleColumn(context)) {
    if (appStateSettings[sectionSetting + "FullScreen"] != null)
      return appStateSettings[sectionSetting + "FullScreen"];
    return false;
  } else {
    if (appStateSettings[sectionSetting] != null)
      return appStateSettings[sectionSetting];
    return false;
  }
}

String getHomePageOrderSettingsKey(BuildContext context) {
  if (enableDoubleColumn(context)) {
    return "homePageOrderFullScreen";
  } else {
    return "homePageOrder";
  }
}

const List<String> homePagePanelMarkers = ["ORDER:LEFT", "ORDER:RIGHT"];

// Splits the stored order into the enabled sections and the disabled ones, each in stored order.
// The panel markers stay with the enabled sections.
({List<String> enabled, List<String> disabled}) splitHomePageOrder(
    List<String> order, bool Function(String key) isEnabled) {
  List<String> enabled = [];
  List<String> disabled = [];
  for (String key in order) {
    if (homePagePanelMarkers.contains(key) || isEnabled(key)) {
      enabled.add(key);
    } else {
      disabled.add(key);
    }
  }
  return (enabled: enabled, disabled: disabled);
}

// Returns the stored order with the enabled sections in their new order. Each disabled section
// stays right after the key that preceded it in the stored order, or first if nothing did.
List<String> mergeHomePageOrder(
    List<String> stored, List<String> reorderedEnabled) {
  List<String> merged = [...reorderedEnabled];
  for (int index = 0; index < stored.length; index++) {
    String key = stored[index];
    if (reorderedEnabled.contains(key)) continue;
    int predecessorIndex = index == 0 ? -1 : merged.indexOf(stored[index - 1]);
    merged.insert(predecessorIndex + 1, key);
  }
  return merged;
}

fixHomePageOrder(Map<String, dynamic> defaultPreferences, settingsKey) {
  List<String> defaultPrefPageOrder = List<String>.from(
      defaultPreferences[settingsKey].map((element) => element.toString()));
  List<String> currentPageOrder = List<String>.from(
      appStateSettings[settingsKey].map((element) => element.toString()));
  int index = 0;
  for (String key in [...currentPageOrder]) {
    if (!defaultPrefPageOrder.contains(key)) {
      currentPageOrder.removeWhere((item) => item == key);
      // print("Fixed homepage ordering: " + currentPageOrder.toString());
    }
    index++;
  }
  index = 0;
  String? keyBefore;
  for (String key in defaultPrefPageOrder) {
    if (!currentPageOrder.contains(key)) {
      int indexOfItem =
          keyBefore == null ? -1 : currentPageOrder.indexOf(keyBefore);
      // print("Fixed homepage ordering finding " + keyBefore.toString());
      if (indexOfItem != -1) {
        // print("Fixed homepage ordering inserted at" +
        //     (indexOfItem + 1).toString());
        currentPageOrder.insert(indexOfItem + 1, key);
      } else {
        currentPageOrder.insert(index, key);
      }
      // print("Fixed homepage ordering: " + currentPageOrder.toString());
    }
    keyBefore = key;
    index++;
  }
  appStateSettings[settingsKey] = currentPageOrder;
}
