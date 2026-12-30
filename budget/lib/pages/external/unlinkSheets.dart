import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalAccountCards.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/merge.dart' show MergeContext;
import 'package:budget/widgets/accountText.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Unlinking an external account (EA-36) and removing one of its sources (EA-37), each after a sheet
// that states what goes and what stays. Cashcaval transactions never go.

// What unlinking removes and keeps, as the sheet and the account delete confirmation state it.
class ExternalUnlinkSummary {
  const ExternalUnlinkSummary({required this.removes, required this.stays});
  // Noun phrases, listed under "This removes from Cashcaval:".
  final List<String> removes;
  // Whole sentences.
  final List<String> stays;
}

// Returns "ZIPRIDE* → ZipRide, FRESHMART* → FreshMart": the rules with their patterns.
String renameRulesList(List<MerchantRenameRule> rules) =>
    rules.map((r) => r.pattern + " → " + r.displayName).join(", ");

// Builds the summary of unlinking from its counts. Deleting the Cashcaval account deletes its
// transactions too, so that case leaves out the sentence that they stay.
ExternalUnlinkSummary externalUnlinkSummary(
  ExternalUnlinkCounts counts, {
  bool cashcavalTransactionsStay = true,
}) {
  int rules = counts.accountRules.length;
  return ExternalUnlinkSummary(
    removes: [
      counts.sources == 0
          ? "external-unlink-account".tr()
          : externalCount("external-unlink-account-sources", counts.sources),
      if (counts.externalTransactions > 0)
        externalCount(
          "external-unlink-transactions",
          counts.externalTransactions,
        ),
    ],
    stays: [
      if (cashcavalTransactionsStay)
        counts.createdTransactions == 0
            ? "external-unlink-cashcaval-stay".tr()
            : externalCount(
                "external-unlink-cashcaval-stay-created",
                counts.createdTransactions,
              ),
      "external-unlink-files-stay".tr(),
      if (rules == 1)
        "external-unlink-rules-one".tr(
          args: [renameRulesList(counts.accountRules)],
        )
      else if (rules > 1)
        "external-unlink-rules".tr(
          args: [rules.toString(), renameRulesList(counts.accountRules)],
        ),
    ],
  );
}

// Returns what deleting a Cashcaval account does to its external account, as one paragraph for the
// delete confirmation, or null when the account isn't linked.
Future<String?> externalUnlinkNoticeOfWallet(String walletPk) async {
  ExternalAccountsDao dao = database.externalAccountsDao;
  ExternalAccount? account = await dao.accountOfWallet(walletPk);
  if (account == null) return null;
  ExternalUnlinkSummary summary = externalUnlinkSummary(
    await dao.unlinkCounts(account.externalAccountPk),
    cashcavalTransactionsStay: false,
  );
  return [
    "external-unlink-wallet-notice".tr(args: [account.name]),
    "external-unlink-removes".tr() + " " + summary.removes.join("; ") + ".",
    ...summary.stays,
  ].join(" ");
}

// Asks to unlink an external account and unlinks it. Returns whether it did.
Future<bool> openUnlinkAccountSheet(
  BuildContext context,
  ExternalAccount account,
) async {
  ExternalUnlinkCounts counts = await database.externalAccountsDao.unlinkCounts(
    account.externalAccountPk,
  );
  if (!context.mounted) return false;
  dynamic unlinked = await openBottomSheet(
    context,
    fullSnap: true,
    UnlinkAccountSheet(account: account, counts: counts),
  );
  return unlinked == true;
}

// The unlink sheet (EA-36). Pops true after the unlink.
class UnlinkAccountSheet extends StatefulWidget {
  const UnlinkAccountSheet({
    required this.account,
    required this.counts,
    super.key,
  });

  final ExternalAccount account;
  final ExternalUnlinkCounts counts;

  @override
  State<UnlinkAccountSheet> createState() => _UnlinkAccountSheetState();
}

class _UnlinkAccountSheetState extends State<UnlinkAccountSheet> {
  bool working = false;

  Future<void> unlink() async {
    if (working) return;
    setState(() => working = true);
    await database.externalAccountsDao.unlinkAccount(
      widget.account.externalAccountPk,
    );
    if (!mounted) return;
    popRoute(context, true);
    openSnackbar(
      SnackbarMessage(
        title: "external-unlink-done".tr(),
        description: widget.account.name,
        icon: externalIcon(Icons.link_off_outlined, Icons.link_off_rounded),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ExternalUnlinkSummary summary = externalUnlinkSummary(widget.counts);
    return PopupFramework(
      title: "external-unlink-title".tr(args: [widget.account.name]),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextFont(
            text: "external-unlink-removes".tr(),
            fontSize: 15,
            maxLines: 3,
          ),
          SizedBox(height: 4),
          for (String line in summary.removes) _Bullet(text: line),
          SizedBox(height: 10),
          _StaysCard(lines: summary.stays),
          SizedBox(height: 14),
          _DangerActions(
            actionLabel: "external-unlink-action".tr(),
            disabled: working,
            onAction: unlink,
          ),
        ],
      ),
    );
  }
}

// Asks to remove one source of an external account and removes it. Returns whether it did.
Future<bool> openRemoveSourceSheet(
  BuildContext context,
  ExternalSource source,
) async {
  ExternalAccountsDao dao = database.externalAccountsDao;
  ExternalSourceRemovalCounts counts = await dao.sourceRemovalCounts(
    source.externalSourcePk,
  );
  ExternalAccount? account = await dao.getAccount(source.externalAccountFk);
  if (account == null || !context.mounted) return false;
  dynamic removed = await openBottomSheet(
    context,
    fullSnap: true,
    RemoveSourceSheet(source: source, account: account, counts: counts),
  );
  return removed == true;
}

// Removes a source, then merges again the external transactions that kept rows of other sources.
Future<void> removeExternalSource(
  FinanceDatabase db,
  ExternalSource source,
) async {
  Set<String> kept = await db.externalAccountsDao.removeSource(
    source.externalSourcePk,
  );
  ExternalAccount? account = await db.externalAccountsDao.getAccount(
    source.externalAccountFk,
  );
  if (account == null || kept.isEmpty) return;
  ExternalImporter importer = ExternalImporter(db);
  MergeContext context = await importer.contextFor(account);
  for (String externalTransactionPk in kept) {
    await importer.recompute(externalTransactionPk, context);
  }
}

// The sheet that removes one source (EA-37). Pops true after the removal.
class RemoveSourceSheet extends StatefulWidget {
  const RemoveSourceSheet({
    required this.source,
    required this.account,
    required this.counts,
    super.key,
  });

  final ExternalSource source;
  final ExternalAccount account;
  final ExternalSourceRemovalCounts counts;

  @override
  State<RemoveSourceSheet> createState() => _RemoveSourceSheetState();
}

class _RemoveSourceSheetState extends State<RemoveSourceSheet> {
  bool working = false;

  Future<void> remove() async {
    if (working) return;
    setState(() => working = true);
    await removeExternalSource(database, widget.source);
    if (mounted) popRoute(context, true);
  }

  // Returns the sheet's sentences: how many rows go, which transactions stay and which go.
  List<String> lines() {
    ExternalSourceRemovalCounts counts = widget.counts;
    if (counts.rows == 0) return ["external-unlink-source-no-rows".tr()];
    int shared = counts.rows - counts.onlyThisSource;
    String rows = counts.rows == 1
        ? "external-unlink-source-rows-one".tr(args: [widget.account.name])
        : "external-unlink-source-rows".tr(
            args: [counts.rows.toString(), widget.account.name],
          );
    return [
      rows,
      if (shared > 0) externalCount("external-unlink-source-shared", shared),
      if (counts.onlyThisSource > 0)
        externalCount("external-unlink-source-only", counts.onlyThisSource),
      "external-unlink-cashcaval-stay".tr(),
    ];
  }

  @override
  Widget build(BuildContext context) {
    return PopupFramework(
      title: "external-unlink-remove-source-title".tr(),
      subtitle: externalSourceKindName(widget.source.kind),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (String line in lines())
            Padding(
              padding: const EdgeInsetsDirectional.only(bottom: 6),
              child: TextFont(text: line, fontSize: 15, maxLines: 6),
            ),
          SizedBox(height: 10),
          _DangerActions(
            actionLabel: "remove".tr(),
            disabled: working,
            onAction: remove,
          ),
        ],
      ),
    );
  }
}

// Asks which external account stays when two linked Cashcaval accounts merge, and their currencies
// match. Returns true to keep the external account of `from`, false to keep the one of `to` or when
// there is nothing to ask, and null when the user cancels.
Future<bool?> askExternalAccountToKeep(
  BuildContext context, {
  required TransactionWallet from,
  required TransactionWallet to,
}) async {
  ExternalAccountsDao dao = database.externalAccountsDao;
  ExternalAccount? moved = await dao.accountOfWallet(from.walletPk);
  ExternalAccount? target = await dao.accountOfWallet(to.walletPk);
  if (moved == null || target == null) return false;
  if (moved.currency != (to.currency ?? "").toLowerCase()) return false;
  if (!context.mounted) return null;
  dynamic kept = await openBottomSheet(
    context,
    fullSnap: true,
    KeepExternalAccountSheet(moved: moved, target: target, targetWallet: to),
  );
  if (kept is! ExternalAccount) return null;
  return kept.externalAccountPk == moved.externalAccountPk;
}

// The question of a merge between two linked accounts. Pops the external account to keep.
class KeepExternalAccountSheet extends StatelessWidget {
  const KeepExternalAccountSheet({
    required this.moved,
    required this.target,
    required this.targetWallet,
    super.key,
  });

  final ExternalAccount moved;
  final ExternalAccount target;
  final TransactionWallet targetWallet;

  @override
  Widget build(BuildContext context) {
    return PopupFramework(
      title: "external-unlink-keep-title".tr(),
      customSubtitleWidget: AccountText(
        text: "external-unlink-keep-subtitle".tr(args: [accountName(targetWallet)]),
        fontSize: 15,
        maxLines: 5,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (ExternalAccount account in [target, moved])
            Padding(
              padding: const EdgeInsetsDirectional.only(bottom: 8),
              child: ExternalOutlinedRow(
                key: ValueKey("external-keep-" + account.externalAccountPk),
                icon: externalLinkIcon(),
                title: account.name,
                description: AccountText(
                  text: _linkedTo(context, account),
                  fontSize: 13,
                  maxLines: 3,
                  textColor: externalSecondaryText(context),
                ),
                onTap: () => popRoute(context, account),
              ),
            ),
          SizedBox(height: 4),
          Button(
            label: "cancel".tr(),
            color: Theme.of(context).colorScheme.secondaryContainer,
            textColor: Theme.of(context).colorScheme.onSecondaryContainer,
            onTap: () => popRoute(context),
          ),
        ],
      ),
    );
  }

  String _linkedTo(BuildContext context, ExternalAccount account) {
    String? walletName = account.externalAccountPk == target.externalAccountPk
        ? accountName(targetWallet)
        : null;
    return [
      if (account.institution != null) account.institution!,
      if (walletName != null)
        "external-unlink-keep-linked-to".tr(args: [walletName]),
    ].join(" · ");
  }
}

class _Bullet extends StatelessWidget {
  const _Bullet({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 4, top: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextFont(
            text: "·  ",
            fontSize: 15,
            textColor: externalSecondaryText(context),
          ),
          Expanded(
            child: TextFont(
              text: text,
              fontSize: 15,
              maxLines: 4,
              textColor: externalSecondaryText(context),
            ),
          ),
        ],
      ),
    );
  }
}

// The tinted card of what stays.
class _StaysCard extends StatelessWidget {
  const _StaysCard({required this.lines});

  final List<String> lines;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey("external-unlink-stays"),
      padding: const EdgeInsetsDirectional.symmetric(
        horizontal: 14,
        vertical: 11,
      ),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.secondaryContainer
            .withValues(alpha: 0.6),
        borderRadius: BorderRadiusDirectional.circular(12),
      ),
      child: TextFont(text: lines.join(" "), fontSize: 14, maxLines: 20),
    );
  }
}

// The red action and Cancel under it.
class _DangerActions extends StatelessWidget {
  const _DangerActions({
    required this.actionLabel,
    required this.onAction,
    this.disabled = false,
  });

  final String actionLabel;
  final VoidCallback onAction;
  final bool disabled;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Button(
          key: const ValueKey("external-danger-action"),
          label: actionLabel,
          disabled: disabled,
          color: Theme.of(context).colorScheme.errorContainer,
          textColor: Theme.of(context).colorScheme.onErrorContainer,
          onTap: onAction,
        ),
        SizedBox(height: 8),
        Button(
          label: "cancel".tr(),
          color: getColor(context, "lightDarkAccentHeavyLight"),
          textColor: getColor(context, "black"),
          onTap: () => popRoute(context),
        ),
      ],
    );
  }
}
