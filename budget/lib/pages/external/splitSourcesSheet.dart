import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/externalAccountCards.dart' show externalSecondaryText;
import 'package:budget/pages/external/externalTransactionPage.dart' show externalDateText;
import 'package:budget/pages/external/externalTransactionsPage.dart' show externalTransactionName;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/reviewActions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/decisions.dart' show splitExternalSources;
import 'package:budget/struct/external/statementFiles.dart' show lastStatementExtension;
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:drift/drift.dart' show OrderingTerm;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

IconData splitSourcesIcon() => externalIcon(Icons.call_split_outlined, Icons.call_split_rounded);

// Moves one source row that the user picks out into its own external transaction ("Split sources").
Future<void> openSplitSources(BuildContext context, ExternalTransaction x, ExternalAccount account) async {
  List<ExternalSourceRow> rows = await (database.select(database.externalSourceRows)
        ..where((r) => r.externalTransactionFk.equals(x.externalTransactionPk))
        ..orderBy([(r) => OrderingTerm.asc(r.firstSeen)]))
      .get();
  Map<String, ExternalSource> sources = {
    for (ExternalSource s in await database.externalAccountsDao.getSources(account.externalAccountPk))
      s.externalSourcePk: s,
  };
  String? statementExtension = await lastStatementExtension(database, account.externalAccountPk);
  if (!context.mounted || rows.length < 2) return;
  ExternalSourceRow? picked = await reviewPickOne<ExternalSourceRow>(context, "review-split-title".tr(), [
    for (ExternalSourceRow r in rows)
      (
        r,
        (onTap) => Tappable(
          key: ValueKey("review-split-" + r.externalSourceRowPk),
          color: Colors.transparent,
          borderRadius: 12,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsetsDirectional.symmetric(vertical: 6),
            child: ExternalAmountRow(
              crossAxisAlignment: CrossAxisAlignment.center,
              leading: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if ((r.counterparty ?? "").trim().isNotEmpty)
                    TextFont(text: r.counterparty!.trim(), fontSize: 15, maxLines: 2),
                  Padding(
                    padding: const EdgeInsetsDirectional.only(top: 2),
                    child: Wrap(
                      runSpacing: 2,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (sources[r.externalSourceFk] != null)
                          ExternalSourceBadge(
                            kind: sources[r.externalSourceFk]!.kind,
                            statementExtension: statementExtension,
                          ),
                        TextFont(
                          text: externalDateText(r.eventDate, timeKnown: r.eventTimeKnown),
                          fontSize: 12,
                          textColor: externalSecondaryText(context),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              trailing: TextFont(
                text: r.amount != null
                    ? externalAmountText(context, r.amount!, account: account)
                    : r.originalAmount != null && r.originalCurrency != null
                    ? externalOriginalAmountText(context, r.originalAmount!, r.originalCurrency!)
                    : "",
                fontSize: 15,
                fontWeight: FontWeight.bold,
                textAlign: TextAlign.end,
                maxLines: 2,
              ),
            ),
          ),
        ),
      ),
  ]);
  if (picked == null) return;
  await splitExternalSources(database, x.externalTransactionPk, {picked.externalSourceRowPk});
  reviewSnackbar(
    "review-split-done".tr(),
    description: externalTransactionName(x),
    icon: splitSourcesIcon(),
  );
}
