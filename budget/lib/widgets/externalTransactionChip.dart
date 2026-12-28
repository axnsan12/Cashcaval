import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalAccountCards.dart';
import 'package:budget/pages/external/externalTransactionPage.dart';
import 'package:budget/pages/external/externalTransactionsPage.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/struct/compositeTransactions.dart'
    show CashcavalEntryRef, ResolvedEntry, resolveEntry;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/cleanSlates.dart' show slateOf;
import 'package:budget/struct/external/duePayments.dart';
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/statementFiles.dart' show lastStatementExtension;
import 'package:budget/struct/transactionLinks.dart' show mainTransaction, wholeCompositeKey;
import 'package:budget/widgets/bankRowPicker.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/linkChip.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:drift/drift.dart' show TableUpdateQuery;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The chip of a linked Cashcaval entry (EA-30): "Seen by Northbank card" with the badges of the sources
// that saw it, or "2 bank rows" when several bank rows map to the entry. A tap opens the external
// transaction, and a long press opens "Link Bank Rows" (bankRowPicker.dart) to change them. A composite shows the chip
// in its editor, never on its items. An entry that no bank row maps to, in a Cashcaval account with an external account,
// shows an outline instead, and a tap picks its bank rows. Picking rows for a pending entry marks it paid.

// A bank row linked to a Cashcaval entry, with its external account and the file type of the account's statements.
class ExternalRowOfEntry {
  const ExternalRowOfEntry(this.transaction, this.account, {this.statementExtension});
  final ExternalTransaction transaction;
  final ExternalAccount account;
  final String? statementExtension;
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
  Map<String, String?> extensions = {};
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
    if (account == null) continue;
    if (!extensions.containsKey(x.externalAccountFk)) {
      extensions[x.externalAccountFk] = await lastStatementExtension(db, x.externalAccountFk);
    }
    rows.add(ExternalRowOfEntry(x, account, statementExtension: extensions[x.externalAccountFk]));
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

// What the chip shows: the linked bank rows, or for an entry without any, the external account whose
// rows can be linked to it.
class _ChipData {
  const _ChipData(this.rows, {this.ghostAccount, this.entry, this.due});

  final List<ExternalRowOfEntry> rows;
  final ExternalAccount? ghostAccount;
  final ResolvedEntry? entry;
  // The entry's transaction while it waits to be paid.
  final Transaction? due;
}

Future<_ChipData> _loadChip(FinanceDatabase db, CashcavalEntryRef ref) async {
  List<ExternalRowOfEntry> rows = await externalRowsOfEntry(db, ref);
  if (rows.isNotEmpty) return _ChipData(rows);
  Transaction? due;
  Transaction? transaction = ref.compositePk != null
      ? await mainTransaction(db, wholeCompositeKey(ref.compositePk!))
      : await db.tryGetTransactionFromPk(ref.transactionPk!);
  if (transaction == null) return const _ChipData([]);
  // While a payment of today would belong to an earlier occurrence, no bank row can pay this one.
  if (isPendingEntry(transaction) && canPayOn(transaction, DateTime.now(), days: pickBankRowDays)) {
    due = transaction;
  }
  if (!transaction.paid && due == null) return const _ChipData([]);
  ResolvedEntry? entry = await resolveEntry(db, ref);
  if (entry == null) return const _ChipData([]);
  ExternalAccount? account = await db.externalAccountsDao.accountOfWallet(entry.walletPk);
  if (account == null) return const _ChipData([]);
  // Nothing from before the clean slate waits for a link, apart from a payment that is still due.
  if (due == null &&
      ((await slateOf(db, account.externalAccountPk))?.includes(entry.date) ?? false)) {
    return const _ChipData([]);
  }
  return _ChipData(const [], ghostAccount: account, entry: entry, due: due);
}

class ExternalTransactionChip extends StatefulWidget {
  const ExternalTransactionChip({required this.entry, this.beforePaying, super.key});

  final CashcavalEntryRef entry;
  // Runs before the bank rows that the user picked mark a pending entry paid. The page that edits the entry
  // saves and closes here, because its fields would write the unpaid entry back. Returns whether to go on.
  final Future<bool> Function()? beforePaying;

  @override
  State<ExternalTransactionChip> createState() =>
      _ExternalTransactionChipState();
}

class _ExternalTransactionChipState extends State<ExternalTransactionChip> {
  late Stream<_ChipData> rows = watch();

  Stream<_ChipData> watch() => watchExternalLinks(
    database,
    () => _loadChip(database, widget.entry),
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

  // Opens "Link Bank Rows" with the rows of the entry checked.
  Future<void> pickMore(ExternalAccount account) async {
    ResolvedEntry? entry = await resolveEntry(database, widget.entry);
    if (entry == null || !mounted) return;
    await pickBankRowsFor(context, widget.entry, account, entry);
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<_ChipData>(
      stream: rows,
      builder: (context, snapshot) {
        List<ExternalRowOfEntry> list = snapshot.data?.rows ?? const [];
        ExternalAccount? ghostAccount = snapshot.data?.ghostAccount;
        if (list.isEmpty && ghostAccount == null) return SizedBox.shrink();
        if (list.isEmpty) {
          return LinkChip(
            key: const ValueKey("external-transaction-ghost-chip"),
            linked: false,
            icon: externalLinkIcon(),
            title: "external-chip-ghost-title".tr(),
            description: "external-chip-ghost-description".tr(),
            onTap: () => pickBankRowsFor(
              context,
              widget.entry,
              ghostAccount!,
              snapshot.data!.entry!,
              due: snapshot.data!.due,
              beforePaying: widget.beforePaying,
            ),
          );
        }
        Set<String> accountNames = {for (ExternalRowOfEntry row in list) row.account.name};
        return LinkChip(
          key: const ValueKey("external-transaction-chip"),
          icon: externalLinkIcon(),
          title: "external-chip-seen-by".tr(args: [accountNames.join(", ")]),
          description: "external-chip-bank-rows".tr(args: [list.length.toString()]),
          badges: list.length > 1
              ? null
              : ExternalSourceBadges(
                  sourceKinds: list.single.transaction.sourceKinds,
                  statementExtension: list.single.statementExtension,
                ),
          onTap: () => open(list),
          onLongPress: () => pickMore(list.first.account),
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
              statementExtension: row.statementExtension,
              onTap: () =>
                  popRoute(context, row.transaction.externalTransactionPk),
            ),
          SizedBox(height: 10),
        ],
      ),
    );
  }
}
