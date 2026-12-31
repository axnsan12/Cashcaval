import 'package:budget/widgets/amountUnlock.dart';
import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/balanceForm.dart';
import 'package:budget/pages/external/cleanSlateSheet.dart';
import 'package:budget/pages/external/externalAccountCards.dart';
import 'package:budget/pages/external/externalTransactionsPage.dart' show externalTransactionName;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/recordBalanceSheet.dart';
import 'package:budget/pages/external/reviewActions.dart';
import 'package:budget/pages/renameRules/renameRuleLabels.dart' show RenameTextLink;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/editExternal.dart';
import 'package:budget/struct/external/editedValues.dart';
import 'package:budget/struct/external/linkState.dart' show typedOnly;
import 'package:budget/struct/external/typedRows.dart';
import 'package:budget/widgets/balanceCheckCard.dart' show balanceDayText;
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/incomeExpenseTabSelector.dart';
import 'package:budget/widgets/navigationFramework.dart' show navigatorKey;
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/showDatePicker.dart';
import 'package:budget/widgets/util/showTimePicker.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Inserting an external transaction by hand (EA-52), for a payment that no source reported, and editing one, whether
// the user inserted it or a source reported it (EA-72).

// Opens what "+" adds to an account's list of external transactions.
Future<void> openExternalAddMenu(BuildContext context, ExternalAccount account) async {
  dynamic picked = await openBottomSheet(
    context,
    PopupFramework(
      title: "add".tr(),
      hasPadding: false,
      child: Builder(
        builder: (context) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SettingsContainer(
              key: const ValueKey("external-add-transaction"),
              title: "external-insert-title".tr(),
              icon: externalIcon(Icons.playlist_add_outlined, Icons.playlist_add_rounded),
              onTap: () => popRoute(context, "transaction"),
            ),
            SettingsContainer(
              key: const ValueKey("external-add-balance"),
              title: "balance-record".tr(),
              icon: externalIcon(Icons.balance_outlined, Icons.balance_rounded),
              onTap: () => popRoute(context, "balance"),
            ),
            SettingsContainer(
              key: const ValueKey("external-add-slate"),
              title: "clean-slate".tr(),
              icon: externalIcon(Icons.flag_outlined, Icons.flag_rounded),
              onTap: () => popRoute(context, "slate"),
            ),
          ],
        ),
      ),
    ),
  );
  if (!context.mounted) return;
  if (picked == "transaction") await openInsertTransaction(context, account);
  if (picked == "balance") await openRecordBalanceSheet(context, account);
  if (picked == "slate") await openCleanSlateSheet(context, account);
}

// Asks for a transaction and inserts it. `initial` fills the form in. The snackbar offers to add the
// transaction to Cashcaval when nothing there belongs to it.
Future<void> openInsertTransaction(
  BuildContext context,
  ExternalAccount account, {
  TypedTransaction? initial,
}) async {
  TypedTransaction? typed = await _askTransaction(context, account, initial: initial);
  if (typed == null) return;
  await runReviewAction(() async {
    String pk = await insertTypedTransaction(database, account, typed);
    ExternalTransaction? x = await database.externalAccountsDao.getTransaction(pk);
    if (x == null || !context.mounted) return;
    bool offerAdd = await nothingMatches(database, pk);
    if (!context.mounted) return;
    openSnackbar(SnackbarMessage(
      title: "external-inserted".tr(),
      description: [
        reviewRowTitle(context, x, account),
        if (offerAdd) "external-insert-tap-to-add".tr(),
      ].join(" · "),
      icon: externalIcon(Icons.playlist_add_check_outlined, Icons.playlist_add_check_rounded),
      timeout: Duration(milliseconds: offerAdd ? 6000 : 3500),
      onTap: offerAdd
          ? () => runReviewAction(() async {
                BuildContext? target = context.mounted ? context : navigatorKey.currentContext;
                if (target != null) await reviewAdd(target, x, account);
              })
          : null,
    ));
  });
}

// Asks for the values of an external transaction and saves them. Returns the key of the one that has its rows
// afterwards, because with its new values it can be a payment that the list already had, or null when nothing was
// saved. One that only the user reported has no source to go back to, so its row itself changes.
Future<String?> openEditExternal(BuildContext context, ExternalAccount account, ExternalTransaction x) async {
  String pk = x.externalTransactionPk;
  EditableExternal? editable = await editableExternal(database, account, pk);
  List<ExternalSourceRow> rows = await database.externalAccountsDao.watchRowsOf(pk).first;
  if (editable == null || rows.isEmpty || !context.mounted) return null;
  bool ownRow = typedOnly(x) && rows.length == 1 && editable.edits.isEmpty;
  TypedTransaction? typed = await _askTransaction(
    context,
    account,
    initial: ownRow ? TypedTransaction.of(rows.single) : editable.shown,
    source: ownRow ? null : editable.source,
    editing: pk,
  );
  if (typed == null) return null;
  String? now;
  await runReviewAction(() async {
    if (!ownRow) {
      now = await editExternal(database, account, pk, typed);
      return;
    }
    await updateTypedTransaction(database, account, rows.single.externalSourceRowPk, typed);
    now = await externalOfRow(database, rows.single.externalSourceRowPk);
  });
  return now;
}

// Shows what the sources of an external transaction say in place of what the user edited.
Future<void> useSourceValues(ExternalAccount account, String externalTransactionPk) async {
  EditableExternal? editable = await editableExternal(database, account, externalTransactionPk);
  if (editable == null) return;
  String? now = await storeEdits(database, account, externalTransactionPk, EditedValues.none);
  if (now == null) return;
  reviewSnackbar(
    "external-edits-removed".tr(),
    icon: externalIcon(Icons.undo_outlined, Icons.undo_rounded),
    undo: () => runReviewAction(() => storeEdits(database, account, now, editable.edits)),
  );
}

Future<TypedTransaction?> _askTransaction(
  BuildContext context,
  ExternalAccount account, {
  TypedTransaction? initial,
  TypedTransaction? source,
  String? editing,
}) async {
  List<ExternalTransaction> listed =
      await database.externalAccountsDao.watchTransactions(account.externalAccountPk).first;
  int decimals =
      (await database.getWalletInstanceOrNull(account.walletFk))?.decimals ?? 2;
  if (!context.mounted) return null;
  // A payment in another currency can have its original amount alone.
  double? shown = initial?.amount ?? initial?.originalAmount;
  String? currency = initial?.amount != null ? account.currency : initial?.originalCurrency;
  if (shown != null && !await unlockAmount(context, shown, currency: currency)) return null;
  if (!context.mounted) return null;
  dynamic typed = await openBottomSheet(
    context,
    fullSnap: true,
    popupWithKeyboard: true,
    TypedTransactionSheet(
      account: account,
      listed: listed,
      decimals: decimals,
      initial: initial,
      source: source,
      editing: editing,
    ),
  );
  return typed is TypedTransaction ? typed : null;
}

// The form of a transaction that the user inserts or edits. Pops a TypedTransaction. It names the transactions of the
// same amount that the list already has within a day, because the payment may be one of them. For one that a source
// reported, it shows what the source says under each value that differs.
class TypedTransactionSheet extends StatefulWidget {
  const TypedTransactionSheet({
    required this.account,
    required this.listed,
    this.decimals = 2,
    this.initial,
    this.source,
    this.editing,
    super.key,
  });

  final ExternalAccount account;
  final List<ExternalTransaction> listed;
  final int decimals;
  final TypedTransaction? initial;
  // What the sources say about the transaction. Null for one that only the user reported.
  final TypedTransaction? source;
  // The external transaction that changes. Null for a new one.
  final String? editing;

  @override
  State<TypedTransactionSheet> createState() => _TypedTransactionSheetState();
}

class _TypedTransactionSheetState extends State<TypedTransactionSheet> {
  // How many transactions of the same amount the form names.
  static const int named = 2;

  late final TextEditingController amount =
      TextEditingController(text: _amountText(widget.initial?.amount, widget.decimals));
  // In the currency that the source names, when it names one.
  late final TextEditingController original =
      TextEditingController(text: _amountText(widget.initial?.originalAmount, 2));
  late final TextEditingController name = TextEditingController(text: widget.initial?.name);
  late final TextEditingController note = TextEditingController(text: widget.initial?.note);
  late bool income = (widget.initial?.amount ?? widget.initial?.originalAmount ?? 0) > 0;
  late DateTime date = widget.initial?.date ?? _thisMinute();
  late bool timeKnown = widget.initial?.timeKnown ?? true;

  String? get originalCurrency =>
      widget.initial?.originalAmount == null ? null : widget.initial?.originalCurrency;

  static String _amountText(double? amount, int decimals) =>
      (amount ?? 0) == 0 ? "" : amount!.abs().toStringAsFixed(decimals);

  static DateTime _thisMinute() {
    DateTime now = DateTime.now();
    return DateTime(now.year, now.month, now.day, now.hour, now.minute);
  }

  @override
  void dispose() {
    amount.dispose();
    original.dispose();
    name.dispose();
    note.dispose();
    super.dispose();
  }

  // The amount in a field, with the sign of the form. Null when the field holds none.
  double? _signed(TextEditingController field, int decimals) {
    double? value = parseTypedAmount(field.text)?.abs();
    if (value == null || value.toStringAsFixed(decimals) == 0.0.toStringAsFixed(decimals)) return null;
    return income ? value : -value;
  }

  // What the form holds, or null when an amount is missing. A payment that the source states in another currency
  // alone can stay without an amount in the account's.
  TypedTransaction? get typed {
    double? value = _signed(amount, widget.decimals);
    double? foreign = originalCurrency == null ? null : _signed(original, 2);
    if (originalCurrency != null && foreign == null) return null;
    if (value == null && (foreign == null || widget.source?.amount != null || amount.text.trim().isNotEmpty)) {
      return null;
    }
    return TypedTransaction(
      amount: value,
      originalAmount: foreign,
      originalCurrency: originalCurrency,
      date: date,
      timeKnown: timeKnown,
      name: name.text,
      note: note.text,
    );
  }

  // Sets the date, no later than now.
  void setDate(DateTime picked, {required bool time}) {
    DateTime now = _thisMinute();
    setState(() {
      date = picked.isAfter(now) ? now : picked;
      timeKnown = time;
    });
  }

  // Another day has no time until the user picks one.
  Future<void> pickDate() async {
    DateTime? picked = await showCustomDatePicker(context, date, lastDate: DateTime.now());
    if (picked == null || !mounted || picked.justDay() == date.justDay()) return;
    setDate(picked.justDay(), time: false);
  }

  Future<void> pickTime() async {
    TimeOfDay? picked = await showCustomTimePicker(
      context,
      timeKnown ? TimeOfDay.fromDateTime(date) : const TimeOfDay(hour: 12, minute: 0),
      skipLabel: "external-insert-no-time".tr(),
      onSkip: () => setDate(date.justDay(), time: false),
    );
    if (picked == null || !mounted) return;
    DateTime chosen = DateTime(date.year, date.month, date.day, picked.hour, picked.minute);
    if (!saysFuture(chosen)) setDate(chosen, time: true);
  }

  // Fills the form with what the sources say.
  void useSource() {
    TypedTransaction source = widget.source!;
    setState(() {
      amount.text = _amountText(source.amount, widget.decimals);
      original.text = _amountText(source.originalAmount, 2);
      name.text = source.name;
      note.text = source.note;
      income = (source.amount ?? source.originalAmount ?? 0) > 0;
      date = source.date;
      timeKnown = source.timeKnown;
    });
  }

  // What the source says about the value of one field, for under the field, when `said` has it.
  List<Widget> _sourceSays(Map<String, String> said, String field) => [
        if (said[field] case String text)
          Padding(
            key: ValueKey("external-edit-source-" + field),
            padding: const EdgeInsetsDirectional.only(top: 4, start: 4, end: 4),
            child: TextFont(
              text: "external-edit-source".tr(args: [text]),
              fontSize: 13,
              maxLines: 2,
              textColor: externalSecondaryText(context),
            ),
          ),
      ];

  void save() {
    TypedTransaction? value = typed;
    if (value != null) popRoute(context, value);
  }

  // How many of the list's transactions and of the source's values the form names.
  int shown = 0;

  // Grows the sheet with the form, so that the buttons stay in view when the form starts to name something.
  void growWith(int rows) {
    if (rows > shown) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) bottomSheetControllerGlobal.snapToExtent(0);
      });
    }
    shown = rows;
  }

  @override
  Widget build(BuildContext context) {
    TypedTransaction? value = typed;
    TypedTransaction? source = widget.source;
    // The values that Save would keep in place of the source's.
    EditedValues edits =
        source == null || value == null ? EditedValues.none : editsBetween(source, value, decimals: widget.decimals);
    List<ExternalTransaction> same = value == null
        ? const []
        : alreadyListed(
            widget.listed,
            value,
            unit: 0.5 / _power(widget.decimals),
            except: widget.editing,
          ).take(named).toList();
    // The source's values, each with a line of its own under its field, and the link that brings them back.
    Map<String, String> said = {
      if (edits.amount != null && source!.amount != null)
        "amount": externalAmountText(context, source.amount!, account: widget.account),
      if (edits.originalAmount != null)
        "original": externalOriginalAmountText(context, source!.originalAmount!, originalCurrency!),
      if (edits.name != null && source!.name.trim().isNotEmpty) "name": source.name.trim(),
      if (edits.date != null)
        "date": [
          balanceDayText(source!.date),
          if (source.timeKnown) getWordedTime(null, source.date),
        ].join(", "),
      if (edits.note != null && source!.note.trim().isNotEmpty) "note": source.note.trim(),
    };
    growWith(same.length + said.length + (edits.isEmpty ? 0 : 1));
    return PopupFramework(
      title: (widget.editing == null ? "external-insert-title" : "external-insert-edit").tr(),
      customSubtitleWidget: BalanceFormAccount(account: widget.account),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          IncomeExpenseTabSelector(
            initialTabIsIncome: income,
            syncWithInitial: true,
            onTabChanged: (value) => setState(() => income = value),
          ),
          SizedBox(height: 10),
          TextInput(
            key: const ValueKey("external-insert-amount"),
            labelText: "external-insert-amount".tr(args: [widget.account.currency.toUpperCase()]),
            suffix: " " + widget.account.currency.toUpperCase(),
            controller: amount,
            autoFocus: widget.initial == null,
            padding: EdgeInsetsDirectional.zero,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            textInputAction: TextInputAction.next,
            onChanged: (_) => setState(() {}),
          ),
          ..._sourceSays(said, "amount"),
          if (originalCurrency != null) ...[
            SizedBox(height: 8),
            TextInput(
              key: const ValueKey("external-edit-original"),
              labelText: "external-insert-amount".tr(args: [originalCurrency!.toUpperCase()]),
              suffix: " " + originalCurrency!.toUpperCase(),
              controller: original,
              padding: EdgeInsetsDirectional.zero,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              textInputAction: TextInputAction.next,
              onChanged: (_) => setState(() {}),
            ),
            ..._sourceSays(said, "original"),
          ],
          SizedBox(height: 8),
          TextInput(
            key: const ValueKey("external-insert-name"),
            labelText: "name-placeholder".tr(),
            controller: name,
            padding: EdgeInsetsDirectional.zero,
            textCapitalization: TextCapitalization.sentences,
            maxLength: NAME_LIMIT,
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => save(),
          ),
          ..._sourceSays(said, "name"),
          SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ExternalSheetChip(
                key: const ValueKey("external-insert-date"),
                icon: externalIcon(Icons.calendar_today_outlined, Icons.calendar_today_rounded),
                label: balanceDayText(date),
                onTap: pickDate,
              ),
              ExternalSheetChip(
                key: const ValueKey("external-insert-time"),
                icon: externalIcon(Icons.schedule_outlined, Icons.schedule_rounded),
                label: timeKnown ? getWordedTime(null, date) : "external-insert-no-time".tr(),
                onTap: pickTime,
              ),
            ],
          ),
          ..._sourceSays(said, "date"),
          SizedBox(height: 10),
          TextInput(
            key: const ValueKey("external-insert-note"),
            labelText: "notes-placeholder".tr(),
            controller: note,
            padding: EdgeInsetsDirectional.zero,
            textCapitalization: TextCapitalization.sentences,
            maxLines: 3,
            maxLength: NOTE_LIMIT,
            onChanged: (_) => setState(() {}),
          ),
          ..._sourceSays(said, "note"),
          if (!edits.isEmpty)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: Padding(
                padding: const EdgeInsetsDirectional.only(top: 8, start: 2),
                child: RenameTextLink(
                  key: const ValueKey("external-edit-use-source"),
                  label: "external-edit-use-source".tr(),
                  onTap: useSource,
                ),
              ),
            ),
          if (same.isNotEmpty) ...[
            SizedBox(height: 12),
            _AlreadyListed(rows: same, account: widget.account),
          ],
          SizedBox(height: 14),
          ExternalButtonRow(
            children: [
              Button(
                key: const ValueKey("external-insert-cancel"),
                label: "cancel".tr(),
                expandedLayout: true,
                color: Theme.of(context).colorScheme.secondaryContainer,
                textColor: Theme.of(context).colorScheme.onSecondaryContainer,
                onTap: () => popRoute(context),
              ),
              Button(
                key: const ValueKey("external-insert-save"),
                label: (widget.editing == null ? "external-insert-save" : "save").tr(),
                expandedLayout: true,
                disabled: value == null,
                onTap: save,
              ),
            ],
          ),
        ],
      ),
    );
  }

  static double _power(int decimals) => double.parse("1e$decimals");
}

// The transactions of the same amount that the list already has: "Phone top-up • −25.00 • Dec 11 • Bank".
class _AlreadyListed extends StatelessWidget {
  const _AlreadyListed({required this.rows, required this.account});

  final List<ExternalTransaction> rows;
  final ExternalAccount account;

  @override
  Widget build(BuildContext context) {
    Color warning = getColor(context, "warningOrange");
    return Container(
      key: const ValueKey("external-insert-listed"),
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 13, vertical: 10),
      decoration: BoxDecoration(
        color: warning.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            externalIcon(Icons.warning_amber_outlined, Icons.warning_amber_rounded),
            size: MediaQuery.textScalerOf(context).scale(20),
            color: warning,
          ),
          SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextFont(
                  text: "external-insert-listed".tr(),
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                  maxLines: 2,
                ),
                for (ExternalTransaction x in rows)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(top: 2),
                    child: TextFont(
                      text: [
                        externalTransactionName(x),
                        externalAmountText(context, x.amount!, account: account),
                        balanceDayText(x.eventDate),
                        ...externalSourceKindsOf(x.sourceKinds).map(externalSourceBadgeLabel),
                      ].join(" • "),
                      fontSize: 13,
                      maxLines: 3,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
