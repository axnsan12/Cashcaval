import 'dart:async';
import 'dart:convert';

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/budgetPage.dart'
    show determineBudgetPolarity, getBudgetOverSpentText, getBudgetSpentText;
import 'package:budget/pages/transactionFilters.dart';
import 'package:budget/struct/budgetHistory.dart';
import 'package:budget/struct/budgetHistoryStorage.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/periodCyclePicker.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Data for Cashcaval's Android home-screen widgets. The app writes every value as a string into the
// home_widget preferences; the Kotlin providers in android/app/src/main/kotlin read them by key.

/// Class names of the widget providers, as `HomeWidget.updateWidget` expects them.
class HomeScreenWidgetProviders {
  static const String plus = "PlusWidgetProvider";
  static const String transfer = "TransferWidgetProvider";
  static const String shortcuts = "ShortcutsWidgetProvider";
  static const String netWorth = "NetWorthWidgetProvider";
  static const String netWorthPlus = "NetWorthPlusWidgetProvider";
  static const String netWorthWide = "NetWorthWideWidgetProvider";
  static const String accountsList = "AccountsListWidgetProvider";
  static const String incomeExpense = "IncomeExpenseWidgetProvider";
  static const String budget = "BudgetWidgetProvider";
  static const String budgetCompact = "BudgetSquareCompactWidgetProvider";

  static const List<String> netTotal = [netWorth, netWorthPlus, netWorthWide];
  static const List<String> budgets = [budget, budgetCompact];
  static const List<String> all = [
    plus,
    transfer,
    shortcuts,
    ...netTotal,
    accountsList,
    incomeExpense,
    ...budgets,
  ];
}

/// The most accounts the Accounts Overview widget shows.
const int accountsWidgetMaxAccounts = 3;

/// Formats [color] as `#RRGGBB`, dropping its alpha.
String widgetRgbHex(Color color) =>
    "#" + (color.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, "0");

/// Formats [color] as `#AARRGGBB`, which Android's `Color.parseColor` reads.
String widgetArgbHex(Color color) =>
    "#" + color.toARGB32().toRadixString(16).padLeft(8, "0");

class WidgetColors {
  const WidgetColors({
    required this.background,
    required this.alpha,
    required this.text,
    required this.subtext,
    required this.primary,
    required this.track,
    required this.button,
    required this.income,
    required this.expense,
  });

  final Color background;

  /// The background's alpha, 0 to 255, from the Background Opacity setting.
  final int alpha;
  final Color text;
  final Color subtext;
  final Color primary;
  final Color track;
  final Color button;
  final Color income;
  final Color expense;
}

/// Returns the brightness the widgets use. "light" and "dark" force it; anything else ("system",
/// shown as App) follows the app.
Brightness widgetBrightness(String? widgetTheme, Brightness appBrightness) {
  if (widgetTheme == "light") return Brightness.light;
  if (widgetTheme == "dark") return Brightness.dark;
  return appBrightness;
}

/// Returns the widgets' own accent, or null while they follow the app's accent.
Color? widgetAccentOverride() {
  if (appStateSettings["widgetAppColor"] != false) return null;
  String? stored = appStateSettings["widgetAccentColor"];
  if (stored == null) return null;
  // A plain Color, so the colour picker can match it against its palette.
  return Color(HexColor(stored).toARGB32());
}

/// Returns the colour scheme for the widgets: the app's scheme while they follow the app's accent,
/// otherwise one seeded from `widgetAccentColor`.
ColorScheme widgetColorScheme(Brightness brightness) {
  Color? accent = widgetAccentOverride();
  if (accent == null) return getColorScheme(brightness);
  return ColorScheme.fromSeed(seedColor: accent, brightness: brightness);
}

WidgetColors widgetColorsFor(ColorScheme scheme, {required double opacity}) {
  bool dark = scheme.brightness == Brightness.dark;
  return WidgetColors(
    background: scheme.secondaryContainer,
    alpha: (opacity.clamp(0.0, 1.0) * 255).round(),
    text: scheme.onSecondaryContainer,
    subtext: scheme.onSecondaryContainer.withValues(alpha: 0.7),
    primary: scheme.primary,
    track: scheme.onSecondaryContainer.withValues(alpha: 0.12),
    button: scheme.primary.withValues(alpha: 0.14),
    // The app's incomeAmount and expenseAmount colours (colors.dart).
    income: dark ? const Color(0xFF62CA77) : const Color(0xFF59A849),
    expense: dark ? const Color(0xFFDA7272) : const Color(0xFFCA5A5A),
  );
}

/// Returns the widget colours for the current settings, given the app's brightness.
WidgetColors currentWidgetColors(Brightness appBrightness) {
  Brightness brightness = widgetBrightness(
    appStateSettings["widgetTheme"],
    appBrightness,
  );
  double opacity =
      double.tryParse((appStateSettings["widgetOpacity"] ?? 1).toString()) ?? 1;
  return widgetColorsFor(widgetColorScheme(brightness), opacity: opacity);
}

Map<String, String> widgetThemeData(WidgetColors colors) {
  return {
    "widgetColorBackground": widgetRgbHex(colors.background),
    "widgetAlpha": colors.alpha.toString(),
    "widgetColorText": widgetRgbHex(colors.text),
    "widgetColorPrimary": widgetRgbHex(colors.primary),
    "widgetColorSubtext": widgetArgbHex(colors.subtext),
    "widgetColorTrack": widgetArgbHex(colors.track),
    "widgetColorButton": widgetArgbHex(colors.button),
    "widgetColorIncome": widgetRgbHex(colors.income),
    "widgetColorExpense": widgetRgbHex(colors.expense),
  };
}

/// Returns "1 transaction" or "N transactions", in lower case.
String widgetTransactionCount(int count) {
  return count.toString() +
      " " +
      (count == 1 ? "transaction".tr() : "transactions".tr()).toLowerCase();
}

Map<String, String> netTotalWidgetData(
  AllWallets allWallets,
  TotalWithCount? total, {
  required String periodLabel,
}) {
  return {
    "netWorthTitle": "net-worth".tr(),
    "netWorthAmount": convertToMoney(allWallets, total?.total ?? 0),
    "netWorthTransactionsNumber": widgetTransactionCount(total?.count ?? 0),
    "netWorthPeriod": periodLabel,
  };
}

Map<String, String> incomeExpenseWidgetData(
  AllWallets allWallets, {
  required TotalWithCount? expense,
  required TotalWithCount? income,
  required String periodLabel,
}) {
  return {
    "incomeExpenseData": jsonEncode({
      "expenseTitle": "expense".tr(),
      "expenseAmount": convertToMoney(allWallets, (expense?.total ?? 0).abs()),
      "expenseCount": "×" + (expense?.count ?? 0).toString(),
      "incomeTitle": "income".tr(),
      "incomeAmount": convertToMoney(allWallets, (income?.total ?? 0).abs()),
      "incomeCount": "×" + (income?.count ?? 0).toString(),
      "period": periodLabel,
    }),
  };
}

/// Returns the accounts Accounts Overview shows: those picked for the home Accounts List section,
/// or every account when none is picked, at most [accountsWidgetMaxAccounts].
List<WalletWithDetails> accountsForWidget(List<WalletWithDetails> wallets) {
  List<WalletWithDetails> picked = wallets
      .where(
        (details) =>
            details.wallet.homePageWidgetDisplay?.contains(
              HomePageWidgetDisplay.WalletList,
            ) ==
            true,
      )
      .toList();
  return (picked.isEmpty ? wallets : picked)
      .take(accountsWidgetMaxAccounts)
      .toList();
}

Map<String, String> accountsWidgetData(
  AllWallets allWallets,
  List<WalletWithDetails> wallets,
  WidgetColors colors,
) {
  bool showCurrency = allWallets.allContainSameCurrency() == false;
  return {
    "accountsListData": jsonEncode([
      for (WalletWithDetails details in accountsForWidget(wallets))
        () {
          Color color = HexColor(
            details.wallet.colour,
            defaultColor: colors.primary,
          );
          return {
            "pk": details.wallet.walletPk,
            "name": details.wallet.name,
            "color": widgetRgbHex(color),
            "card": widgetArgbHex(color.withValues(alpha: 0.18)),
            "amount": convertToMoney(
              allWallets,
              details.totalSpent ?? 0,
              currencyKey: details.wallet.currency,
              decimals: details.wallet.decimals,
              addCurrencyName: showCurrency,
            ),
          };
        }(),
    ]),
  };
}

/// Returns the sentence under a budget's progress bar, such as "You can spend $5/day for 3 more
/// days", as the budget card shows it.
String budgetAmountPerDayText(
  AllWallets allWallets, {
  required Budget budget,
  required double totalAmount,
  required double budgetAmount,
  required int remainingDays,
}) {
  bool showTotalSpent = appStateSettings["showTotalSpentForBudget"] == true;
  double amountPerDay =
      ((totalAmount - budgetAmount) / remainingDays) *
      determineBudgetPolarity(budget);
  String remainingDaysText =
      "for".tr() +
      " " +
      remainingDays.toString() +
      " " +
      (remainingDays == 1 ? "more-day".tr() : "more-days".tr());
  bool isOverBudget =
      amountPerDay > 0 && budget.income || amountPerDay < 0 && !budget.income;
  if (isOverBudget) {
    return convertToMoney(
        currencyKey: budgetCurrency(allWallets, budget),
        allWallets,
          showTotalSpent ? totalAmount - budgetAmount : totalAmount,
        ) +
        (showTotalSpent ? (" " + "over".tr() + " ") : " / ") +
        convertToMoney(
            currencyKey: budgetCurrency(allWallets, budget),
            allWallets, budgetAmount) +
        " " +
        remainingDaysText;
  }
  return (amountPerDay < 0
          ? "saving-tracking".tr()
          : "spending-tracking".tr()) +
      " " +
      convertToMoney(
          currencyKey: budgetCurrency(allWallets, budget),
          allWallets, amountPerDay.abs()) +
      "/" +
      "day".tr() +
      " " +
      remainingDaysText;
}

/// Returns the widget entry of one budget in its period [range].
///
/// [totalSpent] is the budget's total with its polarity applied, so spending counts as positive
/// for an expense budget. `periodEnd` is the end of the period's last day, so Kotlin can place the
/// today marker at (now - periodStart) / (periodEnd - periodStart).
Map<String, Object> budgetWidgetEntry({
  required Budget budget,
  required double totalSpent,
  required AllWallets allWallets,
  required DateTimeRange range,
  required DateTime now,
  required Color accent,
}) {
  bool showTotalSpent = appStateSettings["showTotalSpentForBudget"] == true;
  double budgetAmount = budget.amount;
  bool overBudget = budgetAmount - totalSpent < 0;
  double shownAmount = showTotalSpent
      ? totalSpent
      : overBudget
      ? totalSpent - budgetAmount
      : budgetAmount - totalSpent;
  double percent = budgetAmount == 0 ? 0 : totalSpent / budgetAmount * 100;
  bool isOutOfRange =
      range.end.difference(now).inDays < 0 ||
      range.start.difference(now).inDays > 0;
  // The last day counts, so a period that ends today has one day left.
  int remainingDays = range.end.difference(now.justDay()).inDays + 1;
  return {
    "pk": budget.budgetPk,
    "name": budget.name,
    "amount": convertToMoney(
        currencyKey: budgetCurrency(allWallets, budget),
        allWallets, shownAmount),
    "suffix":
        ((overBudget
                    ? getBudgetOverSpentText(budget.income)
                    : getBudgetSpentText(budget.income)) +
                convertToMoney(
                    currencyKey: budgetCurrency(allWallets, budget),
                    allWallets, budgetAmount))
            .trim(),
    "percent": percent,
    "percentText": convertToPercent(percent, numberDecimals: 0),
    "periodStart": range.start.millisecondsSinceEpoch,
    "periodEnd": range.end.justDay(dayOffset: 1).millisecondsSinceEpoch,
    "startLabel": getWordedDateShort(range.start, showTodayTomorrow: false),
    "endLabel": getWordedDateShort(range.end, showTodayTomorrow: false),
    "perDay": isOutOfRange
        ? ""
        : budgetAmountPerDayText(
            allWallets,
            budget: budget,
            totalAmount: totalSpent,
            budgetAmount: budgetAmount,
            remainingDays: remainingDays,
          ),
    "fill": widgetRgbHex(HexColor(budget.colour, defaultColor: accent)),
  };
}

/// Returns the entry of a budget whose total the app has not computed: the configure dialog only
/// needs its key and name.
Map<String, Object> budgetWidgetNameEntry(Budget budget) => {
  "pk": budget.budgetPk,
  "name": budget.name,
};

Map<String, String> budgetWidgetData(List<Map<String, Object>> entries) {
  return {
    "budgetWidgetBudgets": jsonEncode(entries),
    "widgetDefaultBudgetPk": (appStateSettings["widgetBudgetPk"] ?? "")
        .toString(),
  };
}

/// Listens to [source] and forwards the stream [mapper] returns for its latest value, dropping the
/// previous inner stream on each new value.
Stream<T> switchMapStream<S, T>(
  Stream<S> source,
  Stream<T> Function(S value) mapper,
) {
  late StreamController<T> controller;
  StreamSubscription<S>? outer;
  StreamSubscription<T>? inner;
  controller = StreamController<T>(
    onListen: () {
      outer = source.listen((value) {
        inner?.cancel();
        inner = mapper(value)
            .listen(controller.add, onError: controller.addError);
      }, onError: controller.addError);
    },
    onCancel: () async {
      await inner?.cancel();
      await outer?.cancel();
    },
  );
  return controller.stream;
}

/// Emits the latest value of every stream in [streams] once each has emitted, then again whenever
/// any of them emits. Emits an empty list at once when [streams] is empty.
Stream<List<T>> combineLatestStreams<T>(List<Stream<T>> streams) {
  if (streams.isEmpty) return Stream.value(<T>[]);
  late StreamController<List<T>> controller;
  List<StreamSubscription<T>> subscriptions = [];
  controller = StreamController<List<T>>(
    onListen: () {
      List<T?> latest = List<T?>.filled(streams.length, null);
      List<bool> received = List<bool>.filled(streams.length, false);
      for (int i = 0; i < streams.length; i++) {
        subscriptions.add(
          streams[i].listen((value) {
            latest[i] = value;
            received[i] = true;
            if (received.every((value) => value)) {
              controller.add(List<T>.from(latest));
            }
          }, onError: controller.addError),
        );
      }
    },
    onCancel: () async {
      for (StreamSubscription<T> subscription in subscriptions) {
        await subscription.cancel();
      }
    },
  );
  return controller.stream;
}

/// Returns the account keys a home section's setting selects, or null for all accounts.
List<String>? selectedWalletPksForSection(
  List<TransactionWallet> pinned,
  String allWalletsSettingKey,
) {
  if (pinned.isEmpty || appStateSettings[allWalletsSettingKey] == true)
    return null;
  return pinned.map((wallet) => wallet.walletPk).toList();
}

/// Watches the Net Worth total and count for the accounts and period of the Net Worth sheet, the
/// same query as the home section.
Stream<TotalWithCount?> watchNetTotalForWidget(AllWallets allWallets) {
  return switchMapStream(
    database.getAllPinnedWallets(HomePageWidgetDisplay.NetWorth).$1,
    (List<TransactionWallet> pinned) => database.watchTotalWithCountOfWallet(
      isIncome: null,
      allWallets: allWallets,
      followCustomPeriodCycle: true,
      cycleSettingsExtension: "NetWorth",
      searchFilters: SearchFilters(
        walletPks:
            selectedWalletPksForSection(pinned, "netWorthAllWallets") ?? [],
      ),
    ),
  );
}

/// Watches the expense and income totals for the accounts and period of the Income & Expenses sheet,
/// the same queries as the home section. Emits the expense total first, then the income total.
Stream<List<TotalWithCount?>> watchIncomeExpenseForWidget(
  AllWallets allWallets,
) {
  return switchMapStream(
    database.getAllPinnedWallets(HomePageWidgetDisplay.AllSpendingSummary).$1,
    (List<TransactionWallet> pinned) {
      List<String> walletPks =
          selectedWalletPksForSection(pinned, "allSpendingSummaryAllWallets") ??
          [];
      Stream<TotalWithCount?> total(bool isIncome) =>
          database.watchTotalWithCountOfWallet(
            isIncome: isIncome,
            allWallets: allWallets,
            followCustomPeriodCycle: true,
            cycleSettingsExtension: "AllSpendingSummary",
            onlyIncomeAndExpense: true,
            searchFilters: SearchFilters(walletPks: walletPks),
          );
      return combineLatestStreams([total(false), total(true)]);
    },
  );
}

/// Watches what a budget counts in [range], with its polarity applied, the same query as the
/// budget card.
Stream<double> watchBudgetSpentForWidget(
  Budget budget,
  AllWallets allWallets,
  DateTimeRange range,
) {
  return database
      .watchTotalSpentInEachCategoryInTimeRangeFromCategories(
        allWallets: allWallets,
        start: range.start,
        end: range.end,
        categoryFks: budget.categoryFks,
        categoryFksExclude: budget.categoryFksExclude,
        budgetTransactionFilters: budget.budgetTransactionFilters,
        memberTransactionFilters: budget.memberTransactionFilters,
        onlyShowTransactionsBelongingToBudgetPk:
            budget.sharedKey != null || budget.addedTransactionsOnly == true
            ? budget.budgetPk
            : null,
        budget: budget,
        toCurrency: budgetCurrency(allWallets, budget),
      )
      .map(
        (categories) =>
            categories.fold<double>(
              0.0,
              (double total, category) => total + category.total,
            ) *
            determineBudgetPolarity(budget),
      );
}

/// Watches the widget entries of every unarchived budget. Without [withTotals], the entries hold
/// only key and name, which is all the configure dialog needs.
Stream<List<Map<String, Object>>> watchBudgetsForWidget(
  AllWallets allWallets, {
  required bool withTotals,
  required Color accent,
}) {
  return switchMapStream(database.watchAllBudgets(hideArchived: true), (
    List<Budget> budgets,
  ) {
    if (withTotals == false || budgets.isEmpty) {
      return Stream.value([
        for (Budget budget in budgets) budgetWidgetNameEntry(budget),
      ]);
    }
    return switchMapStream(watchBudgetHistories(database), (
      BudgetHistories histories,
    ) {
      DateTime now = DateTime.now();
      List<BudgetPeriod> periods = [
        for (Budget budget in budgets) histories.of(budget).current(now),
      ];
      return combineLatestStreams([
        for (BudgetPeriod period in periods)
          watchBudgetSpentForWidget(period.values, allWallets, period.range),
      ]).map(
        (totals) => [
          for (int i = 0; i < budgets.length; i++)
            budgetWidgetEntry(
              budget: periods[i].values,
              totalSpent: totals[i],
              allWallets: allWallets,
              range: periods[i].range,
              now: now,
              accent: accent,
            ),
        ],
      );
    });
  });
}

/// Watches every unarchived account with its balance.
Stream<List<WalletWithDetails>> watchAccountsForWidget() {
  return database.watchAllWalletsWithDetails(hideArchived: true);
}

/// Returns the Net Worth period label the widgets show.
String netTotalWidgetPeriodLabel() =>
    getLabelOfSelectedCustomPeriod("NetWorth");

/// Returns the Income & Expenses period label the widget shows.
String incomeExpenseWidgetPeriodLabel() =>
    getLabelOfSelectedCustomPeriod("AllSpendingSummary");

/// A tap on a widget, parsed from the launch URI the provider attached.
class HomeWidgetLaunch {
  const HomeWidgetLaunch(this.action, [this.parameters = const {}]);
  final String action;
  final Map<String, String> parameters;
}

class HomeWidgetActions {
  static const String addTransaction = "addTransactionWidget";
  static const String transfer = "transferTransactionWidget";
  static const String netWorth = "netWorthLaunchWidget";
  static const String search = "searchTransactionsWidget";
  static const String allSpending = "allSpendingWidget";
  static const String incomeExpense = "incomeExpenseWidget";
  static const String budget = "budgetWidget";
  static const String budgetsList = "budgetsListWidget";
  static const String account = "accountWidget";
}

/// Parses a launch URI such as `budgetWidget?budgetPk=3`. Returns null for no URI.
HomeWidgetLaunch? homeWidgetLaunchAction(Uri? uri) {
  if (uri == null) return null;
  return HomeWidgetLaunch(uri.path, uri.queryParameters);
}

/// Returns the settings that change what the widgets show, so a change restarts their streams.
String homeScreenWidgetSettingsSignature() {
  List<String> keys = [
    "widgetTheme",
    "widgetOpacity",
    "widgetAppColor",
    "widgetAccentColor",
    "widgetBudgetPk",
    "accentColor",
    "accentSystemColor",
    "materialYou",
    "locale",
    "showTotalSpentForBudget",
    "selectedWalletPk",
    "netWorthAllWallets",
    "allSpendingSummaryAllWallets",
    for (String extension in ["NetWorth", "AllSpendingSummary"]) ...[
      "selectedPeriodCycleType" + extension,
      "cyclePeriodLength" + extension,
      "cycleReoccurrence" + extension,
      "cycleStartDate" + extension,
      "customPeriodStartDate" + extension,
      "customPeriodEndDate" + extension,
      "customPeriodPastDays" + extension,
    ],
  ];
  return jsonEncode([
    DateTime.now().justDay().toIso8601String(),
    for (String key in keys) appStateSettings[key]?.toString(),
  ]);
}
