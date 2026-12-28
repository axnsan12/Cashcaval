import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/budgetPage.dart';
import 'package:budget/pages/transactionFilters.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/backgroundReads.dart';
import 'package:budget/struct/external/recordedReads.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/globalLoadingProgress.dart';
import 'package:budget/widgets/periodCyclePicker.dart';
import 'package:budget/widgets/util/keepAliveClientMixin.dart';
import 'package:budget/widgets/lineGraph.dart';
import 'package:flutter/foundation.dart';
import 'package:budget/struct/datedRates.dart';
import 'package:budget/widgets/watchAllWallets.dart';
import 'package:budget/struct/settingsTables.dart';
import 'package:budget/widgets/util/tabStreamBuilder.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// Values of lineGraphDisplayType. Budget shows the budget line graph. The others show all
// transactions, and migrateLineGraphPreferences turns each into a LineGraph period.
enum LineGraphDisplay {
  Default30Days,
  CustomStartDate,
  Budget,
  AllTime,
}

// Returns whether the home line graph shows its reference budget. Any other display type shows all
// transactions.
bool lineGraphShowsBudget(Map<String, dynamic> settings) =>
    settings["lineGraphDisplayType"] == LineGraphDisplay.Budget.index;

class HomePageLineGraph extends StatelessWidget {
  const HomePageLineGraph({super.key});
  @override
  Widget build(BuildContext context) {
    return KeepAliveClientMixin(
      child: Padding(
        padding: const EdgeInsetsDirectional.only(bottom: 13),
        child: Container(
          margin: EdgeInsetsDirectional.symmetric(horizontal: 13),
          decoration: BoxDecoration(
            borderRadius: BorderRadiusDirectional.all(Radius.circular(15)),
            color: getColor(context, "lightDarkAccentHeavyLight"),
            boxShadow: boxShadowCheck(boxShadowGeneral(context)),
          ),
          child: lineGraphShowsBudget(appStateSettings)
              ? TabStreamBuilder<Budget>(
                  stream: database.getBudget(
                      appStateSettings["lineGraphReferenceBudgetPk"]
                          .toString()),
                  builder: (context, snapshot) {
                    if (snapshot.hasData && snapshot.data != null) {
                      Budget budget = snapshot.data!;
                      return BudgetLineGraph(
                        key: ValueKey(budget.budgetPk),
                        budget: budget,
                        dateForRange: DateTime.now(),
                        budgetRange:
                            budgetHistoryOf(context, budget).current().range,
                        isPastBudget: false,
                        selectedCategory: null,
                        showPastSpending: false,
                      );
                    }
                    return SizedBox.shrink();
                  },
                )
              : HomePageAllTransactionsLineGraph(),
        ),
      ),
    );
  }
}

// Draws every transaction over the LineGraph period. It covers the accounts pinned to the line
// graph, or every account while lineGraphAllWallets is on or nothing is pinned.
class HomePageAllTransactionsLineGraph extends StatelessWidget {
  const HomePageAllTransactionsLineGraph({super.key});

  @override
  Widget build(BuildContext context) {
    return TabStreamBuilder<List<TransactionWallet>>(
      stream: database.getAllPinnedWallets(HomePageWidgetDisplay.LineGraph).$1,
      builder: (context, snapshot) {
        bool allWallets = appStateSettings["lineGraphAllWallets"] == true;
        if (snapshot.hasData == false && allWallets == false) {
          return SizedBox.shrink();
        }
        List<String>? walletPks =
            (snapshot.data ?? []).map((wallet) => wallet.walletPk).toList();
        if (walletPks.isEmpty || allWallets) walletPks = null;
        DateTime? startDate = getStartDateOfSelectedCustomPeriod("LineGraph");
        if (startDate == null) {
          return PastSpendingGraph(
            isIncome: null,
            walletPks: walletPks,
            searchFilters: SearchFilters(walletPks: walletPks ?? []),
            allTimeUpToFirstTransaction: true,
          );
        }
        // The graph stops at today, also when the period ends later.
        DateTime? endDate = getEndDateOfSelectedCustomPeriod("LineGraph");
        if (endDate != null && endDate.isAfter(DateTime.now())) endDate = null;
        return PastSpendingGraph(
          isIncome: null,
          walletPks: walletPks,
          customStartDate: startDate,
          customEndDate: endDate,
        );
      },
    );
  }
}

class PastSpendingGraph extends StatelessWidget {
  const PastSpendingGraph({
    super.key,
    required this.isIncome,
    this.monthsToLoad = 1,
    this.customStartDate,
    this.customEndDate,
    this.walletPks,
    this.extraLeftPaddingIfSmall = 0,
    this.followCustomPeriodCycle = false,
    this.cycleSettingsExtension = "",
    this.searchFilters,
    this.forcedDateTimeRange,
    this.hideIfOnlyOneEntry = false,
    this.builder,
    this.allTimeUpToFirstTransaction = false,
    this.account,
  });
  final bool? isIncome;
  final int monthsToLoad;
  final DateTime? customStartDate;
  final DateTime? customEndDate;
  final List<String>? walletPks;
  final double extraLeftPaddingIfSmall;
  final bool followCustomPeriodCycle;
  final String cycleSettingsExtension;
  final SearchFilters? searchFilters;
  final DateTimeRange? forcedDateTimeRange;
  final bool hideIfOnlyOneEntry;
  final Widget Function(Widget)? builder;
  final bool allTimeUpToFirstTransaction;
  // The account whose page shows the graph, in the account's own currency. Null is the primary currency.
  final TransactionWallet? account;

  Widget buildLineChart(BuildContext context,
      {DateTime? earliestTransactionDate, DateTime? latestTransactionDate}) {
    DateTime? customStartDateCheckedNull =
        earliestTransactionDate ?? customStartDate;
    if (customStartDate?.isAfter(DateTime.now()) ?? false) {
      customStartDateCheckedNull = DateTime.now();
    }
    DateTime customStartDateChecked = customStartDateCheckedNull ??
        DateTime.now().justDay(monthOffset: -monthsToLoad);

    DateTime customEndDateChecked =
        customEndDate ?? latestTransactionDate ?? DateTime.now();

    // Days limit no longer needed, it was incorporated into calculatePoints()
    // by using 'resolution'
    // int daysLimit = 365 * 250;
    // Duration difference =
    //     customStartDateChecked.difference(customEndDateChecked);
    // if (difference.inDays.abs() > daysLimit) {
    //   print("daysLimitReached!");
    //   customStartDateChecked =
    //       customEndDateChecked.subtract(Duration(days: daysLimit));
    // }

    // The running net total with past amounts is the net worth graph: it values each currency's
    // balance at each point's date, so its last point is today's net worth.
    bool netWorthMode = exchangeRatesByDateOn() &&
        appStateSettings["showCumulativeSpending"] == true &&
        appStateSettings["ignorePastAmountSpent"] != true &&
        isIncome == null;
    DatedRates rates = watchDatedRatesOf(context);
    return TabStreamBuilder<GraphPoints?>(
      stream: watchGraphPoints(
        database,
        GraphPointsRequest(
          startDate: customStartDateChecked,
          endDate: customEndDateChecked,
          isIncome: isIncome,
          walletPks: walletPks,
          allWallets: Provider.of<AllWallets>(context),
          followCustomPeriodCycle: followCustomPeriodCycle,
          cycleSettingsExtension: cycleSettingsExtension,
          searchFilters: searchFilters,
          forcedDateTimeRange: forcedDateTimeRange,
          toCurrency: account?.currency,
          netWorth: netWorthMode,
          rates: rates,
        ),
      ),
      builder: (context, snapshot) {
        // watchReads has logged the error. A loading bar would never end.
        if (snapshot.hasError) return SizedBox.shrink();
        GraphPoints? graph = snapshot.data;
        Widget lineChartWidget;
        if (graph == null) {
          lineChartWidget = IndeterminateProgressBar();
        } else {
          if (graph.points.length <= 1 && hideIfOnlyOneEntry == true) {
            return SizedBox.shrink();
          }
          lineChartWidget = LineChartWrapper(
            points: [graph.points],
            isCurved: true,
            extraLeftPaddingIfSmall: extraLeftPaddingIfSmall,
            amountBefore: graph.amountBefore,
            endDate: customEndDateChecked,
            currencyKey: account?.currency,
            decimals: account?.decimals,
          );
        }
        return builder == null ? lineChartWidget : builder!(lineChartWidget);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    if (allTimeUpToFirstTransaction) {
      return TabStreamBuilder<EarliestLatestDateTime?>(
        stream: database.watchEarliestLatestTransactionDateTime(
            searchFilters: searchFilters),
        builder: (context, snapshot) {
          if (snapshot.hasData == false) return SizedBox.shrink();
          return buildLineChart(
            context,
            earliestTransactionDate: snapshot.data?.earliest,
            latestTransactionDate: snapshot.data?.latest,
          );
        },
      );
    }
    return buildLineChart(context);
  }
}

// What PastSpendingGraph draws: its points, and the total before the first of them.
class GraphPoints {
  const GraphPoints({required this.points, required this.amountBefore});
  final List<Pair> points;
  final double amountBefore;
}

// Which points a PastSpendingGraph needs. Holds plain data, because the points are computed in another isolate.
class GraphPointsRequest {
  const GraphPointsRequest({
    required this.startDate,
    required this.endDate,
    required this.isIncome,
    required this.walletPks,
    required this.allWallets,
    required this.followCustomPeriodCycle,
    required this.cycleSettingsExtension,
    required this.searchFilters,
    required this.forcedDateTimeRange,
    required this.toCurrency,
    required this.netWorth,
    required this.rates,
  });
  final DateTime startDate;
  final DateTime endDate;
  final bool? isIncome;
  final List<String>? walletPks;
  final AllWallets allWallets;
  final bool followCustomPeriodCycle;
  final String cycleSettingsExtension;
  final SearchFilters? searchFilters;
  final DateTimeRange? forcedDateTimeRange;
  final String? toCurrency;
  // Whether each point values the balances of its day, see CalculatePointsParams.balancesBeforeStart.
  final bool netWorth;
  final DatedRates rates;
}

// Emits the points of a graph, and again after a change. A graph can go back to the first transaction, so the rows are
// read and added up away from the UI thread. Emits null when there is no account.
Stream<GraphPoints?> watchGraphPoints(FinanceDatabase db, GraphPointsRequest request) =>
    watchReads(db, tablesOfTransactionQueries(db), _graphPointsJob(request));

Future<GraphPoints?> Function(ReadSession session) _graphPointsJob(GraphPointsRequest r) =>
    (session) async {
      if (r.allWallets.list.isEmpty) return null;
      FinanceDatabase db = session.db;
      double before = appStateSettings["ignorePastAmountSpent"] == true
          ? 0
          : await db
                  .getTotalBeforeStartDateInTimeRangeFromCategories(
                    r.startDate, [], true, true, r.isIncome, null, null,
                    walletPks: r.walletPks,
                    allWallets: r.allWallets,
                    followCustomPeriodCycle: r.followCustomPeriodCycle,
                    cycleSettingsExtension: r.cycleSettingsExtension,
                    searchFilters: r.searchFilters,
                    forcedDateTimeRange: r.forcedDateTimeRange,
                    toCurrency: r.toCurrency,
                  )
                  .first ??
              0;
      Map<String, double>? balances = r.netWorth
          ? await db
              .watchBalancesBeforeDateByCurrency(
                r.startDate, [], true, true, r.isIncome, null, null,
                walletPks: r.walletPks,
                allWallets: r.allWallets,
                followCustomPeriodCycle: r.followCustomPeriodCycle,
                cycleSettingsExtension: r.cycleSettingsExtension,
                searchFilters: r.searchFilters,
                forcedDateTimeRange: r.forcedDateTimeRange,
              )
              .first
          : null;
      List<Transaction> rows = await db
          .getTransactionsInTimeRangeFromCategories(
            r.startDate, r.endDate, null, null, true, r.isIncome, null, null,
            walletPks: r.walletPks,
            followCustomPeriodCycle: r.followCustomPeriodCycle,
            cycleSettingsExtension: r.cycleSettingsExtension,
            searchFilters: r.searchFilters,
            forcedDateTimeRange: r.forcedDateTimeRange,
          )
          .first;
      return GraphPoints(
        amountBefore: before,
        points: calculatePoints(CalculatePointsParams(
          transactions: rows,
          customStartDate: r.startDate,
          customEndDate: r.endDate,
          totalSpentBefore: before,
          isIncome: r.isIncome,
          allWallets: r.allWallets,
          showCumulativeSpending: appStateSettings["showCumulativeSpending"],
          appStateSettingsPassed: appStateSettings,
          rates: r.rates,
          toCurrency: r.toCurrency,
          balancesBeforeStart: balances,
        )),
      );
    };

class CalculatePointsParams {
  final List<Transaction> transactions;
  final DateTime customStartDate;
  final DateTime customEndDate;
  final double totalSpentBefore;
  final bool? isIncome;
  final bool? removeBalanceCorrection;
  final AllWallets allWallets;
  final bool showCumulativeSpending;
  final Map<String, dynamic> appStateSettingsPassed;
  final bool invertPolarity;
  final bool cycleThroughAllDays;
  final bool isPaidOnly;
  // The rates that convert each row at its day's rate.
  final DatedRates? rates;
  // The currency of the points: the own currency of a budget or of an account's page, else the primary
  // currency.
  final String? toCurrency;
  // The balance of each currency before the start. When given, the graph is the net worth graph:
  // each point values every currency's running balance at that point's date.
  final Map<String, double>? balancesBeforeStart;

  CalculatePointsParams({
    required this.transactions,
    required this.customStartDate,
    required this.customEndDate,
    required this.totalSpentBefore,
    required this.isIncome,
    this.removeBalanceCorrection = null,
    required this.allWallets,
    required this.showCumulativeSpending,
    required this.appStateSettingsPassed,
    this.invertPolarity = false,
    this.cycleThroughAllDays = false,
    this.isPaidOnly = false,
    this.rates,
    this.toCurrency,
    this.balancesBeforeStart,
  });
}

List<Pair> calculatePoints(CalculatePointsParams p) {
  double cumulativeTotal = p.totalSpentBefore;
  List<Pair> points = [];
  Map<DateTime, double> dailyTotals = {};
  double transactionsBeforeStartDateTotal = 0;
  int invertPolarity = p.invertPolarity ? -1 : 1;
  String? to = p.toCurrency ??
      primaryCurrency(p.allWallets, appStateSettingsPassed: p.appStateSettingsPassed);
  // Net worth mode keeps a running balance per currency, unconverted.
  bool netWorthMode = p.balancesBeforeStart != null && to != null;
  Map<String, double> balances = {...(p.balancesBeforeStart ?? {})};
  Map<DateTime, Map<String, double>> dailyByCurrency = {};

  for (Transaction transaction in p.transactions) {
    // Remove balance correction transactions if not showing all transactions
    if (p.isIncome != null && transaction.categoryFk == "0") continue;

    if (p.removeBalanceCorrection == true && transaction.categoryFk == "0")
      continue;

    if (p.isPaidOnly && transaction.paid == false) continue;

    DateTime day = transaction.dateCreated.justDay();
    double amount = transactionAmountIn(
          transaction,
          accountCurrency:
              p.allWallets.indexedByPk[transaction.walletFk]?.currency,
          to: to,
          appStateSettingsPassed: p.appStateSettingsPassed,
          rates: p.rates,
        ) *
        invertPolarity;
    String currency =
        p.allWallets.indexedByPk[transaction.walletFk]?.currency ?? "";

    if (p.customStartDate.millisecondsSinceEpoch >
        transaction.dateCreated.millisecondsSinceEpoch) {
      transactionsBeforeStartDateTotal += amount;
      balances[currency] =
          (balances[currency] ?? 0) + transaction.amount * invertPolarity;
    }

    dailyTotals[day] = (dailyTotals[day] ?? 0) + amount;
    Map<String, double> dayBalances = dailyByCurrency[day] ??= {};
    dayBalances[currency] =
        (dayBalances[currency] ?? 0) + transaction.amount * invertPolarity;
  }

  // Values the running balances of every currency at a day's rates.
  double netWorthOn(DateTime day) {
    String dayKey = dayOf(day);
    double total = 0;
    balances.forEach((currency, balance) {
      total += currency == to || currency == ""
          ? balance
          : balance *
              (p.rates ?? DatedRates.empty()).rateOn(dayKey, currency, to!);
    });
    return total;
  }

  cumulativeTotal += transactionsBeforeStartDateTotal;

  if (p.cycleThroughAllDays) {
    int index = -1;
    for (DateTime indexDay = p.customStartDate;
        indexDay.compareTo(p.customEndDate) <= 0;
        indexDay = indexDay.justDay(dayOffset: 1)) {
      index++;
      if (indexDay == p.customStartDate) {
        indexDay = p.customStartDate.justDay();
      }

      double totalForDay = dailyTotals[indexDay] ?? 0;
      cumulativeTotal += totalForDay;
      points.add(
        Pair(
          index.toDouble(),
          p.showCumulativeSpending ? cumulativeTotal : totalForDay,
          dateTime: indexDay,
        ),
      );
    }
  } else {
    // Higher number is more resolution!
    // Means for every resolutionThreshold point, it will skip one
    double resolutionThreshold = 500;
    double resolution =
        (dailyTotals.length / resolutionThreshold).round().toDouble();
    if (resolution <= 1) resolution = 1;

    DateTime customStartDateStatic = p.customStartDate.justDay();

    DateTime customEndDateStatic = p.customEndDate.justDay();

    final List<DateTime> filteredDates = dailyTotals.keys
        .where((date) =>
            !date.isBefore(customStartDateStatic) &&
            !date.isAfter(customEndDateStatic))
        .toList();

    if (!filteredDates.contains(customStartDateStatic))
      filteredDates.add(customStartDateStatic);

    if (!filteredDates.contains(customEndDateStatic))
      filteredDates.insert(0, customEndDateStatic);

    // We assume the transactions are passed in in order!

    for (int i = filteredDates.length - 1; i >= 0; i--) {
      DateTime indexDay = filteredDates[i];
      int index = indexDay.difference(customStartDateStatic).inDays;
      double totalForDay = dailyTotals[indexDay] ?? 0;
      cumulativeTotal += totalForDay;
      if (netWorthMode) {
        dailyByCurrency[indexDay]?.forEach((currency, amount) {
          balances[currency] = (balances[currency] ?? 0) + amount;
        });
      }
      if (indexDay != customStartDateStatic &&
          indexDay != customEndDateStatic &&
          index % resolution >= 1) continue;
      points.add(
        Pair(
          index.toDouble(),
          netWorthMode
              ? netWorthOn(indexDay)
              : p.showCumulativeSpending
                  ? cumulativeTotal
                  : totalForDay,
          dateTime: indexDay,
        ),
      );
    }
  }

  return points;
}
