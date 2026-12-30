import 'package:budget/colors.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/dateFormats.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

/// Returns the wheel order of the scrolling date picker for the Date Format
/// field order, or null to follow the language. English follows the phone's
/// region, as [defaultDateLocale] does.
DatePickerDateOrder? scrollingDateOrder(DateOrder order, String? locale) {
  switch (order) {
    case DateOrder.monthDayYear:
      return DatePickerDateOrder.mdy;
    case DateOrder.dayMonthYear:
      return DatePickerDateOrder.dmy;
    case DateOrder.localeDefault:
      return defaultDateLocale(locale) != locale && prefersDayFirst({}, locale)
          ? DatePickerDateOrder.dmy
          : null;
  }
}

/// Opens a sheet with month, day and year wheels. Returns the chosen day, or
/// null when the sheet closes without OK.
Future<DateTime?> showScrollingDatePicker(
  BuildContext context,
  DateTime initialDate, {
  DateTime? firstDate,
  DateTime? lastDate,
  String? confirmText,
  String? cancelText,
}) async {
  DateTime minimum = firstDate ?? DateTime(DateTime.now().year - 1000);
  DateTime maximum = lastDate ?? DateTime(DateTime.now().year + 1000);
  DateTime selected = initialDate.isBefore(minimum)
      ? minimum
      : initialDate.isAfter(maximum)
      ? maximum
      : initialDate;
  dynamic result = await openBottomSheet(
    context,
    fullSnap: true,
    PopupFramework(
      title: "select-date".tr(),
      child: ScrollingPickerBody(
        picker: CupertinoDatePicker(
          mode: CupertinoDatePickerMode.date,
          initialDateTime: selected,
          minimumDate: minimum,
          maximumDate: maximum,
          dateOrder: scrollingDateOrder(
            dateOrderOf(appStateSettings),
            context.locale.toString(),
          ),
          onDateTimeChanged: (DateTime value) => selected = value,
        ),
        onConfirm: () => selected,
        confirmText: confirmText,
        cancelText: cancelText,
      ),
    ),
  );
  if (result is DateTime) return result;
  return null;
}

/// Opens a sheet with hour and minute wheels. Returns the chosen time, or
/// null when the sheet closes without OK. With [onSkip] and [skipLabel] a
/// third button calls [onSkip] and closes the sheet.
Future<TimeOfDay?> showScrollingTimePicker(
  BuildContext context,
  TimeOfDay initialTime, {
  bool? use24HourFormat,
  String? confirmText,
  VoidCallback? onSkip,
  String? skipLabel,
}) async {
  DateTime now = DateTime.now();
  DateTime selected = DateTime(
    now.year,
    now.month,
    now.day,
    initialTime.hour,
    initialTime.minute,
  );
  dynamic result = await openBottomSheet(
    context,
    fullSnap: true,
    PopupFramework(
      title: "select-time".tr(),
      child: Builder(
        builder: (context) {
          return ScrollingPickerBody(
            picker: CupertinoDatePicker(
              mode: CupertinoDatePickerMode.time,
              initialDateTime: selected,
              use24hFormat:
                  use24HourFormat ??
                  MediaQuery.alwaysUse24HourFormatOf(context),
              onDateTimeChanged: (DateTime value) => selected = value,
            ),
            onConfirm: () =>
                TimeOfDay(hour: selected.hour, minute: selected.minute),
            confirmText: confirmText,
            onSkip: onSkip,
            skipLabel: skipLabel,
          );
        },
      ),
    ),
  );
  if (result is TimeOfDay) return result;
  return null;
}

/// Lays out a wheel picker above Cancel and OK. OK closes the sheet with the
/// value [onConfirm] returns.
class ScrollingPickerBody extends StatelessWidget {
  const ScrollingPickerBody({
    required this.picker,
    required this.onConfirm,
    this.confirmText,
    this.cancelText,
    this.onSkip,
    this.skipLabel,
    super.key,
  });

  final Widget picker;
  final Object Function() onConfirm;
  final String? confirmText;
  final String? cancelText;
  final VoidCallback? onSkip;
  final String? skipLabel;

  Widget button(BuildContext context, String label, VoidCallback onTap) {
    return Tappable(
      onTap: onTap,
      color: Colors.transparent,
      borderRadius: 15,
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(
          horizontal: 15,
          vertical: 10,
        ),
        child: TextFont(
          text: label,
          fontSize: 15,
          textColor: Theme.of(context).colorScheme.primary,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        SizedBox(
          height: 216,
          child: CupertinoTheme(
            data: CupertinoThemeData(
              brightness: Theme.of(context).brightness,
              textTheme: CupertinoTextThemeData(
                dateTimePickerTextStyle: TextStyle(
                  color: getColor(context, "black"),
                  fontSize: 21,
                  fontFamily: textFontFamily(),
                  fontFamilyFallback: ['Inter'],
                ),
              ),
            ),
            child: picker,
          ),
        ),
        SizedBox(height: 10),
        Row(
          children: [
            if (onSkip != null && skipLabel != null)
              button(context, skipLabel!, () {
                onSkip!();
                popRoute(context);
              }),
            Spacer(),
            button(
              context,
              cancelText ?? "cancel".tr(),
              () => popRoute(context),
            ),
            button(
              context,
              confirmText ?? "ok".tr(),
              () => popRoute(context, onConfirm()),
            ),
          ],
        ),
      ],
    );
  }
}
