import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/repeatDay.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/radioItems.dart';
import 'package:budget/widgets/tappableTextEntry.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

/// The words after "Repeat every 1 month" that name the day of the month: "on day 15" or "on the last
/// day". A tap opens the choice between the day of the date and the last day of the month.
///
/// Shows nothing for a daily or weekly repeat. A yearly repeat shows it only when the day can differ
/// from one year to the next, at the end of February.
class RepeatDayEntry extends StatefulWidget {
  const RepeatDayEntry({
    required this.date,
    required this.reoccurrence,
    required this.repeatDay,
    required this.onChanged,
    super.key,
  });

  final DateTime date;
  final BudgetReoccurence reoccurrence;

  /// The day that the repeat falls on when [date] alone does not show it, or null.
  final int? repeatDay;

  /// Called with the date moved to the chosen day of its month, and the chosen day.
  final void Function(DateTime date, int? repeatDay) onChanged;

  @override
  State<RepeatDayEntry> createState() => _RepeatDayEntryState();
}

class _RepeatDayEntryState extends State<RepeatDayEntry> {
  // The date before and after the user chose the last day here. The sheet offers the earlier day again
  // while the date stays where the choice put it.
  DateTime? dateBeforeLastDay;
  DateTime? dateOnLastDay;

  int get shownDay => repeatDayOn(widget.date, widget.repeatDay);

  bool get isShown {
    if (widget.reoccurrence == BudgetReoccurence.monthly) return true;
    if (widget.reoccurrence != BudgetReoccurence.yearly) return false;
    return shownDay != widget.date.day ||
        (widget.date.month == DateTime.february && widget.date.day >= 28);
  }

  List<int> get choices {
    Set<int> days = {
      shownDay,
      widget.date.day,
      if (dateBeforeLastDay != null && dateOnLastDay == widget.date) dateBeforeLastDay!.day,
      lastDayOfMonthRepeatDay,
    };
    return days.toList()..sort();
  }

  void choose(int day) {
    if (day == shownDay) return;
    DateTime date = repeatDateInMonth(widget.date.year, widget.date.month, day, widget.date);
    if (day == lastDayOfMonthRepeatDay) {
      dateBeforeLastDay = widget.date;
      dateOnLastDay = date;
    }
    widget.onChanged(date, day == date.day && day != lastDayOfMonthRepeatDay ? null : day);
  }

  void openChoices() {
    openBottomSheet(
      context,
      PopupFramework(
        title: "repeat-day".tr(),
        subtitle: "repeat-day-description".tr(),
        child: RadioItems<int>(
          items: choices,
          initial: shownDay,
          displayFilter: (day) => day == lastDayOfMonthRepeatDay
              ? "repeat-day-last".tr()
              : "repeat-day-number".tr(args: [day.toString()]),
          onChanged: (day) {
            popRoute(context);
            choose(day);
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!isShown) return const SizedBox.shrink();
    // On the 31st the last day is the only choice, so the words are plain text.
    bool hasChoice = choices.length > 1;
    return TappableTextEntry(
      title: shownDay == lastDayOfMonthRepeatDay
          ? "repeat-on-last-day".tr()
          : "repeat-on-day".tr(args: [shownDay.toString()]),
      placeholder: "",
      addTappableBackground: hasChoice,
      disabled: !hasChoice,
      onTap: openChoices,
      fontSize: 23,
      fontWeight: FontWeight.bold,
      internalPadding: const EdgeInsetsDirectional.symmetric(vertical: 4, horizontal: 6),
      padding: const EdgeInsetsDirectional.symmetric(vertical: 0, horizontal: 4),
    );
  }
}
