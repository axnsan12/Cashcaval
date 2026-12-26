import 'dart:math';

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/addSourceSheet.dart';
import 'package:budget/pages/external/bankConsentPage.dart';
import 'package:budget/pages/external/cleanSlateSheet.dart';
import 'package:budget/pages/external/externalAccountCards.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/notificationSetupPage.dart';
import 'package:budget/pages/external/recordBalanceSheet.dart' show parseTypedAmount;
import 'package:budget/pages/external/scanSourcePage.dart';
import 'package:budget/pages/external/statementUploadPage.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/reconcile.dart' show slateTimeOn;
import 'package:budget/struct/external/slateKeys.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/selectChips.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/showDatePicker.dart';
import 'package:drift/drift.dart' hide Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// Links an external account to a Cashcaval account (EA-03): opens the link sheet, and once it created
// the account, the first source's setup: the statement upload or the notification setup. Returns
// the new account, or null when the user closed the sheet.
//
// With `forStatement`, the account is for a statement that the caller holds already. The sheet then has one
// button instead of the sources, and the caller goes on with the statement.
Future<ExternalAccount?> openLinkExternalAccountSheet(
  BuildContext context,
  TransactionWallet wallet, {
  bool forStatement = false,
}) async {
  dynamic linked = await openBottomSheet(
    context,
    LinkExternalAccountSheet(wallet: wallet, forStatement: forStatement),
  );
  if (linked is! LinkedExternalAccount) return null;
  if (context.mounted && !forStatement) {
    if (linked.firstSource == ExternalSourceKind.notification) {
      await openNotificationSetup(context, linked.account);
    } else if (linked.firstSource == ExternalSourceKind.psd2) {
      await openBankConnection(context, linked.account);
    } else if (linked.firstSource == ExternalSourceKind.scan) {
      await openScanSetup(context, linked.account);
    } else {
      await openStatementUpload(context, linked.account);
    }
  }
  return linked.account;
}

// What the link sheet pops: the new account and the source the user picked first.
class LinkedExternalAccount {
  const LinkedExternalAccount(this.account, this.firstSource);
  final ExternalAccount account;
  final ExternalSourceKind firstSource;
}

// Returns the day 30 days before `now`, where the checks of an account start until the user vouches for a
// balance.
DateTime defaultMatchFrom(DateTime now) =>
    DateTime(now.year, now.month, now.day - 30);

String _clampName(String text) =>
    text.substring(0, min(text.length, NAME_LIMIT));

// The link sheet (EA-03): name, kind, institution, the currency of the Cashcaval account, Match from
// and the first source. Picking Statement upload creates the account and its statement source;
// picking Notifications creates the account, whose source the notification setup adds. Either
// pops a LinkedExternalAccount.
class LinkExternalAccountSheet extends StatefulWidget {
  const LinkExternalAccountSheet({
    required this.wallet,
    this.forStatement = false,
    super.key,
  });

  final TransactionWallet wallet;
  // Whether a statement waits for the account, so the first source is settled.
  final bool forStatement;

  @override
  State<LinkExternalAccountSheet> createState() =>
      _LinkExternalAccountSheetState();
}

class _LinkExternalAccountSheetState extends State<LinkExternalAccountSheet> {
  late final TextEditingController name = TextEditingController(
    text: widget.wallet.name,
  );
  final TextEditingController institution = TextEditingController();
  ExternalAccountKind kind = ExternalAccountKind.bankAccount;
  bool saving = false;

  // The first clean slate: its balance and the last day that it was right. By default the user leaves it for
  // later, because only they can vouch for a balance.
  SlateBalance balance = SlateBalance.none;
  DateTime day = DateTime.now().justDay();
  final TextEditingController amount = TextEditingController();
  // The paid transactions of the Cashcaval account. Null until they are loaded.
  List<Transaction>? transactions;

  @override
  void initState() {
    super.initState();
    loadTransactions();
  }

  Future<void> loadTransactions() async {
    List<Transaction> loaded = await (database.select(database.transactions)
          ..where((t) => t.walletFk.equals(widget.wallet.walletPk) & t.paid.equals(true)))
        .get();
    if (mounted) setState(() => transactions = loaded);
  }

  bool get today => day == DateTime.now().justDay();

  // What the Cashcaval account held at the end of `day`, or by now.
  double get cashcavalThen => (transactions ?? const <Transaction>[])
      .where((t) => !t.dateCreated.isAfter(slateTimeOn(day)))
      .fold(0, (sum, t) => sum + t.amount);

  // Whether Cashcaval has a history to compare with. Without one, only the balance of now is asked for.
  bool get hasHistory => transactions?.isNotEmpty ?? true;

  double? get typedAmount =>
      balance == SlateBalance.typed ? parseTypedAmount(amount.text) : null;

  @override
  void dispose() {
    name.dispose();
    institution.dispose();
    amount.dispose();
    super.dispose();
  }

  Future<void> pickDay() async {
    DateTime? picked = await showCustomDatePicker(context, day);
    if (picked == null || !mounted) return;
    DateTime today = DateTime.now().justDay();
    setState(() => day = picked.isAfter(today) ? today : picked.justDay());
  }

  void choose(SlateBalance picked) => setState(() => balance = picked);

  // Puts the clean slate with the balance that the user vouches for in the place of the start that a new
  // account has.
  Future<void> setFirstSlate(ExternalAccount account) async {
    double? typed = typedAmount;
    if (balance != SlateBalance.cashcaval && typed == null) return;
    await database.externalAccountsDao.saveSlate(
      balancePk: firstSlateKey(account.externalAccountPk),
      accountPk: account.externalAccountPk,
      // The bank's amount for a day is its balance, and the one of now is what its app shows.
      type: balance == SlateBalance.cashcaval
          ? ExternalBalanceType.cashcaval
          : today
              ? ExternalBalanceType.reading
              : ExternalBalanceType.closingBooked,
      amount: typed ?? cashcavalThen,
      referenceDate: slateTimeOn(day),
    );
  }

  Future<void> link(ExternalSourceKind firstSource) async {
    if (saving) return;
    setState(() => saving = true);
    String typedName = name.text.trim();
    String typedInstitution = institution.text.trim();
    ExternalAccountsDao dao = database.externalAccountsDao;
    ExternalAccount account = await dao.createAccount(
      walletPk: widget.wallet.walletPk,
      currency: widget.wallet.currency ?? "",
      name: _clampName(typedName == "" ? widget.wallet.name : typedName),
      kind: kind,
      institution: typedInstitution == "" ? null : _clampName(typedInstitution),
      matchFrom: balance == SlateBalance.cashcaval || typedAmount != null
          ? day
          : defaultMatchFrom(DateTime.now()),
    );
    await setFirstSlate(account);
    if (firstSource == ExternalSourceKind.statement) {
      await dao.sourceOfKind(
        account.externalAccountPk,
        ExternalSourceKind.statement,
        label: "external-source-statements".tr(),
      );
    }
    if (mounted) popRoute(context, LinkedExternalAccount(account, firstSource));
  }

  @override
  Widget build(BuildContext context) {
    return PopupFramework(
      title: "external-account-link-action".tr(),
      subtitle: "external-link-subtitle".tr(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _FieldLabel(text: "name-placeholder".tr()),
          TextInput(
            key: const ValueKey("external-link-name"),
            labelText: "name-placeholder".tr(),
            controller: name,
            padding: EdgeInsetsDirectional.zero,
          ),
          SizedBox(height: 12),
          _KindChips(
            selected: kind,
            onSelected: (k) => setState(() => kind = k),
          ),
          _HelpText(text: "external-link-kind-other-help".tr()),
          SizedBox(height: 12),
          _FieldLabel(text: "external-account-institution".tr()),
          TextInput(
            key: const ValueKey("external-link-institution"),
            labelText: "external-link-institution".tr(),
            controller: institution,
            padding: EdgeInsetsDirectional.zero,
          ),
          SizedBox(height: 8),
          _SheetField(
            title: "currency".tr(),
            value: "external-link-currency".tr(
              args: [
                (widget.wallet.currency ?? "").toUpperCase(),
                widget.wallet.name,
              ],
            ),
          ),
          SizedBox(height: 8),
          _FieldLabel(
            text: (hasHistory ? "external-link-last-right" : "external-link-balance-now").tr(),
          ),
          SlateChoice(
            key: const ValueKey("external-link-slate-later"),
            selected: balance == SlateBalance.none,
            text: "external-link-slate-later".tr(),
            onTap: () => choose(SlateBalance.none),
          ),
          if (hasHistory && transactions != null)
            SlateChoice(
              key: const ValueKey("external-link-slate-cashcaval"),
              selected: balance == SlateBalance.cashcaval,
              text: convertToMoney(
                Provider.of<AllWallets>(context, listen: false),
                cashcavalThen,
                currencyKey: widget.wallet.currency,
                decimals: widget.wallet.decimals,
              ),
              detail: "slate-as-in-cashcaval".tr(),
              onTap: () => choose(SlateBalance.cashcaval),
            ),
          SlateChoice(
            key: const ValueKey("external-link-slate-amount"),
            selected: balance == SlateBalance.typed,
            text: "slate-another-amount".tr(),
            onTap: () => choose(SlateBalance.typed),
          ),
          if (balance != SlateBalance.none && hasHistory) ...[
            _SheetField(
              key: const ValueKey("external-link-slate-day"),
              title: (today ? "date" : "external-link-slate-end-of").tr(),
              value: today
                  ? "today".tr()
                  : getWordedDateShort(day, includeYear: true, showTodayTomorrow: false),
              icon: externalIcon(Icons.calendar_month_outlined, Icons.calendar_month_rounded),
              onTap: pickDay,
            ),
            _HelpText(text: "external-link-slate-help".tr()),
          ],
          if (balance == SlateBalance.typed) ...[
            SizedBox(height: 6),
            TextInput(
              key: const ValueKey("external-link-slate-value"),
              labelText: "balance-line".tr(),
              controller: amount,
              padding: EdgeInsetsDirectional.zero,
              keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
            ),
          ],
          SizedBox(height: 14),
          if (widget.forStatement)
            Button(
              key: const ValueKey("external-link-for-statement"),
              label: "link".tr(),
              expandedLayout: true,
              onTap: () => link(ExternalSourceKind.statement),
            )
          else ...[
            TextFont(
              text: "external-link-first-source".tr(),
              fontSize: 15,
              fontWeight: FontWeight.bold,
              textColor: Theme.of(context).colorScheme.primary,
              maxLines: 2,
            ),
            _HelpText(text: "external-link-first-source-help".tr()),
            SizedBox(height: 4),
            for (ExternalSourceKind source in externalSourceKindsToOffer)
              ExternalSourceOption(
                kind: source,
                description: externalSourceOptionDescription(source),
                mark: externalSourceAvailable(source)
                    ? ExternalSourceOptionMark.open
                    : ExternalSourceOptionMark.unavailable,
                onTap: externalSourceAvailable(source) && !saving
                    ? () => link(source)
                    : null,
              ),
          ],
        ],
      ),
    );
  }
}

class _KindChips extends StatelessWidget {
  const _KindChips({required this.selected, required this.onSelected});

  final ExternalAccountKind selected;
  final ValueChanged<ExternalAccountKind> onSelected;

  @override
  Widget build(BuildContext context) {
    return SelectChips<ExternalAccountKind>(
      key: const ValueKey("external-link-kind"),
      items: ExternalAccountKind.values,
      getLabel: externalAccountKindName,
      getSelected: (kind) => kind == selected,
      onSelected: onSelected,
      allowMultipleSelected: false,
      wrapped: true,
      padding: EdgeInsetsDirectional.zero,
    );
  }
}

// The label above a text field, which keeps naming the field once it holds a value.
class _FieldLabel extends StatelessWidget {
  const _FieldLabel({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 2, bottom: 4),
      child: TextFont(
        text: text,
        fontSize: 13,
        maxLines: 2,
        textColor: externalSecondaryText(context),
      ),
    );
  }
}

class _HelpText extends StatelessWidget {
  const _HelpText({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(top: 3, start: 2),
      child: TextFont(
        text: text,
        fontSize: 13,
        maxLines: 5,
        textColor: externalSecondaryText(context),
      ),
    );
  }
}

// A labelled value of the sheet. With `onTap`, it shows `icon` and changes the value.
class _SheetField extends StatelessWidget {
  const _SheetField({
    required this.title,
    required this.value,
    this.icon,
    this.onTap,
    super.key,
  });

  final String title;
  final String value;
  final IconData? icon;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Tappable(
      onTap: onTap,
      color: Colors.transparent,
      borderRadius: 10,
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(
          horizontal: 2,
          vertical: 7,
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextFont(
                    text: title,
                    fontSize: 13,
                    maxLines: 2,
                    textColor: externalSecondaryText(context),
                  ),
                  TextFont(text: value, fontSize: 16, maxLines: 3),
                ],
              ),
            ),
            if (icon != null)
              Icon(
                icon,
                color: getColor(context, "black").withValues(alpha: 0.6),
              ),
          ],
        ),
      ),
    );
  }
}
