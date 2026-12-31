import 'package:budget/widgets/accountText.dart';
import 'package:budget/widgets/amountUnlock.dart';
import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/balanceForm.dart';
import 'package:budget/pages/external/balanceLineRow.dart' show balanceLineTimeText, slateBlue;
import 'package:budget/pages/external/externalAccountCards.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/goToTransaction.dart' show goToTransactions;
import 'package:budget/pages/external/reviewActions.dart' show reviewSnackbar, runReviewAction;
import 'package:budget/pages/external/slateIntroSheet.dart';
import 'package:budget/pages/external/slateReview.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/cleanSlates.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/reviewStore.dart';
import 'package:budget/struct/external/slateActions.dart';
import 'package:budget/struct/external/slateKeys.dart';
import 'package:budget/widgets/balanceCheckCard.dart';
import 'package:budget/widgets/balanceNumbersCard.dart' show balanceAmber;
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// Clean slates (docs/features/external-accounts.md §5.11): the sheet that sets one or changes it (EA-51,
// EA-57 and EA-61), and the sheet that asks before one is deleted (EA-54).

// Opens the clean slate sheet of an account: for a new clean slate, for `editing` to change or delete it, or
// for the balance of a line (`from`). With `startOf`, it offers to start at that day without a balance. With `endOf`, it
// starts as in Cashcaval at the end of that day. With `fromCorrection`, the user comes from its balance correction, so the
// sheet doesn't lead there.
// Returns whether something was saved or deleted.
Future<bool> openCleanSlateSheet(
  BuildContext context,
  ExternalAccount account, {
  String? editing,
  BalanceRowInput? from,
  DateTime? startOf,
  DateTime? endOf,
  bool fromCorrection = false,
}) async {
  ExternalAccount current =
      await database.externalAccountsDao.getAccount(account.externalAccountPk) ?? account;
  Future<void> stretch = editing == null ? Future.value() : _loadStretch(account, editing);
  BalanceCheckData data = await loadBalanceCheck(database, current);
  // The sheet opens with the line for what lies before the clean slate, because one that came later would move the rest.
  await stretch;
  BalanceRowInput? slate = editing == null
      ? null
      : data.input.balances.where((b) => b.key == editing && b.cleanSlate).firstOrNull;
  if (!context.mounted || (editing != null && slate == null)) return false;
  if (slate == null && !await passSlateIntro(context, current)) return false;
  if (!context.mounted) return false;
  Transaction? correction = slate == null || fromCorrection
      ? null
      : await database.tryGetTransactionFromPk(correctionKey(slate.key));
  if (!context.mounted) return false;
  double? known = (slate ?? from)?.amount ??
      (endOf == null ? null : data.reconciler.cashcavalAt(slateTimeOn(endOf)));
  if (known != null && !await unlockAmount(context, known, currency: current.currency)) return false;
  if (!context.mounted) return false;
  dynamic result = await openBottomSheet(
    context,
    fullSnap: true,
    popupWithKeyboard: true,
    CleanSlateSheet(
        data: data, editing: slate, from: from, startOf: startOf, endOf: endOf, correction: correction),
  );
  if (result == CleanSlateSheet.goToCorrection && context.mounted) {
    await goToTransactions(context, [correction!.transactionPk],
        walletPk: correction.walletFk, date: correction.dateCreated);
    return false;
  }
  if (result == CleanSlateSheet.review && context.mounted) {
    await openStretchReview(context, current, slate!.key);
    return false;
  }
  if (result == CleanSlateSheet.delete && context.mounted) {
    return openDeleteCleanSlate(context, data, slate!);
  }
  if (result == CleanSlateSheet.correct) {
    await runReviewAction(() => correctToSlate(database, data, slate!.key));
    return true;
  }
  if (result == CleanSlateSheet.takeBack) {
    await runReviewAction(() => removeCorrection(database, data, slate!.key));
    return true;
  }
  if (result is! BalanceRowInput) return false;
  await saveCleanSlate(current, result, editing: slate?.key);
  return true;
}

// Saves the clean slate that a sheet has popped, in place of `editing`. Returns its key, or null after an error.
Future<String?> saveCleanSlate(ExternalAccount account, BalanceRowInput slate, {String? editing}) async {
  String? key;
  await runReviewAction(() async {
    // The user can have set what the bank's app shows from the sheet.
    ExternalAccount current =
        await database.externalAccountsDao.getAccount(account.externalAccountPk) ?? account;
    key = await setSlate(database, await loadBalanceCheck(database, current), slate, editing: editing);
  });
  return key;
}

// Loads what lies before the clean slate `slateKey`, unless it is known. Gives up after a second, and the sheet then opens
// without it.
Future<void> _loadStretch(ExternalAccount account, String slateKey) async {
  ReviewStore store = ReviewStore.of(database);
  String accountPk = account.externalAccountPk;
  if (store.last(accountPk: accountPk, beforeSlate: slateKey) != null) return;
  try {
    // Nobody asks about an ignored one.
    if ((await database.externalAccountsDao.getBalance(slateKey))?.note == ignoresBeforeNote) return;
    await store.load(accountPk: accountPk, beforeSlate: slateKey).timeout(const Duration(seconds: 1));
  } catch (_) {
    // The line watches the store by itself.
  }
}

// Opens the clean slate that a balance correction belongs to. Returns whether there is one: a correction
// whose account was unlinked is an ordinary transaction.
Future<bool> openSlateOfCorrection(BuildContext context, String transactionPk) async {
  if (!isSlateCorrection(transactionPk)) return false;
  ExternalBalance? slate =
      await database.externalAccountsDao.getBalance(slateOfCorrection(transactionPk));
  ExternalAccount? account = slate == null
      ? null
      : await database.externalAccountsDao.getAccount(slate.externalAccountFk);
  if (account == null || !context.mounted) return false;
  await openCleanSlateSheet(context, account, editing: slate!.externalBalancePk, fromCorrection: true);
  return true;
}

// Asks before a clean slate is removed, and removes it with its balance correction. A balance of the bank's stays as an
// ordinary one. Returns whether it did.
Future<bool> openDeleteCleanSlate(
  BuildContext context,
  BalanceCheckData data,
  BalanceRowInput slate,
) async {
  bool keeps = hasBankBalance(slate);
  dynamic confirmed = await openBottomSheet(
    context,
    fullSnap: true,
    DeleteCleanSlateSheet(data: data, slate: slate, keepBalance: keeps),
  );
  if (confirmed != true) return false;
  await runReviewAction(() async {
    await removeSlateOf(database, data, slate.key);
    reviewSnackbar(
      (keeps ? "slate-removed" : "slate-deleted").tr(),
      description: slateWhenText(slate),
      icon: externalIcon(Icons.flag_outlined, Icons.flag_rounded),
    );
  });
  return true;
}

// "Dec 14, 9:30", or "Dec 12 • end of day".
String slateWhenText(BalanceRowInput slate) => slate.endOfItsDay || slate.startOfDay || slate.wholeDay
    ? balanceDayText(slate.time) + " • " + balanceLineTimeText(slate)
    : externalDayAndTime(slate.time);

String externalDayAndTime(DateTime time) => balanceDayText(time) + ", " + getWordedTime(null, time);

// Where the balance of a clean slate comes from. `stored` is the one that the sheet opened with: a line's, or that of the
// clean slate to change.
enum SlateBalance { typed, cashcaval, stored, none }

// The clean slate sheet (docs/features/balance-checks.md, BC-05 and BC-06): the form of Record Balance. On an earlier day
// the amount starts as what Cashcaval held then. The box says what follows before the sheet saves: the balance correction,
// and what is left alone. Pops the clean slate to save, `delete`, `review` for the review of what lies
// before it, or `goToCorrection`.
class CleanSlateSheet extends StatefulWidget {
  const CleanSlateSheet({
    required this.data,
    this.editing,
    this.from,
    this.startOf,
    this.endOf,
    this.correction,
    this.input,
    super.key,
  });

  static const String delete = "delete";
  static const String review = "review";
  static const String goToCorrection = "goToCorrection";
  static const String correct = "correct";
  static const String takeBack = "takeBack";

  final BalanceCheckData data;
  // The clean slate to change. Null for a new one.
  final BalanceRowInput? editing;
  // The balance to take over.
  final BalanceRowInput? from;
  // The day that a clean slate without a balance starts with.
  final DateTime? startOf;
  // The day at the end of which the clean slate takes Cashcaval's balance.
  final DateTime? endOf;
  // The stored balance correction of `editing`, which the sheet leads to. Null when there is none.
  final Transaction? correction;
  // What the user typed in Record Balance.
  final BalanceFormInput? input;

  @override
  State<CleanSlateSheet> createState() => _CleanSlateSheetState();
}

class _CleanSlateSheetState extends State<CleanSlateSheet> with BalanceFormState {
  late SlateBalance balance;
  // The Cashcaval account.
  late final Future<TransactionWallet?> wallet = database.getWalletInstanceOrNull(account.walletFk);

  @override
  void initState() {
    super.initState();
    startForm(widget.data, input: widget.input);
    BalanceRowInput? known = widget.editing ?? widget.from;
    if (widget.endOf case DateTime day when known == null) {
      balance = SlateBalance.cashcaval;
      time = slateTimeOn(day);
      asShown = false;
      _writeCashcaval();
      return;
    }
    if (known == null) {
      balance = widget.startOf == null ? SlateBalance.typed : SlateBalance.none;
      if (widget.startOf != null) time = widget.startOf!;
      return;
    }
    balance = SlateBalance.stored;
    time = (widget.from?.wholeDay ?? false) ? slateEndOf(known.referenceDate) : known.referenceDate;
    asShown = converts && shown.isShownType(known.type);
    if (!known.startOnly) {
      amount.text = (asShown ? known.amount : shown.balanceOf(known)).toStringAsFixed(decimals);
    }
  }

  // Whether the clean slate takes Cashcaval's own balance: one that the user picked, or a stored one that nobody has
  // corrected since.
  bool get asInCashcaval =>
      balance == SlateBalance.cashcaval ||
      (balance == SlateBalance.stored &&
          (widget.editing?.ofCashcaval ?? false) &&
          !data.corrections.containsKey(widget.editing!.key));
  bool get withoutBalance =>
      balance == SlateBalance.none ||
      (balance == SlateBalance.stored && (widget.editing?.startOnly ?? false));

  // For now, only the bank's own value makes sense.
  bool get offersCashcaval => !today || widget.editing != null;
  bool get offersNoBalance => widget.startOf != null || (widget.editing?.startOnly ?? false);

  // What the Cashcaval account held at the time, without the stored correction of this clean slate.
  double get cashcavalThen {
    CashcavalRowInput? own = widget.editing == null
        ? null
        : data.input.cashcaval.where((k) => k.key == correctionKey(widget.editing!.key)).firstOrNull;
    double account = data.reconciler.cashcavalAt(time);
    return own == null || own.date.isAfter(time) ? account : account - own.amount;
  }

  // The clean slate that the form describes, or null while its amount is missing.
  BalanceRowInput? get slate {
    BalanceRowInput row(ExternalBalanceType type, double amount, {DateTime? at}) => BalanceRowInput(
          key: widget.editing?.key ?? "new-slate",
          type: type,
          amount: amount,
          referenceDate: at ?? time,
          enteredByUser: true,
          cleanSlate: true,
        );
    switch (balance) {
      case SlateBalance.stored:
        return widget.editing ?? slateFrom(shown, widget.from!);
      case SlateBalance.none:
        return row(ExternalBalanceType.other, 0, at: time.justDay());
      case SlateBalance.cashcaval:
        return row(ExternalBalanceType.cashcaval, cashcavalThen);
      case SlateBalance.typed:
        double? value = parseTypedAmount(amount.text);
        // A balance that the bank gave for the end of today is one of now, once the user has changed it.
        return value == null
            ? null
            : row(typedType, typedAmount(value), at: time.isAfter(thisMinute()) ? thisMinute() : null);
    }
  }

  // Whether `row` says something else than the stored clean slate. One that takes Cashcaval's balance is the stored one
  // only while that has no correction.
  bool changed(BalanceRowInput row) {
    BalanceRowInput stored = widget.editing!;
    if (identical(row, stored)) return false;
    if (row.type != stored.type || row.referenceDate != stored.referenceDate) return true;
    return row.ofCashcaval ? data.corrections.containsKey(stored.key) : row.amount != stored.amount;
  }

  // On another day than today, the balance starts as Cashcaval's own.
  @override
  void timeChanged({required bool sameDay}) {
    // Cashcaval's balance is another one then, also of a stored one that was corrected since.
    bool cashcaval = balance == SlateBalance.cashcaval ||
        (balance == SlateBalance.stored && (widget.editing?.ofCashcaval ?? false));
    if (withoutBalance) {
      setState(() => balance = SlateBalance.none);
    } else if (today && !offersCashcaval) {
      if (cashcaval) amount.clear();
      setState(() {
        balance = SlateBalance.typed;
        if (cashcaval) asShown = converts;
      });
    } else if (cashcaval || (!sameDay && !today && amount.text.trim().isEmpty)) {
      takeCashcaval();
    } else {
      setState(() => balance = SlateBalance.typed);
    }
  }

  // Fills the amount with Cashcaval's balance of the time. While private mode hides it and the user doesn't confirm the
  // screen lock, the field stays empty.
  Future<void> takeCashcaval() async {
    setState(() {
      if (withoutBalance) time = slateTimeOn(time);
      balance = SlateBalance.cashcaval;
      asShown = false;
      amount.clear();
    });
    fitSheet();
    double then = cashcavalThen;
    if (!await unlockAmount(context, then, currency: account.currency)) return;
    if (mounted && balance == SlateBalance.cashcaval) setState(() => _writeCashcaval());
  }

  void _writeCashcaval() => amount.text =
      (cashcavalThen + (converts && asShown ? shown.offsetAt(time) : 0)).toStringAsFixed(decimals);

  void leaveEmpty(SlateBalance picked) {
    setState(() {
      // A clean slate without a balance starts with its day, and any other one ends it.
      if (withoutBalance) time = slateTimeOn(time);
      balance = picked;
      amount.clear();
      asShown = converts && today;
    });
    fitSheet();
  }

  void typedAnother() => setState(() {
        if (withoutBalance) time = slateTimeOn(time);
        balance = SlateBalance.typed;
      });

  void switchShown() => setState(() {
        asShown = !asShown;
        // Cashcaval's balance stays the same one, written the other way.
        if (balance == SlateBalance.cashcaval && amount.text.isNotEmpty) {
          _writeCashcaval();
        } else if (balance != SlateBalance.cashcaval) {
          balance = SlateBalance.typed;
        }
      });

  // Without a change there is nothing to save.
  void save() {
    if (slate case BalanceRowInput row) popRoute(context, widget.editing != null && !changed(row) ? null : row);
  }

  // How the balance comes from the amount in the field.
  String? _conversion(BuildContext context) {
    double? value = withoutBalance ? null : parseTypedAmount(amount.text);
    return value == null ? null : conversionText(context, value);
  }

  @override
  Widget build(BuildContext context) {
    BalanceRowInput? row = slate;
    bool editing = widget.editing != null;
    bool stored = editing && row != null && !changed(row);
    double? off = stored ? data.offFromSlate(widget.editing!.key) : null;
    return PopupFramework(
      title: "clean-slate".tr(),
      customSubtitleWidget: BalanceFormAccount(account: account),
      titleAction: PopupTitleButton(
        key: const ValueKey("slate-info"),
        iconData: externalIcon(Icons.info_outlined, Icons.info_outline_rounded),
        tooltip: "slate-info".tr(),
        onPressed: () => openSlateIntro(context, account),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          amountField(
            key: const ValueKey("slate-amount"),
            autoFocus: balance == SlateBalance.typed && today && widget.input == null,
            onChanged: typedAnother,
            onSubmitted: save,
          ),
          SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              dayChip(key: const ValueKey("slate-date")),
              // A clean slate without a balance starts with its day.
              if (!withoutBalance) timeChip(key: const ValueKey("slate-time")),
              if (offersCashcaval)
                ExternalSheetChip(
                  key: const ValueKey("slate-as-in-cashcaval"),
                  icon: asInCashcaval
                      ? externalIcon(Icons.check_outlined, Icons.check_rounded)
                      : externalIcon(Icons.account_balance_wallet_outlined, Icons.account_balance_wallet_rounded),
                  label: "slate-as-in-cashcaval".tr(),
                  selected: asInCashcaval,
                  onTap: () => asInCashcaval ? leaveEmpty(SlateBalance.typed) : takeCashcaval(),
                ),
              if (offersNoBalance)
                ExternalSheetChip(
                  key: const ValueKey("slate-no-balance"),
                  icon: withoutBalance
                      ? externalIcon(Icons.check_outlined, Icons.check_rounded)
                      : externalIcon(Icons.block_outlined, Icons.block_rounded),
                  label: "slate-no-balance".tr(),
                  selected: withoutBalance,
                  onTap: () => leaveEmpty(withoutBalance ? SlateBalance.typed : SlateBalance.none),
                ),
              if (!withoutBalance)
                offsetChip(key: const ValueKey("slate-shown-as"), onSwitch: switchShown),
            ],
          ),
          if (row != null) ...[
            SizedBox(height: 10),
            FutureBuilder<TransactionWallet?>(
              future: wallet,
              initialData: Provider.of<AllWallets>(context, listen: false).indexedByPk[account.walletFk],
              builder: (context, wallet) => SlateEffects(
                data: data,
                slate: row,
                editing: widget.editing?.key,
                wallet: wallet.data,
                stored: stored,
                off: off,
                conversion: _conversion(context),
                // With another day or amount in the form, the box tells of a correction that isn't there yet.
                onTap: widget.correction == null || !stored
                    ? null
                    : () => popRoute(context, CleanSlateSheet.goToCorrection),
              ),
            ),
            if (off != null) ...[
              SizedBox(height: 8),
              Button(
                key: const ValueKey("slate-correct"),
                label: "slate-correct".tr(),
                expandedLayout: true,
                onTap: () => popRoute(context, CleanSlateSheet.correct),
              ),
            ] else if (stored && (data.corrections[widget.editing!.key] ?? 0) != 0) ...[
              SizedBox(height: 8),
              Button(
                key: const ValueKey("slate-remove-correction"),
                label: "slate-remove-correction".tr(),
                expandedLayout: true,
                color: Theme.of(context).colorScheme.secondaryContainer,
                textColor: Theme.of(context).colorScheme.onSecondaryContainer,
                onTap: () => popRoute(context, CleanSlateSheet.takeBack),
              ),
            ],
          ],
          if (editing && !widget.editing!.startOnly) ...[
            SizedBox(height: 6),
            StretchRow(
              account: account,
              slate: widget.editing!,
              ownSheet: true,
              horizontal: 4,
              onTap: () => popRoute(context, CleanSlateSheet.review),
              onShown: fitSheet,
            ),
          ],
          SizedBox(height: 14),
          ExternalButtonRow(
            children: [
              if (editing)
                Button(
                  key: const ValueKey("slate-delete"),
                  // Its balance stays, unless it has none of the bank's.
                  label: (hasBankBalance(widget.editing!) ? "remove" : "delete").tr(),
                  expandedLayout: true,
                  color: hasBankBalance(widget.editing!)
                      ? Theme.of(context).colorScheme.secondaryContainer
                      : Theme.of(context).colorScheme.errorContainer,
                  textColor: hasBankBalance(widget.editing!)
                      ? Theme.of(context).colorScheme.onSecondaryContainer
                      : Theme.of(context).colorScheme.onErrorContainer,
                  onTap: () => popRoute(context, CleanSlateSheet.delete),
                )
              else
                Button(
                  key: const ValueKey("slate-cancel"),
                  label: "cancel".tr(),
                  expandedLayout: true,
                  color: Theme.of(context).colorScheme.secondaryContainer,
                  textColor: Theme.of(context).colorScheme.onSecondaryContainer,
                  onTap: () => popRoute(context),
                ),
              Button(
                key: const ValueKey("slate-save"),
                label: (editing ? "save" : "slate-set").tr(),
                expandedLayout: true,
                disabled: row == null,
                onTap: save,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// What a clean slate does, before it is saved: how its balance comes from the amount, what Cashcaval's account had then,
// the balance correction, what the clean slate leaves alone, and what is checked from it on. Takes no space when none of it
// applies.
class SlateEffects extends StatelessWidget {
  const SlateEffects({
    required this.data,
    required this.slate,
    this.editing,
    required this.wallet,
    this.stored = false,
    this.off,
    this.conversion,
    this.onTap,
    super.key,
  });

  final BalanceCheckData data;
  final BalanceRowInput slate;
  final String? editing;
  // The Cashcaval account.
  final TransactionWallet? wallet;
  // Whether `slate` is the clean slate as it is stored.
  final bool stored;
  // How far the account is from a stored clean slate without a correction. Null while they agree.
  final double? off;
  // How the balance comes from the amount in the form. Null when the amount is the balance.
  final String? conversion;
  // Opens the stored balance correction.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    ExternalAccount account = data.account;
    SlateOutcome outcome =
        stored ? storedSlate(data, slate.key) : previewSlate(data, slate, editing: editing);
    double balance = data.input.shown.balanceOf(slate);
    // What the account had at the time of the clean slate.
    double then = balance - outcome.correction - (off ?? 0);
    bool applies = outcome.slate?.row.key == slate.key;
    int minor(double value) => data.reconciler.minorOf(value);
    String money(double value) => balanceMoney(context, account, value);
    bool sum = outcome.correction != 0 || off != null;
    List<Widget> lines = [
      if (!slate.startOnly) ...[
        if (conversion != null) BalanceValueRow(label: conversion!, value: money(balance)),
        if (sum)
          BalanceValueRow(
            key: const ValueKey("slate-effect-then"),
            label: cashcavalThenText(wallet, slate.time),
            value: money(then),
          ),
        if (outcome.correction != 0) ...[
          BalanceValueRow(
            key: const ValueKey("slate-effect-correction"),
            label: "balance-correction".tr().capitalizeFirstofEach,
            color: getColor(context, "black"),
            value: externalAmountText(context, outcome.correction, account: account, plus: false),
            bold: true,
          ),
          const BalanceSumLine(),
          BalanceValueRow(
            key: const ValueKey("slate-effect-balance"),
            label: accountName(wallet),
            color: getColor(context, "black"),
            value: money(balance),
            bold: true,
          ),
        ] else if (off != null) ...[
          const BalanceSumLine(),
          BalanceValueRow(
            key: const ValueKey("slate-difference"),
            label: "balance-difference".tr(),
            value: balanceDifferenceMoney(context, account, off!),
            color: balanceAmber(context),
            bold: true,
          ),
        ] else
          BalanceAgreesRow(
            key: const ValueKey("slate-effect-none"),
            text: "slate-no-correction".tr(),
            value: money(balance),
          ),
        // With a clean slate of an earlier day, the balance of today is another one than those above.
        if (minor(outcome.accountAfter - outcome.accountBefore) != 0 &&
            minor(outcome.accountAfter - balance) != 0)
          BalanceValueRow(
            key: const ValueKey("slate-effect-account"),
            label: "slate-account-now".tr(args: [accountName(wallet)]),
            valueShare: 0.7,
            value: money(outcome.accountBefore) + " → " + money(outcome.accountAfter),
          ),
      ],
      if (!applies && outcome.slate != null)
        ExternalFact(
          key: const ValueKey("slate-effect-newer"),
          icon: externalIcon(Icons.flag_outlined, Icons.flag_rounded),
          color: externalSecondaryText(context),
          text: "slate-stays-in-use".tr(args: [balanceDayText(outcome.slate!.time)]),
        )
      else ...[
        if (!outcome.leftAlone.isEmpty)
          _workFact(context, "slate-effect-left", "slate-left-alone", outcome.leftAlone),
        if (!outcome.back.isEmpty)
          _workFact(context, "slate-effect-back", "slate-comes-back", outcome.back),
      ],
      if (applies && (outcome.checkedRows > 0 || outcome.checkedBalances > 0))
        ExternalFact(
          key: const ValueKey("slate-effect-checked"),
          icon: externalIcon(Icons.fact_check_outlined, Icons.fact_check_rounded),
          color: outcome.checkedDiffering > 0
              ? getColor(context, "warningOrange")
              : slateBlue(context),
          text: [
            "slate-checked".tr(),
            if (outcome.checkedBalances > 0)
              externalCount("slate-balances", outcome.checkedBalances),
            if (outcome.checkedRows > 0)
              externalCount("balance-line-transactions", outcome.checkedRows),
            if (outcome.checkedDiffering > 0)
              externalCount("balance-lines-off", outcome.checkedDiffering),
          ].join(" • "),
        ),
    ];
    if (lines.isEmpty) return const SizedBox.shrink();
    return BalancePreviewBox(
      key: const ValueKey("slate-effects"),
      onTap: onTap,
      children: lines,
    );
  }
}

// What a change of the clean slates leaves alone or brings back: "Left alone • 2 to review • 1 balance
// doesn't match".
Widget _workFact(BuildContext context, String key, String label, SlateWork work) => ExternalFact(
      key: ValueKey(key),
      icon: externalIcon(Icons.inventory_2_outlined, Icons.inventory_2_rounded),
      color: externalSecondaryText(context),
      text: [
        label.tr(),
        if (work.toReview > 0) externalCount("review-count", work.toReview),
        if (work.differing > 0) externalCount("balance-lines-off", work.differing),
      ].join(" • "),
    );

// "● Card 930.00 → 950.00", for an `AccountText`: how the Cashcaval account changes with a clean slate.
String slateAccountText(BuildContext context, ExternalAccount account, SlateOutcome outcome) => [
      accountName(Provider.of<AllWallets>(context, listen: false).indexedByPk[account.walletFk]),
      balanceMoney(context, account, outcome.accountBefore),
      "→",
      balanceMoney(context, account, outcome.accountAfter),
    ].join(" ");

// Asks before a clean slate is deleted or removed (EA-54): what happens to the account, which clean slate applies then,
// and what comes back to the review.
class DeleteCleanSlateSheet extends StatelessWidget {
  const DeleteCleanSlateSheet({
    required this.data,
    required this.slate,
    this.keepBalance = false,
    super.key,
  });

  final BalanceCheckData data;
  final BalanceRowInput slate;
  // Whether its balance stays, so only the clean slate goes.
  final bool keepBalance;

  @override
  Widget build(BuildContext context) {
    ExternalAccount account = data.account;
    SlateOutcome outcome =
        keepBalance ? previewSlateRemoval(data, slate.key) : previewSlateDelete(data, slate.key);
    bool applied = data.reconciler.lines.slate?.row.key == slate.key;
    Color grey = externalSecondaryText(context);
    String money(double value) => balanceMoney(context, account, value);
    return PopupFramework(
      title: (keepBalance ? "slate-remove-title" : "slate-delete-title").tr(),
      subtitle: [
        slateWhenText(slate),
        if (!slate.startOnly) money(data.reconciler.balanceOf(slate)),
      ].join(" · "),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (outcome.correction != 0)
            ExternalFact(
              key: const ValueKey("slate-delete-correction"),
              icon: externalIcon(Icons.balance_outlined, Icons.balance_rounded),
              color: grey,
              text: "slate-correction-goes".tr(args: [
                externalAmountText(context, outcome.correction, account: account),
              ]),
            ),
          if (outcome.changesAccount(data))
            ExternalFact(
              key: const ValueKey("slate-delete-account"),
              icon: externalIcon(
                  Icons.account_balance_wallet_outlined, Icons.account_balance_wallet_rounded),
              color: grey,
              text: slateAccountText(context, account, outcome),
            ),
          if (keepBalance)
            ExternalFact(
              key: const ValueKey("slate-delete-kept"),
              icon: externalIcon(Icons.account_balance_outlined, Icons.account_balance_rounded),
              color: grey,
              text: "slate-balance-kept".tr(),
            ),
          if (applied)
            ExternalFact(
              key: const ValueKey("slate-delete-next"),
              icon: externalIcon(Icons.flag_outlined, Icons.flag_rounded),
              color: outcome.slate == null ? grey : slateBlue(context),
              text: outcome.slate == null
                  ? "slate-none-left".tr()
                  : "slate-applies-again".tr(args: [balanceDayText(outcome.slate!.time)]),
            ),
          if (!outcome.back.isEmpty)
            _workFact(context, "slate-delete-back", "slate-comes-back", outcome.back),
          SizedBox(height: 14),
          ExternalButtonRow(
            children: [
              Button(
                key: const ValueKey("slate-delete-cancel"),
                label: "cancel".tr(),
                expandedLayout: true,
                color: Theme.of(context).colorScheme.secondaryContainer,
                textColor: Theme.of(context).colorScheme.onSecondaryContainer,
                onTap: () => popRoute(context),
              ),
              Button(
                key: const ValueKey("slate-delete-confirm"),
                label: (keepBalance ? "remove" : "delete").tr(),
                expandedLayout: true,
                color: keepBalance ? null : Theme.of(context).colorScheme.errorContainer,
                textColor: keepBalance ? null : Theme.of(context).colorScheme.onErrorContainer,
                onTap: () => popRoute(context, true),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
