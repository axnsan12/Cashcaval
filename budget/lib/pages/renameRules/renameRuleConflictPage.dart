import 'package:budget/colors.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalAccountCards.dart'
    show ExternalButtonRow;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/renameRules/renameRuleLabels.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/renameRuleService.dart';
import 'package:budget/struct/renameRules.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryTag.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// What the user picked on the conflict page (RR-07).
enum RenameConflictChoice { useWinner, useLoser, editWinner, editLoser }

// Opens the conflict page and returns the user's choice, or null when they went back. With
// `beforeSave`, the conflict comes from a rule the editor hasn't saved yet. The caller applies the
// choice.
Future<RenameConflictChoice?> openRenameRuleConflict(
  BuildContext context, {
  required RenameRuleConflict conflict,
  required RenameRuleData data,
  bool beforeSave = false,
}) async {
  Map<String, String> accountNames = await database.externalAccountsDao.accountNames();
  if (!context.mounted) return null;
  dynamic choice = await pushRoute(
    context,
    RenameRuleConflictPage(
      conflict: conflict,
      data: data,
      beforeSave: beforeSave,
      accountNames: accountNames,
    ),
  );
  return choice is RenameConflictChoice ? choice : null;
}

// Returns why the winner of a conflict wins today, as a sentence.
String conflictReasonText(
  RenameRuleConflict conflict,
  Map<String, String> accountNames,
) {
  Map<String, String> args = {"name": conflict.winner.displayName};
  return switch (conflict.reason) {
    RenameRuleOrderStep.priority => "rename-conflict-reason-priority".tr(
      namedArgs: args,
    ),
    RenameRuleOrderStep.account => "rename-conflict-reason-account".tr(
      namedArgs: {
        ...args,
        "account": renameRuleAccountName(conflict.winner, accountNames),
      },
    ),
    RenameRuleOrderStep.specificity => "rename-conflict-reason-specificity".tr(
      namedArgs: args,
    ),
    RenameRuleOrderStep.anchor => "rename-conflict-reason-anchor".tr(
      namedArgs: args,
    ),
    RenameRuleOrderStep.origin => "rename-conflict-reason-origin".tr(
      namedArgs: args,
    ),
    RenameRuleOrderStep.dateCreated => "rename-conflict-reason-date".tr(
      namedArgs: args,
    ),
    RenameRuleOrderStep.pk => "rename-conflict-reason-pk".tr(namedArgs: args),
  };
}

// The conflict between two rules (RR-07): the merchants they name differently, both rules, why one
// wins today, and the choices. It pops a RenameConflictChoice.
class RenameRuleConflictPage extends StatelessWidget {
  const RenameRuleConflictPage({
    required this.conflict,
    required this.data,
    this.beforeSave = false,
    this.accountNames = const {},
    super.key,
  });

  final RenameRuleConflict conflict;
  final RenameRuleData data;
  final bool beforeSave;
  final Map<String, String> accountNames;

  @override
  Widget build(BuildContext context) {
    RenameRule winner = conflict.winner;
    RenameRule loser = conflict.loser;
    Map<String, int> rowsOfKey = {
      for (RenameMerchant m in data.merchants) m.key: m.rows,
    };
    return PageFramework(
      title: "rename-conflict-title".tr(),
      dragDownToDismiss: true,
      horizontalPaddingConstrained: true,
      listWidgets: [
        if (beforeSave)
          ExternalCard(
            key: ValueKey("rename-conflict-not-saved"),
            borderColor: getColor(context, "warningOrange"),
            child: TextFont(
              text: "rename-conflict-not-saved".tr(),
              fontSize: 14,
              maxLines: 5,
            ),
          ),
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(
            horizontal: 15,
            vertical: 6,
          ),
          child: conflict.keys.length == 1
              ? RenameRichText(
                  key: ValueKey("rename-conflict-heading"),
                  template: "rename-conflict-heading".tr(),
                  parts: {"key": patternSpan(conflict.keys.single)},
                  fontSize: 17,
                )
              : TextFont(
                  key: ValueKey("rename-conflict-heading"),
                  text: "rename-conflict-heading-several".tr(
                    namedArgs: {"count": conflict.keys.length.toString()},
                  ),
                  fontSize: 17,
                  maxLines: 4,
                ),
        ),
        ConflictRuleCard(
          key: ValueKey("rename-conflict-winner"),
          rule: winner,
          winsToday: true,
          accountNames: accountNames,
        ),
        ConflictRuleCard(
          key: ValueKey("rename-conflict-loser"),
          rule: loser,
          accountNames: accountNames,
        ),
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(
            horizontal: 15,
            vertical: 6,
          ),
          child: TextFont(
            key: ValueKey("rename-conflict-reason"),
            text:
                conflictReasonText(conflict, accountNames) +
                " " +
                "rename-conflict-not-narrower".tr(),
            fontSize: 14,
            maxLines: 6,
            textColor: getColor(context, "textLight"),
          ),
        ),
        SettingsHeader(
          title: "rename-conflict-merchants".tr(
            namedArgs: {"count": conflict.keys.length.toString()},
          ),
        ),
        ExternalCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (int i = 0; i < conflict.keys.length; i++)
                Padding(
                  key: ValueKey("rename-conflict-key-" + conflict.keys[i]),
                  padding: EdgeInsetsDirectional.only(top: i == 0 ? 0 : 10),
                  child: ConflictMerchantRow(
                    merchantKey: conflict.keys[i],
                    name: winner.displayName,
                    rows: rowsOfKey[conflict.keys[i]] ?? 0,
                  ),
                ),
            ],
          ),
        ),
        SizedBox(height: 10),
        ConflictChoices(conflict: conflict),
        SizedBox(height: 40),
      ],
    );
  }
}

// One rule of a conflict: pattern → name, "wins today" on the winner, then its account and origin.
class ConflictRuleCard extends StatelessWidget {
  const ConflictRuleCard({
    required this.rule,
    this.winsToday = false,
    this.accountNames = const {},
    super.key,
  });

  final RenameRule rule;
  final bool winsToday;
  final Map<String, String> accountNames;

  @override
  Widget build(BuildContext context) {
    return ExternalCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              RenameRuleLine(pattern: rule.pattern, name: rule.displayName),
              if (winsToday)
                TransactionTag(
                  color: getColor(context, "incomeAmount"),
                  name: "rename-conflict-wins-today".tr(),
                  margin: EdgeInsetsDirectional.zero,
                ),
            ],
          ),
          SizedBox(height: 4),
          TextFont(
            text:
                renameRuleAccountName(rule, accountNames) +
                " · " +
                renameRuleOriginName(rule.origin),
            fontSize: 13,
            maxLines: 3,
            textColor: getColor(context, "textLight"),
          ),
        ],
      ),
    );
  }
}

// A merchant both rules match: the name it shows today, its key and its rows.
class ConflictMerchantRow extends StatelessWidget {
  const ConflictMerchantRow({
    required this.merchantKey,
    required this.name,
    required this.rows,
    super.key,
  });

  final String merchantKey;
  final String name;
  // The merchant's external transactions. Zero for a key that only Cashcaval titles hold.
  final int rows;

  @override
  Widget build(BuildContext context) {
    Color faint = getColor(context, "textLight");
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextFont(text: name, fontSize: 15, maxLines: 2),
        Text.rich(
          TextSpan(
            children: [
              patternSpan(merchantKey),
              TextSpan(
                text:
                    " · " +
                    (rows == 0
                        ? "rename-conflict-from-titles".tr()
                        : externalCount("rename-tester-rows", rows)),
              ),
            ],
          ),
          style: renameTextStyle(context, fontSize: 13, color: faint),
        ),
      ],
    );
  }
}

// The four choices: use either rule's name for these merchants, or edit either pattern.
class ConflictChoices extends StatelessWidget {
  const ConflictChoices({required this.conflict, super.key});

  final RenameRuleConflict conflict;

  @override
  Widget build(BuildContext context) {
    Color secondary = Theme.of(context).colorScheme.tertiaryContainer;
    Color onSecondary = Theme.of(context).colorScheme.onTertiaryContainer;
    void pick(RenameConflictChoice choice) => popRoute(context, choice);
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 13),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Button(
            key: ValueKey("rename-conflict-use-winner"),
            label: "rename-conflict-use".tr(
              namedArgs: {"name": conflict.winner.displayName},
            ),
            expandedLayout: true,
            color: secondary,
            textColor: onSecondary,
            onTap: () => pick(RenameConflictChoice.useWinner),
          ),
          SizedBox(height: 8),
          Button(
            key: ValueKey("rename-conflict-use-loser"),
            label: "rename-conflict-use".tr(
              namedArgs: {"name": conflict.loser.displayName},
            ),
            expandedLayout: true,
            onTap: () => pick(RenameConflictChoice.useLoser),
          ),
          SizedBox(height: 8),
          ExternalButtonRow(
            children: [
              Button(
                key: ValueKey("rename-conflict-edit-winner"),
                label: "rename-conflict-edit".tr(
                  namedArgs: {"pattern": conflict.winner.pattern},
                ),
                expandedLayout: true,
                color: secondary,
                textColor: onSecondary,
                onTap: () => pick(RenameConflictChoice.editWinner),
              ),
              Button(
                key: ValueKey("rename-conflict-edit-loser"),
                label: "rename-conflict-edit".tr(
                  namedArgs: {"pattern": conflict.loser.pattern},
                ),
                expandedLayout: true,
                color: secondary,
                textColor: onSecondary,
                onTap: () => pick(RenameConflictChoice.editLoser),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
