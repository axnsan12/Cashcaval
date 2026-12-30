import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalAccountCards.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/shownBalancePage.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/widgets/accountText.dart';
import 'package:budget/widgets/balanceCheckCard.dart';
import 'package:budget/widgets/budgetTransactionTypes.dart' show DashedRoundedBorderPainter;
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/showDatePicker.dart';
import 'package:budget/widgets/util/showTimePicker.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// The form that Record Balance and Clean Slate share (docs/features/balance-checks.md, BC-04 to BC-06). Both have the same
// parts in the same order: the amount, the day and the time, how the bank's app shows the amount, and a box that says what
// follows.

// Reads an amount as the user typed it: "3,715.40", "3715,4", "−1 284.60". Of a dot and a comma, the
// last one separates decimals; one of them alone does too, unless it repeats or a comma has three
// digits after it. Returns null for text without a number.
double? parseTypedAmount(String text) {
  String t = text
      .trim()
      .replaceAll(RegExp('[\u2212\u2013]'), "-")
      .replaceAll(RegExp("[\\s\u00A0']"), "");
  bool negative = t.startsWith("-");
  if (negative) t = t.substring(1);
  if (t.isEmpty || !RegExp(r'^[0-9.,]+$').hasMatch(t)) return null;
  int dot = t.lastIndexOf(".");
  int comma = t.lastIndexOf(",");
  String decimal = "";
  if (dot >= 0 && comma >= 0) {
    decimal = dot > comma ? "." : ",";
  } else if (dot >= 0) {
    decimal = t.indexOf(".") == dot ? "." : "";
  } else if (comma >= 0) {
    decimal = t.indexOf(",") == comma && t.length - comma - 1 != 3 ? "," : "";
  }
  if (decimal.isEmpty) {
    t = t.replaceAll(RegExp(r'[.,]'), "");
  } else {
    t = t.replaceAll(decimal == "." ? "," : ".", "").replaceAll(",", ".");
  }
  double? value = double.tryParse(t);
  if (value == null) return null;
  return negative ? -value : value;
}

DateTime thisMinute() {
  DateTime now = DateTime.now();
  return DateTime(now.year, now.month, now.day, now.hour, now.minute);
}

// Says that the bank can't have had a balance or a transaction yet at a time that the user picked, and returns whether that
// time is still to come.
bool saysFuture(DateTime chosen) {
  if (!chosen.isAfter(DateTime.now())) return false;
  openSnackbar(SnackbarMessage(
    title: "balance-time-in-future".tr(),
    icon: externalIcon(Icons.schedule_outlined, Icons.schedule_rounded),
  ));
  return true;
}

// What the user has filled in, for a sheet that goes on with it.
class BalanceFormInput {
  const BalanceFormInput({required this.text, required this.time, required this.asShown});

  final String text;
  final DateTime time;
  final bool asShown;
}

// The state of the form.
mixin BalanceFormState<T extends StatefulWidget> on State<T> {
  late BalanceCheckData data;
  late DateTime time;
  // Whether the amount is what the app shows, for an account whose app shows something other than the balance.
  late bool asShown;
  final TextEditingController amount = TextEditingController();

  ExternalAccount get account => data.account;
  ShownBalance get shown => data.input.shown;
  int get decimals => data.input.decimals;

  // Whether the app shows something other than the balance, and the user's readings are what it shows.
  bool get converts =>
      shown.mode != ExternalShownBalanceMode.balance && shown.isShownType(ExternalBalanceType.reading);

  bool get today => time.justDay() == DateTime.now().justDay();
  // Whether the balance is that of the end of its day.
  bool get wholeDay => time == slateEndOf(time);

  BalanceFormInput get input => BalanceFormInput(text: amount.text, time: time, asShown: asShown);

  // Starts the form at now, or with what the user typed elsewhere.
  void startForm(BalanceCheckData data, {BalanceFormInput? input}) {
    this.data = data;
    time = input?.time ?? thisMinute();
    asShown = input?.asShown ?? converts;
    if (input != null) amount.text = input.text;
  }

  // An amount for the end of an earlier day comes from a statement or a message, and not from what the app shows now.
  bool get booked => !today && wholeDay && !(converts && asShown);

  // The kind of balance that an amount of the user's stands for.
  ExternalBalanceType get typedType =>
      booked ? ExternalBalanceType.closingBooked : ExternalBalanceType.reading;

  // The amount to store for `value`. A reading holds what the app shows, so a value typed as the balance gets the offset
  // of its day added.
  double typedAmount(double value) =>
      !booked && converts && !asShown ? value + shown.offsetAt(time) : value;

  // Sets the time. The pickers offer nothing later than now.
  void setTime(DateTime picked) {
    DateTime now = thisMinute();
    bool sameDay = picked.justDay() == time.justDay();
    setState(() {
      time = picked.isAfter(now) ? now : picked;
      if (!sameDay && amount.text.trim().isEmpty) asShown = converts && today;
    });
    timeChanged(sameDay: sameDay);
    fitSheet();
  }

  // Runs after the user picked another day or time.
  void timeChanged({required bool sameDay}) {}

  Future<void> pickDay() async {
    DateTime? picked = await showCustomDatePicker(context, time, lastDate: DateTime.now());
    if (picked == null || !mounted || picked.justDay() == time.justDay()) return;
    setTime(picked.justDay() == DateTime.now().justDay() ? thisMinute() : slateEndOf(picked));
  }

  Future<void> pickTime() async {
    TimeOfDay? picked = await showCustomTimePicker(
      context,
      wholeDay || time == time.justDay()
          ? const TimeOfDay(hour: 12, minute: 0)
          : TimeOfDay.fromDateTime(time),
      skipLabel: today ? null : "slate-end-of-day".tr(),
      onSkip: today ? null : () => setTime(slateEndOf(time)),
    );
    if (picked == null || !mounted) return;
    DateTime chosen = DateTime(time.year, time.month, time.day, picked.hour, picked.minute);
    if (!saysFuture(chosen)) setTime(chosen);
  }

  // Opens what the bank's app shows (EA-38). The form keeps what was typed, and reads it as the setting says then.
  Future<void> setOffset() async {
    bool before = converts;
    await openShownBalancePage(context, account);
    await reloadForm();
    if (mounted && converts != before) setState(() => asShown = converts && today);
  }

  Future<void> reloadForm() async {
    ExternalAccount? current =
        await database.externalAccountsDao.getAccount(account.externalAccountPk);
    if (current == null) return;
    BalanceCheckData fresh = await loadBalanceCheck(database, current);
    if (!mounted) return;
    setState(() => data = fresh);
    fitSheet();
  }

  // Lets the sheet follow the height of the form.
  void fitSheet() => WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) bottomSheetControllerGlobal.snapToExtent(0);
      });

  @override
  void dispose() {
    amount.dispose();
    super.dispose();
  }

  // The label of the field: what to read off the app, or off a statement for an earlier day.
  String get amountLabel => !converts || !asShown
      ? (today ? "balance-field-balance" : "balance-line").tr()
      : shown.mode == ExternalShownBalanceMode.availableCredit
          ? "balance-field-available".tr()
          : "balance-field-plus".tr();

  // How the balance comes from the amount: "3,270.00 − limit 5,000.00". Null when the amount is the balance.
  String? conversionText(BuildContext context, double value) => converts && asShown
      ? balanceConversionText(context, account, shown, value: value, offset: shown.offsetAt(time))
      : null;

  Widget amountField({
    required Key key,
    required bool autoFocus,
    required VoidCallback onChanged,
    required VoidCallback onSubmitted,
    String? label,
  }) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 2, bottom: 5),
            child: TextFont(
              text: label ?? amountLabel,
              fontSize: 13,
              maxLines: 3,
              textColor: externalSecondaryText(context),
            ),
          ),
          TextInput(
            key: key,
            labelText: "0",
            controller: amount,
            autoFocus: autoFocus,
            padding: EdgeInsetsDirectional.zero,
            keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
            onChanged: (_) {
              onChanged();
              fitSheet();
            },
            onSubmitted: (_) => onSubmitted(),
          ),
        ],
      );

  Widget dayChip({required Key key}) => ExternalSheetChip(
        key: key,
        icon: externalIcon(Icons.calendar_month_outlined, Icons.calendar_month_rounded),
        label: balanceDayText(time),
        onTap: pickDay,
      );

  Widget timeChip({required Key key}) => ExternalSheetChip(
        key: key,
        icon: externalIcon(Icons.schedule_outlined, Icons.schedule_rounded),
        label: wholeDay
            ? "balance-line-end-of-day".tr()
            : time == time.justDay() && !today
                ? "balance-line-start-of-day".tr()
                : getWordedTime(null, time),
        onTap: pickTime,
      );

  // Switches how the amount is read. While the account has no offset, it leads to where one is set.
  Widget offsetChip({required Key key, required VoidCallback onSwitch}) => converts
      ? ExternalSheetChip(
          key: key,
          icon: externalIcon(Icons.swap_horiz_outlined, Icons.swap_horiz_rounded),
          label: !asShown
              ? "balance-shown-as-balance".tr()
              : shown.mode == ExternalShownBalanceMode.availableCredit
                  ? "balance-shown-as-available".tr()
                  : "balance-shown-as-plus".tr(),
          onTap: onSwitch,
        )
      : ExternalSheetChip(
          key: key,
          icon: externalIcon(Icons.swap_horiz_outlined, Icons.swap_horiz_rounded),
          label: "balance-set-offset".tr(),
          dashed: true,
          onTap: setOffset,
        );
}

// The name of the Cashcaval account under the title of the sheet.
class BalanceFormAccount extends StatelessWidget {
  const BalanceFormAccount({required this.account, super.key});

  final ExternalAccount account;

  @override
  Widget build(BuildContext context) => AccountText(
        text: accountName(Provider.of<AllWallets>(context).indexedByPk[account.walletFk]),
        fontSize: 16,
      );
}

// "● Card at 2:05 PM", for the balance that Cashcaval has at the time of a form.
String cashcavalThenText(TransactionWallet? wallet, DateTime time) {
  bool wholeDay = time == slateEndOf(time);
  return (wholeDay ? "balance-account-on" : "balance-account-at").tr(args: [
    accountName(wallet),
    wholeDay ? balanceDayText(time) : balanceTimeText(time),
  ]);
}

// "3,715.40 − limit 5,000.00", or "12,000.00 + 2,000.00" for an app that shows less than the balance.
String balanceConversionText(
  BuildContext context,
  ExternalAccount account,
  ShownBalance shown, {
  required double value,
  required double offset,
}) {
  bool limit = shown.mode == ExternalShownBalanceMode.availableCredit;
  return (limit ? "balance-conversion-limit" : "balance-conversion-sum").tr(args: [
    balanceMoney(context, account, value),
    if (!limit) offset < 0 ? "+" : "−",
    limit
        ? balanceMoney(context, account, offset)
        : balanceDifferenceMoney(context, account, offset),
  ]);
}

// The box in which a sheet shows what a balance means before it is saved.
class BalancePreviewBox extends StatelessWidget {
  const BalancePreviewBox({required this.children, this.action, this.onTap, super.key});

  final List<Widget> children;
  // A row across the whole width of the box, under a line.
  final Widget? action;
  // Makes the whole box lead somewhere, with a chevron at its end.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    Widget body = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children);
    return Tappable(
      color: getColor(context, "lightDarkAccent"),
      borderRadius: 12,
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsetsDirectional.only(start: 14, end: onTap == null ? 14 : 6, top: 10, bottom: 10),
            child: onTap == null
                ? body
                : Row(
                    children: [
                      Expanded(child: body),
                      SizedBox(width: 6),
                      Icon(
                        externalIcon(Icons.chevron_right_outlined, Icons.chevron_right_rounded),
                        color: Theme.of(context).colorScheme.secondary,
                      ),
                    ],
                  ),
          ),
          if (action != null) ...[
            Divider(height: 1, thickness: 1, color: getColor(context, "black").withValues(alpha: 0.12)),
            action!,
          ],
        ],
      ),
    );
  }
}

// Says that Cashcaval agrees with a balance: a check mark, a few words, and the balance itself.
class BalanceAgreesRow extends StatelessWidget {
  const BalanceAgreesRow({required this.text, this.value, super.key});

  final String text;
  final String? value;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsetsDirectional.symmetric(vertical: 4),
        child: Row(
          children: [
            Icon(
              externalIcon(Icons.check_circle_outlined, Icons.check_circle_rounded),
              size: MediaQuery.textScalerOf(context).scale(20),
              color: getColor(context, "incomeAmount"),
            ),
            SizedBox(width: 8),
            Expanded(
              child: value == null
                  ? TextFont(text: text, fontSize: 14, maxLines: 3)
                  : BalanceValueRow(
                      label: text,
                      color: getColor(context, "black"),
                      value: value!,
                      boldValue: true,
                    ),
            ),
          ],
        ),
      );
}

// The line between the rows of a sum and its result.
class BalanceSumLine extends StatelessWidget {
  const BalanceSumLine({super.key});

  @override
  Widget build(BuildContext context) => Divider(
        height: 14,
        thickness: 1,
        color: getColor(context, "black").withValues(alpha: 0.3),
      );
}

// A rounded chip of a sheet with an icon and a label.
class ExternalSheetChip extends StatelessWidget {
  const ExternalSheetChip({
    required this.icon,
    required this.label,
    required this.onTap,
    this.selected = false,
    this.dashed = false,
    super.key,
  });

  final IconData icon;
  final String label;
  // Null for a value that can't change.
  final VoidCallback? onTap;
  // Marks a choice that is on.
  final bool selected;
  // For a value that isn't set.
  final bool dashed;

  @override
  Widget build(BuildContext context) {
    Color? faint = dashed ? externalSecondaryText(context) : null;
    Widget content = Padding(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 18, color: faint ?? Theme.of(context).colorScheme.secondary),
          SizedBox(width: 6),
          Flexible(child: TextFont(text: label, fontSize: 14, maxLines: 3, textColor: faint)),
        ],
      ),
    );
    return Semantics(
      selected: selected ? true : null,
      child: Tappable(
        color: selected
            ? Theme.of(context).colorScheme.secondaryContainer
            : dashed
                ? Colors.transparent
                : getColor(context, "lightDarkAccent"),
        borderRadius: 20,
        onTap: onTap,
        child: dashed
            ? CustomPaint(
                foregroundPainter: DashedRoundedBorderPainter(
                  color: faint!.withValues(alpha: 0.5),
                  radius: 20,
                  strokeWidth: 1.2,
                  dashLength: 4,
                  gapLength: 3,
                ),
                child: content,
              )
            : content,
      ),
    );
  }
}
