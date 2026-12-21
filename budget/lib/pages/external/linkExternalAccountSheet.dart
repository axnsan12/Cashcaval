import 'dart:math';

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/addSourceSheet.dart';
import 'package:budget/pages/external/bankConsentPage.dart';
import 'package:budget/pages/external/externalAccountCards.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/notificationSetupPage.dart';
import 'package:budget/pages/external/scanSourcePage.dart';
import 'package:budget/pages/external/statementUploadPage.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/selectChips.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/showDatePicker.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Links an external account to a Cashcaval account (EA-03): opens the link sheet, and once it created
// the account, the first source's setup: the statement upload or the notification setup. Returns
// the new account, or null when the user closed the sheet.
Future<ExternalAccount?> openLinkExternalAccountSheet(
  BuildContext context,
  TransactionWallet wallet,
) async {
  dynamic linked = await openBottomSheet(
    context,
    LinkExternalAccountSheet(wallet: wallet),
  );
  if (linked is! LinkedExternalAccount) return null;
  if (context.mounted) {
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

// Returns the day 30 days before `now`, the default start of matching.
DateTime defaultMatchFrom(DateTime now) =>
    DateTime(now.year, now.month, now.day - 30);

String _clampName(String text) =>
    text.substring(0, min(text.length, NAME_LIMIT));

// The link sheet (EA-03): name, kind, institution, the currency of the Cashcaval account, Match from
// and the first source. Picking Statement upload creates the account and its statement source;
// picking Notifications creates the account, whose source the notification setup adds. Either
// pops a LinkedExternalAccount.
class LinkExternalAccountSheet extends StatefulWidget {
  const LinkExternalAccountSheet({required this.wallet, super.key});

  final TransactionWallet wallet;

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
  DateTime matchFrom = defaultMatchFrom(DateTime.now());
  bool saving = false;

  @override
  void dispose() {
    name.dispose();
    institution.dispose();
    super.dispose();
  }

  Future<void> pickMatchFrom() async {
    DateTime? day = await showCustomDatePicker(context, matchFrom);
    if (day == null || !mounted) return;
    setState(() => matchFrom = DateTime(day.year, day.month, day.day));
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
      matchFrom: matchFrom,
    );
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
          _SheetField(
            key: const ValueKey("external-link-match-from"),
            title: "external-account-match-from".tr(),
            value: getWordedDateShort(
              matchFrom,
              includeYear: true,
              showTodayTomorrow: false,
            ),
            icon: externalIcon(
              Icons.calendar_month_outlined,
              Icons.calendar_month_rounded,
            ),
            onTap: pickMatchFrom,
          ),
          _HelpText(text: "external-account-match-from-help".tr()),
          SizedBox(height: 14),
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
