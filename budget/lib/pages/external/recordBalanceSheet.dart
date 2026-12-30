import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/balanceForm.dart';
import 'package:budget/pages/external/balanceLineRow.dart' show slateBlue;
import 'package:budget/pages/external/cleanSlateSheet.dart';
import 'package:budget/pages/external/externalAccountCards.dart';
import 'package:budget/pages/external/externalTransactionsPage.dart' show externalTransactionName;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/slateIntroSheet.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/widgets/accountText.dart';
import 'package:budget/widgets/amountUnlock.dart';
import 'package:budget/widgets/balanceCheckCard.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textInput.dart' show minimizeKeyboard;
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/showDatePicker.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// Recording a balance read in the bank's app (EA-39), and changing or deleting a reading from the
// balance history (EA-40).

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
// value or time or to delete it. With `day`, a new one starts at the end of that day. Returns the key of the balance that
// the user saved, also when it became a clean slate.
Future<String?> openRecordBalanceSheet(
  BuildContext context,
  ExternalAccount account, {
  ExternalBalance? reading,
  DateTime? day,
}) async {
  ExternalAccount current =
      await database.externalAccountsDao.getAccount(account.externalAccountPk) ?? account;
  BalanceCheckData data = await loadBalanceCheck(database, current);
  if (!context.mounted) return null;
  if (reading != null && !await unlockAmount(context, reading.amount, currency: current.currency)) return null;
  if (!context.mounted) return null;
  dynamic result = await openBottomSheet(
    context,
    fullSnap: true,
    popupWithKeyboard: reading == null,
    RecordBalanceSheet(data: data, reading: reading, day: day),
  );
  // The user went on to a clean slate.
  if (result is BalanceRowInput) return saveCleanSlate(current, result);
  return result is String ? result : null;
}

// The Record Balance sheet (docs/features/balance-checks.md, BC-04). The user types the value the bank's app shows; before
// saving, the sheet shows the balance it stands for, Cashcaval's balance at that time and the difference, with the most
// likely cause. The sheet pops the key of the balance that it saved. A row under the difference turns it into Clean Slate
// with the same amount, day and time, and it then pops the clean slate to save. A value further from Cashcaval than the
// offset, or with the wrong sign for the setting, asks whether the app showed available credit.
class RecordBalanceSheet extends StatefulWidget {
  const RecordBalanceSheet({required this.data, this.reading, this.day, super.key});

  final BalanceCheckData data;
  // The day that a new reading starts with. Null for now.
  final DateTime? day;
  // The balance to change. Null for a new reading. One that was a clean slate may be of another type, which it
  // keeps: the bank's own amount for the end of a day, and not what the app shows.
  final ExternalBalance? reading;

  @override
  State<RecordBalanceSheet> createState() => _RecordBalanceSheetState();
}

class _RecordBalanceSheetState extends State<RecordBalanceSheet> with BalanceFormState {
  bool saving = false;
  // What the user typed, once the sheet goes on as Clean Slate.
  BalanceFormInput? correcting;

  @override
  void initState() {
    super.initState();
    startForm(
      widget.data,
      input: widget.day == null
          ? null
          : BalanceFormInput(text: "", time: slateTimeOn(widget.day!), asShown: false),
    );
    if (widget.reading case ExternalBalance reading) {
      amount.text = reading.amount.toStringAsFixed(decimals);
      time = reading.referenceDate;
      asShown = converts && isReading;
    }
  }

  // A stored balance keeps its type.
  @override
  bool get booked => widget.reading == null ? super.booked : !isReading;
  ExternalBalanceType get type => widget.reading?.type ?? typedType;
  bool get isReading => widget.reading == null || widget.reading!.type == ExternalBalanceType.reading;

  // A reconciler without the reading being changed, so the typed value takes its place.
  BalanceCheckData? _reconciled;
  late BalanceReconciler _reconciler;
  BalanceReconciler get reconciler {
    if (!identical(_reconciled, data)) {
      _reconciled = data;
      _reconciler = BalanceReconciler(
        data.input.copyWith(
          balances: [
            for (BalanceRowInput b in data.input.balances)
              if (b.key != widget.reading?.externalBalancePk) b,
          ],
        ),
        now: DateTime.now(),
      );
    }
    return _reconciler;
  }

  double? get typed => parseTypedAmount(amount.text);

  BalanceRowInput rowFor(double value) => BalanceRowInput(
        key: widget.reading?.externalBalancePk ?? "new-reading",
        type: type,
        amount: typedAmount(value),
        referenceDate: time,
        enteredByUser: true,
      );

  // The balance for the end of a day has no time to pick.
  @override
  Future<void> pickDay() async {
    if (isReading) return super.pickDay();
    DateTime? day = await showCustomDatePicker(context, time, lastDate: DateTime.now());
    if (day != null && mounted) setTime(slateTimeOn(day));
  }

  // Whether the value looks typed in the wrong form: available credit below zero, a balance further
  // from Cashcaval than the offset itself, or a card balance with the other sign than Cashcaval's.
  bool looksWrong(double value, BalancePoint point) {
    if (booked) return false;
    if (converts && asShown) {
      double offset = shown.offsetAt(time).abs();
      if (shown.mode == ExternalShownBalanceMode.availableCredit && value < 0) return true;
      return offset > 0 && (point.bank - point.cashcaval).abs() > offset;
    }
    if (converts) return false;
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

  // Asks about a value that looks typed in the wrong form. Returns whether to go on with it.
  Future<bool> checkForm(double value) async {
    if (!looksWrong(value, reconciler.pointAt(rowFor(value)))) return true;
    bool? showedOffset = await askShownForm(value);
    if (showedOffset == null || !mounted) return false;
    if (converts) {
      if (!showedOffset) setState(() => asShown = false);
    } else if (showedOffset) {
      // The account reads the app's value as the balance: set up what the app shows first.
      await setOffset();
      return false;
    }
    return true;
  }

  Future<void> save() async {
    double? value = typed;
    if (value == null || saving) return;
    if (!await checkForm(value) || !mounted) return;
    setState(() => saving = true);
    String key = await database.externalAccountsDao.saveReading(
      balancePk: widget.reading?.externalBalancePk,
      accountPk: account.externalAccountPk,
      amount: typedAmount(value),
      referenceDate: time,
      type: type,
    );
    if (mounted) popRoute(context, key);
  }

  Future<void> delete() async {
    if (await deleteBalancePopup(context, widget.reading!) && mounted) popRoute(context);
  }

  // Turns the sheet into Clean Slate.
  Future<void> correct() async {
    double? value = typed;
    if (value == null || !await checkForm(value) || !mounted) return;
    if (!await passSlateIntro(context, account, overSheet: true) || !mounted) return;
    minimizeKeyboard(context);
    setState(() => correcting = input);
    fitSheet();
  }

  @override
  Widget build(BuildContext context) {
    if (correcting != null) return CleanSlateSheet(data: data, input: correcting);
    double? value = typed;
    return PopupFramework(
      title: widget.reading == null
          ? "balance-record".tr()
          : (isReading ? "balance-edit-reading" : "balance-line-change").tr(),
      customSubtitleWidget: BalanceFormAccount(account: account),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          amountField(
            key: const ValueKey("balance-reading-value"),
            autoFocus: widget.reading == null,
            label: isReading ? null : balanceTypeName(type),
            onChanged: () => setState(() {}),
            onSubmitted: save,
          ),
          SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              dayChip(key: const ValueKey("balance-reading-day")),
              if (isReading) ...[
                timeChip(key: const ValueKey("balance-reading-time")),
                offsetChip(
                  key: const ValueKey("balance-reading-shown-as"),
                  onSwitch: () => setState(() => asShown = !asShown),
                ),
              ],
            ],
          ),
          if (value != null) ...[
            SizedBox(height: 10),
            _box(context, value),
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

  // "3,270.00 − limit 5,000.00 = −1,730.00 · ● Card at 2:05 PM −1,681.80 · Difference 48.20", with the most likely cause,
  // and the way to a clean slate.
  Widget _box(BuildContext context, double value) {
    BalanceRowInput row = rowFor(value);
    BalancePoint point = reconciler.pointAt(row);
    bool agrees = reconciler.agrees(point.bank, point.cashcaval);
    double late = agrees ? 0 : reconciler.notBookedIn(row);
    return BalancePreviewBox(
      key: const ValueKey("balance-reading-comparison"),
      // A correction would take payments out of the account that are still on their way.
      action: widget.reading != null || agrees || late != 0
          ? null
          : _correctRow(context, point.bank - point.cashcaval),
      children: [
        BalanceComparison(
          data: data,
          reconciler: reconciler,
          row: row,
          time: time,
          conversion: booked ? null : conversionText(context, value),
          notBooked: late,
        ),
      ],
    );
  }

  Widget _correctRow(BuildContext context, double correction) => Tappable(
        key: const ValueKey("balance-reading-correct"),
        color: Colors.transparent,
        onTap: correct,
        child: Padding(
          padding: const EdgeInsetsDirectional.only(start: 14, end: 6, top: 15, bottom: 15),
          child: Row(
            children: [
              Icon(
                externalIcon(Icons.flag_outlined, Icons.flag_rounded),
                size: MediaQuery.textScalerOf(context).scale(20),
                color: slateBlue(context),
              ),
              SizedBox(width: 8),
              Expanded(
                child: AccountText(
                  text: "balance-correct-by".tr(args: [
                    accountName(Provider.of<AllWallets>(context).indexedByPk[account.walletFk]),
                    externalAmountText(context, correction, account: account, plus: false),
                  ]),
                  fontSize: 14,
                ),
              ),
              Icon(
                externalIcon(Icons.chevron_right_outlined, Icons.chevron_right_rounded),
                color: Theme.of(context).colorScheme.secondary,
              ),
            ],
          ),
        ),
      );
}

// Compares the balance that `row` stands for with Cashcaval's at that time: both, and ✓ or the difference with the
// most likely cause.
class BalanceComparison extends StatelessWidget {
  const BalanceComparison({
    required this.data,
    required this.reconciler,
    required this.row,
    required this.time,
    required this.conversion,
    this.notBooked = 0,
    super.key,
  });

  final BalanceCheckData data;
  final BalanceReconciler reconciler;
  final BalanceRowInput row;
  final DateTime time;
  // How the balance comes from the value of `row`. Null when the value is the balance.
  final String? conversion;
  // What Cashcaval has of the payments that the bank books later.
  final double notBooked;

  // "Most likely: Monthly card fee −12.50 on Dec 1", or null when no single change explains the difference.
  String? _cause(BuildContext context) {
    BalanceCheck check = reconciler.checkAt(row);
    if (check.earlier != null ||
        check.explanations.length != 1 ||
        check.explanations.single.length != 1) return null;
    BalanceCandidate c = check.explanations.single.single;
    ExternalTransaction? x = c.externalKeys.isEmpty ? null : data.external(c.externalKeys.first);
    return "balance-most-likely-cause".tr(args: [
      x != null ? externalTransactionName(x) : (data.entryNames[c.entryKey] ?? ""),
      externalAmountText(
          context, c.kind == BalanceCandidateKind.notAtBank ? -c.effect : c.effect,
          account: data.account),
      balanceDayText(c.date),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    ExternalAccount account = data.account;
    BalancePoint point = reconciler.pointAt(row);
    double cashcaval = point.cashcaval - notBooked;
    bool agrees = reconciler.agrees(point.bank, cashcaval);
    String? cause = agrees || notBooked != 0 ? null : _cause(context);
    TransactionWallet? wallet = Provider.of<AllWallets>(context).indexedByPk[account.walletFk];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (conversion != null)
          BalanceValueRow(label: conversion!, value: balanceMoney(context, account, point.bank)),
        BalanceValueRow(
          label: cashcavalThenText(wallet, time),
          value: balanceMoney(context, account, point.cashcaval),
        ),
        if (notBooked != 0)
          BalanceValueRow(
            key: const ValueKey("balance-reading-not-booked"),
            label: "balance-not-booked".tr(),
            value: externalAmountText(context, -notBooked, account: account),
          ),
        const BalanceSumLine(),
        if (agrees)
          BalanceAgreesRow(text: "balance-matches-cashcaval".tr())
        else ...[
          BalanceValueRow(
            label: "balance-difference".tr(),
            value: balanceDifferenceMoney(context, account, point.bank - cashcaval),
            color: getColor(context, "warningOrange"),
            bold: true,
          ),
          if (cause != null)
            TextFont(
              text: cause,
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
