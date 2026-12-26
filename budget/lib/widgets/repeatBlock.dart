import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addBudgetPage.dart';
import 'package:budget/pages/addTransactionPage.dart' show selectPeriodLength, selectRecurrence, transactionTypeDisplayToEnum;
import 'package:budget/struct/compositeTransactions.dart' show CompositeSchedule;
import 'package:budget/struct/repeatDay.dart';
import 'package:budget/struct/upcomingTransactionsFunctions.dart';
import 'package:budget/widgets/animatedExpanded.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/iconButtonScaled.dart';
import 'package:budget/widgets/navigationSidebar.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/repeatDayEntry.dart';
import 'package:budget/widgets/repeatEndPlaceholder.dart';
import 'package:budget/widgets/selectAmount.dart';
import 'package:budget/widgets/selectChips.dart';
import 'package:budget/widgets/tappableTextEntry.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/showDatePicker.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

/// How a scheduled transaction repeats, as the user sets it: every [periodLength] units of [reoccurrence], on
/// [repeatDay], until [endDate]. [count] is a number of payments that the user entered in place of an end date.
class RepeatChoice {
  const RepeatChoice({
    this.periodLength = 1,
    this.reoccurrence = BudgetReoccurence.monthly,
    this.repeatDay,
    this.endDate,
    this.count,
  });

  RepeatChoice.of(CompositeSchedule schedule, DateTime date)
      : this(
          periodLength: schedule.periodLength ?? 1,
          reoccurrence: schedule.reoccurrence ?? BudgetReoccurence.monthly,
          repeatDay: repeatDayOn(date, schedule.repeatDay),
          endDate: schedule.endDate,
        );

  final int periodLength;
  final BudgetReoccurence reoccurrence;
  final int? repeatDay;
  final DateTime? endDate;
  final int? count;

  RepeatChoice copyWith({
    int? periodLength,
    BudgetReoccurence? reoccurrence,
    int? Function()? repeatDay,
    DateTime? Function()? endDate,
    int? Function()? count,
  }) =>
      RepeatChoice(
        periodLength: periodLength ?? this.periodLength,
        reoccurrence: reoccurrence ?? this.reoccurrence,
        repeatDay: repeatDay == null ? this.repeatDay : repeatDay(),
        endDate: endDate == null ? this.endDate : endDate(),
        count: count == null ? this.count : count(),
      );

  /// Returns this choice with the end date that an entered number of payments gives from [date] on.
  RepeatChoice endingFrom(DateTime date) => count == null
      ? this
      : copyWith(
          endDate: () =>
              repeatEndForCount(
                dateCreated: date,
                reoccurrence: reoccurrence,
                periodLength: periodLength,
                count: count!,
                repeatDay: repeatDay,
              ) ??
              endDate);

  /// Returns the schedule of a transaction of type [type] on [date]. What [before] says about its occurrence
  /// stays, unless the type changed: then its next occurrence still has to be made.
  CompositeSchedule scheduleFor(TransactionSpecialType? type, DateTime date,
      {CompositeSchedule before = const CompositeSchedule()}) {
    bool repeats = type == TransactionSpecialType.subscription ||
        type == TransactionSpecialType.repetitive;
    if (type == null) {
      return CompositeSchedule(originalDateDue: before.originalDateDue);
    }
    return CompositeSchedule(
      type: type,
      reoccurrence: reoccurrence,
      periodLength: periodLength <= 0 ? 1 : periodLength,
      repeatDay: repeatDayToStore(
          type: type, reoccurrence: reoccurrence, date: date, repeatDay: repeatDay),
      endDate: repeats ? endDate : null,
      createdAnotherFutureTransaction:
          before.type == type ? before.createdAnotherFutureTransaction ?? false : false,
      originalDateDue: before.originalDateDue,
      upcomingTransactionNotification: before.upcomingTransactionNotification,
    );
  }
}

/// The chips that choose when a transaction is due: at once (Default), once on a day, or again and again.
class ScheduleTypeChips extends StatelessWidget {
  const ScheduleTypeChips({
    required this.types,
    required this.selected,
    required this.onSelected,
    super.key,
  });
  final List<TransactionSpecialType?> types;
  final TransactionSpecialType? selected;
  final ValueChanged<TransactionSpecialType?> onSelected;

  @override
  Widget build(BuildContext context) {
    return SelectChips<TransactionSpecialType?>(
      allowMultipleSelected: false,
      wrapped: enableDoubleColumn(context),
      items: types,
      getLabel: (type) =>
          transactionTypeDisplayToEnum[type]?.toString().toLowerCase().tr() ?? "",
      getSelected: (type) => type == selected,
      onSelected: onSelected,
    );
  }
}

/// "Repeat every 1 month on day 28", with an end date and a number of payments. Shows for the types that repeat.
class RepeatBlock extends StatelessWidget {
  const RepeatBlock({
    required this.type,
    required this.choice,
    required this.date,
    required this.onChanged,
    this.occurrenceDone = false,
    this.goalPk,
    this.loanPk,
    super.key,
  });
  final TransactionSpecialType? type;
  final RepeatChoice choice;
  final DateTime date;

  /// Whether this occurrence has already created the next one. It then doesn't decide the day of the series.
  final bool occurrenceDone;
  final String? goalPk;
  final String? loanPk;

  /// Gets the changed choice, and the date, which moves with a new repeat day.
  final void Function(RepeatChoice choice, DateTime date) onChanged;

  void change(RepeatChoice changed, [DateTime? changedDate]) {
    DateTime day = changedDate ?? date;
    onChanged(changed.endingFrom(day), day);
  }

  Future<void> selectEndDate(BuildContext context) async {
    DateTime firstDate = date.justDay();
    DateTime initialDate = choice.endDate ?? DateTime.now();
    if (initialDate.isBefore(firstDate)) initialDate = firstDate;
    DateTime? picked =
        await showCustomDatePicker(context, initialDate, firstDate: firstDate);
    if (picked != null) change(choice.copyWith(endDate: () => picked, count: () => null));
  }

  Future<void> selectCount(BuildContext context, int? shownCount) async {
    int? entered;
    await openBottomSheet(
      context,
      fullSnap: true,
      PopupFramework(
        title: "repeat-count".tr(),
        subtitle: "repeat-count-description".tr(),
        child: SelectAmountValue(
          enableDecimal: false,
          amountPassed: shownCount?.toString() ?? "",
          setSelectedAmount: (amount, _) => entered = amount.toInt(),
          next: () async => popRoute(context),
          nextLabel: "set-repeat-count".tr(),
        ),
      ),
    );
    if (entered == null || entered! < 1) return;
    change(choice.copyWith(count: () => entered! > 999 ? 999 : entered));
  }

  @override
  Widget build(BuildContext context) {
    String recurrence = enumRecurrence[choice.reoccurrence];
    Widget entry(String title, VoidCallback onTap,
            {String placeholder = "", bool dimmed = false, String whenEmpty = "", double vertical = 4}) =>
        TappableTextEntry(
          title: title,
          placeholder: placeholder,
          showPlaceHolderWhenTextEquals: whenEmpty,
          addTappableBackground: true,
          dimmed: dimmed,
          onTap: onTap,
          fontSize: 23,
          fontWeight: FontWeight.bold,
          internalPadding: EdgeInsetsDirectional.symmetric(
              vertical: vertical, horizontal: vertical == 4 ? 6 : 4),
          padding: EdgeInsetsDirectional.symmetric(
              vertical: 0, horizontal: vertical == 4 ? 4 : 5),
        );
    return AnimatedExpanded(
      expand: type == TransactionSpecialType.repetitive ||
          type == TransactionSpecialType.subscription,
      child: Padding(
        padding: const EdgeInsetsDirectional.only(bottom: 9),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 5, start: 20, end: 20),
              child: Wrap(
                alignment: WrapAlignment.center,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  TextFont(
                    text: "repeat-every".tr(),
                    fontSize: 23,
                    fontWeight: FontWeight.bold,
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      entry(
                        choice.periodLength.toString(),
                        placeholder: "0",
                        whenEmpty: "0",
                        () => selectPeriodLength(
                          context: context,
                          selectedPeriodLength: choice.periodLength,
                          setSelectedPeriodLength: (period) => change(choice.copyWith(
                              periodLength: period.isFinite ? period.toInt() : 0)),
                        ),
                      ),
                      entry(
                        (choice.periodLength == 1
                                ? nameRecurrence[recurrence]
                                : namesRecurrence[recurrence])
                            .toString()
                            .toLowerCase()
                            .tr()
                            .toLowerCase(),
                        () => selectRecurrence(
                          context: context,
                          selectedRecurrence: recurrence,
                          selectedPeriodLength: choice.periodLength,
                          onChanged: (_, selected, __) =>
                              change(choice.copyWith(reoccurrence: selected)),
                        ),
                      ),
                    ],
                  ),
                  if (!occurrenceDone)
                    RepeatDayEntry(
                      date: date,
                      reoccurrence: choice.reoccurrence,
                      repeatDay: choice.repeatDay,
                      onChanged: (date, repeatDay) =>
                          change(choice.copyWith(repeatDay: () => repeatDay), date),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsetsDirectional.only(bottom: 5),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  AnimatedExpanded(
                    expand: choice.endDate != null,
                    axis: Axis.horizontal,
                    child: TextFont(
                      text: "until".tr(),
                      fontSize: 23,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  Flexible(
                    child: RepeatEndPlaceholder(
                      goalPk: goalPk,
                      loanPk: loanPk,
                      builder: (placeholder) => entry(
                        choice.endDate == null
                            ? ""
                            : getWordedDateShort(
                                choice.endDate!,
                                includeYear: choice.endDate!.year != DateTime.now().year,
                              ),
                        placeholder: placeholder,
                        dimmed: choice.count != null,
                        vertical: 5,
                        () => selectEndDate(context),
                      ),
                    ),
                  ),
                  if (!occurrenceDone)
                    Builder(builder: (context) {
                      int? shownCount = choice.endDate == null
                          ? null
                          : choice.count ??
                              countTransactionOccurrences(
                                type: type,
                                reoccurrence: choice.reoccurrence,
                                periodLength: choice.periodLength,
                                dateCreated: date,
                                endDate: choice.endDate,
                                repeatDay: choice.repeatDay,
                              );
                      return entry(
                        shownCount == null ? "" : "×" + shownCount.toString(),
                        placeholder: "×?",
                        dimmed: choice.count == null,
                        vertical: 5,
                        () => selectCount(context, shownCount),
                      );
                    }),
                  AnimatedSizeSwitcher(
                    child: choice.endDate != null
                        ? Opacity(
                            key: ValueKey(1),
                            opacity: 0.5,
                            child: IconButtonScaled(
                              tooltip: "clear".tr(),
                              iconData: Icons.close_rounded,
                              iconSize: 16,
                              scale: 1.5,
                              onTap: () => change(
                                  choice.copyWith(endDate: () => null, count: () => null)),
                            ),
                          )
                        : Container(key: ValueKey(2)),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
