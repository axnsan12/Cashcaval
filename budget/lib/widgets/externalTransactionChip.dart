import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalAccountCards.dart';
import 'package:budget/pages/external/externalTransactionPage.dart';
import 'package:budget/pages/external/externalTransactionsPage.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/links.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:drift/drift.dart' show TableUpdateQuery;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The chip of a linked Cashcaval entry (EA-30): "Seen by Northbank card" with the badges of the sources
// that saw it, or "2 bank rows" when several bank rows map to the entry. A tap opens the external
// transaction. A composite shows the chip in its editor, never on its items.

// A bank row linked to a Cashcaval entry, with its external account.
class ExternalRowOfEntry {
  const ExternalRowOfEntry(this.transaction, this.account);
  final ExternalTransaction transaction;
  final ExternalAccount account;
}

// Returns the bank rows whose effective link is the entry `ref`, oldest first.
Future<List<ExternalRowOfEntry>> externalRowsOfEntry(
  FinanceDatabase db,
  CashcavalEntryRef ref,
) async {
  String key = entryKey(ref);
  Set<String> pks = {
    for (ExternalMatchDecision d in await (db.select(
      db.externalMatchDecisions,
    )..where((d) => d.entryRef.equalsValue(ref))).get())
      d.externalTransactionFk,
    for (ExternalMatch m in await (db.select(
      db.externalMatches,
    )..where((m) => m.entryRef.equalsValue(ref))).get())
      m.externalTransactionFk,
  };
  List<ExternalRowOfEntry> rows = [];
  Map<String, ExternalAccount?> accounts = {};
  for (String pk in pks) {
    ExternalMatchDecision? decision = await db.externalAccountsDao.decisionOf(
      pk,
    );
    ExternalMatch? match = await (db.select(
      db.externalMatches,
    )..where((m) => m.externalTransactionFk.equals(pk))).getSingleOrNull();
    if (effectiveLink(decision, match, (_) => true)?.key != key) continue;
    ExternalTransaction? x = await db.externalAccountsDao.getTransaction(pk);
    if (x == null) continue;
    ExternalAccount? account = accounts.containsKey(x.externalAccountFk)
        ? accounts[x.externalAccountFk]
        : accounts[x.externalAccountFk] = await db.externalAccountsDao
              .getAccount(x.externalAccountFk);
    if (account != null) rows.add(ExternalRowOfEntry(x, account));
  }
  rows.sort((a, b) {
    int byDate = a.transaction.eventDate.compareTo(b.transaction.eventDate);
    return byDate != 0
        ? byDate
        : a.transaction.externalTransactionPk.compareTo(
            b.transaction.externalTransactionPk,
          );
  });
  return rows;
}

// Emits `load()` at once and again after each change to the tables that links read.
Stream<T> watchExternalLinks<T>(
  FinanceDatabase db,
  Future<T> Function() load,
) async* {
  yield await load();
  await for (var _ in db.tableUpdates(
    TableUpdateQuery.onAllTables([
      db.externalMatches,
      db.externalMatchDecisions,
      db.externalTransactions,
      db.transactions,
      db.compositeTransactions,
    ]),
  )) {
    yield await load();
  }
}

class ExternalTransactionChip extends StatefulWidget {
  const ExternalTransactionChip({required this.entry, super.key});

  final CashcavalEntryRef entry;

  @override
  State<ExternalTransactionChip> createState() =>
      _ExternalTransactionChipState();
}

class _ExternalTransactionChipState extends State<ExternalTransactionChip> {
  late Stream<List<ExternalRowOfEntry>> rows = watch();

  Stream<List<ExternalRowOfEntry>> watch() => watchExternalLinks(
    database,
    () => externalRowsOfEntry(database, widget.entry),
  );

  @override
  void didUpdateWidget(ExternalTransactionChip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entry != widget.entry) rows = watch();
  }

  Future<void> open(List<ExternalRowOfEntry> list) async {
    if (list.length == 1) {
      await pushRoute(
        context,
        ExternalTransactionPage(
          externalTransactionPk: list.single.transaction.externalTransactionPk,
        ),
      );
      return;
    }
    dynamic picked = await openBottomSheet(context, _BankRowsSheet(rows: list));
    if (picked is String && mounted) {
      await pushRoute(
        context,
        ExternalTransactionPage(externalTransactionPk: picked),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<ExternalRowOfEntry>>(
      stream: rows,
      builder: (context, snapshot) {
        List<ExternalRowOfEntry> list = snapshot.data ?? const [];
        if (list.isEmpty) return SizedBox.shrink();
        List<String> accountNames = [
          for (ExternalRowOfEntry row in list) row.account.name,
        ].toSet().toList();
        int kinds = list.fold(0, (bits, r) => bits | r.transaction.sourceKinds);
        return Padding(
          padding: const EdgeInsetsDirectional.symmetric(
            horizontal: 22,
            vertical: 5,
          ),
          child: Tappable(
            key: const ValueKey("external-transaction-chip"),
            color: Theme.of(
              context,
            ).colorScheme.secondaryContainer.withValues(alpha: 0.6),
            borderRadius: 15,
            onTap: () => open(list),
            child: Padding(
              padding: const EdgeInsetsDirectional.symmetric(
                horizontal: 14,
                vertical: 11,
              ),
              child: Row(
                children: [
                  Icon(
                    externalLinkIcon(),
                    size: 22,
                    color: Theme.of(context).colorScheme.secondary,
                  ),
                  SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        TextFont(
                          text: "external-chip-seen-by".tr(
                            args: [accountNames.join(", ")],
                          ),
                          fontSize: 15,
                          fontWeight: FontWeight.bold,
                          maxLines: 3,
                        ),
                        SizedBox(height: 3),
                        list.length > 1
                            ? TextFont(
                                key: const ValueKey("external-chip-count"),
                                text: "external-chip-bank-rows".tr(
                                  args: [list.length.toString()],
                                ),
                                fontSize: 13,
                                maxLines: 2,
                                textColor: externalSecondaryText(context),
                              )
                            : ExternalSourceBadges(sourceKinds: kinds),
                      ],
                    ),
                  ),
                  Icon(
                    externalIcon(
                      Icons.chevron_right_outlined,
                      Icons.chevron_right_rounded,
                    ),
                    color: Theme.of(context).colorScheme.secondary,
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

// The bank rows of an entry that several rows map to. A tap pops the row's key.
class _BankRowsSheet extends StatelessWidget {
  const _BankRowsSheet({required this.rows});

  final List<ExternalRowOfEntry> rows;

  @override
  Widget build(BuildContext context) {
    return PopupFramework(
      title: "external-chip-bank-rows".tr(args: [rows.length.toString()]),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (ExternalRowOfEntry row in rows)
            ExternalTransactionRow(
              key: ValueKey(
                "external-chip-row-" + row.transaction.externalTransactionPk,
              ),
              transaction: row.transaction,
              account: row.account,
              onTap: () =>
                  popRoute(context, row.transaction.externalTransactionPk),
            ),
          SizedBox(height: 10),
        ],
      ),
    );
  }
}
