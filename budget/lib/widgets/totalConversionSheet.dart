import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/transactionFilters.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/exchangeRateHistory.dart';
import 'package:budget/struct/external/backgroundReads.dart';
import 'package:budget/struct/external/recordedReads.dart';
import 'package:budget/struct/settingsTables.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/tabStreamBuilder.dart';
import 'package:budget/widgets/watchAllWallets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// The rows of one currency in a total, and how they converted into the total's currency.
class CurrencyBreakdown {
  CurrencyBreakdown(this.currency);
  final String currency;
  double sum = 0;
  double converted = 0;
  int count = 0;
  int dayRateCount = 0;
  int fixedByUserCount = 0;
  int statementCount = 0;
  // Payments in another currency: those that count as they were paid, because the total is in their currency, and
  // those that convert from what was paid.
  int asPaidCount = 0;
  int fromOriginalCount = 0;
  int approximateCount = 0;
  // The day rates used, per unit of the currency that is not the primary one.
  double? lowestRate;
  double? highestRate;
}

// A total split by currency, with what today's rates would give.
class TotalBreakdown {
  TotalBreakdown(this.to);
  final String to;
  final Map<String, CurrencyBreakdown> currencies = {};
  double atTodaysRates = 0;
  // The rows that count with an estimated amount, and what they add to the total.
  int estimateCount = 0;
  double estimates = 0;

  double get total => currencies.values.fold(0, (sum, c) => sum + c.converted);
  int get approximateCount =>
      currencies.values.fold(0, (sum, c) => sum + c.approximateCount);
  // Whether the total has something to explain: conversions, or amounts that the bank hasn't confirmed.
  bool get hasDetails => hasConversions || estimateCount > 0;
  // Whether any amount is in a currency other than the total's.
  bool get hasConversions => currencies.keys.any((currency) => currency != to);
}

// Splits `rows` by account currency and converts each into `to` as the totals do: an amount in `to`
// as it is, else a fixed rate, else the rate of its day.
TotalBreakdown totalBreakdown(
  Iterable<Transaction> rows, {
  required AllWallets allWallets,
  required String to,
  required DatedRates rates,
  Map<String, dynamic>? settings,
}) {
  TotalBreakdown breakdown = TotalBreakdown(to);
  String? primary =
      primaryCurrency(allWallets, appStateSettingsPassed: settings);
  for (Transaction row in rows) {
    String currency = allWallets.indexedByPk[row.walletFk]?.currency ?? to;
    CurrencyBreakdown entry =
        breakdown.currencies[currency] ??= CurrencyBreakdown(currency);
    entry.count++;
    entry.sum += row.amount;
    double converted = transactionAmountIn(row,
        accountCurrency: currency,
        to: to,
        appStateSettingsPassed: settings,
        rates: rates);
    entry.converted += converted;
    if (hasEstimatedAmount(row) && row.originalCurrency != to) {
      breakdown.estimateCount++;
      breakdown.estimates += converted;
    }
    breakdown.atTodaysRates += row.amount *
        todaysRatio(currency, to, appStateSettingsPassed: settings);
    if (currency == to) continue;
    if (row.originalAmount != null) {
      if (row.originalCurrency == to) {
        entry.asPaidCount++;
      } else {
        entry.fromOriginalCount++;
      }
      continue;
    }
    if (row.exchangeRate != null && row.exchangeRateCurrency != null) {
      if (row.exchangeRateOrigin == FixedRateOrigin.statement) {
        entry.statementCount++;
      } else {
        entry.fixedByUserCount++;
      }
      continue;
    }
    String day = dayOf(row.dateCreated);
    entry.dayRateCount++;
    if (rates.isApproximate(day, currency, to)) entry.approximateCount++;
    double rate = fixedRateLabel(
      accountCurrency: currency,
      rate: rates.rateOn(day, currency, to),
      rateCurrency: to,
      primaryCurrency: primary,
    ).value;
    entry.lowestRate =
        entry.lowestRate == null || rate < entry.lowestRate! ? rate : entry.lowestRate;
    entry.highestRate = entry.highestRate == null || rate > entry.highestRate!
        ? rate
        : entry.highestRate;
  }
  return breakdown;
}

String _count(int count) => count == 1
    ? "breakdown-transaction".tr()
    : "breakdown-transactions".tr(args: [count.toString()]);

// Returns the line under a currency's sum: how its rows converted.
String currencyBreakdownDetail(
    AllWallets allWallets, CurrencyBreakdown entry, String to) {
  if (entry.currency == to) {
    return "breakdown-same-currency".tr(args: [_count(entry.count)]);
  }
  List<String> parts = [];
  if (entry.dayRateCount > 0) {
    String low = formatRate(allWallets, entry.lowestRate!);
    String high = formatRate(allWallets, entry.highestRate!);
    parts.add(entry.dayRateCount == 1 || low == high
        ? "breakdown-day-rate-one"
            .tr(args: [entry.dayRateCount.toString(), low])
        : "breakdown-day-rates"
            .tr(args: [entry.dayRateCount.toString(), low, high]));
  }
  if (entry.asPaidCount > 0) {
    parts.add("breakdown-as-paid".tr(args: [entry.asPaidCount.toString()]));
  }
  if (entry.fromOriginalCount > 0) {
    parts.add("breakdown-from-original"
        .tr(args: [entry.fromOriginalCount.toString()]));
  }
  if (entry.statementCount > 0) {
    parts.add("breakdown-statement-rate"
        .tr(args: [entry.statementCount.toString()]));
  }
  if (entry.fixedByUserCount > 0) {
    parts.add(
        "breakdown-fixed-rate".tr(args: [entry.fixedByUserCount.toString()]));
  }
  return parts.join(" · ");
}

// The sheet "How This Total Is Converted": one card per currency, the total, the limit and what
// today's rates would give.
class TotalConversionSheet extends StatelessWidget {
  const TotalConversionSheet({
    required this.breakdown,
    this.limit,
    this.polarity = 1,
    super.key,
  });
  final TotalBreakdown breakdown;
  final double? limit;
  // -1 for an expense budget, whose spending shows as positive.
  final int polarity;

  @override
  Widget build(BuildContext context) {
    AllWallets allWallets = Provider.of<AllWallets>(context);
    String money(double value, String currency) =>
        convertToMoney(allWallets, value, currencyKey: currency);
    String approximateMark = breakdown.approximateCount > 0 ? "≈ " : "";
    List<CurrencyBreakdown> currencies = breakdown.currencies.values.toList()
      ..sort((a, b) => a.currency == breakdown.to
          ? -1
          : b.currency == breakdown.to
              ? 1
              : a.currency.compareTo(b.currency));
    return PopupFramework(
      title: "how-total-converted".tr(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (CurrencyBreakdown entry in currencies)
            Container(
              margin: const EdgeInsetsDirectional.only(bottom: 8),
              padding: const EdgeInsetsDirectional.symmetric(
                  horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: getColor(context, "lightDarkAccentHeavyLight"),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextFont(
                    text: money(entry.sum * polarity, entry.currency) +
                        (entry.currency == breakdown.to
                            ? ""
                            : " → " +
                                money(entry.converted * polarity,
                                    breakdown.to)),
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    maxLines: 2,
                  ),
                  SizedBox(height: 2),
                  TextFont(
                    text: currencyBreakdownDetail(
                        allWallets, entry, breakdown.to),
                    fontSize: 13,
                    maxLines: 3,
                    textColor: getColor(context, "textLight"),
                  ),
                ],
              ),
            ),
          SizedBox(height: 6),
          TextFont(
            text: "breakdown-total".tr(args: [
              approximateMark + money(breakdown.total * polarity, breakdown.to)
            ]),
            fontSize: 16,
            fontWeight: FontWeight.bold,
          ),
          if (breakdown.estimateCount > 0)
            TextFont(
              text: (breakdown.estimateCount == 1
                          ? "breakdown-estimate"
                          : "breakdown-estimates")
                      .tr(args: [breakdown.estimateCount.toString()]) +
                  " · " +
                  money(breakdown.estimates * polarity, breakdown.to),
              fontSize: 15,
            ),
          if (limit != null)
            TextFont(
              text: "breakdown-limit".tr(args: [money(limit!, breakdown.to)]),
              fontSize: 15,
            ),
          SizedBox(height: 4),
          TextFont(
            text: "breakdown-todays-rate".tr(args: [
              money(breakdown.atTodaysRates * polarity, breakdown.to)
            ]),
            fontSize: 13,
            maxLines: 2,
            textColor: getColor(context, "textLight"),
          ),
          if (breakdown.approximateCount > 0) ...[
            SizedBox(height: 6),
            TextFont(
              text: "breakdown-approximate"
                  .tr(args: [_count(breakdown.approximateCount)]),
              fontSize: 13,
              maxLines: 3,
              textColor: getColor(context, "warningOrange"),
            ),
          ],
        ],
      ),
    );
  }
}

// The rows of a total, as getTransactionsInTimeRangeFromCategories selects them. Holds plain data, because the rows are
// read and added up in another isolate.
class TotalRows {
  const TotalRows({
    required this.start,
    required this.end,
    this.categoryFks,
    this.categoryFksExclude,
    this.isIncome,
    this.budgetTransactionFilters,
    this.memberTransactionFilters,
    this.member,
    this.onlyShowTransactionsBelongingToBudgetPk,
    this.budget,
    this.walletPks,
    this.followCustomPeriodCycle = false,
    this.searchFilters,
    this.forcedDateTimeRange,
    this.withoutCorrections = false,
  });
  final DateTime start;
  final DateTime end;
  final List<String>? categoryFks;
  final List<String>? categoryFksExclude;
  final bool? isIncome;
  final List<BudgetTransactionFilters>? budgetTransactionFilters;
  final List<String>? memberTransactionFilters;
  final String? member;
  final String? onlyShowTransactionsBelongingToBudgetPk;
  final Budget? budget;
  final List<String>? walletPks;
  final bool followCustomPeriodCycle;
  final SearchFilters? searchFilters;
  final DateTimeRange? forcedDateTimeRange;
  // Leaves out balance corrections.
  final bool withoutCorrections;

  Future<List<Transaction>> read(FinanceDatabase db) async {
    List<Transaction> rows = await db
          .getTransactionsInTimeRangeFromCategories(
            start, end, categoryFks, categoryFksExclude, true, isIncome,
            budgetTransactionFilters, memberTransactionFilters,
            member: member,
            onlyShowTransactionsBelongingToBudgetPk: onlyShowTransactionsBelongingToBudgetPk,
            budget: budget,
            walletPks: walletPks,
            followCustomPeriodCycle: followCustomPeriodCycle,
            searchFilters: searchFilters,
            forcedDateTimeRange: forcedDateTimeRange,
          )
          .first;
    return [
      for (Transaction row in rows)
        if (!withoutCorrections || row.categoryFk != "0") row,
    ];
  }
}

// The breakdown of `rows`, for `watchReads`.
Future<TotalBreakdown> Function(ReadSession session) totalBreakdownJob(
  TotalRows rows,
  AllWallets allWallets,
  String to,
  DatedRates rates,
) =>
    (session) async =>
        totalBreakdown(await rows.read(session.db), allWallets: allWallets, to: to, rates: rates);

// The ⓘ next to a total that holds amounts in other currencies or estimates, amber when a rate of another day was
// used. Hidden when every amount is final and in the total's currency.
class TotalConversionInfoButton extends StatelessWidget {
  const TotalConversionInfoButton({
    required this.rows,
    required this.to,
    this.limit,
    this.polarity = 1,
    super.key,
  });
  final TotalRows rows;
  final String to;
  final double? limit;
  final int polarity;

  @override
  Widget build(BuildContext context) {
    if (!exchangeRatesByDateOn()) return SizedBox.shrink();
    DatedRates rates = watchDatedRatesOf(context);
    AllWallets allWallets = Provider.of<AllWallets>(context);
    return TabStreamBuilder<TotalBreakdown>(
      stream: watchReads(
        database,
        tablesOfTransactionQueries(database),
        totalBreakdownJob(rows, allWallets, to, rates),
      ),
      builder: (context, snapshot) {
        TotalBreakdown? breakdown = snapshot.data;
        // watchReads has logged an error.
        if (snapshot.hasError || breakdown == null || !breakdown.hasDetails) return SizedBox.shrink();
        return IconButton(
          tooltip: "how-total-converted".tr(),
          padding: EdgeInsets.zero,
          constraints: BoxConstraints(minWidth: 32, minHeight: 32),
          iconSize: 20,
          icon: Icon(
            Icons.info_outline_rounded,
            color: breakdown.approximateCount > 0
                ? getColor(context, "warningOrange")
                : getColor(context, "textLight"),
          ),
          onPressed: () => openBottomSheet(
            context,
            TotalConversionSheet(
              breakdown: breakdown,
              limit: limit,
              polarity: polarity,
            ),
          ),
        );
      },
    );
  }
}
