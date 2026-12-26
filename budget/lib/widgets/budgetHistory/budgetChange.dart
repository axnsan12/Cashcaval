import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addBudgetPage.dart' show nameRecurrence, namesRecurrence;
import 'package:budget/struct/budgetHistory.dart';
import 'package:budget/struct/budgetHistoryStorage.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/budgetHistory/budgetPeriodText.dart';
import 'package:budget/widgets/budgetTransactionTypes.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/navigationFramework.dart' show navigatorKey;
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// What changed between two periods of a budget, on the History page (docs/features/budget-history.md §6).

/// One difference in words: "Limit", "1,000.00" and "1,200.00". A list, such as the accounts, has the
/// names that were added and removed instead.
class BudgetDifferenceText {
  const BudgetDifferenceText(this.label, {this.before, this.after, this.lines = const []});
  final String label;
  final String? before;
  final String? after;
  final List<String> lines;

  /// Returns the difference on one line, such as "Limit 1,000.00 → 1,200.00".
  String get short => before == null ? label : "$label $before → $after";
}

/// Returns [differences] in words. The limit of a category that is gone is left out.
List<BudgetDifferenceText> budgetDifferenceTexts(
  List<BudgetDifference> differences, {
  required AllWallets allWallets,
  required Map<String, TransactionCategory> categories,
}) {
  List<String> changes(List<String>? before, List<String>? after, String Function(String) name) {
    Set<String> had = {...?before};
    Set<String> has = {...?after};
    return [
      for (String pk in has.difference(had)) "+ " + name(pk),
      for (String pk in had.difference(has)) "− " + name(pk),
    ];
  }

  String categoryName(String pk) => categories[pk]?.name ?? pk;
  String limitText(Budget values, SpanCategoryLimit? limit) => limit == null
      ? "–"
      : values.isAbsoluteSpendingLimit
      ? convertToMoney(
          allWallets,
          limit.amount,
          currencyKey: allWallets.indexedByPk[limit.walletFk]?.currency,
        )
      : convertToPercent(limit.amount, numberDecimals: 2, shouldRemoveTrailingZeroes: true);

  List<BudgetDifferenceText> describe(BudgetDifference difference) {
    Budget before = difference.before;
    Budget after = difference.after;
    BudgetDifferenceText words(String label, String Function(Budget budget) value) =>
        BudgetDifferenceText(label, before: value(before), after: value(after));
    switch (difference.field) {
      case null:
        if (!categories.containsKey(difference.categoryFk)) return [];
        return [
          BudgetDifferenceText(
            "budget-change-category-limit".tr(args: [categoryName(difference.categoryFk!)]),
            before: limitText(before, difference.limitBefore),
            after: limitText(after, difference.limitAfter),
          ),
        ];
      case BudgetField.limit:
        return [
          words(
            "budget-change-limit".tr(),
            (b) => convertToMoney(allWallets, b.amount, currencyKey: budgetCurrency(allWallets, b)),
          ),
        ];
      case BudgetField.income:
        return [
          words(
            "budget-change-type".tr(),
            (b) => (b.income ? "savings-budget" : "expense-budget").tr(),
          ),
        ];
      case BudgetField.schedule:
        if (before.reoccurrence != after.reoccurrence ||
            before.periodLength != after.periodLength) {
          return [words("budget-change-length".tr(), _lengthText)];
        }
        return [words("budget-change-start-day".tr(), _startDayText)];
      case BudgetField.accounts:
        return [
          BudgetDifferenceText(
            "included-accounts".tr(),
            lines: (before.walletFks ?? []).isEmpty || (after.walletFks ?? []).isEmpty
                ? [
                    for (String pk in after.walletFks ?? []) allWallets.indexedByPk[pk]?.name ?? pk,
                    if ((after.walletFks ?? []).isEmpty) "all-accounts".tr(),
                  ]
                : changes(
                    before.walletFks,
                    after.walletFks,
                    (pk) => allWallets.indexedByPk[pk]?.name ?? pk,
                  ),
          ),
        ];
      case BudgetField.categories:
        List<String> included(Budget b) => b.categoryFks ?? [];
        List<String> excluded(Budget b) => b.categoryFksExclude ?? [];
        return [
          if (included(before).isNotEmpty || included(after).isNotEmpty)
            BudgetDifferenceText(
              "included-categories".tr(),
              lines: included(before).isEmpty || included(after).isEmpty
                  ? [
                      for (String pk in included(after)) categoryName(pk),
                      if (included(after).isEmpty) "all-categories".tr(),
                    ]
                  : changes(included(before), included(after), categoryName),
            ),
          if (changes(excluded(before), excluded(after), categoryName).isNotEmpty)
            BudgetDifferenceText(
              "excluded-categories".tr(),
              lines: changes(excluded(before), excluded(after), categoryName),
            ),
        ];
      case BudgetField.types:
        return [
          BudgetDifferenceText(
            "included-transaction-types".tr(),
            lines: [
              for (BudgetTransactionFilters filter
                  in after.budgetTransactionFilters ?? BudgetTransactionFilters.values.skip(1))
                budgetTransactionFilterLabelKey(filter, isIncomeBudget: after.income).tr(),
            ],
          ),
        ];
      case BudgetField.limitType:
        return [
          words(
            (after.income ? "saving-goal-type" : "spending-limit-type").tr(),
            (b) => (b.isAbsoluteSpendingLimit ? "amount" : "percent").tr().capitalizeFirst,
          ),
        ];
    }
  }

  return [for (BudgetDifference difference in differences) ...describe(difference)];
}

String _lengthText(Budget budget) => budget.periodLength == 1
    ? nameRecurrence[budget.reoccurrence].toString().tr().toLowerCase()
    : budget.periodLength.toString() +
          " " +
          namesRecurrence[budget.reoccurrence].toString().tr().toLowerCase();

String _startDayText(Budget budget) {
  String? locale = navigatorKey.currentContext?.locale.toString();
  return switch (budget.reoccurrence) {
    BudgetReoccurence.weekly => DateFormat.EEEE(locale).format(budget.startDate),
    BudgetReoccurence.monthly => budget.startDate.day.toString(),
    _ => budgetDayText(budget.startDate),
  };
}

/// The line between two periods that says what changed (BH-05), and above the current period the one of
/// a change planned for later. A tap opens BH-06.
class BudgetChangeLine extends StatelessWidget {
  const BudgetChangeLine({
    required this.history,
    required this.earlier,
    required this.later,
    required this.categories,
    super.key,
  });

  final BudgetHistory history;
  final BudgetPeriod earlier;
  final BudgetPeriod later;
  final Map<String, TransactionCategory> categories;

  @override
  Widget build(BuildContext context) {
    List<BudgetDifferenceText> texts = budgetDifferenceTexts(
      history.differences(earlier, later),
      allWallets: Provider.of<AllWallets>(context),
      categories: categories,
    );
    if (texts.isEmpty) return const SizedBox.shrink();
    bool planned = later.range.start.isAfter(DateTime.now());
    Color color = Theme.of(context).colorScheme.primary;
    return Tappable(
      color: Colors.transparent,
      borderRadius: 10,
      onTap: () => openBudgetChangeSheet(
        context,
        history: history,
        earlier: earlier,
        later: later,
        categories: categories,
      ),
      child: Padding(
        padding: const EdgeInsetsDirectional.only(start: 16, end: 8, top: 7, bottom: 7),
        child: Row(
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: planned ? null : color,
                border: Border.all(color: color, width: 1.5),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: TextFont(
                text: [
                  budgetDayText(later.range.start),
                  texts.first.short,
                  if (texts.length > 1)
                    "budget-change-more".tr(args: [(texts.length - 1).toString()]),
                ].join(" · "),
                fontSize: 14,
                maxLines: 3,
                textColor: budgetSecondaryText(context),
              ),
            ),
            Icon(
              appStateSettings["outlinedIcons"]
                  ? Icons.chevron_right_outlined
                  : Icons.chevron_right_rounded,
              size: 18,
              color: budgetSecondaryText(context),
            ),
          ],
        ),
      ),
    );
  }
}

/// Opens BH-06: every difference between two periods, and Apply to Earlier Periods.
void openBudgetChangeSheet(
  BuildContext context, {
  required BudgetHistory history,
  required BudgetPeriod earlier,
  required BudgetPeriod later,
  required Map<String, TransactionCategory> categories,
}) => openBottomSheet(
  context,
  PopupFramework(
    title: (later.range.start.isAfter(DateTime.now()) ? "budget-changes-on" : "budget-changed-on")
        .tr(args: [budgetDayText(later.range.start)]),
    child: BudgetChangeDetails(
      history: history,
      earlier: earlier,
      later: later,
      categories: categories,
    ),
  ),
);

class BudgetChangeDetails extends StatelessWidget {
  const BudgetChangeDetails({
    required this.history,
    required this.earlier,
    required this.later,
    required this.categories,
    super.key,
  });

  final BudgetHistory history;
  final BudgetPeriod earlier;
  final BudgetPeriod later;
  final Map<String, TransactionCategory> categories;

  @override
  Widget build(BuildContext context) {
    DateTime? since = history.sameValuesSince(earlier);
    String until = budgetDayWithYear(earlier.range.end);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 16, vertical: 8),
          decoration: BoxDecoration(
            color: getColor(context, "lightDarkAccentHeavyLight"),
            borderRadius: BorderRadiusDirectional.circular(15),
          ),
          child: Column(
            children: [
              for (BudgetDifferenceText text in budgetDifferenceTexts(
                history.differences(earlier, later),
                allWallets: Provider.of<AllWallets>(context),
                categories: categories,
              ))
                _DifferenceRow(text),
            ],
          ),
        ),
        const SizedBox(height: 12),
        TextFont(
          text: since == null
              ? "budget-change-apply-note".tr(args: [until])
              : "budget-change-apply-note-range".tr(args: [budgetDayWithYear(since), until]),
          fontSize: 14,
          maxLines: 6,
          textColor: budgetSecondaryText(context),
        ),
        const SizedBox(height: 12),
        Button(
          label: "budget-change-apply".tr(),
          expandedLayout: true,
          color: Theme.of(context).colorScheme.secondaryContainer,
          textColor: Theme.of(context).colorScheme.onSecondaryContainer,
          onTap: () async {
            popRoute(context);
            await applyChangeToEarlierPeriods(
              database,
              budgetPk: history.budget.budgetPk,
              firstDay: later.range.start,
            );
          },
        ),
      ],
    );
  }
}

class _DifferenceRow extends StatelessWidget {
  const _DifferenceRow(this.text);
  final BudgetDifferenceText text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            flex: 4,
            child: TextFont(
              text: text.label,
              fontSize: 15,
              maxLines: 3,
              textColor: budgetSecondaryText(context),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            flex: 6,
            child: Wrap(
              alignment: WrapAlignment.end,
              spacing: 6,
              children: text.before == null
                  ? [
                      TextFont(
                        text: text.lines.join("\n"),
                        fontSize: 15,
                        maxLines: 50,
                        textAlign: TextAlign.end,
                        fontWeight: FontWeight.bold,
                      ),
                    ]
                  : [
                      TextFont(
                        text: text.before! + " →",
                        fontSize: 15,
                        textColor: budgetSecondaryText(context),
                      ),
                      TextFont(text: text.after!, fontSize: 15, fontWeight: FontWeight.bold),
                    ],
            ),
          ),
        ],
      ),
    );
  }
}
