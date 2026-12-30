import 'package:budget/widgets/amountUnlock.dart';
import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/balanceLineRow.dart'
    show ExternalCardFill, balanceLineTimeText, slateBlue;
import 'package:budget/pages/external/externalAccountCards.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/goToTransaction.dart' show goToTransactions;
import 'package:budget/pages/external/recordBalanceSheet.dart';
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
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/showDatePicker.dart';
import 'package:budget/widgets/util/showTimePicker.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// Clean slates (docs/features/external-accounts.md §5.11): the sheet that sets one or changes it (EA-51,
// EA-57 and EA-61), and the sheet that asks before one is deleted (EA-54).

// Opens the clean slate sheet of an account: for a new clean slate, for `editing` to change or delete it, or
// for the balance of a line (`from`). With `startOf`, it offers to start at that day without a balance. With
// `fromCorrection`, the user comes from its balance correction, so the sheet doesn't lead there.
// Returns whether something was saved or deleted.
Future<bool> openCleanSlateSheet(
  BuildContext context,
  ExternalAccount account, {
  String? editing,
  BalanceRowInput? from,
  DateTime? startOf,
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
  if (slate != null && !await unlockAmount(context, slate.amount, currency: current.currency)) return false;
  if (!context.mounted) return false;
  dynamic result = await openBottomSheet(
    context,
    fullSnap: true,
    popupWithKeyboard: true,
    CleanSlateSheet(data: data, editing: slate, from: from, startOf: startOf, correction: correction),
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
  await runReviewAction(() => setSlate(database, data, result, editing: slate?.key));
  return true;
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

// The name of the Cashcaval account that an external account mirrors.
Future<String> _walletName(ExternalAccount account) async =>
    (await database.getWalletInstanceOrNull(account.walletFk))?.name ?? "";

// Where the balance of a clean slate comes from. `corrected` is one of Cashcaval's own that the user corrected since.
enum SlateBalance { typed, cashcaval, corrected, line, none }

// The clean slate sheet. For now it asks for the value that the bank's app shows. For an earlier day it
// offers what Cashcaval held then, or another amount. It says what follows before it saves: the balance
// correction, and what is left alone. Pops the clean slate to save, `delete`, `review` for the review of what lies
// before it, or `goToCorrection`.
class CleanSlateSheet extends StatefulWidget {
  const CleanSlateSheet({required this.data, this.editing, this.from, this.startOf, this.correction, super.key});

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
  // The stored balance correction of `editing`, which the sheet leads to. Null when there is none.
  final Transaction? correction;

  @override
  State<CleanSlateSheet> createState() => _CleanSlateSheetState();
}

class _CleanSlateSheetState extends State<CleanSlateSheet> {
  late DateTime time;
  late SlateBalance balance;
  // Whether a typed value is what the app shows, for an account whose app adds an amount to the balance.
  late bool asShown;
  // Whether the user changed the form since it showed the stored clean slate.
  bool edited = false;
  late final TextEditingController amount;
  late final Future<String> wallet = _walletName(account);

  BalanceCheckData get data => widget.data;
  ExternalAccount get account => data.account;
  ShownBalance get shown => data.input.shown;
  int get decimals => data.input.decimals;

  bool get converts =>
      shown.mode != ExternalShownBalanceMode.balance && shown.isShownType(ExternalBalanceType.reading);

  static DateTime _thisMinute() {
    DateTime now = DateTime.now();
    return DateTime(now.year, now.month, now.day, now.hour, now.minute);
  }

  @override
  void initState() {
    super.initState();
    BalanceRowInput? known = widget.editing ?? widget.from;
    asShown = converts && known?.type != ExternalBalanceType.closingBooked;
    time = known?.referenceDate ?? widget.startOf ?? _thisMinute();
    if (widget.from?.wholeDay ?? false) time = slateEndOf(time);
    balance = widget.from != null
        ? SlateBalance.line
        : switch (known?.type) {
            ExternalBalanceType.other => SlateBalance.none,
            ExternalBalanceType.cashcaval =>
              data.corrections.containsKey(known!.key) ? SlateBalance.corrected : SlateBalance.cashcaval,
            ExternalBalanceType.reading || ExternalBalanceType.closingBooked => SlateBalance.typed,
            null => widget.startOf == null ? SlateBalance.typed : SlateBalance.none,
            _ => SlateBalance.line,
          };
    amount = TextEditingController(
      text: balance == SlateBalance.typed && known != null
          ? known.amount.toStringAsFixed(decimals)
          : "",
    );
  }

  @override
  void dispose() {
    amount.dispose();
    super.dispose();
  }

  bool get today => time.justDay() == DateTime.now().justDay();
  // The start of a day without a balance belongs to nothing of that day.
  bool get wholeDay => time == slateEndOf(time) || time == time.justDay();
  // Whether the day offers a choice of balances. For now, only the bank's own value makes sense.
  bool get choosable =>
      balance != SlateBalance.line &&
      (!today || balance != SlateBalance.typed || widget.editing != null);

  // What the Cashcaval account held at the time, without the stored correction of this clean slate.
  double get cashcavalThen {
    CashcavalRowInput? own = widget.editing == null
        ? null
        : data.input.cashcaval.where((k) => k.key == correctionKey(widget.editing!.key)).firstOrNull;
    double account = data.reconciler.cashcavalAt(time);
    return own == null || own.date.isAfter(time) ? account : account - own.amount;
  }

  // Whether the form still shows the stored clean slate.
  bool get untouched => widget.editing != null && !edited;

  // The clean slate that the form describes, or null while its amount is missing.
  BalanceRowInput? get slate {
    if (untouched) return widget.editing;
    BalanceRowInput row(ExternalBalanceType type, double amount, {DateTime? at}) => BalanceRowInput(
          key: widget.editing?.key ?? "new-slate",
          type: type,
          amount: amount,
          referenceDate: at ?? time,
          enteredByUser: true,
          cleanSlate: true,
        );
    switch (balance) {
      case SlateBalance.none:
        return row(ExternalBalanceType.other, 0, at: time.justDay());
      case SlateBalance.cashcaval:
        return row(ExternalBalanceType.cashcaval, cashcavalThen);
      case SlateBalance.corrected:
        return widget.editing;
      case SlateBalance.line:
        BalanceRowInput known = widget.from ?? widget.editing!;
        // The clean slate is a balance of the user's. Where that is the balance itself, the bank's own is converted.
        return row(known.type, shown.isShownType(known.type) ? known.amount : shown.balanceOf(known));
      case SlateBalance.typed:
        double? value = parseTypedAmount(amount.text);
        if (value == null) return null;
        // What the bank gave for the end of a day, such as on a statement, and never what the app shows.
        if (!today && wholeDay && !(converts && asShown)) {
          return row(ExternalBalanceType.closingBooked, value);
        }
        return row(ExternalBalanceType.reading,
            converts && !asShown ? value + shown.offsetAt(time) : value);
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

  // Sets the time, no later than now. For another day than today the balance starts as Cashcaval's own.
  void setTime(DateTime picked) {
    DateTime now = _thisMinute();
    bool sameDay = picked.justDay() == time.justDay();
    setState(() {
      edited = true;
      time = picked.isAfter(now) ? now : picked;
      // Cashcaval's balance is another one then.
      if (balance == SlateBalance.corrected) balance = SlateBalance.cashcaval;
      if (sameDay || balance == SlateBalance.line || amount.text.trim().isNotEmpty) return;
      if (today) {
        balance = SlateBalance.typed;
        asShown = converts;
      } else if (balance == SlateBalance.typed) {
        balance = SlateBalance.cashcaval;
      }
    });
    _grow();
  }

  Future<void> pickDay() async {
    DateTime? picked = await showCustomDatePicker(context, time);
    if (picked == null || !mounted || picked.justDay() == time.justDay()) return;
    setTime(slateTimeOn(picked));
  }

  Future<void> pickTime() async {
    TimeOfDay? picked = await showCustomTimePicker(
      context,
      wholeDay ? const TimeOfDay(hour: 12, minute: 0) : TimeOfDay.fromDateTime(time),
      skipLabel: today ? null : "slate-end-of-day".tr(),
      onSkip: today ? null : () => setTime(slateEndOf(time)),
    );
    if (picked == null || !mounted) return;
    setTime(DateTime(time.year, time.month, time.day, picked.hour, picked.minute));
  }

  void choose(SlateBalance picked) {
    setState(() {
      edited = true;
      balance = picked;
      if (picked != SlateBalance.none && time == time.justDay()) time = slateTimeOn(time);
      // An amount for an earlier day comes from a statement or a message, not from today's app.
      if (picked == SlateBalance.typed && !today) asShown = false;
    });
    _grow();
  }

  // Lets the sheet follow the height of the form.
  void _grow() => WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) bottomSheetControllerGlobal.snapToExtent(0);
      });

  // Without a change there is nothing to save.
  void save() {
    if (slate case BalanceRowInput row) popRoute(context, widget.editing != null && !changed(row) ? null : row);
  }

  @override
  Widget build(BuildContext context) {
    BalanceRowInput? row = slate;
    bool editing = widget.editing != null;
    bool fixed = balance == SlateBalance.line;
    return PopupFramework(
      title: "clean-slate".tr(),
      subtitle: account.name,
      titleAction: PopupTitleButton(
        key: const ValueKey("slate-info"),
        iconData: externalIcon(Icons.info_outlined, Icons.info_outline_rounded),
        tooltip: "slate-info".tr(),
        onPressed: () => openSlateIntro(context, account),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ExternalSheetChip(
                key: const ValueKey("slate-date"),
                icon: externalIcon(Icons.calendar_today_outlined, Icons.calendar_today_rounded),
                label: balanceDayText(time),
                onTap: fixed ? null : pickDay,
              ),
              // A clean slate without a balance starts with its day.
              if (balance != SlateBalance.none)
                ExternalSheetChip(
                  key: const ValueKey("slate-time"),
                  icon: externalIcon(Icons.schedule_outlined, Icons.schedule_rounded),
                  label: wholeDay ? "balance-line-end-of-day".tr() : getWordedTime(null, time),
                  onTap: fixed ? null : pickTime,
                ),
              if (converts && balance == SlateBalance.typed)
                ExternalSheetChip(
                  key: const ValueKey("slate-shown-as"),
                  icon: externalIcon(Icons.swap_horiz_outlined, Icons.swap_horiz_rounded),
                  label: !asShown
                      ? "balance-shown-as-balance".tr()
                      : shown.mode == ExternalShownBalanceMode.availableCredit
                          ? "balance-shown-as-available".tr()
                          : "balance-shown-as-plus".tr(),
                  onTap: () => setState(() {
                    edited = true;
                    asShown = !asShown;
                  }),
                ),
            ],
          ),
          SizedBox(height: 10),
          if (choosable) ...[
            if (widget.editing case BalanceRowInput stored
                when stored.ofCashcaval && data.corrections.containsKey(stored.key))
              SlateChoice(
                key: const ValueKey("slate-corrected"),
                selected: balance == SlateBalance.corrected,
                text: balanceMoney(context, account, stored.amount),
                detail: "slate-corrected".tr(),
                onTap: () => setState(() {
                  // Goes back to the clean slate as it is stored, with its time.
                  edited = false;
                  balance = SlateBalance.corrected;
                  time = stored.referenceDate;
                }),
              ),
            SlateChoice(
              key: const ValueKey("slate-as-in-cashcaval"),
              selected: balance == SlateBalance.cashcaval,
              text: balanceMoney(context, account, cashcavalThen),
              detail: "slate-as-in-cashcaval".tr(),
              onTap: () => choose(SlateBalance.cashcaval),
            ),
            SlateChoice(
              key: const ValueKey("slate-another-amount"),
              selected: balance == SlateBalance.typed,
              text: "slate-another-amount".tr(),
              onTap: () => choose(SlateBalance.typed),
            ),
            if (widget.startOf != null || widget.editing?.startOnly == true)
              SlateChoice(
                key: const ValueKey("slate-no-balance"),
                selected: balance == SlateBalance.none,
                text: "slate-no-balance".tr(),
                onTap: () => choose(SlateBalance.none),
              ),
          ],
          if (balance == SlateBalance.typed) ...[
            SizedBox(height: choosable ? 6 : 0),
            TextInput(
              key: const ValueKey("slate-amount"),
              labelText: !converts || !asShown
                  ? (today ? "balance-field-balance" : "balance-line").tr()
                  : shown.mode == ExternalShownBalanceMode.availableCredit
                      ? "balance-field-available".tr()
                      : "balance-field-plus".tr(),
              controller: amount,
              autoFocus: !editing && !choosable,
              padding: EdgeInsetsDirectional.zero,
              keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
              onChanged: (_) {
                setState(() => edited = true);
                _grow();
              },
              onSubmitted: (_) => save(),
            ),
          ],
          if (row != null) ...[
            SizedBox(height: 12),
            FutureBuilder<String>(
              future: wallet,
              initialData:
                  Provider.of<AllWallets>(context, listen: false).indexedByPk[account.walletFk]?.name,
              builder: (context, name) => SlateEffects(
                data: data,
                slate: row,
                editing: widget.editing?.key,
                wallet: name.data ?? "",
                stored: editing && !changed(row),
                // With another day or amount in the form, the box tells of a correction that isn't there yet.
                onTap: widget.correction == null || changed(row)
                    ? null
                    : () => popRoute(context, CleanSlateSheet.goToCorrection),
              ),
            ),
            if (editing && !changed(row))
              if (data.offFromSlate(widget.editing!.key) case double off) ...[
                SizedBox(height: 6),
                // In line with the text of the box above.
                Padding(
                  padding: const EdgeInsetsDirectional.symmetric(horizontal: 14),
                  child: BalanceValueRow(
                    key: const ValueKey("slate-difference"),
                    label: "balance-difference".tr(),
                    value: balanceDifferenceMoney(context, account, off),
                    color: balanceAmber(context),
                    bold: true,
                  ),
                ),
                SizedBox(height: 4),
                Button(
                  key: const ValueKey("slate-correct"),
                  label: "slate-correct".tr(),
                  expandedLayout: true,
                  onTap: () => popRoute(context, CleanSlateSheet.correct),
                ),
              ] else if ((data.corrections[widget.editing!.key] ?? 0) != 0) ...[
                SizedBox(height: 6),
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
              onShown: _grow,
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

// One way to give a clean slate its balance.
class SlateChoice extends StatelessWidget {
  const SlateChoice({
    required this.selected,
    required this.text,
    this.detail,
    required this.onTap,
    super.key,
  });

  final bool selected;
  final String text;
  final String? detail;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tappable(
      color: Colors.transparent,
      borderRadius: 12,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(horizontal: 4, vertical: 8),
        child: Row(
          children: [
            Icon(
              selected
                  ? externalIcon(Icons.radio_button_checked_outlined, Icons.radio_button_checked_rounded)
                  : externalIcon(
                      Icons.radio_button_unchecked_outlined, Icons.radio_button_unchecked_rounded),
              size: MediaQuery.textScalerOf(context).scale(20),
              color: selected
                  ? Theme.of(context).colorScheme.primary
                  : externalSecondaryText(context),
            ),
            SizedBox(width: 12),
            Expanded(
              child: Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  TextFont(text: text, fontSize: 16, maxLines: 2),
                  if (detail != null)
                    BesideLabel(
                      labelSize: 16,
                      textSize: 13,
                      child: TextFont(
                        text: detail!,
                        fontSize: 13,
                        maxLines: 2,
                        textColor: externalSecondaryText(context),
                      ),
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

// What a clean slate does, before it is saved: its balance when the typed value isn't it, the balance
// correction with the account's balance before and after, what it leaves alone, and what is checked from it on.
class SlateEffects extends StatelessWidget {
  const SlateEffects({
    required this.data,
    required this.slate,
    this.editing,
    required this.wallet,
    this.stored = false,
    this.onTap,
    super.key,
  });

  final BalanceCheckData data;
  final BalanceRowInput slate;
  final String? editing;
  // The name of the Cashcaval account.
  final String wallet;
  // Whether `slate` is the clean slate as it is stored.
  final bool stored;
  // Opens the stored balance correction.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    ExternalAccount account = data.account;
    SlateOutcome outcome =
        stored ? storedSlate(data, slate.key) : previewSlate(data, slate, editing: editing);
    double balance = data.input.shown.balanceOf(slate);
    bool applies = outcome.slate?.row.key == slate.key;
    String money(double value) => balanceMoney(context, account, value);
    Widget effects = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!slate.startOnly) ...[
          if (balance != slate.amount)
            BalanceValueRow(label: "balance-line".tr(), value: money(balance)),
          BalanceValueRow(
            key: const ValueKey("slate-effect-correction"),
            label: "slate-correction-in".tr(args: [wallet]),
            value: outcome.correction == 0
                ? "–"
                : externalAmountText(context, outcome.correction, account: account),
            bold: outcome.correction != 0,
          ),
          if (data.reconciler.minorOf(outcome.accountAfter - outcome.accountBefore) != 0)
            BalanceValueRow(
              key: const ValueKey("slate-effect-account"),
              label: wallet,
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
      ],
    );
    return ExternalCardFill(
      key: const ValueKey("slate-effects"),
      onTap: onTap,
      child: onTap == null
          ? effects
          : Row(
              children: [
                Expanded(child: effects),
                SizedBox(width: 6),
                Icon(
                  externalIcon(Icons.chevron_right_outlined, Icons.chevron_right_rounded),
                  color: Theme.of(context).colorScheme.secondary,
                ),
              ],
            ),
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

// "Card 930.00 → 950.00": how the Cashcaval account changes with a clean slate.
String slateAccountText(BuildContext context, ExternalAccount account, SlateOutcome outcome) => [
      Provider.of<AllWallets>(context, listen: false).indexedByPk[account.walletFk]?.name ?? "",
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
