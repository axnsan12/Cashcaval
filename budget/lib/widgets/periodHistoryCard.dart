import 'dart:math';

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/periodHistory.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

/// Returns the label of a span of history periods, such as "Aug 1 – Dec 31".
/// The start carries its year when the span crosses a year, and the end
/// carries its year when it is not the current one.
String periodHistoryRangeLabel(DateTimeRange range) {
  String start = getWordedDateShort(
    range.start,
    includeYear: range.start.year != range.end.year,
    showTodayTomorrow: false,
  );
  String end = getWordedDateShort(
    range.end,
    includeYear: range.end.year != DateTime.now().year,
    showTodayTomorrow: false,
  );
  return start == end ? start : start + " – " + end;
}

/// Returns the colour of a net total on the History tab. Net totals are
/// coloured only when the Colorful Net Totals setting is on.
Color periodNetTotalColor(BuildContext context, double netTotal) {
  if (appStateSettings["netTotalsColorful"] != true ||
      periodNetTotalIsZero(netTotal))
    return getColor(context, "black");
  return netTotal > 0
      ? getColor(context, "incomeAmount")
      : getColor(context, "expenseAmount");
}

/// Opens the popup that explains which periods the average counts.
Future<void> openAverageInfoPopup(BuildContext context) async {
  await openPopup(
    context,
    icon: appStateSettings["outlinedIcons"]
        ? Icons.insights_outlined
        : Icons.insights_rounded,
    title: "average-info-title".tr(),
    description: "average-info-description".tr(),
    onSubmitLabel: "ok".tr(),
    onSubmit: () => popRoute(context),
  );
}

/// Shows [count] periods with a minus button before it and a plus button
/// after it. Each button calls [onChanged] with the count one lower or one
/// higher. The minus button turns faint and stops responding at [min].
class PeriodCountStepper extends StatelessWidget {
  const PeriodCountStepper({
    required this.count,
    required this.onChanged,
    this.min = minHistoryPeriodsLoaded,
    super.key,
  });

  final int count;
  final ValueChanged<int> onChanged;
  final int min;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _PeriodStepperButton(
          key: ValueKey("period-stepper-minus"),
          tooltip: "fewer-periods".tr(),
          icon: appStateSettings["outlinedIcons"]
              ? Icons.remove_outlined
              : Icons.remove_rounded,
          onTap: count > min ? () => onChanged(count - 1) : null,
        ),
        ConstrainedBox(
          constraints: BoxConstraints(minWidth: 56),
          child: Padding(
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 4),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFont(
                  key: ValueKey("period-stepper-count"),
                  text: count.toString(),
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  textAlign: TextAlign.center,
                ),
                TextFont(
                  text: count == 1
                      ? "period-count-singular".tr()
                      : "period-count-plural".tr(),
                  fontSize: 12,
                  textAlign: TextAlign.center,
                  maxLines: 1,
                ),
              ],
            ),
          ),
        ),
        _PeriodStepperButton(
          key: ValueKey("period-stepper-plus"),
          tooltip: "more-periods".tr(),
          icon: appStateSettings["outlinedIcons"]
              ? Icons.add_outlined
              : Icons.add_rounded,
          onTap: () => onChanged(count + 1),
        ),
      ],
    );
  }
}

class _PeriodStepperButton extends StatelessWidget {
  const _PeriodStepperButton({
    required this.tooltip,
    required this.icon,
    required this.onTap,
    super.key,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: AnimatedOpacity(
        duration: Duration(milliseconds: 200),
        opacity: onTap == null ? 0.3 : 1,
        child: IgnorePointer(
          ignoring: onTap == null,
          child: Tappable(
            color: Theme.of(context).colorScheme.secondaryContainer,
            borderRadius: 100,
            onTap: onTap,
            child: SizedBox(
              width: 32,
              height: 32,
              child: Icon(
                icon,
                size: 20,
                color: Theme.of(context).colorScheme.onSecondaryContainer,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The card at the top of the History tab: the span of the loaded periods
/// with a stepper for their number, then the Total and Average rows while
/// [showStats] is on.
class PeriodHistoryStatsCard extends StatelessWidget {
  const PeriodHistoryStatsCard({
    required this.range,
    required this.periodsLoaded,
    required this.onPeriodsLoadedChanged,
    required this.stats,
    required this.showStats,
    super.key,
  });

  final DateTimeRange? range;
  final int periodsLoaded;
  final ValueChanged<int> onPeriodsLoadedChanged;
  final PeriodHistoryStats stats;
  final bool showStats;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: getColor(context, "lightDarkAccentHeavyLight"),
        boxShadow: boxShadowCheck(boxShadowGeneral(context)),
        borderRadius: BorderRadiusDirectional.circular(15),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.only(
              start: 20,
              end: 10,
              top: 10,
              bottom: 10,
            ),
            child: Row(
              children: [
                Expanded(
                  child: TextFont(
                    text: range == null ? "" : periodHistoryRangeLabel(range!),
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    maxLines: 2,
                  ),
                ),
                PeriodCountStepper(
                  count: periodsLoaded,
                  onChanged: onPeriodsLoadedChanged,
                ),
              ],
            ),
          ),
          if (showStats) ...[
            Container(
              height: 2,
              color: Theme.of(context).colorScheme.secondaryContainer
                  .withValues(alpha: 0.5),
            ),
            SizedBox(height: 8),
            _PeriodHistoryStatRow(
              key: ValueKey("period-history-total"),
              label: "total".tr(),
              amount: stats.total,
            ),
            _PeriodHistoryStatRow(
              key: ValueKey("period-history-average"),
              label: "history-average".tr(),
              amount: stats.average,
              afterLabel: Tooltip(
                message: "info".tr(),
                child: Tappable(
                  key: ValueKey("average-info-button"),
                  borderRadius: 100,
                  color: Colors.transparent,
                  onTap: () => openAverageInfoPopup(context),
                  child: Padding(
                    padding: const EdgeInsetsDirectional.all(4),
                    child: Icon(
                      appStateSettings["outlinedIcons"]
                          ? Icons.info_outlined
                          : Icons.info_outline_rounded,
                      size: 22,
                      color: getColor(context, "black").withValues(alpha: 0.6),
                    ),
                  ),
                ),
              ),
            ),
            SizedBox(height: 8),
          ],
        ],
      ),
    );
  }
}

class _PeriodHistoryStatRow extends StatelessWidget {
  const _PeriodHistoryStatRow({
    required this.label,
    required this.amount,
    this.afterLabel,
    super.key,
  });

  final String label;
  final double amount;
  final Widget? afterLabel;

  /// The space on each side of the line between the label and the amount.
  static const double _lineMargin = 10;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(
        horizontal: 20,
        vertical: 4,
      ),
      child: LayoutBuilder(
        builder: (context, row) => Row(
          children: [
            Expanded(child: _labelAndLine(context)),
            // An amount too long for its share shrinks, so the label keeps some
            // room with large text.
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: row.maxWidth * 2 / 3),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: TextFont(
                  text: convertToMoney(
                    Provider.of<AllWallets>(context),
                    amount,
                  ),
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  textAlign: TextAlign.end,
                  textColor: periodNetTotalColor(context, amount),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // The label takes the width it needs, and the line takes the rest. Flexible
  // and Expanded in one Row would split the width evenly and leave what a short
  // label doesn't use empty, after the line.
  Widget _labelAndLine(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) => Row(
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: max(0, constraints.maxWidth - 2 * _lineMargin),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: TextFont(
                    text: label,
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    maxLines: 1,
                  ),
                ),
                if (afterLabel != null)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(start: 4),
                    child: afterLabel!,
                  ),
              ],
            ),
          ),
          Expanded(
            child: Container(
              margin: EdgeInsetsDirectional.only(
                start: _lineMargin,
                end: _lineMargin,
                top: 1,
              ),
              height: 2,
              color: Theme.of(context).colorScheme.secondaryContainer
                  .withValues(alpha: 0.5),
            ),
          ),
        ],
      ),
    );
  }
}

/// The History tab's settings: how period totals add up, the Total and
/// Average rows, and the number of periods shown. Each change calls its
/// callback; the page saves the settings that persist.
class PeriodHistorySettings extends StatefulWidget {
  const PeriodHistorySettings({
    required this.cumulative,
    required this.onCumulativeChanged,
    required this.showStats,
    required this.onShowStatsChanged,
    required this.periodsLoaded,
    required this.onPeriodsLoadedChanged,
    super.key,
  });

  final bool cumulative;
  final ValueChanged<bool> onCumulativeChanged;
  final bool showStats;
  final ValueChanged<bool> onShowStatsChanged;
  final int periodsLoaded;
  final ValueChanged<int> onPeriodsLoadedChanged;

  @override
  State<PeriodHistorySettings> createState() => _PeriodHistorySettingsState();
}

class _PeriodHistorySettingsState extends State<PeriodHistorySettings> {
  late int periodsLoaded = widget.periodsLoaded;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        SettingsContainerDropdown(
          title: "spending-totals".tr(),
          icon: appStateSettings["outlinedIcons"]
              ? Icons.create_new_folder_outlined
              : Icons.create_new_folder_rounded,
          initial: widget.cumulative.toString(),
          items: ["false", "true"],
          onChanged: (value) => widget.onCumulativeChanged(value == "true"),
          getLabel: (item) {
            if (item == "true") return "cumulative".tr();
            if (item == "false") return "per-period".tr();
            return "";
          },
        ),
        SettingsContainerSwitch(
          title: "total-and-average".tr(),
          icon: appStateSettings["outlinedIcons"]
              ? Icons.insights_outlined
              : Icons.insights_rounded,
          initialValue: widget.showStats,
          onSwitched: (value) => widget.onShowStatsChanged(value),
        ),
        SettingsContainer(
          title: "periods-shown".tr(),
          icon: appStateSettings["outlinedIcons"]
              ? Icons.history_outlined
              : Icons.history_rounded,
          afterWidget: PeriodCountStepper(
            count: periodsLoaded,
            onChanged: (value) {
              setState(() {
                periodsLoaded = clampHistoryPeriodsLoaded(value);
              });
              widget.onPeriodsLoadedChanged(periodsLoaded);
            },
          ),
        ),
      ],
    );
  }
}
