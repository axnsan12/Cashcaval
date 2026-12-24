import 'package:budget/functions.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/unusualDate.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/util/showDatePicker.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The date as "Dec 28, 2020", with the year only when it isn't the current one.
String dateWithOtherYear(DateTime date) => getWordedDateShort(date,
    includeYear: date.year != DateTime.now().year, showTodayTomorrow: false);

// What the user decided about a date that stands out: save with it, or stay on the page, with another
// day when they picked one.
class UnusualDateAnswer {
  const UnusualDateAnswer({required this.save, this.picked});

  final bool save;
  final DateTime? picked;
}

// Asks whether `date` is right when it stands out, before a save. The caller asks only about a date that
// the user didn't set. "Change Date" opens the date picker, and the page stays open after it.
Future<UnusualDateAnswer> confirmUnusualDate(
    BuildContext context, DateTime date) async {
  UnusualDate? unusual = unusualDate(date);
  if (unusual == null) return const UnusualDateAnswer(save: true);
  bool? save = await openPopup<bool>(
    context,
    icon: appStateSettings["outlinedIcons"]
        ? Icons.calendar_month_outlined
        : Icons.calendar_month_rounded,
    title: "check-date".tr(),
    description: (unusual == UnusualDate.past
            ? "check-date-past-description"
            : "check-date-future-description")
        .tr(args: [dateWithOtherYear(date)]),
    onCancelLabel: "change-date".tr(),
    onCancel: () => popRoute(context, false),
    onSubmitLabel: "save".tr(),
    onSubmit: () => popRoute(context, true),
  );
  if (save != false || !context.mounted) {
    return UnusualDateAnswer(save: save == true);
  }
  DateTime? day = await showCustomDatePicker(context, date);
  return UnusualDateAnswer(
    save: false,
    picked: day == null
        ? null
        : date.copyWith(year: day.year, month: day.month, day: day.day),
  );
}

// Says that a new transaction was added, and on which day unless that is today.
void showAddedSnackbar(DateTime date, {String? description}) {
  bool today = date.justDay() == DateTime.now().justDay();
  openSnackbar(SnackbarMessage(
    title: today
        ? "transaction-added".tr()
        : "transaction-added-on".tr(args: [dateWithOtherYear(date)]),
    description: description,
    icon: appStateSettings["outlinedIcons"]
        ? Icons.post_add_outlined
        : Icons.post_add_rounded,
  ));
}
