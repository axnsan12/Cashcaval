import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalAccountsPage.dart'
    show linkExternalAccountToWallet;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/sharedFiles/sharedChoiceRow.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// An external account that a shared statement can go to.
class StatementAccountOption {
  const StatementAccountOption({
    required this.account,
    required this.wallet,
    this.lastStatement,
    this.sameFormat = false,
  });

  final ExternalAccount account;
  final TransactionWallet? wallet;
  // The end of the latest statement's period.
  final DateTime? lastStatement;
  final bool sameFormat;
}

// The sheet's answer for Add Shadow Account.
const String _linkNew = "link";

// Asks which external account a shared statement goes to (SH-03). The accounts in `sameFormat` come first.
// `currentPk` marks the account that the statement goes to now. Add Shadow Account adds one for this
// statement. Returns null when the user stops.
Future<ExternalAccount?> pickStatementAccount(
  BuildContext context, {
  required String fileName,
  Set<String> sameFormat = const {},
  String? currentPk,
}) async {
  AllWallets wallets = Provider.of<AllWallets>(context, listen: false);
  ExternalAccountsDao dao = database.externalAccountsDao;
  List<ExternalAccount> accounts = await dao.getAccounts();
  List<StatementAccountOption> options = [];
  for (ExternalAccount account in accounts) {
    TransactionWallet? wallet = wallets.indexedByPk[account.walletFk];
    if (wallet?.archived == true) continue;
    ExternalSource? source = (await dao.getSources(
      account.externalAccountPk,
    )).where((s) => s.kind == ExternalSourceKind.statement).firstOrNull;
    options.add(
      StatementAccountOption(
        account: account,
        wallet: wallet,
        lastStatement: source == null
            ? null
            : (await dao.latestImport(source.externalSourcePk))?.periodEnd,
        sameFormat: sameFormat.contains(account.externalAccountPk),
      ),
    );
  }
  options = [
    ...options.where((o) => o.sameFormat),
    ...options.where((o) => !o.sameFormat),
  ];
  if (!context.mounted) return null;
  dynamic picked = await openBottomSheet(
    context,
    fullSnap: true,
    StatementAccountSheet(
      fileName: fileName,
      options: options,
      currentPk: currentPk,
    ),
  );
  if (picked is ExternalAccount) return picked;
  if (picked != _linkNew || !context.mounted) return null;
  return linkExternalAccountToWallet(context, {
    for (ExternalAccount account in accounts) account.walletFk,
  }, forStatement: true);
}

class StatementAccountSheet extends StatelessWidget {
  const StatementAccountSheet({
    required this.fileName,
    required this.options,
    this.currentPk,
    super.key,
  });

  final String fileName;
  final List<StatementAccountOption> options;
  final String? currentPk;

  String description(StatementAccountOption option) => [
    if (option.sameFormat) "shared-account-same-format".tr(),
    option.lastStatement == null
        ? "external-account-no-statements".tr()
        : "external-account-last-statement".tr(
            args: [
              getWordedDateShort(
                option.lastStatement!,
                includeYear: option.lastStatement!.year != DateTime.now().year,
                showTodayTomorrow: false,
              ),
            ],
          ),
  ].join(" · ");

  @override
  Widget build(BuildContext context) {
    return PopupFramework(
      title: "shared-import-statement".tr(),
      subtitle: fileName,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (StatementAccountOption option in options)
            SharedChoiceRow(
              key: ValueKey(
                "shared-account-" + option.account.externalAccountPk,
              ),
              color: HexColor(
                option.wallet?.colour,
                defaultColor: Theme.of(context).colorScheme.primary,
              ),
              title: option.wallet?.name ?? option.account.storedName,
              description: description(option),
              selected: option.account.externalAccountPk == currentPk,
              onTap: () => popRoute(context, option.account),
            ),
          SharedChoiceRow(
            key: const ValueKey("shared-account-link"),
            icon: externalIcon(Icons.add_outlined, Icons.add_rounded),
            title: "external-account-link-action".tr(),
            onTap: () => popRoute(context, _linkNew),
          ),
        ],
      ),
    );
  }
}
