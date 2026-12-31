import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalAccountCards.dart';
import 'package:budget/pages/external/externalTransactionPage.dart';
import 'package:budget/pages/external/externalTransactionsPage.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/reviewActions.dart' show reviewPickOne;
import 'package:budget/struct/compositeTransactions.dart'
    show CashcavalEntryRef, ResolvedEntry, itemOfLeg, resolveEntry;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/bankChoice.dart' show BankChoice;
import 'package:budget/struct/external/cleanSlates.dart' show slateOf;
import 'package:budget/struct/external/duePayments.dart';
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/statementFiles.dart' show lastStatementExtension;
import 'package:budget/struct/transactionLinks.dart' show storedTransaction, wholeCompositeKey;
import 'package:budget/widgets/accountText.dart';
import 'package:budget/widgets/bankRowPicker.dart';
import 'package:budget/widgets/linkChip.dart';
import 'package:drift/drift.dart' show TableUpdateQuery;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// The bank box of a transaction (EA-30): "Linked to Bank" with the badges of the sources that saw it, or
// "2 bank transactions" when several belong to it. A tap opens "Link Bank Transactions" (bankRowPicker.dart), where the
// linked ones are checked, and a long press opens the bank transaction. A composite has the box on its page, and the other
// side of a transfer item has one of its own (legBankBox.dart). Without a bank transaction the box is an outline, in an
// account with an external account. Linking a pending entry marks it paid.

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

// What the box shows: the linked bank rows, or for an entry without any, the external account whose
// rows can be linked to it.
class BankBoxData {
  const BankBoxData(this.rows, {this.emptyFor, this.entry, this.due, this.expected = true, this.waitsForWhole = false});

  final List<ExternalRowOfEntry> rows;
  // The external account of an entry without bank rows.
  final ExternalAccount? emptyFor;
  final ResolvedEntry? entry;
  // The entry's transaction while it waits to be paid.
  final Transaction? due;
  // Whether a bank row should come for the entry. An empty box stands on the page only then, and otherwise under More
  // Options.
  final bool expected;
  // Whether the entry is the other side of a transfer item, in a composite that waits to be paid. A bank row can't pay it
  // alone, so nothing can be linked to it until then.
  final bool waitsForWhole;
}

Future<BankBoxData> loadBankBox(FinanceDatabase db, CashcavalEntryRef ref) async {
  List<ExternalRowOfEntry> rows = await externalRowsOfEntry(db, ref);
  Transaction? due;
  Transaction? transaction = ref.compositePk != null
      ? await storedTransaction(db, wholeCompositeKey(ref.compositePk!))
      : await db.tryGetTransactionFromPk(ref.transactionPk!);
  bool waitsForWhole = transaction != null &&
      ref.compositePk == null &&
      isPendingEntry(transaction) &&
      await itemOfLeg(db, transaction.transactionPk) != null;
  if (rows.isNotEmpty) return BankBoxData(rows, waitsForWhole: waitsForWhole);
  if (transaction == null || waitsForWhole) return const BankBoxData([]);
  // While a payment of today would belong to an earlier occurrence, no bank row can pay this one.
  if (isPendingEntry(transaction) && canPayOn(transaction, DateTime.now(), days: pickBankRowDays)) {
    due = transaction;
  }
  if (!transaction.paid && due == null) return const BankBoxData([]);
  ResolvedEntry? entry = await resolveEntry(db, ref);
  if (entry == null) return const BankBoxData([]);
  ExternalAccount? account = await db.externalAccountsDao.accountOfWallet(entry.walletPk);
  if (account == null) return const BankBoxData([]);
  // Nothing from before the clean slate waits for a link, apart from a payment that is still due.
  bool before = due == null &&
      ((await slateOf(db, account.externalAccountPk))?.includes(entry.date) ?? false);
  return BankBoxData(const [], emptyFor: account, entry: entry, due: due, expected: !before);
}

// The box of a saved transaction. It links at once, whatever the page still has to save.
class ExternalTransactionChip extends StatefulWidget {
  const ExternalTransactionChip({
    required this.entry,
    this.inMoreOptions = false,
    this.edited,
    this.beforePaying,
    this.initial,
    this.namesAccount = false,
    this.margin = 22,
    super.key,
  });

  final CashcavalEntryRef entry;
  // What the box shows until it has read the database itself.
  final BankBoxData? initial;
  // Whether the box names its Cashcaval account, where several accounts have a box.
  final bool namesAccount;
  final double margin;
  // The page has the box in two places, and one of the two shows it: a linked one and one that a bank row should come for
  // stand on the page, and an empty one from before the clean slate stands under More Options.
  final bool inMoreOptions;
  // Returns the entry as its page has it now, with changes that aren't saved. The picker compares the rows with that.
  final ResolvedEntry? Function()? edited;
  // Runs before the bank rows that the user picked mark a pending entry paid. The page that edits the entry
  // saves and closes here, because its fields would write the unpaid entry back. Returns the entry as it is saved, or
  // null to stop.
  final Future<CashcavalEntryRef?> Function()? beforePaying;

  @override
  State<ExternalTransactionChip> createState() =>
      _ExternalTransactionChipState();
}

class _ExternalTransactionChipState extends State<ExternalTransactionChip> {
  late Stream<BankBoxData> rows = watch();

  Stream<BankBoxData> watch() => watchExternalLinks(
    database,
    () => loadBankBox(database, widget.entry),
  );

  @override
  void didUpdateWidget(ExternalTransactionChip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entry != widget.entry) rows = watch();
  }

  // Opens "Link Bank Transactions", with the rows of the entry checked.
  Future<void> pick(ExternalAccount account, {Transaction? due}) async {
    ResolvedEntry? entry = widget.edited?.call() ?? await resolveEntry(database, widget.entry);
    if (entry == null || !mounted) return;
    await pickBankRowsFor(
      context,
      widget.entry,
      account,
      entry,
      due: due,
      beforePaying: widget.beforePaying,
    );
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<BankBoxData>(
      stream: rows,
      initialData: widget.initial,
      builder: (context, snapshot) {
        BankBoxData? data = snapshot.data;
        bool empty = data == null || data.rows.isEmpty;
        if (data == null || empty && data.emptyFor == null) return SizedBox.shrink();
        if ((empty && !data.expected) != widget.inMoreOptions) return SizedBox.shrink();
        ExternalAccount account = empty ? data.emptyFor! : data.rows.first.account;
        TransactionWallet? wallet =
            widget.namesAccount ? Provider.of<AllWallets>(context).indexedByPk[account.walletFk] : null;
        String? named = wallet == null ? null : accountName(wallet);
        if (empty) {
          return EmptyBankBox(
            account: named,
            margin: widget.margin,
            onTap: () => pick(data.emptyFor!, due: data.due),
          );
        }
        void open() => openBankRowOf(context, data.rows);
        return LinkedBankBox(
          rows: data.rows,
          account: named,
          margin: widget.margin,
          onTap: data.waitsForWhole ? open : () => pick(data.rows.first.account),
          onLongPress: open,
        );
      },
    );
  }
}

// The box of a transaction that isn't saved yet: what the user chose for it, or under More Options an empty one.
class UnsavedBankChip extends StatefulWidget {
  const UnsavedBankChip({
    required this.walletPk,
    required this.choice,
    required this.inMoreOptions,
    required this.marksPaid,
    required this.onChoose,
    super.key,
  });

  final String walletPk;
  final BankChoice? choice;
  final bool inMoreOptions;
  // Whether the save pays the transaction with the bank transactions.
  final bool marksPaid;
  final void Function(ExternalAccount account) onChoose;

  @override
  State<UnsavedBankChip> createState() => _UnsavedBankChipState();
}

class _UnsavedBankChipState extends State<UnsavedBankChip> {
  late Stream<ExternalAccount?> account = watch();

  Stream<ExternalAccount?> watch() => database.externalAccountsDao.watchAccountOfWallet(widget.walletPk);

  @override
  void didUpdateWidget(UnsavedBankChip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.walletPk != widget.walletPk) account = watch();
  }

  @override
  Widget build(BuildContext context) {
    BankChoice? choice = widget.choice;
    if ((choice == null) != widget.inMoreOptions) return SizedBox.shrink();
    if (choice != null) {
      List<ExternalRowOfEntry> rows = [
        for (ExternalTransaction x in choice.rows)
          ExternalRowOfEntry(x, choice.account, statementExtension: choice.statementExtension),
      ];
      return LinkedBankBox(
        rows: rows,
        description: widget.marksPaid ? "external-chosen-pays".tr() : null,
        onTap: () => widget.onChoose(choice.account),
        onLongPress: () => openBankRowOf(context, rows),
      );
    }
    return StreamBuilder<ExternalAccount?>(
      stream: account,
      builder: (context, snapshot) => snapshot.data == null
          ? SizedBox.shrink()
          : EmptyBankBox(onTap: () => widget.onChoose(snapshot.data!)),
    );
  }
}

class EmptyBankBox extends StatelessWidget {
  const EmptyBankBox({required this.onTap, this.account, this.margin = 22, super.key});
  final String? account;
  final double margin;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => LinkChip(
        key: const ValueKey("external-transaction-ghost-chip"),
        linked: false,
        icon: externalLinkIcon(),
        title: "external-chip-ghost-title".tr(),
        account: account,
        description: "tap-to-choose".tr(),
        margin: margin,
        onTap: onTap,
      );
}

class LinkedBankBox extends StatelessWidget {
  const LinkedBankBox({
    required this.rows,
    required this.onTap,
    required this.onLongPress,
    this.account,
    this.description,
    this.margin = 22,
    super.key,
  });
  final List<ExternalRowOfEntry> rows;
  final String? account;
  final double margin;
  // Takes the place of the badges and of the number of bank rows.
  final String? description;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    // Rows of several accounts name them. The page shows the only one already.
    Set<String> accountNames = {for (ExternalRowOfEntry row in rows) shadowAccountName(context, row.account)};
    return LinkChip(
      key: const ValueKey("external-transaction-chip"),
      icon: externalLinkIcon(),
      title: "external-chip-linked".tr(),
      description: description ??
          [
            "external-chip-bank-rows".tr(args: [rows.length.toString()]),
            if (accountNames.length > 1) accountNames.join(", "),
          ].join(" · "),
      badges: description != null || rows.length > 1
          ? null
          : ExternalSourceBadges(
              sourceKinds: rows.single.transaction.sourceKinds,
              statementExtension: rows.single.statementExtension,
            ),
      account: account,
      margin: margin,
      onTap: onTap,
      onLongPress: onLongPress,
    );
  }
}

// Opens the bank transaction of an entry, and asks which one when several belong to it.
Future<void> openBankRowOf(BuildContext context, List<ExternalRowOfEntry> rows) async {
  String? picked = rows.length == 1
      ? rows.single.transaction.externalTransactionPk
      : await reviewPickOne<String>(
          context,
          "external-chip-open-title".tr(),
          [
            for (ExternalRowOfEntry row in rows)
              (
                row.transaction.externalTransactionPk,
                (onTap) => ExternalTransactionRow(
                      key: ValueKey("external-chip-row-" + row.transaction.externalTransactionPk),
                      inSheet: true,
                      transaction: row.transaction,
                      account: row.account,
                      statementExtension: row.statementExtension,
                      onTap: onTap,
                    ),
              ),
          ],
          padded: false,
        );
  if (picked == null || !context.mounted) return;
  await pushRoute(context, ExternalTransactionPage(externalTransactionPk: picked));
}
