import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/editHomePage.dart';
import 'package:budget/pages/transactionFilters.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/spendingSummaryHelper.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/stackedBarGraph.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/transactionEntry/incomeAmountArrow.dart';
import 'package:budget/widgets/util/keepAliveClientMixin.dart';
import 'package:budget/widgets/util/tabStreamBuilder.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

const String homeStackedBarOutgoingKey = "outgoing";
const String homeStackedBarIncomingKey = "incoming";

/// Draws the home page's stacked bar card: outgoing and incoming totals split
/// by category, for the accounts and period of the Stacked Bar Graph sheet.
/// A tap on a segment labels it; a long-press opens the sheet.
class HomePageStackedBarGraph extends StatefulWidget {
  const HomePageStackedBarGraph({super.key});

  @override
  State<HomePageStackedBarGraph> createState() =>
      _HomePageStackedBarGraphState();
}

class _HomePageStackedBarGraphState extends State<HomePageStackedBarGraph> {
  String? selectedRowKey;
  String? selectedSegmentKey;

  Future<void> openSettings() async {
    await openStackedBarGraphHomePageBottomSheetSettings(context);
    homePageStateKey.currentState?.refreshState();
  }

  Stream<List<CategoryWithTotal>> watchSide(
      List<String>? walletPks, bool isIncome) {
    return database.watchTotalSpentInEachCategoryInTimeRangeFromCategories(
      allWallets: Provider.of<AllWallets>(context),
      start: DateTime.now(),
      end: DateTime.now(),
      categoryFks: null,
      categoryFksExclude: null,
      budgetTransactionFilters: null,
      memberTransactionFilters: null,
      allTime: true,
      walletPks: walletPks,
      isIncome: isIncome,
      followCustomPeriodCycle: true,
      cycleSettingsExtension: "StackedBarGraph",
      countUnassignedTransactions: true,
      includeAllSubCategories: true,
      searchFilters: SearchFilters(expenseIncome: [
        if (appStateSettings["stackedBarGraphIncomeAndExpenseOnly"] == true)
          (isIncome ? ExpenseIncome.income : ExpenseIncome.expense)
      ]),
    );
  }

  List<CategoryWithTotal> sectionsOf(List<CategoryWithTotal>? data) {
    if (data == null) return [];
    return watchTotalSpentInTimeRangeHelper(
      dataInput: data,
      showAllSubcategories: false,
      multiplyTotalBy: -1,
    ).dataFilterUnassignedTransactions;
  }

  Widget buildGraph(
    List<CategoryWithTotal> expenseSections,
    List<CategoryWithTotal> incomeSections,
  ) {
    List<StackedBarRow> rows = [
      StackedBarRow(
        key: homeStackedBarOutgoingKey,
        leading: IncomeOutcomeArrow(
            isIncome: false, iconSize: 28, scaleWithText: false),
        segments: categoryStackedBarSegments(context, expenseSections),
      ),
      StackedBarRow(
        key: homeStackedBarIncomingKey,
        leading: IncomeOutcomeArrow(
            isIncome: true, iconSize: 28, scaleWithText: false),
        segments: categoryStackedBarSegments(context, incomeSections),
      ),
    ];
    if (rows.every((StackedBarRow row) => row.total == 0))
      return SizedBox.shrink();
    AllWallets allWallets = Provider.of<AllWallets>(context);
    const double borderRadius = 15;
    return Padding(
      padding: const EdgeInsetsDirectional.only(bottom: 13, start: 13, end: 13),
      child: Container(
        decoration: BoxDecoration(
          boxShadow: boxShadowCheck(boxShadowGeneral(context)),
          borderRadius: BorderRadiusDirectional.circular(borderRadius),
        ),
        child: Tappable(
          borderRadius: borderRadius,
          color: getColor(context, "lightDarkAccentHeavyLight"),
          onLongPress: openSettings,
          onTap: () => setState(() {
            selectedRowKey = null;
            selectedSegmentKey = null;
          }),
          child: Padding(
            padding: const EdgeInsetsDirectional.only(
                start: 8, end: 22, top: 18, bottom: 12),
            child: StackedBarGraph(
              rows: rows,
              axisLabel: (double value) =>
                  getWordedNumber(context, allWallets, value,
                      peak: stackedBarPeak(rows)),
              selectedRowKey: selectedRowKey,
              selectedSegmentKey: selectedSegmentKey,
              onSegmentTap: (StackedBarRow row, StackedBarSegment segment) {
                setState(() {
                  bool same = selectedRowKey == row.key &&
                      selectedSegmentKey == segment.key;
                  selectedRowKey = same ? null : row.key;
                  selectedSegmentKey = same ? null : segment.key;
                });
              },
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return KeepAliveClientMixin(
      child: TabStreamBuilder<List<TransactionWallet>>(
        stream: database
            .getAllPinnedWallets(HomePageWidgetDisplay.StackedBarGraph)
            .$1,
        builder: (context, walletsSnapshot) {
          bool allWallets =
              appStateSettings["stackedBarGraphAllWallets"] != false;
          if (!walletsSnapshot.hasData && !allWallets)
            return SizedBox.shrink();
          List<String>? walletPks = (walletsSnapshot.data ?? [])
              .map((TransactionWallet wallet) => wallet.walletPk)
              .toList();
          if (walletPks.isEmpty || allWallets) walletPks = null;
          return TabStreamBuilder<List<CategoryWithTotal>>(
            stream: watchSide(walletPks, false),
            builder: (context, expenseSnapshot) {
              return TabStreamBuilder<List<CategoryWithTotal>>(
                stream: watchSide(walletPks, true),
                builder: (context, incomeSnapshot) {
                  if (!expenseSnapshot.hasData && !incomeSnapshot.hasData)
                    return SizedBox.shrink();
                  return buildGraph(
                    sectionsOf(expenseSnapshot.data),
                    sectionsOf(incomeSnapshot.data),
                  );
                },
              );
            },
          );
        },
      ),
    );
  }
}
