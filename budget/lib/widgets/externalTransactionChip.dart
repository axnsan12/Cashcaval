import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalAccountCards.dart';
import 'package:budget/pages/external/externalTransactionPage.dart';
import 'package:budget/pages/external/externalTransactionsPage.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/reviewActions.dart' show reviewLinkRows, runReviewAction;
import 'package:budget/pages/external/reviewQueuePage.dart' show ReviewUnmatchedRow;
import 'package:budget/colors.dart';
import 'package:budget/struct/compositeTransactions.dart'
    show CashcavalEntryRef, ResolvedEntry, resolveEntry;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/cleanSlates.dart' show slateOf;
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/struct/transactionLinks.dart' show mainTransaction, wholeCompositeKey;
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:drift/drift.dart' show TableUpdateQuery;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The chip of a linked Cashcaval entry (EA-30): "Seen by Northbank card" with the badges of the sources
// that saw it, or "2 bank rows" when several bank rows map to the entry. A tap opens the external
// transaction. A composite shows the chip in its editor, never on its items. An entry that no bank
// row maps to, in a Cashcaval account with an external account, shows a faded chip instead: a tap
// picks the bank rows to link to it, the other way round from the review queue. Picking rows for a
// pending entry marks it paid.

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
  // No bank row can be near enough yet when the due date is further ahead than the picker looks.
  if (isPendingEntry(transaction) &&
      transaction.dateCreated.isBefore(DateTime.now().add(const Duration(days: pickBankRowDays)))) {
    due = transaction;
  }
  if (!transaction.paid && due == null) return const _ChipData([]);
  ResolvedEntry? entry = await resolveEntry(db, ref);
  if (entry == null) return const _ChipData([]);
  ExternalAccount? account = await db.externalAccountsDao.accountOfWallet(entry.walletPk);
  if (account == null) return const _ChipData([]);
  // Nothing from before the clean slate waits for a link.
  if ((await slateOf(db, account.externalAccountPk))?.includes(entry.date) ?? false) {
    return const _ChipData([]);
  }
  return _ChipData(const [], ghostAccount: account, entry: entry, due: due);
}

// The days around an entry whose bank rows the picker offers.
const int pickBankRowDays = 31;

// Returns the account's bank rows that no Cashcaval entry has, within 31 days of `entry`: rows of the
// same amount first, then the nearest days. With `income`, only the rows that go that way.
Future<List<ReviewRow>> unlinkedRowsNear(
  FinanceDatabase db,
  ExternalAccount account,
  ResolvedEntry entry, {
  bool? income,
}) async {
  ReviewQueue queue = await loadReviewQueue(db, account);
  Map<String, ReviewRow> rows = {
    for (SuggestionCard card in queue.suggested)
      for (ReviewRow r in card.rows) r.pk: r,
    for (ReviewRow r in queue.unmatched) r.pk: r,
  };
  DateTime day = entry.date.justDay();
  int gap(ReviewRow r) => r.x.eventDate.justDay().difference(day).inDays.abs();
  bool sameCurrency(ReviewRow r) =>
      entry.originalCurrency != null && r.x.originalCurrency?.toLowerCase() == entry.originalCurrency;
  bool same(ReviewRow r) => sameCurrency(r)
      ? ((r.x.originalAmount ?? 0) - entry.originalAmount!).abs() < 0.005
      : r.x.amount != null && (r.amount - entry.total).abs() < 0.005;
  return [
    for (ReviewRow r in rows.values)
      if ((r.x.amount != null || sameCurrency(r)) &&
          gap(r) <= pickBankRowDays &&
          (income == null || (r.x.amount ?? r.x.originalAmount ?? 0) > 0 == income))
        r,
  ]..sort((a, b) {
      int bySame = (same(a) ? 0 : 1).compareTo(same(b) ? 0 : 1);
      if (bySame != 0) return bySame;
      int byGap = gap(a).compareTo(gap(b));
      return byGap != 0 ? byGap : a.pk.compareTo(b.pk);
    });
}

// Opens the picker of bank rows for an entry that none maps to, and links the rows the user picks:
// one as a link, several as a group. Rows for an entry that is still `due` mark it paid, after
// `beforePaying`, which returns whether to go on. They fit the stored entry, so an entry that
// `beforePaying` moved to another account or turned around isn't paid.
Future<void> pickBankRowsFor(
  BuildContext context,
  CashcavalEntryRef ref,
  ExternalAccount account,
  ResolvedEntry entry, {
  Transaction? due,
  Future<bool> Function()? beforePaying,
}) async {
  // Money that goes the other way can't pay the entry.
  List<ReviewRow> rows = await unlinkedRowsNear(database, account, entry, income: due?.income);
  if (!context.mounted) return;
  dynamic picked = await openBottomSheet(
    context,
    fullSnap: true,
    _PickBankRowsSheet(account: account, entry: entry, rows: rows, pending: due != null),
  );
  if (picked is! List<String> || picked.isEmpty) return;
  if (due != null && beforePaying != null && !await beforePaying()) return;
  await runReviewAction(
      () => reviewLinkRows(picked, ref, name: entry.name, asPayment: due != null));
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

  // The faded chip of an entry that no bank row maps to: a tap picks the rows to link.
  Widget ghost(ExternalAccount account, ResolvedEntry entry, Transaction? due) {
    Color faint = externalSecondaryText(context);
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 22, vertical: 5),
      child: Tappable(
        key: const ValueKey("external-transaction-ghost-chip"),
        color: Colors.transparent,
        borderRadius: 15,
        onTap: () => pickBankRowsFor(
          context,
          widget.entry,
          account,
          entry,
          due: due,
          beforePaying: widget.beforePaying,
        ),
        child: Container(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 14, vertical: 11),
          decoration: BoxDecoration(
            border: Border.all(
              color: Theme.of(context).colorScheme.secondary.withValues(alpha: 0.35),
              width: 1.2,
            ),
            borderRadius: BorderRadius.circular(15),
          ),
          child: Row(
            children: [
              Icon(
                externalLinkIcon(),
                size: 22,
                color: Theme.of(context).colorScheme.secondary.withValues(alpha: 0.5),
              ),
              SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextFont(
                      text: "external-chip-ghost-title".tr(),
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                      maxLines: 3,
                      textColor: faint,
                    ),
                    SizedBox(height: 3),
                    TextFont(
                      text: "external-chip-ghost-description".tr(),
                      fontSize: 13,
                      maxLines: 3,
                      textColor: faint,
                    ),
                  ],
                ),
              ),
              Icon(
                externalIcon(Icons.add_link_outlined, Icons.add_link_rounded),
                color: Theme.of(context).colorScheme.secondary.withValues(alpha: 0.6),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<_ChipData>(
      stream: rows,
      builder: (context, snapshot) {
        List<ExternalRowOfEntry> list = snapshot.data?.rows ?? const [];
        ExternalAccount? ghostAccount = snapshot.data?.ghostAccount;
        if (list.isEmpty && ghostAccount != null) {
          return ghost(ghostAccount, snapshot.data!.entry!, snapshot.data!.due);
        }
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

// The picker of bank rows for an entry: the account's rows that no entry has, near the entry's date,
// with checkboxes. Shows the total of the picked rows against the entry's, and pops their keys.
class _PickBankRowsSheet extends StatefulWidget {
  const _PickBankRowsSheet({
    required this.account,
    required this.entry,
    required this.rows,
    required this.pending,
  });

  final ExternalAccount account;
  final ResolvedEntry entry;
  final List<ReviewRow> rows;
  final bool pending;

  @override
  State<_PickBankRowsSheet> createState() => _PickBankRowsSheetState();
}

class _PickBankRowsSheetState extends State<_PickBankRowsSheet> {
  // In the order the user picked them.
  final List<String> picked = [];

  void toggle(String pk) => setState(() {
        if (!picked.remove(pk)) picked.add(pk);
      });

  @override
  Widget build(BuildContext context) {
    ExternalAccount account = widget.account;
    ResolvedEntry entry = widget.entry;
    double sum = [
      for (ReviewRow r in widget.rows)
        if (picked.contains(r.pk)) r.amount,
    ].fold(0.0, (a, b) => a + b);
    bool adds = (sum - entry.total).abs() < 0.005;
    String day = externalDateText(entry.date);
    return PopupFramework(
      title: "external-pick-title".tr(),
      subtitle: [
        [
          entry.title,
          widget.pending ? "review-due".tr(args: [day]) : day,
          externalAmountText(context, entry.total, account: account),
        ].join(" · "),
        if (widget.pending) "external-pick-marks-paid".tr(),
      ].join("\n"),
      hasPadding: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.rows.isEmpty)
            Padding(
              padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 8),
              child: TextFont(
                key: const ValueKey("external-pick-none"),
                text: "external-pick-none".tr(args: [account.name]),
                fontSize: 15,
                maxLines: 4,
                textColor: externalSecondaryText(context),
              ),
            ),
          for (ReviewRow r in widget.rows)
            ReviewUnmatchedRow(
              key: ValueKey("external-pick-row-" + r.pk),
              row: r,
              account: account,
              selected: picked.contains(r.pk),
              checkbox: true,
              onToggle: () => toggle(r.pk),
              onTap: () => toggle(r.pk),
            ),
          if (picked.isNotEmpty) ...[
            SizedBox(height: 8),
            Padding(
              padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
              child: TextFont(
                key: const ValueKey("external-pick-sum"),
                text: "external-pick-sum".tr(args: [
                  externalAmountText(context, sum, account: account),
                  externalAmountText(context, entry.total, account: account),
                ]),
                fontSize: 14,
                maxLines: 3,
                textColor: adds
                    ? getColor(context, "incomeAmount")
                    : getColor(context, "warningOrange"),
              ),
            ),
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(18, 10, 18, 0),
              child: Button(
                key: const ValueKey("external-pick-link"),
                label: widget.pending
                    ? "external-pick-mark-paid".tr()
                    : picked.length == 1
                    ? "external-pick-link-one".tr()
                    : "external-pick-link-many".tr(args: [picked.length.toString()]),
                expandedLayout: true,
                onTap: () => popRoute(context, [...picked]),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
