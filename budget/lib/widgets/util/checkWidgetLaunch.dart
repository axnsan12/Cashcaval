import 'dart:async';
import 'package:budget/pages/budgetPage.dart';
import 'package:budget/pages/budgetsListPage.dart';
import 'package:budget/pages/transactionsSearchPage.dart';
import 'package:budget/pages/transferBalancePage.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/transactionFilters.dart';
import 'package:budget/pages/walletDetailsPage.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/homeScreenWidgets.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/util/onAppResume.dart';
import 'package:flutter/material.dart';
import 'package:home_widget/home_widget.dart';
import 'package:provider/provider.dart';
import "package:budget/struct/throttler.dart";

class AndroidOnly extends StatelessWidget {
  const AndroidOnly({required this.child, super.key});
  final Widget child;
  @override
  Widget build(BuildContext context) {
    if (getPlatform(ignoreEmulation: true) != PlatformOS.isAndroid)
      return SizedBox.shrink();
    return child;
  }
}

class CheckWidgetLaunch extends StatefulWidget {
  const CheckWidgetLaunch({super.key});

  @override
  State<CheckWidgetLaunch> createState() => _CheckWidgetLaunchState();
}

Throttler widgetActionThrottler =
    Throttler(duration: Duration(milliseconds: 350));

class _CheckWidgetLaunchState extends State<CheckWidgetLaunch> {
  @override
  void initState() {
    super.initState();
    HomeWidget.setAppGroupId('WIDGET_GROUP_ID');
    Future.delayed(Duration(milliseconds: 50), () {
      _checkForWidgetLaunch();
    });
    HomeWidget.widgetClicked.listen(_launchedFromWidget);
  }

  void _checkForWidgetLaunch() {
    HomeWidget.initiallyLaunchedFromHomeWidget().then(_launchedFromWidget);
  }

  // For some reason, older Android versions open an entirely new app instance... weird!
  // has this been fixed with: android:launchMode="singleInstance" ?
  void _launchedFromWidget(Uri? uri) async {
    // Only perform one widget action per launch/continue of the app
    if (!widgetActionThrottler.canProceed()) return;

    HomeWidgetLaunch? launch = homeWidgetLaunchAction(uri);
    if (launch == null) return;
    switch (launch.action) {
      case HomeWidgetActions.addTransaction:
        // Add a delay so the keyboard can focus
        Future.delayed(Duration(milliseconds: 50), () {
          pushRoute(
            context,
            AddTransactionPage(
              routesToPopAfterDelete: RoutesToPopAfterDelete.None,
            ),
          );
        });
        break;
      case HomeWidgetActions.transfer:
        // This fixes an issue on older versions of Android where the route would popup twice
        // We can detect when this is going to happen if the Provider is not yet loaded, so just pop
        // the route when this is called so the first time routing does not persist (i.e. we end with one route)
        if (Provider.of<AllWallets>(context, listen: false)
                .indexedByPk[appStateSettings["selectedWalletPk"]] ==
            null) popAllRoutes(context);

        openTransferBalancePage(context);
        break;
      case HomeWidgetActions.netWorth:
      case HomeWidgetActions.allSpending:
        pushRoute(
          context,
          WalletDetailsPage(
            wallet: null,
          ),
        );
        break;
      case HomeWidgetActions.search:
        pushRoute(context, TransactionsSearchPage());
        break;
      case HomeWidgetActions.incomeExpense:
        List<TransactionWallet> pinned = await database
            .getAllPinnedWallets(HomePageWidgetDisplay.AllSpendingSummary)
            .$2;
        if (!mounted) return;
        pushRoute(
          context,
          TransactionsSearchPage(
            initialFilters: SearchFilters().copyWith(
              dateTimeRange: getDateTimeRangeForPassedSearchFilters(
                  cycleSettingsExtension: "AllSpendingSummary"),
              walletPks: selectedWalletPksForSection(
                      pinned, "allSpendingSummaryAllWallets") ??
                  [],
              expenseIncome: [
                launch.parameters["type"] == "income"
                    ? ExpenseIncome.income
                    : ExpenseIncome.expense
              ],
            ),
          ),
        );
        break;
      case HomeWidgetActions.budget:
        String? budgetPk = launch.parameters["budgetPk"];
        Budget? budget;
        try {
          if (budgetPk != null)
            budget = await database.getBudgetInstance(budgetPk);
        } catch (e) {
          budget = null;
        }
        if (!mounted) return;
        pushRoute(
          context,
          budget == null
              ? BudgetsListPage(enableBackButton: true)
              : BudgetPage(budgetPk: budget.budgetPk),
        );
        break;
      case HomeWidgetActions.budgetsList:
        pushRoute(context, BudgetsListPage(enableBackButton: true));
        break;
      case HomeWidgetActions.account:
        TransactionWallet? wallet = Provider.of<AllWallets>(context,
                listen: false)
            .indexedByPk[launch.parameters["walletPk"]];
        if (wallet != null)
          pushRoute(context, WalletDetailsPage(wallet: wallet));
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox.shrink();
  }
}

/// Notifies [RenderHomePageWidgets] that the widget data should be rewritten.
final ValueNotifier<int> homeScreenWidgetsUpdateRequests = ValueNotifier(0);

/// Asks the home-screen widgets to rewrite their data, for example after a settings change.
void requestHomeScreenWidgetsUpdate() {
  homeScreenWidgetsUpdateRequests.value++;
}

/// Asks the home-screen widgets to redraw with the current theme and accent colour.
Future updateWidgetColorsAndText(BuildContext context) async {
  requestHomeScreenWidgetsUpdate();
}

/// Returns the class names of the widget providers that have a widget on the home screen.
/// Returns every provider when the launcher cannot tell, so the data stays complete.
Future<Set<String>> installedHomeScreenWidgetProviders() async {
  try {
    List<HomeWidgetInfo> widgets = await HomeWidget.getInstalledWidgets();
    return {
      for (HomeWidgetInfo widget in widgets)
        for (String provider in HomeScreenWidgetProviders.all)
          if ((widget.androidClassName ?? "").endsWith(provider)) provider
    };
  } catch (e) {
    return HomeScreenWidgetProviders.all.toSet();
  }
}

/// Writes widget data through home_widget, skipping values that did not change.
class HomeScreenWidgetWriter {
  final Map<String, String> _written = {};

  /// Saves the values of [data] that changed since they were last saved, then redraws
  /// [providers] when any did.
  Future<void> save(Map<String, String> data, List<String> providers) async {
    Map<String, String> changed = {
      for (MapEntry<String, String> entry in data.entries)
        if (_written[entry.key] != entry.value) entry.key: entry.value
    };
    if (changed.isEmpty) return;
    _written.addAll(changed);
    try {
      for (MapEntry<String, String> entry in changed.entries) {
        await HomeWidget.saveWidgetData<String>(entry.key, entry.value);
      }
      for (String provider in providers) {
        await HomeWidget.updateWidget(name: provider);
      }
    } catch (e) {
      for (String key in changed.keys) _written.remove(key);
      print("Error updating home screen widgets: " + e.toString());
    }
  }
}

class RenderHomePageWidgets extends StatefulWidget {
  const RenderHomePageWidgets({super.key});

  @override
  State<RenderHomePageWidgets> createState() => RenderHomePageWidgetsState();
}

/// Keeps the home-screen widget data current. It watches the data of each widget type on the home
/// screen and restarts its streams on app resume, on [requestHomeScreenWidgetsUpdate], and when the
/// accounts, the app brightness, the day or a setting the widgets read changes.
class RenderHomePageWidgetsState extends State<RenderHomePageWidgets> {
  final HomeScreenWidgetWriter _writer = HomeScreenWidgetWriter();
  final List<StreamSubscription> _subscriptions = [];
  Timer? _restartTimer;
  int _generation = 0;
  AllWallets? _allWallets;
  Brightness? _appBrightness;
  String? _settingsSignature;

  @override
  void initState() {
    super.initState();
    homeScreenWidgetsUpdateRequests.addListener(_scheduleRestart);
  }

  @override
  void dispose() {
    homeScreenWidgetsUpdateRequests.removeListener(_scheduleRestart);
    _restartTimer?.cancel();
    _cancelSubscriptions();
    super.dispose();
  }

  void refreshState() {
    _scheduleRestart();
  }

  // Waits briefly so a burst of setting changes restarts the streams once.
  void _scheduleRestart() {
    _restartTimer?.cancel();
    _restartTimer = Timer(Duration(milliseconds: 400), _restart);
  }

  void _cancelSubscriptions() {
    for (StreamSubscription subscription in _subscriptions) {
      subscription.cancel();
    }
    _subscriptions.clear();
  }

  Future<void> _restart() async {
    if (!mounted || _allWallets == null || _appBrightness == null) return;
    int generation = ++_generation;
    _cancelSubscriptions();
    AllWallets allWallets = _allWallets!;
    WidgetColors colors = currentWidgetColors(_appBrightness!);
    await _writer.save(widgetThemeData(colors), HomeScreenWidgetProviders.all);
    Set<String> installed = await installedHomeScreenWidgetProviders();
    if (!mounted || generation != _generation) return;
    bool isInstalled(List<String> providers) =>
        providers.any(installed.contains);

    if (isInstalled(HomeScreenWidgetProviders.netTotal)) {
      _subscriptions.add(watchNetTotalForWidget(allWallets).listen((total) {
        _writer.save(
          netTotalWidgetData(allWallets, total,
              periodLabel: netTotalWidgetPeriodLabel()),
          HomeScreenWidgetProviders.netTotal,
        );
      }));
    }
    if (isInstalled([HomeScreenWidgetProviders.incomeExpense])) {
      _subscriptions
          .add(watchIncomeExpenseForWidget(allWallets).listen((totals) {
        _writer.save(
          incomeExpenseWidgetData(
            allWallets,
            expense: totals[0],
            income: totals[1],
            periodLabel: incomeExpenseWidgetPeriodLabel(),
          ),
          [HomeScreenWidgetProviders.incomeExpense],
        );
      }));
    }
    if (isInstalled([HomeScreenWidgetProviders.accountsList])) {
      _subscriptions.add(watchAccountsForWidget().listen((wallets) {
        _writer.save(
          accountsWidgetData(allWallets, wallets, colors),
          [HomeScreenWidgetProviders.accountsList],
        );
      }));
    }
    // The budget names are always written, so the configure dialog of a newly placed budget
    // widget can list them.
    _subscriptions.add(watchBudgetsForWidget(
      allWallets,
      withTotals: isInstalled(HomeScreenWidgetProviders.budgets),
      accent: colors.primary,
    ).listen((entries) {
      _writer.save(
          budgetWidgetData(entries), HomeScreenWidgetProviders.budgets);
    }));
  }

  @override
  Widget build(BuildContext context) {
    AllWallets allWallets = Provider.of<AllWallets>(context);
    Brightness appBrightness = Theme.of(context).brightness;
    String settingsSignature = homeScreenWidgetSettingsSignature();
    if (allWallets != _allWallets ||
        appBrightness != _appBrightness ||
        settingsSignature != _settingsSignature) {
      _allWallets = allWallets;
      _appBrightness = appBrightness;
      _settingsSignature = settingsSignature;
      _scheduleRestart();
    }
    return OnAppResume(
      onAppResume: _scheduleRestart,
      child: SizedBox.shrink(),
    );
  }
}
