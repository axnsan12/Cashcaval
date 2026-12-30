import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/addSourceSheet.dart';
import 'package:budget/pages/external/bankConsentPage.dart';
import 'package:budget/pages/external/externalAccountCards.dart';
import 'package:budget/pages/external/externalAccountPage.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/notificationSetupPage.dart';
import 'package:budget/pages/external/scanSourcePage.dart';
import 'package:budget/pages/external/statementUploadPage.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/widgets/accountText.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/selectChips.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Links an external account to a Cashcaval account (EA-03): opens the link sheet, and once it created
// the account, the setup of the source that the user picked, or the account's page when they fill it by hand.
// Returns the new account, or null when the user closed the sheet.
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
    fullSnap: true,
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
    } else if (linked.firstSource == ExternalSourceKind.manual) {
      await pushRoute(
        context,
        ExternalAccountPage(
          externalAccountPk: linked.account.externalAccountPk,
          initialAccount: linked.account,
          recordBalance: true,
        ),
      );
    } else {
      await openStatementUpload(context, linked.account);
    }
  }
  return linked.account;
}

// What the link sheet pops: the new account and the way to fill it that the user picked. `manual` has no source.
class LinkedExternalAccount {
  const LinkedExternalAccount(this.account, this.firstSource);
  final ExternalAccount account;
  final ExternalSourceKind firstSource;
}

String _clampName(String text) =>
    text.substring(0, min(text.length, NAME_LIMIT));

// The link sheet (EA-03): name, kind, institution, the currency of the Cashcaval account and
// the ways to fill the new account. Picking one creates the account and pops a LinkedExternalAccount.
// Statement upload also creates the statement source. The setup of the other sources adds theirs.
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

  @override
  void dispose() {
    name.dispose();
    institution.dispose();
    super.dispose();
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
                accountName(widget.wallet),
              ],
            ),
          ),
          SizedBox(height: 14),
          if (widget.forStatement)
            Button(
              key: const ValueKey("external-link-for-statement"),
              label: "add".tr(),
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
            for (ExternalSourceKind source in waysToFillExternalAccount)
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

// A labelled value of the sheet.
class _SheetField extends StatelessWidget {
  const _SheetField({required this.title, required this.value});

  final String title;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 2, vertical: 7),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextFont(
            text: title,
            fontSize: 13,
            maxLines: 2,
            textColor: externalSecondaryText(context),
          ),
          AccountText(text: value, fontSize: 16, maxLines: 3),
        ],
      ),
    );
  }
}
