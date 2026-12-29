import 'package:budget/widgets/amountUnlock.dart';
import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalAccountCards.dart';
import 'package:budget/pages/external/externalTransactionsPage.dart' show externalTransactionName;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/shownBalancePage.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/widgets/balanceCheckCard.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/showDatePicker.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Recording a balance read in the bank's app (EA-39), and changing or deleting a reading from the
// balance history (EA-40).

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

// Asks before a balance that the user entered is deleted, and deletes it. Returns whether it did.
Future<bool> deleteBalancePopup(BuildContext context, ExternalBalance balance) async {
  bool reading = balance.type == ExternalBalanceType.reading;
  DeletePopupAction? action = await openDeletePopup(
    context,
    title: (reading ? "balance-delete-reading-title" : "balance-delete-title").tr(),
    description: "balance-delete-reading-description".tr(),
  );
  if (action != DeletePopupAction.Delete) return false;
  await database.externalAccountsDao.deleteReading(balance.externalBalancePk);
  return true;
}

// Opens Record Balance for a new reading, or for `reading`, a balance that the user entered, to change its
// value or time or to delete it.
Future<void> openRecordBalanceSheet(
  BuildContext context,
  ExternalAccount account, {
  ExternalBalance? reading,
}) async {
  ExternalAccount current =
      await database.externalAccountsDao.getAccount(account.externalAccountPk) ?? account;
  BalanceCheckData data = await loadBalanceCheck(database, current);
  if (!context.mounted) return;
  if (reading != null && !await unlockAmount(context, reading.amount, currency: current.currency)) return;
  if (!context.mounted) return;
  await openBottomSheet(
    context,
    fullSnap: true,
    popupWithKeyboard: reading == null,
    RecordBalanceSheet(data: data, reading: reading),
  );
}

// The Record Balance sheet. The user types the value the bank's app shows; before saving, the sheet
// shows the balance it stands for, Cashcaval's balance at that time and the difference, with the most
// likely cause. A value further from Cashcaval than the offset, or with the wrong sign for the setting,
// asks whether the app showed available credit.
class RecordBalanceSheet extends StatefulWidget {
  const RecordBalanceSheet({required this.data, this.reading, super.key});

  final BalanceCheckData data;
  // The balance to change. Null for a new reading. One that was a clean slate may be of another type, which it
  // keeps: the bank's own amount for the end of a day, and not what the app shows.
  final ExternalBalance? reading;

  @override
  State<RecordBalanceSheet> createState() => _RecordBalanceSheetState();
}

class _RecordBalanceSheetState extends State<RecordBalanceSheet> {
  late BalanceCheckData data = widget.data;
  late BalanceReconciler reconciler = _reconcilerFor(data);
  late final TextEditingController controller = TextEditingController(
    text: widget.reading == null ? "" : widget.reading!.amount.toStringAsFixed(data.input.decimals),
  );
  late DateTime time = widget.reading?.referenceDate ?? _thisMinute();
  // How the typed value is read: as the account's setting says, or as the balance.
  late ExternalShownBalanceMode shownAs = data.input.shown.mode;
  bool saving = false;

  ExternalAccount get account => data.account;
  ShownBalance get shown => data.input.shown;
  ExternalBalanceType get type => widget.reading?.type ?? ExternalBalanceType.reading;
  bool get isReading => type == ExternalBalanceType.reading;
  // Whether it stands for the end of a day.
  bool get wholeDay => isDayBalance(type);
  String get when => wholeDay ? "balance-end-of-day".tr(args: [balanceDayText(time)]) : balanceTimeText(time);

  static DateTime _thisMinute() {
    DateTime now = DateTime.now();
    return DateTime(now.year, now.month, now.day, now.hour, now.minute);
  }

  // A reconciler without the reading being changed, so the typed value takes its place.
  BalanceReconciler _reconcilerFor(BalanceCheckData data) {
    String? editing = widget.reading?.externalBalancePk;
    return BalanceReconciler(
      data.input.copyWith(
        balances: [
          for (BalanceRowInput b in data.input.balances)
            if (b.key != editing) b,
        ],
      ),
      now: DateTime.now(),
    );
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  // Whether the account converts the value: its app shows something other than the balance.
  bool get readingIsShown =>
      shown.mode != ExternalShownBalanceMode.balance && shown.isShownType(type);

  bool get convertsTyped => readingIsShown && shownAs == shown.mode;

  double? get typed => parseTypedAmount(controller.text);

  // The amount stored for `value`: a reading holds what the app shows, so a value typed as the
  // balance gets the offset of its day added.
  double storedAmount(double value) =>
      readingIsShown && !convertsTyped ? value + shown.offsetAt(time) : value;

  BalanceRowInput rowFor(double value) => BalanceRowInput(
        key: widget.reading?.externalBalancePk ?? "new-reading",
        type: type,
        amount: storedAmount(value),
        referenceDate: time,
        enteredByUser: true,
      );

  String fieldLabel() {
    if (!isReading) return balanceTypeName(type);
    if (!convertsTyped) return "balance-field-balance".tr();
    return shown.mode == ExternalShownBalanceMode.availableCredit
        ? "balance-field-available".tr()
        : "balance-field-plus".tr();
  }

  String shownAsLabel() => switch (shownAs) {
        ExternalShownBalanceMode.availableCredit => "balance-shown-as-available".tr(),
        ExternalShownBalanceMode.balancePlusAmount => "balance-shown-as-plus".tr(),
        ExternalShownBalanceMode.balance => "balance-shown-as-balance".tr(),
      };

  Future<void> pickTime() async {
    if (wholeDay) {
      DateTime? day = await showCustomDatePicker(context, time);
      if (day != null && mounted) setState(() => time = slateTimeOn(day));
      return;
    }
    DateTime? picked = await selectDateAndTimeSequence(context, time);
    if (picked == null || !mounted) return;
    DateTime now = _thisMinute();
    setState(() => time = picked.isAfter(now) ? now : picked);
  }

  // Lets the sheet follow the height of what the amount adds to it.
  void _typed() {
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) bottomSheetControllerGlobal.snapToExtent(0);
    });
  }

  // Whether the value looks typed in the wrong form: available credit below zero, a balance further
  // from Cashcaval than the offset itself, or a card balance with the other sign than Cashcaval's.
  bool looksWrong(double value, BalancePoint point) {
    if (!isReading) return false;
    if (convertsTyped) {
      double offset = shown.offsetAt(time).abs();
      if (shown.mode == ExternalShownBalanceMode.availableCredit && value < 0) return true;
      return offset > 0 && (point.bank - point.cashcaval).abs() > offset;
    }
    if (readingIsShown) return false;
    return data.input.card && value > 0 && point.cashcaval < 0;
  }

  // Asks whether the app showed available credit (or the balance plus the amount). Returns true for
  // yes, false for no, and null when the user closed the question.
  Future<bool?> askShownForm(double value) async {
    bool plus = shown.mode == ExternalShownBalanceMode.balancePlusAmount;
    dynamic answer = await openBottomSheet(
      context,
      fullSnap: true,
      reAssignBottomSheetControllerGlobal: false,
      ShownFormQuestion(
        title: plus
            ? "balance-ask-plus-title".tr(
                args: [balanceMoney(context, account, shown.offsetAt(time))])
            : "balance-ask-available-title".tr(),
        description:
            "balance-ask-description".tr(args: [balanceMoney(context, account, value)]),
        yesLabel: plus ? "balance-ask-yes-plus".tr() : "balance-ask-yes-available".tr(),
      ),
    );
    return answer is bool ? answer : null;
  }

  Future<void> reload() async {
    ExternalAccount? current =
        await database.externalAccountsDao.getAccount(account.externalAccountPk);
    if (current == null) return;
    BalanceCheckData fresh = await loadBalanceCheck(database, current);
    if (!mounted) return;
    setState(() {
      data = fresh;
      reconciler = _reconcilerFor(fresh);
      shownAs = fresh.input.shown.mode;
    });
  }

  Future<void> save() async {
    double? value = typed;
    if (value == null || saving) return;
    BalancePoint point = reconciler.pointAt(rowFor(value));
    if (looksWrong(value, point)) {
      bool? showedOffset = await askShownForm(value);
      if (showedOffset == null || !mounted) return;
      if (readingIsShown) {
        if (!showedOffset) setState(() => shownAs = ExternalShownBalanceMode.balance);
      } else if (showedOffset) {
        // The account reads the app's value as the balance: set up what the app shows first.
        await openShownBalancePage(context, account);
        await reload();
        return;
      }
    }
    setState(() => saving = true);
    await database.externalAccountsDao.saveReading(
      balancePk: widget.reading?.externalBalancePk,
      accountPk: account.externalAccountPk,
      amount: storedAmount(value),
      referenceDate: time,
      type: type,
    );
    if (mounted) popRoute(context);
  }

  Future<void> delete() async {
    if (await deleteBalancePopup(context, widget.reading!) && mounted) popRoute(context);
  }

  @override
  Widget build(BuildContext context) {
    double? value = typed;
    return PopupFramework(
      title: widget.reading == null
          ? "balance-record".tr()
          : (isReading ? "balance-edit-reading" : "balance-line-change").tr(),
      subtitle: isReading ? "balance-record-subtitle".tr() : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextInput(
            key: const ValueKey("balance-reading-value"),
            labelText: fieldLabel(),
            controller: controller,
            autoFocus: widget.reading == null,
            padding: EdgeInsetsDirectional.zero,
            keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
            onChanged: (_) => _typed(),
            onSubmitted: (_) => save(),
          ),
          SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ExternalSheetChip(
                key: const ValueKey("balance-reading-time"),
                icon: externalIcon(Icons.schedule_outlined, Icons.schedule_rounded),
                label: when,
                onTap: pickTime,
              ),
              if (readingIsShown)
                ExternalSheetChip(
                  key: const ValueKey("balance-reading-shown-as"),
                  icon: externalIcon(Icons.swap_horiz_outlined, Icons.swap_horiz_rounded),
                  label: shownAsLabel(),
                  onTap: () => setState(() => shownAs = shownAs == shown.mode
                      ? ExternalShownBalanceMode.balance
                      : shown.mode),
                ),
            ],
          ),
          if (value != null) ...[
            SizedBox(height: 12),
            _comparison(context, value),
          ],
          if (convertsTyped) ...[
            SizedBox(height: 8),
            TextFont(
              text: shown.includesPendingSetting
                  ? "balance-pending-note-on".tr()
                  : "balance-pending-note-off".tr(),
              fontSize: 12,
              maxLines: 4,
              textColor: externalSecondaryText(context),
            ),
          ],
          SizedBox(height: 14),
          ExternalButtonRow(
            children: [
              Button(
                key: const ValueKey("balance-reading-cancel"),
                label: "cancel".tr(),
                expandedLayout: true,
                color: Theme.of(context).colorScheme.secondaryContainer,
                textColor: Theme.of(context).colorScheme.onSecondaryContainer,
                onTap: () => popRoute(context),
              ),
              Button(
                key: const ValueKey("balance-reading-save"),
                label: (isReading ? "balance-save-reading" : "save").tr(),
                expandedLayout: true,
                disabled: value == null,
                onTap: save,
              ),
            ],
          ),
          if (widget.reading != null) ...[
            SizedBox(height: 8),
            Button(
              key: const ValueKey("balance-reading-delete"),
              label: (isReading ? "balance-delete-reading" : "delete").tr(),
              expandedLayout: true,
              color: Theme.of(context).colorScheme.errorContainer,
              textColor: Theme.of(context).colorScheme.onErrorContainer,
              onTap: delete,
            ),
          ],
        ],
      ),
    );
  }

  // "Balance: 3,715.40 − limit 5,000.00 = −1,284.60 · Cashcaval at 09:30 −1,272.10 · Difference 12.50",
  // with the most likely cause.
  Widget _comparison(BuildContext context, double value) => BalancePreviewBox(
        key: const ValueKey("balance-reading-comparison"),
        children: [
          BalanceComparison(
            data: data,
            reconciler: reconciler,
            row: rowFor(value),
            when: when,
            label: convertsTyped
                ? balanceConversionText(context, account, shown,
                    value: value, offset: shown.offsetAt(time))
                : "balance-conversion-none".tr(),
          ),
        ],
      );
}

// "Balance: 3,715.40 − limit 5,000.00", or "Balance: 12,000.00 + 2,000.00" for an app that shows less than the
// balance.
String balanceConversionText(
  BuildContext context,
  ExternalAccount account,
  ShownBalance shown, {
  required double value,
  required double offset,
}) {
  String key = shown.mode == ExternalShownBalanceMode.availableCredit
      ? "balance-conversion-available"
      : offset < 0
          ? "balance-conversion-minus"
          : "balance-conversion-plus";
  return key.tr(args: [
    balanceMoney(context, account, value),
    shown.mode == ExternalShownBalanceMode.availableCredit
        ? balanceMoney(context, account, offset)
        : balanceDifferenceMoney(context, account, offset),
  ]);
}

// The box in which a sheet shows what a balance means before it is saved.
class BalancePreviewBox extends StatelessWidget {
  const BalancePreviewBox({required this.children, super.key});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 13, vertical: 10),
      decoration: BoxDecoration(
        color: getColor(context, "lightDarkAccent"),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
    );
  }
}

// Compares the balance that `row` stands for with Cashcaval's at that time: both, and ✓ or the difference with the
// most likely cause.
class BalanceComparison extends StatelessWidget {
  const BalanceComparison({
    required this.data,
    required this.reconciler,
    required this.row,
    required this.when,
    required this.label,
    super.key,
  });

  final BalanceCheckData data;
  final BalanceReconciler reconciler;
  final BalanceRowInput row;
  // The time of `row`, as the sheet writes it.
  final String when;
  // How the balance comes from the value of `row`.
  final String label;

  @override
  Widget build(BuildContext context) {
    ExternalAccount account = data.account;
    BalancePoint point = reconciler.pointAt(row);
    bool agrees = reconciler.agrees(point.bank, point.cashcaval);
    String? cause;
    if (!agrees) {
      BalanceCheck check = reconciler.checkAt(row);
      if (check.earlier == null &&
          check.explanations.length == 1 &&
          check.explanations.single.length == 1) {
        BalanceCandidate c = check.explanations.single.single;
        ExternalTransaction? x =
            c.externalKeys.isEmpty ? null : data.external(c.externalKeys.first);
        String name = x != null ? externalTransactionName(x) : (data.entryNames[c.entryKey] ?? "");
        double amount = c.kind == BalanceCandidateKind.notAtBank ? -c.effect : c.effect;
        cause = "balance-most-likely-cause".tr(args: [
          name,
          externalAmountText(context, amount, account: account),
          balanceDayText(c.date),
        ]);
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        BalanceValueRow(label: label, value: balanceMoney(context, account, point.bank), bold: true),
        BalanceValueRow(
          label: "balance-cashcaval-at-time".tr(args: [when]),
          value: balanceMoney(context, account, point.cashcaval),
        ),
        Divider(height: 14),
        if (agrees)
          TextFont(
            text: "✓ " + "balance-matches-cashcaval".tr(),
            fontSize: 15,
            maxLines: 3,
            textColor: getColor(context, "incomeAmount"),
          )
        else ...[
          BalanceValueRow(
            label: "balance-difference".tr(),
            value: balanceDifferenceMoney(context, account, point.difference),
            color: getColor(context, "warningOrange"),
            bold: true,
          ),
          TextFont(
            text: balanceSpentText(context, account, point.difference) +
                (cause == null ? "" : " " + cause),
            fontSize: 13,
            maxLines: 6,
            textColor: externalSecondaryText(context),
          ),
        ],
      ],
    );
  }
}

// Asks whether the bank's app showed available credit (or the balance plus an amount). Pops true for
// yes and false for the balance.
class ShownFormQuestion extends StatelessWidget {
  const ShownFormQuestion({
    required this.title,
    required this.description,
    required this.yesLabel,
    super.key,
  });

  final String title;
  final String description;
  final String yesLabel;

  @override
  Widget build(BuildContext context) {
    // The question goes in the body: the framework's title would capitalize every word.
    return PopupFramework(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextFont(
            text: title,
            fontSize: 22,
            fontWeight: FontWeight.bold,
            maxLines: 4,
            textAlign: TextAlign.center,
          ),
          SizedBox(height: 8),
          TextFont(
            text: description,
            fontSize: 15,
            maxLines: 6,
            textAlign: TextAlign.center,
            textColor: externalSecondaryText(context),
          ),
          SizedBox(height: 16),
          Button(
            key: const ValueKey("balance-ask-yes"),
            label: yesLabel,
            expandedLayout: true,
            onTap: () => popRoute(context, true),
          ),
          SizedBox(height: 8),
          Button(
            key: const ValueKey("balance-ask-no"),
            label: "balance-ask-no-balance".tr(),
            expandedLayout: true,
            color: Theme.of(context).colorScheme.secondaryContainer,
            textColor: Theme.of(context).colorScheme.onSecondaryContainer,
            onTap: () => popRoute(context, false),
          ),
        ],
      ),
    );
  }
}

// A rounded chip of the sheet with an icon and a label.
class ExternalSheetChip extends StatelessWidget {
  const ExternalSheetChip({required this.icon, required this.label, required this.onTap, super.key});

  final IconData icon;
  final String label;
  // Null for a value that can't change.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Tappable(
      color: getColor(context, "lightDarkAccent"),
      borderRadius: 20,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 18, color: Theme.of(context).colorScheme.secondary),
            SizedBox(width: 6),
            Flexible(child: TextFont(text: label, fontSize: 14, maxLines: 3)),
          ],
        ),
      ),
    );
  }
}
