import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/cleanSlateSheet.dart';
import 'package:budget/pages/external/externalAccountCards.dart';
import 'package:budget/pages/external/externalTransactionsPage.dart' show externalTransactionName;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/recordBalanceSheet.dart';
import 'package:budget/pages/external/reviewActions.dart';
import 'package:budget/struct/databaseGlobal.dart';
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

// Inserting an external transaction by hand (EA-52), for a payment that no source reported, and changing
// it from the detail (EA-23).

// Opens what "+" adds to an account's list of external transactions.
Future<void> openExternalAddMenu(BuildContext context, ExternalAccount account) async {
  dynamic picked = await openBottomSheet(
    context,
    PopupFramework(
      title: "add".tr(),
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

// Changes a row that the user inserted.
Future<void> openEditTypedTransaction(
  BuildContext context,
  ExternalAccount account,
  ExternalSourceRow row,
) async {
  TypedTransaction? typed = await _askTransaction(
    context,
    account,
    initial: TypedTransaction.of(row),
    editing: row.externalTransactionFk,
  );
  if (typed == null) return;
  await runReviewAction(
    () => updateTypedTransaction(database, account, row.externalSourceRowPk, typed),
  );
}

Future<TypedTransaction?> _askTransaction(
  BuildContext context,
  ExternalAccount account, {
  TypedTransaction? initial,
  String? editing,
}) async {
  List<ExternalTransaction> listed =
      await database.externalAccountsDao.watchTransactions(account.externalAccountPk).first;
  int decimals =
      (await database.getWalletInstanceOrNull(account.walletFk))?.decimals ?? 2;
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
      editing: editing,
    ),
  );
  return typed is TypedTransaction ? typed : null;
}

// The form of a typed transaction. Pops a TypedTransaction. It names the transactions of the same amount
// that the list already has within a day, because inserting adds another one.
class TypedTransactionSheet extends StatefulWidget {
  const TypedTransactionSheet({
    required this.account,
    required this.listed,
    this.decimals = 2,
    this.initial,
    this.editing,
    super.key,
  });

  final ExternalAccount account;
  final List<ExternalTransaction> listed;
  final int decimals;
  final TypedTransaction? initial;
  // The external transaction whose row changes. Null for a new one.
  final String? editing;

  @override
  State<TypedTransactionSheet> createState() => _TypedTransactionSheetState();
}

class _TypedTransactionSheetState extends State<TypedTransactionSheet> {
  // How many transactions of the same amount the form names.
  static const int named = 2;

  late final TextEditingController amount = TextEditingController(
    text: (widget.initial?.amount ?? 0) == 0
        ? ""
        : widget.initial!.amount.abs().toStringAsFixed(widget.decimals),
  );
  late final TextEditingController name = TextEditingController(text: widget.initial?.name);
  late final TextEditingController note = TextEditingController(text: widget.initial?.note);
  late bool income = (widget.initial?.amount ?? 0) > 0;
  late DateTime date = widget.initial?.date ?? _thisMinute();
  late bool timeKnown = widget.initial?.timeKnown ?? true;

  static DateTime _thisMinute() {
    DateTime now = DateTime.now();
    return DateTime(now.year, now.month, now.day, now.hour, now.minute);
  }

  @override
  void dispose() {
    amount.dispose();
    name.dispose();
    note.dispose();
    super.dispose();
  }

  // What the form holds, or null without an amount.
  TypedTransaction? get typed {
    double? value = parseTypedAmount(amount.text)?.abs();
    if (value == null || value.toStringAsFixed(widget.decimals) == 0.0.toStringAsFixed(widget.decimals)) {
      return null;
    }
    return TypedTransaction(
      amount: income ? value : -value,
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
    DateTime? picked = await showCustomDatePicker(context, date);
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
    setDate(
      DateTime(date.year, date.month, date.day, picked.hour, picked.minute),
      time: true,
    );
  }

  void save() {
    TypedTransaction? value = typed;
    if (value != null) popRoute(context, value);
  }

  // How many of the list's transactions the form names.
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
    List<ExternalTransaction> same = value == null
        ? const []
        : alreadyListed(
            widget.listed,
            value,
            unit: 0.5 / _power(widget.decimals),
            except: widget.editing,
          ).take(named).toList();
    growWith(same.length);
    return PopupFramework(
      title: (widget.editing == null ? "external-insert-title" : "external-insert-edit").tr(),
      subtitle: widget.account.name,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          IncomeExpenseTabSelector(
            initialTabIsIncome: income,
            onTabChanged: (value) => setState(() => income = value),
          ),
          SizedBox(height: 10),
          TextInput(
            key: const ValueKey("external-insert-amount"),
            labelText: "external-insert-amount".tr(args: [widget.account.currency.toUpperCase()]),
            controller: amount,
            autoFocus: widget.initial == null,
            padding: EdgeInsetsDirectional.zero,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            textInputAction: TextInputAction.next,
            onChanged: (_) => setState(() {}),
          ),
          SizedBox(height: 8),
          TextInput(
            key: const ValueKey("external-insert-name"),
            labelText: "name-placeholder".tr(),
            controller: name,
            padding: EdgeInsetsDirectional.zero,
            textCapitalization: TextCapitalization.sentences,
            maxLength: NAME_LIMIT,
            onSubmitted: (_) => save(),
          ),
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
          SizedBox(height: 10),
          TextInput(
            key: const ValueKey("external-insert-note"),
            labelText: "notes-placeholder".tr(),
            controller: note,
            padding: EdgeInsetsDirectional.zero,
            textCapitalization: TextCapitalization.sentences,
            maxLines: 3,
            maxLength: NOTE_LIMIT,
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
