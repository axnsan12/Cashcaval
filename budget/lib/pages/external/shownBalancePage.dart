import 'package:budget/widgets/amountUnlock.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/balanceForm.dart';
import 'package:budget/pages/external/externalAccountCards.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/recordBalanceSheet.dart' show BalanceComparison;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/widgets/balanceCheckCard.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/showDatePicker.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// What the bank's app shows as the balance (EA-38): the balance itself, the available credit, or the
// balance plus another amount; the history of the limit or amount; which values it applies to; and
// whether the app's value already holds pending payments.

Future<void> openShownBalancePage(BuildContext context, ExternalAccount account) async {
  await pushRoute(context, ShownBalancePage(externalAccountPk: account.externalAccountPk));
}

// The "Use it for" choices: the value types whose values are shown values.
const List<ExternalBalanceType> shownBalanceUseFor = [
  ExternalBalanceType.reading,
  ExternalBalanceType.appScreen,
  ExternalBalanceType.notification,
  ExternalBalanceType.interimAvailable,
  ExternalBalanceType.statementClosing,
];

String _useForLabel(ExternalBalanceType type, {required bool limit}) => switch (type) {
      ExternalBalanceType.reading => "balance-use-readings".tr(),
      ExternalBalanceType.appScreen => "balance-use-scans".tr(),
      ExternalBalanceType.notification => "balance-use-notifications".tr(),
      // A limit applies only to the balances that hold it. The others are what the card owes.
      ExternalBalanceType.interimAvailable => (limit ? "balance-use-bank" : "balance-use-bank-all").tr(),
      _ => "balance-use-statements".tr(),
    };

class ShownBalancePage extends StatefulWidget {
  const ShownBalancePage({required this.externalAccountPk, super.key});

  final String externalAccountPk;

  @override
  State<ShownBalancePage> createState() => _ShownBalancePageState();
}

class _ShownBalancePageState extends State<ShownBalancePage> {
  late final Stream<ExternalAccount?> account =
      database.externalAccountsDao.watchAccount(widget.externalAccountPk);
  late final Stream<List<ExternalBalanceOffset>> offsets =
      database.externalAccountsDao.watchOffsets(widget.externalAccountPk);

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<ExternalAccount?>(
      stream: account,
      builder: (context, accountSnapshot) => StreamBuilder<List<ExternalBalanceOffset>>(
        stream: offsets,
        builder: (context, offsetsSnapshot) {
          ExternalAccount? current = accountSnapshot.data;
          return PageFramework(
            title: "balance-shown-title".tr(),
            dragDownToDismiss: true,
            horizontalPaddingConstrained: true,
            listWidgets: [
              if (current != null)
                _ShownBalanceSettings(
                  account: current,
                  offsets: offsetsSnapshot.data ?? const [],
                ),
            ],
          );
        },
      ),
    );
  }
}

class _ShownBalanceSettings extends StatelessWidget {
  const _ShownBalanceSettings({required this.account, required this.offsets});

  final ExternalAccount account;
  // The newest first.
  final List<ExternalBalanceOffset> offsets;

  ExternalAccountsDao get dao => database.externalAccountsDao;
  bool get card => account.kind == ExternalAccountKind.card;
  bool get limit => account.shownBalanceMode == ExternalShownBalanceMode.availableCredit;

  double? get currentOffset {
    DateTime today = DateTime.now();
    for (ExternalBalanceOffset o in offsets) {
      if (!o.effectiveFrom.isAfter(today)) return o.amount;
    }
    return null;
  }

  Future<void> setMode(ExternalShownBalanceMode mode) async {
    if (mode == account.shownBalanceMode) return;
    int appliesTo = account.offsetAppliesTo;
    if (mode != ExternalShownBalanceMode.balance && appliesTo == 0) {
      appliesTo = defaultOffsetAppliesTo(card: card);
    }
    // With the balance itself, the page has no box for the bank connection. It starts on, because the user reads in the
    // bank's app what the bank reports.
    if (account.shownBalanceMode == ExternalShownBalanceMode.balance) {
      appliesTo |= balanceTypeBit(ExternalBalanceType.interimAvailable);
    }
    await dao.updateAccount(account.copyWith(shownBalanceMode: mode, offsetAppliesTo: appliesTo));
  }

  Future<void> setUseFor(ExternalBalanceType type, bool on) async {
    int bit = balanceTypeBit(type);
    int appliesTo = on ? account.offsetAppliesTo | bit : account.offsetAppliesTo & ~bit;
    await dao.updateAccount(account.copyWith(offsetAppliesTo: appliesTo));
  }

  // The day a new offset starts on: the beginning for the first one, so that every value of the account converts, and
  // today for a change of it.
  DateTime get newOffsetDay => offsets.isEmpty ? offsetBeginning : DateTime.now().justDay();

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
          child: TextFont(
            text: "balance-shown-intro".tr(),
            fontSize: 14,
            maxLines: 8,
            textColor: externalSecondaryText(context),
          ),
        ),
        SizedBox(height: 8),
        _WalletTotal(
          walletPk: account.walletFk,
          builder: (context, total) => _modeOptions(context, total),
        ),
        if (account.shownBalanceMode != ExternalShownBalanceMode.balance) ...[
          ExternalSectionHeader(
            title: limit ? "balance-limit-header".tr() : "balance-amount-header".tr(),
          ),
          if (offsets.isEmpty)
            Padding(
              padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 4),
              child: TextFont(
                text: limit ? "balance-no-limit".tr() : "balance-no-amount".tr(),
                fontSize: 14,
                maxLines: 5,
                textColor: externalSecondaryText(context),
              ),
            ),
          for (ExternalBalanceOffset o in offsets)
            Tappable(
              key: ValueKey("balance-offset-" + o.externalBalanceOffsetPk),
              color: Colors.transparent,
              onTap: () => openOffsetSheet(context, account, limit: limit, offset: o),
              child: Padding(
                padding: const EdgeInsetsDirectional.only(start: 18, end: 6),
                child: Row(
                  children: [
                    Expanded(
                      child: ExternalAmountRow(
                        leading: TextFont(
                          text: offsetFromText(o.effectiveFrom),
                          fontSize: 15,
                          maxLines: 2,
                        ),
                        trailing: TextFont(
                          text: externalAmountText(context, o.amount, account: account, plus: !limit),
                          fontSize: 15,
                          fontWeight: FontWeight.bold,
                          maxLines: 2,
                          textAlign: TextAlign.end,
                        ),
                      ),
                    ),
                    IconButton(
                      key: ValueKey("balance-offset-remove-" + o.externalBalanceOffsetPk),
                      tooltip: "delete".tr(),
                      icon: Icon(externalIcon(Icons.delete_outlined, Icons.delete_rounded), size: 20),
                      color: Theme.of(context).colorScheme.secondary,
                      onPressed: () => deleteOffset(context, o, limit: limit),
                    ),
                  ],
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 6),
            child: Button(
              key: const ValueKey("balance-offset-add"),
              label: offsets.isEmpty
                  ? (limit ? "balance-add-limit".tr() : "balance-add-amount".tr())
                  : (limit ? "balance-limit-changed".tr() : "balance-amount-changed".tr()),
              expandedLayout: true,
              onTap: () => openOffsetSheet(context, account, limit: limit, defaultDay: newOffsetDay),
            ),
          ),
          ExternalSectionHeader(title: "balance-use-for".tr()),
          for (ExternalBalanceType type in shownBalanceUseFor)
            _CheckRow(
              key: ValueKey("balance-use-" + type.name),
              label: _useForLabel(type, limit: limit),
              value: account.offsetAppliesTo & balanceTypeBit(type) != 0,
              onChanged: (on) => setUseFor(type, on),
            ),
        ],
        // The balance mode has no offset, but readings and app scans still follow this switch.
        SettingsContainerSwitch(
          key: const ValueKey("balance-includes-pending"),
          title: "balance-includes-pending".tr(),
          description: "balance-includes-pending-description".tr(),
          initialValue: account.shownIncludesPending,
          onSwitched: (value) => dao.updateAccount(account.copyWith(shownIncludesPending: value)),
        ),
        SizedBox(height: 20),
      ],
    );
  }

  Widget _modeOptions(BuildContext context, double cashcaval) {
    String money(double value) => balanceMoney(context, account, value);
    double? offset = currentOffset;
    // A negative amount is no limit.
    String availableDescription = offset == null || offset < 0
        ? "balance-mode-available-description".tr()
        : "balance-mode-available-formula".tr(args: [
            money(offset),
            cashcaval < 0 ? "−" : "+",
            balanceDifferenceMoney(context, account, cashcaval),
            money(offset + cashcaval),
          ]);
    return ExternalCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _ModeOption(
            mode: ExternalShownBalanceMode.balance,
            title: "balance-mode-balance".tr(),
            description: (card ? "balance-mode-balance-card" : "balance-mode-balance-other")
                .tr(args: [money(cashcaval)]),
            selected: account.shownBalanceMode,
            onSelected: setMode,
          ),
          Divider(height: 8),
          _ModeOption(
            mode: ExternalShownBalanceMode.availableCredit,
            title: "balance-mode-available".tr(),
            description: availableDescription,
            selected: account.shownBalanceMode,
            onSelected: setMode,
          ),
          Divider(height: 8),
          _ModeOption(
            mode: ExternalShownBalanceMode.balancePlusAmount,
            title: "balance-mode-plus".tr(),
            description: offset == null || account.shownBalanceMode != ExternalShownBalanceMode.balancePlusAmount
                ? "balance-mode-plus-description".tr()
                : "balance-mode-plus-formula".tr(args: [
                    money(cashcaval),
                    offset < 0 ? "−" : "+",
                    balanceDifferenceMoney(context, account, offset),
                    money(cashcaval + offset),
                  ]),
            selected: account.shownBalanceMode,
            onSelected: setMode,
          ),
        ],
      ),
    );
  }
}

// Builds with the Cashcaval account's balance, for the examples of the options.
class _WalletTotal extends StatefulWidget {
  const _WalletTotal({required this.walletPk, required this.builder});

  final String walletPk;
  final Widget Function(BuildContext context, double total) builder;

  @override
  State<_WalletTotal> createState() => _WalletTotalState();
}

class _WalletTotalState extends State<_WalletTotal> {
  late Stream<double?> total = database.watchTotalOfWalletNoConversion(widget.walletPk);

  @override
  void didUpdateWidget(_WalletTotal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.walletPk != widget.walletPk) {
      total = database.watchTotalOfWalletNoConversion(widget.walletPk);
    }
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<double?>(
      stream: total,
      builder: (context, snapshot) => widget.builder(context, snapshot.data ?? 0),
    );
  }
}

class _ModeOption extends StatelessWidget {
  const _ModeOption({
    required this.mode,
    required this.title,
    required this.description,
    required this.selected,
    required this.onSelected,
  });

  final ExternalShownBalanceMode mode;
  final String title;
  final String description;
  final ExternalShownBalanceMode selected;
  final ValueChanged<ExternalShownBalanceMode> onSelected;

  @override
  Widget build(BuildContext context) {
    bool on = mode == selected;
    return Tappable(
      key: ValueKey("balance-mode-" + mode.name),
      color: Colors.transparent,
      borderRadius: 10,
      onTap: () => onSelected(mode),
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(vertical: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              on ? Icons.radio_button_checked : Icons.radio_button_unchecked,
              color: on
                  ? Theme.of(context).colorScheme.primary
                  : Theme.of(context).colorScheme.secondary,
            ),
            SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextFont(text: title, fontSize: 15, maxLines: 3),
                  TextFont(
                    text: description,
                    fontSize: 13,
                    maxLines: 5,
                    textColor: externalSecondaryText(context),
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

class _CheckRow extends StatelessWidget {
  const _CheckRow({
    required this.label,
    required this.value,
    required this.onChanged,
    super.key,
  });

  final String label;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Tappable(
      color: Colors.transparent,
      onTap: () => onChanged(!value),
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(horizontal: 10, vertical: 2),
        child: Row(
          children: [
            Checkbox(value: value, onChanged: (on) => onChanged(on ?? false)),
            SizedBox(width: 4),
            Expanded(
              child: TextFont(
                text: label,
                fontSize: 15,
                maxLines: 3,
                textColor: value ? null : externalSecondaryText(context),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// "From Mar 1", or "From the beginning".
String offsetFromText(DateTime day) => isOffsetBeginning(day)
    ? "balance-offset-beginning".tr()
    : "balance-offset-from".tr(args: [balanceDayText(day)]);

// Asks, then deletes an offset. Returns whether it is gone.
Future<bool> deleteOffset(BuildContext context, ExternalBalanceOffset offset, {required bool limit}) async {
  DeletePopupAction? action = await openDeletePopup(
    context,
    title: limit ? "balance-delete-limit-title".tr() : "balance-delete-amount-title".tr(),
    description: "balance-delete-offset-description".tr(),
  );
  if (action != DeletePopupAction.Delete) return false;
  await database.externalAccountsDao.deleteOffset(offset);
  return true;
}

// Opens the sheet of one offset: its amount, its first day, and what they make of the balances. Editing an
// offset also offers Delete.
Future<void> openOffsetSheet(
  BuildContext context,
  ExternalAccount account, {
  required bool limit,
  ExternalBalanceOffset? offset,
  DateTime? defaultDay,
}) async {
  BalanceCheckData data = await loadBalanceCheck(database, account);
  List<ExternalBalanceOffset> offsets =
      await database.externalAccountsDao.getOffsets(account.externalAccountPk);
  if (!context.mounted) return;
  if (offset != null && !await unlockAmount(context, offset.amount, currency: account.currency)) return;
  if (!context.mounted) return;
  await openBottomSheet(
    context,
    fullSnap: true,
    popupWithKeyboard: offset == null,
    OffsetSheet(
      data: data,
      offsets: offsets,
      limit: limit,
      offset: offset,
      defaultDay: defaultDay ?? DateTime.now(),
    ),
  );
}

class OffsetSheet extends StatefulWidget {
  const OffsetSheet({
    required this.data,
    required this.offsets,
    required this.limit,
    required this.defaultDay,
    this.offset,
    super.key,
  });

  final BalanceCheckData data;
  // Every offset of the account.
  final List<ExternalBalanceOffset> offsets;
  // A credit limit, or another amount the app adds.
  final bool limit;
  final DateTime defaultDay;
  final ExternalBalanceOffset? offset;

  @override
  State<OffsetSheet> createState() => _OffsetSheetState();
}

class _OffsetSheetState extends State<OffsetSheet> {
  late final TextEditingController controller = TextEditingController(
    text: widget.offset?.amount.toStringAsFixed(2) ?? "",
  );
  late DateTime day = widget.offset?.effectiveFrom ?? widget.defaultDay;

  ExternalAccount get account => widget.data.account;

  // The other offset of the picked day, which this one replaces.
  ExternalBalanceOffset? get replaced => widget.offsets
      .where((o) =>
          o.externalBalanceOffsetPk != widget.offset?.externalBalanceOffsetPk &&
          o.effectiveFrom.justDay() == day.justDay())
      .firstOrNull;

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  // Lets the sheet follow the height of what the amount adds to it.
  void _typed() {
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) bottomSheetControllerGlobal.snapToExtent(0);
    });
  }

  // What the app shows with `amount` from the picked day on.
  ShownBalance shownWith(double amount) => widget.data.input.shown.withOffsets([
        BalanceOffsetInput(day, amount),
        for (ExternalBalanceOffset o in widget.offsets)
          if (o != replaced && o.externalBalanceOffsetPk != widget.offset?.externalBalanceOffsetPk)
            BalanceOffsetInput(o.effectiveFrom, o.amount),
      ]);

  // Cashcaval's balance now and what the app should show for it. Below them, the last value that was read in the
  // app from the picked day on, compared like in Record Balance.
  Widget _preview(BuildContext context, double amount) {
    BalanceCheckData data = widget.data;
    ShownBalance shown = shownWith(amount);
    BalanceReconciler reconciler =
        BalanceReconciler(data.input.copyWith(shown: shown), now: DateTime.now());
    double cashcaval = reconciler
        .pointAt(BalanceRowInput(
          key: "now",
          type: ExternalBalanceType.reading,
          amount: 0,
          referenceDate: DateTime.now(),
        ))
        .cashcaval;
    BalanceRowInput? last;
    for (BalanceRowInput b in data.input.balances) {
      if (!shown.isShown(b) || b.startOnly || b.ofCashcaval) continue;
      if (b.referenceDate.isBefore(day)) continue;
      if (last == null || b.referenceDate.isAfter(last.referenceDate)) last = b;
    }
    return BalancePreviewBox(
      key: const ValueKey("balance-offset-preview"),
      children: [
        BalanceValueRow(
          label: "balance-cashcaval-now".tr(),
          value: balanceMoney(context, account, cashcaval),
        ),
        BalanceValueRow(
          label: "balance-app-now".tr(),
          value: balanceMoney(context, account, cashcaval + shown.offsetAt(DateTime.now())),
          bold: true,
        ),
        if (last != null) ...[
          Divider(height: 14),
          TextFont(
            text: "balance-offset-last-value".tr(args: [balanceTimeText(last.referenceDate)]),
            fontSize: 13,
            maxLines: 2,
            textColor: externalSecondaryText(context),
          ),
          BalanceComparison(
            data: data,
            reconciler: reconciler,
            row: last,
            time: last.time,
            conversion: balanceConversionText(context, account, shown,
                value: last.amount, offset: shown.offsetAt(last.referenceDate)),
          ),
        ],
      ],
    );
  }

  // Whether the picked day can go back to the beginning: no other offset is older.
  bool get canStartAtBeginning =>
      !isOffsetBeginning(day) &&
      !widget.offsets.any((o) =>
          o.externalBalanceOffsetPk != widget.offset?.externalBalanceOffsetPk && o.effectiveFrom.isBefore(day.justDay()));

  Future<void> pickDay() async {
    DateTime? picked = await showCustomDatePicker(context, isOffsetBeginning(day) ? DateTime.now() : day);
    if (picked == null || !mounted) return;
    day = DateTime(picked.year, picked.month, picked.day);
    _typed();
  }

  Future<void> save() async {
    double? amount = parseTypedAmount(controller.text);
    if (amount == null) return;
    await database.externalAccountsDao.saveOffset(
      offsetPk: widget.offset?.externalBalanceOffsetPk,
      accountPk: account.externalAccountPk,
      effectiveFrom: day,
      amount: amount,
    );
    if (mounted) popRoute(context);
  }

  Future<void> delete() async {
    ExternalBalanceOffset? offset = widget.offset;
    if (offset == null) return;
    if (await deleteOffset(context, offset, limit: widget.limit) && mounted) popRoute(context);
  }

  @override
  Widget build(BuildContext context) {
    String title = widget.limit ? "balance-limit-header".tr() : "balance-amount-header".tr();
    double? amount = parseTypedAmount(controller.text);
    return PopupFramework(
      title: title,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextInput(
            key: const ValueKey("balance-offset-amount"),
            labelText: "amount".tr(),
            controller: controller,
            autoFocus: widget.offset == null,
            padding: EdgeInsetsDirectional.zero,
            keyboardType: TextInputType.numberWithOptions(decimal: true, signed: !widget.limit),
            onChanged: (_) => _typed(),
            onSubmitted: (_) => save(),
          ),
          SizedBox(height: 10),
          Tappable(
            key: const ValueKey("balance-offset-day"),
            color: Theme.of(context).colorScheme.secondaryContainer.withValues(alpha: 0.5),
            borderRadius: 12,
            onTap: pickDay,
            child: Padding(
              padding: const EdgeInsetsDirectional.symmetric(horizontal: 14, vertical: 12),
              child: Row(
                children: [
                  Icon(
                    externalIcon(Icons.event_outlined, Icons.event_rounded),
                    color: Theme.of(context).colorScheme.secondary,
                  ),
                  SizedBox(width: 10),
                  Expanded(
                    child: TextFont(
                      text: offsetFromText(day),
                      fontSize: 15,
                      maxLines: 2,
                    ),
                  ),
                  if (canStartAtBeginning)
                    IconButton(
                      key: const ValueKey("balance-offset-day-clear"),
                      tooltip: "balance-offset-beginning".tr(),
                      visualDensity: VisualDensity.compact,
                      constraints: const BoxConstraints(),
                      padding: const EdgeInsets.all(4),
                      icon: Icon(externalIcon(Icons.close_outlined, Icons.close_rounded), size: 18),
                      color: Theme.of(context).colorScheme.secondary,
                      onPressed: () {
                        day = offsetBeginning;
                        _typed();
                      },
                    ),
                ],
              ),
            ),
          ),
          if (replaced != null) ...[
            SizedBox(height: 6),
            TextFont(
              key: const ValueKey("balance-offset-replaces"),
              text: "balance-offset-replaces".tr(args: [
                externalAmountText(context, replaced!.amount, account: account, plus: !widget.limit),
              ]),
              fontSize: 13,
              maxLines: 2,
              textColor: externalSecondaryText(context),
            ),
          ],
          if (amount != null) ...[
            SizedBox(height: 12),
            _preview(context, amount),
          ],
          SizedBox(height: 14),
          Button(
            key: const ValueKey("balance-offset-save"),
            label: "save".tr(),
            expandedLayout: true,
            disabled: amount == null,
            onTap: save,
          ),
          if (widget.offset != null) ...[
            SizedBox(height: 8),
            Button(
              key: const ValueKey("balance-offset-delete"),
              label: "delete".tr(),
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
}
