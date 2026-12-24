import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/editWalletsPage.dart';
import 'package:budget/pages/settingsSections.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/dateFormats.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/iconButtonScaled.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/outlinedButtonStacked.dart';
import 'package:budget/widgets/radioItems.dart';
import 'package:budget/widgets/selectAmount.dart';
import 'package:budget/widgets/selectChips.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/showDatePicker.dart';
import 'package:budget/widgets/util/showTimePicker.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:material_symbols_icons/material_symbols_icons.dart';

bool get _outlined => appStateSettings["outlinedIcons"] == true;

/// Opens the sheet that picks the date picker and the time picker styles.
class DateTimePickerStyleSetting extends StatelessWidget {
  const DateTimePickerStyleSetting({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsContainer(
      title: "date-time-picker-style".tr(),
      icon: _outlined ? Icons.edit_calendar_outlined : Icons.edit_calendar,
      onTap: () => openBottomSheet(context, DateTimePickerStyleSheet()),
    );
  }
}

class DateTimePickerStyleSheet extends StatefulWidget {
  const DateTimePickerStyleSheet({super.key});

  @override
  State<DateTimePickerStyleSheet> createState() =>
      _DateTimePickerStyleSheetState();
}

class _DateTimePickerStyleSheetState extends State<DateTimePickerStyleSheet> {
  Widget styleCard({
    required String label,
    required IconData icon,
    required bool selected,
    required VoidCallback onSelect,
    required VoidCallback onPreview,
  }) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(bottom: 10),
      child: AnimatedOpacity(
        duration: Duration(milliseconds: 300),
        opacity: selected ? 1 : 0.6,
        child: OutlinedButtonStacked(
          filled: selected,
          alignStart: true,
          alignBeside: true,
          padding: EdgeInsetsDirectional.symmetric(
            horizontal: 20,
            vertical: 20,
          ),
          text: label,
          iconData: icon,
          onTap: onSelect,
          infoButton: IconButtonScaled(
            tooltip: "preview".tr(),
            iconData: _outlined ? Icons.info_outlined : Icons.info_outline,
            iconSize: 16,
            scale: 1.6,
            onTap: onPreview,
          ),
        ),
      ),
    );
  }

  Future<void> setStyle(String key, int index) async {
    await updateSettings(key, index, updateGlobalState: false);
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    DatePickerStyle dateStyle = datePickerStyleOf(appStateSettings);
    TimePickerStyle timeStyle = timePickerStyleOf(appStateSettings);
    IconData listIcon = _outlined ? Icons.reorder_outlined : Icons.reorder;
    return PopupFramework(
      title: "date-picker".tr(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          styleCard(
            label: "calendar".tr(),
            icon: _outlined
                ? Icons.calendar_month_outlined
                : Icons.calendar_month_rounded,
            selected: dateStyle == DatePickerStyle.calendar,
            onSelect: () =>
                setStyle("datePickerType", DatePickerStyle.calendar.index),
            onPreview: () => showCustomDatePicker(
              context,
              DateTime.now(),
              style: DatePickerStyle.calendar,
            ),
          ),
          styleCard(
            label: "scrolling-list".tr(),
            icon: listIcon,
            selected: dateStyle == DatePickerStyle.scrollingList,
            onSelect: () =>
                setStyle("datePickerType", DatePickerStyle.scrollingList.index),
            onPreview: () => showCustomDatePicker(
              context,
              DateTime.now(),
              style: DatePickerStyle.scrollingList,
            ),
          ),
          HorizontalBreak(
            padding: EdgeInsetsDirectional.only(top: 10, bottom: 20),
          ),
          TextFont(
            text: "time-picker".tr(),
            fontSize: 29,
            fontWeight: FontWeight.bold,
          ),
          SizedBox(height: 15),
          styleCard(
            label: "clock".tr(),
            icon: _outlined ? Icons.schedule_outlined : Icons.schedule_rounded,
            selected: timeStyle == TimePickerStyle.clock,
            onSelect: () =>
                setStyle("timePickerType", TimePickerStyle.clock.index),
            onPreview: () => showCustomTimePicker(
              context,
              TimeOfDay.now(),
              style: TimePickerStyle.clock,
            ),
          ),
          styleCard(
            label: "scrolling-list".tr(),
            icon: listIcon,
            selected: timeStyle == TimePickerStyle.scrollingList,
            onSelect: () =>
                setStyle("timePickerType", TimePickerStyle.scrollingList.index),
            onPreview: () => showCustomTimePicker(
              context,
              TimeOfDay.now(),
              style: TimePickerStyle.scrollingList,
            ),
          ),
        ],
      ),
    );
  }
}

String dateFormatStyleLabel(DateFormatStyle style) {
  switch (style) {
    case DateFormatStyle.full:
      return "date-format-full".tr();
    case DateFormatStyle.dateOnly:
      return "date-format-date-only".tr();
    case DateFormatStyle.numeric:
      return "date-format-numeric".tr();
    case DateFormatStyle.numericOnly:
      return "date-format-numeric-only".tr();
  }
}

String dateOrderLabel(DateOrder order) {
  switch (order) {
    case DateOrder.localeDefault:
      return "default".tr().capitalizeFirst;
    case DateOrder.monthDayYear:
      return "month-day-year".tr();
    case DateOrder.dayMonthYear:
      return "day-month-year".tr();
  }
}

/// Returns today's date in [style] and [order], as the Date Format row and
/// sheet show it.
String dateFormatSample(DateFormatStyle style, DateOrder order) {
  return formatDateLabel(
    DateTime.now(),
    now: DateTime.now(),
    style: style,
    order: order,
    locale: navigatorKey.currentContext?.locale.toString(),
  );
}

/// Shows a sample of the date format and opens a sheet to change it.
class DateFormatSetting extends StatefulWidget {
  const DateFormatSetting({super.key});

  @override
  State<DateFormatSetting> createState() => _DateFormatSettingState();
}

class _DateFormatSettingState extends State<DateFormatSetting> {
  @override
  Widget build(BuildContext context) {
    return SettingsContainer(
      title: "date-format".tr(),
      icon: _outlined ? Icons.event_note_outlined : Icons.event_note_rounded,
      afterWidget: SettingsValueChip(
        text: dateFormatSample(
          dateFormatStyleOf(appStateSettings),
          dateOrderOf(appStateSettings),
        ),
      ),
      onTap: () async {
        await openBottomSheet(context, DateFormatSheet());
        setState(() {});
      },
    );
  }
}

class DateFormatSheet extends StatefulWidget {
  const DateFormatSheet({super.key});

  @override
  State<DateFormatSheet> createState() => _DateFormatSheetState();
}

class _DateFormatSheetState extends State<DateFormatSheet> {
  @override
  Widget build(BuildContext context) {
    DateOrder order = dateOrderOf(appStateSettings);
    return PopupFramework(
      title: "date-format".tr(),
      child: Column(
        children: [
          RadioItems<DateFormatStyle>(
            items: DateFormatStyle.values,
            initial: dateFormatStyleOf(appStateSettings),
            displayFilter: dateFormatStyleLabel,
            getEndWidget: (DateFormatStyle style) =>
                SettingsValueChip(text: dateFormatSample(style, order)),
            onChanged: (DateFormatStyle style) async {
              await updateSettings(
                "dateFormat",
                style.name,
                updateGlobalState: false,
                setStateAllPageFrameworks: true,
              );
              setState(() {});
            },
          ),
          HorizontalBreak(
            padding: EdgeInsetsDirectional.only(top: 10, bottom: 10),
          ),
          SelectChips<DateOrder>(
            items: DateOrder.values,
            getLabel: dateOrderLabel,
            getSelected: (DateOrder item) => item == order,
            onSelected: (DateOrder item) async {
              await updateSettings(
                "dateOrder",
                item.index,
                updateGlobalState: false,
                setStateAllPageFrameworks: true,
              );
              setState(() {});
            },
          ),
        ],
      ),
    );
  }
}

/// The number pad switch that places the decimal point by itself.
class AutomaticDecimalSetting extends StatelessWidget {
  const AutomaticDecimalSetting({this.enableBorderRadius = false, super.key});
  final bool enableBorderRadius;

  @override
  Widget build(BuildContext context) {
    return SettingsContainerSwitch(
      enableBorderRadius: enableBorderRadius,
      title: "automatic-decimal".tr(),
      description: "automatic-decimal-description".tr(),
      icon: _outlined
          ? Symbols.decimal_increase_sharp
          : Symbols.decimal_increase_rounded,
      initialValue: appStateSettings["autoDecimals"] == true,
      onSwitched: (value) async {
        await updateSettings("autoDecimals", value, updateGlobalState: false);
      },
    );
  }
}

/// Picks an account, then the number of decimals its amounts use.
class DecimalPrecisionSetting extends StatelessWidget {
  const DecimalPrecisionSetting({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsContainer(
      title: "account-decimal-precision".tr(),
      description: "account-decimal-precision-description".tr(),
      icon: _outlined
          ? Symbols.decimal_increase_sharp
          : Symbols.decimal_increase_rounded,
      afterWidget: MoreChevron(
        color: Theme.of(context).colorScheme.secondary,
        size: 30,
      ),
      onTap: () async {
        TransactionWallet? wallet = await selectWalletPopup(
          context,
          allowEditWallet: false,
          allowDeleteWallet: false,
        );
        if (wallet != null) await openWalletDecimalPrecision(context, wallet);
      },
    );
  }
}

/// Asks for the number of decimals of [wallet] (0 to 12) and saves it.
Future<void> openWalletDecimalPrecision(
  BuildContext context,
  TransactionWallet wallet,
) async {
  int selectedDecimals = wallet.decimals;
  bool limitReached = false;
  dynamic confirmed = await openBottomSheet(
    context,
    fullSnap: true,
    PopupFramework(
      title: "decimal-precision".tr(),
      subtitle: wallet.name,
      child: SelectAmountValue(
        enableDecimal: false,
        amountPassed: selectedDecimals.toString(),
        setSelectedAmount: (amount, amountString) {
          if (amountString == "") amount = 2;
          limitReached = amount > 12;
          selectedDecimals = amount.toInt().clamp(0, 12);
        },
        next: () => popRoute(context, true),
        nextLabel: "set-amount".tr(),
      ),
    ),
  );
  if (confirmed != true) return;
  if (limitReached) {
    openSnackbar(
      SnackbarMessage(
        title: "maximum-precision".tr(),
        description: "maximum-precision-description".tr(),
        icon: _outlined
            ? Symbols.decimal_increase_sharp
            : Symbols.decimal_increase_rounded,
      ),
    );
  }
  if (selectedDecimals == wallet.decimals) return;
  await database.createOrUpdateWallet(
    wallet.copyWith(decimals: selectedDecimals),
  );
}
