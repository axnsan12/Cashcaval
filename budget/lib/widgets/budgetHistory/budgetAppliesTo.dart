import 'package:budget/functions.dart';
import 'package:budget/struct/budgetHistory.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/animatedExpanded.dart';
import 'package:budget/widgets/budgetHistory/budgetPeriodText.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/radioItems.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/viewAllTransactionsButton.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Applies To: the periods that a change of a budget counts for (docs/features/budget-history.md §5.1).

/// A choice of Applies To on the page of the period [page].
class BudgetAppliesToChoice {
  const BudgetAppliesToChoice(this.appliesTo, this.page, {this.first, this.last});

  final BudgetAppliesTo appliesTo;
  final BudgetPeriod page;
  // Choose Periods only. No first period stands for the beginning, and no last one for no end.
  final BudgetPeriod? first;
  final BudgetPeriod? last;

  BudgetChangeRange get range => switch (appliesTo) {
    BudgetAppliesTo.fromThisPeriod => BudgetChangeRange.periods(page, null),
    BudgetAppliesTo.thisPeriod => BudgetChangeRange.periods(page, page),
    BudgetAppliesTo.allPeriods => BudgetChangeRange.all,
    BudgetAppliesTo.choosePeriods => BudgetChangeRange.periods(first, last),
  };

  /// The period whose values a page shows for this choice.
  BudgetPeriod get shown =>
      appliesTo == BudgetAppliesTo.choosePeriods ? first ?? last ?? page : page;

  /// Returns the periods for the end of a row or the subtitle of a sheet, such as "From Dec 1".
  String get label => switch (appliesTo) {
    BudgetAppliesTo.fromThisPeriod => _from(page),
    BudgetAppliesTo.thisPeriod => budgetPeriodName(page, short: true),
    BudgetAppliesTo.allPeriods => "budget-applies-all".tr(),
    BudgetAppliesTo.choosePeriods =>
      first == null && last == null
          ? "budget-applies-all".tr()
          : first == null
          ? "budget-applies-until".tr(args: [budgetDayText(last!.range.end)])
          : last == null
          ? _from(first!)
          : first == last
          ? budgetPeriodName(first!, short: true)
          : budgetRangeText(
              DateTimeRange(start: first!.range.start, end: last!.range.end),
              short: true,
            ),
  };

  static String _from(BudgetPeriod period) =>
      "budget-applies-from".tr(args: [budgetDayText(period.range.start)]);
}

String _descriptionOf(BudgetAppliesToChoice choice) {
  String andLater(BudgetPeriod period) =>
      "budget-applies-and-later".tr(args: [budgetDayWithYear(period.range.start)]);
  return switch (choice.appliesTo) {
    BudgetAppliesTo.fromThisPeriod => andLater(choice.page),
    BudgetAppliesTo.thisPeriod => budgetRangeText(choice.page.range),
    BudgetAppliesTo.allPeriods => "budget-applies-all-description".tr(),
    BudgetAppliesTo.choosePeriods => "",
  };
}

IconData appliesToIcon() =>
    appStateSettings["outlinedIcons"] ? Icons.date_range_outlined : Icons.date_range_rounded;

/// Opens BH-02. [onChanged] receives every choice, also the ones of the two period lists.
/// [scheduleChanged] greys out the choices that a new start day or length can't have.
void openBudgetAppliesToSheet(
  BuildContext context, {
  required BudgetHistory history,
  required BudgetAppliesToChoice choice,
  required void Function(BudgetAppliesToChoice choice) onChanged,
  bool scheduleChanged = false,
}) => openBottomSheet(
  context,
  fullSnap: true,
  PopupFramework(
    title: "budget-applies-to".tr(),
    child: BudgetAppliesToChoices(
      history: history,
      choice: choice,
      onChanged: onChanged,
      scheduleChanged: scheduleChanged,
    ),
  ),
);

/// The row of the edit page (BH-01), and with [outlined] off the one of the limits page (BH-04).
class BudgetAppliesToRow extends StatelessWidget {
  const BudgetAppliesToRow({
    required this.history,
    required this.choice,
    required this.onChanged,
    this.scheduleChanged = false,
    this.outlined = true,
    super.key,
  });

  final BudgetHistory history;
  final BudgetAppliesToChoice choice;
  final void Function(BudgetAppliesToChoice choice) onChanged;
  final bool scheduleChanged;
  final bool outlined;

  @override
  Widget build(BuildContext context) {
    void open() => openBudgetAppliesToSheet(
      context,
      history: history,
      choice: choice,
      onChanged: onChanged,
      scheduleChanged: scheduleChanged,
    );
    if (!outlined) {
      return SettingsContainer(
        title: "budget-applies-to".tr(),
        icon: appliesToIcon(),
        onTap: open,
        afterWidget: Container(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 14, vertical: 8),
          constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.45),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.secondaryContainer,
            borderRadius: BorderRadiusDirectional.circular(10),
          ),
          child: TextFont(
            text: choice.label,
            fontSize: 14,
            maxLines: 2,
            textColor: Theme.of(context).colorScheme.onSecondaryContainer,
          ),
        ),
      );
    }
    return SettingsContainer(
      isOutlined: true,
      isWideOutlined: true,
      title: "budget-applies-to".tr(),
      icon: appliesToIcon(),
      iconScale: 1,
      onTap: open,
      afterWidget: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.42),
        child: Padding(
          padding: const EdgeInsetsDirectional.only(start: 8, end: 10),
          child: TextFont(
            text: choice.label,
            fontSize: 14.5,
            maxLines: 2,
            textAlign: TextAlign.end,
            textColor: budgetSecondaryText(context),
          ),
        ),
      ),
    );
  }
}

/// The content of BH-02 and BH-03.
class BudgetAppliesToChoices extends StatefulWidget {
  const BudgetAppliesToChoices({
    required this.history,
    required this.choice,
    required this.onChanged,
    required this.scheduleChanged,
    super.key,
  });

  final BudgetHistory history;
  final BudgetAppliesToChoice choice;
  final void Function(BudgetAppliesToChoice choice) onChanged;
  final bool scheduleChanged;

  @override
  State<BudgetAppliesToChoices> createState() => _BudgetAppliesToChoicesState();
}

class _BudgetAppliesToChoicesState extends State<BudgetAppliesToChoices> {
  late BudgetAppliesToChoice choice = widget.choice;

  bool get choosing => choice.appliesTo == BudgetAppliesTo.choosePeriods;

  void change(BudgetAppliesToChoice changed) {
    setState(() => choice = changed);
    widget.onChanged(changed);
  }

  void pick(BudgetAppliesTo appliesTo) {
    BudgetPeriod page = widget.choice.page;
    if (appliesTo != BudgetAppliesTo.choosePeriods) {
      change(BudgetAppliesToChoice(appliesTo, page));
      popRoute(context);
    } else if (!choosing) {
      // Starts from the periods of the choice before it.
      change(
        BudgetAppliesToChoice(
          appliesTo,
          page,
          first: choice.appliesTo == BudgetAppliesTo.allPeriods ? null : page,
          last: choice.appliesTo == BudgetAppliesTo.thisPeriod ? page : null,
        ),
      );
      // The sheet grows with the two lists once they have unfolded.
      Future.delayed(const Duration(milliseconds: 350), () {
        if (mounted) bottomSheetControllerGlobal.snapToExtent(0);
      });
    }
  }

  void pickFirst(BudgetPeriod? first) {
    BudgetPeriod? last = choice.last;
    if (first != null && last != null && last.range.end.isBefore(first.range.start)) last = first;
    change(BudgetAppliesToChoice(choice.appliesTo, choice.page, first: first, last: last));
  }

  void pickLast(BudgetPeriod? last) =>
      change(BudgetAppliesToChoice(choice.appliesTo, choice.page, first: choice.first, last: last));

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (BudgetAppliesTo item in BudgetAppliesTo.values)
          _Disabled(
            disabled:
                widget.scheduleChanged &&
                (item == BudgetAppliesTo.thisPeriod || item == BudgetAppliesTo.choosePeriods),
            child: RadioItems<BudgetAppliesTo>(
              key: ValueKey((item, choice.appliesTo)),
              items: [item],
              initial: choice.appliesTo,
              displayFilter: (item) => switch (item) {
                BudgetAppliesTo.fromThisPeriod => "budget-applies-from-this".tr(),
                BudgetAppliesTo.thisPeriod => "budget-applies-this".tr(),
                BudgetAppliesTo.allPeriods => "budget-applies-all".tr(),
                BudgetAppliesTo.choosePeriods => "budget-applies-choose".tr(),
              },
              getDescription: (item) =>
                  _descriptionOf(BudgetAppliesToChoice(item, widget.choice.page)),
              onChanged: pick,
            ),
          ),
        AnimatedExpanded(
          expand: choosing,
          child: Column(
            children: [
              const SizedBox(height: 8),
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: _PeriodField(
                        key: const ValueKey("budget-applies-first"),
                        label: "budget-applies-first".tr(),
                        value: choice.first == null
                            ? "budget-first-period".tr()
                            : budgetPeriodName(choice.first!),
                        onTap: () => openBudgetPeriodList(
                          context,
                          title: "budget-applies-first".tr(),
                          history: widget.history,
                          selected: choice.first,
                          openLabel: "budget-first-period".tr(),
                          onSelected: pickFirst,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _PeriodField(
                        key: const ValueKey("budget-applies-last"),
                        label: "budget-applies-last".tr(),
                        value: choice.last == null
                            ? "budget-no-end".tr()
                            : budgetPeriodName(choice.last!),
                        onTap: () => openBudgetPeriodList(
                          context,
                          title: "budget-applies-last".tr(),
                          history: widget.history,
                          selected: choice.last,
                          from: choice.first,
                          openLabel: "budget-no-end".tr(),
                          onSelected: pickLast,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Button(label: "done".tr(), expandedLayout: true, onTap: () => popRoute(context)),
            ],
          ),
        ),
      ],
    );
  }
}

class _Disabled extends StatelessWidget {
  const _Disabled({required this.disabled, required this.child});
  final bool disabled;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!disabled) return child;
    return Semantics(
      enabled: false,
      child: IgnorePointer(child: Opacity(opacity: 0.4, child: child)),
    );
  }
}

class _PeriodField extends StatelessWidget {
  const _PeriodField({required this.label, required this.value, required this.onTap, super.key});
  final String label;
  final String value;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tappable(
      onTap: onTap,
      color: Theme.of(context).colorScheme.secondaryContainer,
      borderRadius: 12,
      child: Padding(
        padding: const EdgeInsetsDirectional.only(start: 14, end: 6, top: 8, bottom: 8),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextFont(text: label, fontSize: 12, textColor: budgetSecondaryText(context)),
                  TextFont(text: value, fontSize: 15, maxLines: 3),
                ],
              ),
            ),
            Icon(
              appStateSettings["outlinedIcons"]
                  ? Icons.arrow_drop_down_outlined
                  : Icons.arrow_drop_down_rounded,
            ),
          ],
        ),
      ),
    );
  }
}

/// Opens the periods of a budget as a list, newest first. The first entry, [openLabel], stands for the
/// beginning or for no end, and gives [onSelected] null. Only the periods from [from] on are listed when it
/// is given.
void openBudgetPeriodList(
  BuildContext context, {
  required String title,
  required BudgetHistory history,
  required BudgetPeriod? selected,
  required String openLabel,
  required void Function(BudgetPeriod? period) onSelected,
  BudgetPeriod? from,
}) => openBottomSheet(
  context,
  fullSnap: true,
  // The sheet below keeps its own controller.
  useCustomController: true,
  reAssignBottomSheetControllerGlobal: false,
  PopupFramework(
    title: title,
    child: _BudgetPeriodList(
      history: history,
      selected: selected,
      openLabel: openLabel,
      onSelected: onSelected,
      from: from,
    ),
  ),
);

class _BudgetPeriodList extends StatefulWidget {
  const _BudgetPeriodList({
    required this.history,
    required this.selected,
    required this.openLabel,
    required this.onSelected,
    required this.from,
  });

  final BudgetHistory history;
  final BudgetPeriod? selected;
  final String openLabel;
  final void Function(BudgetPeriod? period) onSelected;
  final BudgetPeriod? from;

  @override
  State<_BudgetPeriodList> createState() => _BudgetPeriodListState();
}

class _BudgetPeriodListState extends State<_BudgetPeriodList> {
  static const int _laterPeriods = 6;
  static const int _morePeriods = 24;

  late final BudgetPeriod current = widget.history.current();
  int loaded = _morePeriods;

  @override
  Widget build(BuildContext context) {
    List<BudgetPeriod> later = [];
    BudgetPeriod last = current;
    for (int i = 0; i < _laterPeriods; i++) {
      last = widget.history.after(last);
      later.insert(0, last);
    }
    bool listed(BudgetPeriod period) =>
        widget.from == null || !period.range.start.isBefore(widget.from!.range.start);
    List<BudgetPeriod> past = widget.history.lastPeriods(loaded);
    bool hasMore = listed(past.last) && past.last != widget.from;
    return Column(
      children: [
        RadioItems<BudgetPeriod?>(
          initial: widget.selected,
          items: [
            null,
            for (BudgetPeriod period in [...later, ...past])
              if (listed(period)) period,
          ],
          displayFilter: (period) => period == null ? widget.openLabel : budgetPeriodName(period),
          // Together with the row's own padding, it ends 16 from the edge, as the names of long rows do.
          getEndWidget: (period) => period == current
              ? Padding(
                  padding: const EdgeInsetsDirectional.only(end: 9),
                  child: TextFont(
                    text: "current-period".tr(),
                    fontSize: 14,
                    textColor: budgetSecondaryText(context),
                  ),
                )
              : null,
          onChanged: (period) {
            widget.onSelected(period);
            popRoute(context);
          },
        ),
        if (hasMore)
          Padding(
            padding: const EdgeInsetsDirectional.only(top: 8),
            child: LowKeyButton(
              onTap: () => setState(() => loaded += _morePeriods),
              text: "view-more".tr(),
            ),
          ),
      ],
    );
  }
}
