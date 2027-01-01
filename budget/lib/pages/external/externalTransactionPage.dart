import 'dart:convert';

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/deleteExternalSheet.dart';
import 'package:budget/pages/external/externalAccountCards.dart'
    show ExternalButtonRow;
import 'package:budget/pages/external/externalTransactionsPage.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/pairActions.dart';
import 'package:budget/pages/external/reviewQueuePage.dart' show ExternalRowSuggestion;
import 'package:budget/pages/external/reviewActions.dart';
import 'package:budget/pages/external/splitSourcesSheet.dart';
import 'package:budget/pages/external/typedTransactionSheet.dart' show openEditExternal, useSourceValues;
import 'package:budget/pages/openTransaction.dart'
    show openCompositeEditor, openStoredTransaction;
import 'package:budget/pages/renameRules/editRenameRulePage.dart';
import 'package:budget/pages/renameRules/renameRuleLabels.dart';
import 'package:budget/struct/external/statementFiles.dart' show lastStatementExtension, statementExtensionOf;
import 'package:budget/struct/compositeTransactions.dart'
    show
        AllComposites,
        CashcavalEntryRef,
        ResolvedEntry,
        isMoneyFromAccount,
        itemsOf,
        loadAllComposites,
        purchasePrice,
        resolveEntry,
        resolvedTransaction;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/transactionCurrency.dart' show withoutTransactionCurrency;
import 'package:budget/struct/transactionLinks.dart' show mainTransaction, wholeCompositeKey;
import 'package:budget/widgets/accountText.dart';
import 'package:budget/widgets/transactionEntry/compositeRows.dart' show PayerLine;
import 'package:budget/struct/external/cancelledPairs.dart';
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/editExternal.dart';
import 'package:budget/struct/external/deletedRows.dart';
import 'package:budget/struct/external/editedValues.dart';
import 'package:budget/struct/external/linkState.dart' show AccountLinkState, loadLinkState, pendingAtBank, typedOnly;
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/matching.dart' show MatchReason;
import 'package:budget/struct/external/reviewQueue.dart' show ReviewEntry;
import 'package:budget/struct/external/reviewStore.dart';
import 'package:budget/struct/external/statementRates.dart';
import 'package:budget/struct/renameRules.dart' show looksLikePerson;
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/dropdownSelect.dart';
import 'package:budget/widgets/externalMatchCard.dart' show comparedEstimate, matchReasonWords;
import 'package:budget/widgets/externalTransactionChip.dart'
    show watchExternalLinks;
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/noResults.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/renameRulePrompt.dart' show openMerchantRuleEditor, renameMerchant;
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryTag.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Formats a date of an external transaction: "Nov 3, 18:42" when the time is known, "Nov 3"
// otherwise, with the year when it isn't this year's.
String externalDateText(DateTime date, {bool timeKnown = false}) {
  String day = getWordedDateShort(
    date,
    includeYear: date.year != DateTime.now().year,
    showTodayTomorrow: false,
  );
  return timeKnown ? day + ", " + getWordedTime(null, date) : day;
}

String externalStatusName(ExternalRowStatus status) => switch (status) {
  ExternalRowStatus.booked => "external-transaction-status-booked".tr(),
  ExternalRowStatus.pending => "external-transaction-status-pending".tr(),
  ExternalRowStatus.voided => "external-transaction-status-voided".tr(),
};

// The detail of one external transaction (EA-23): its merged values, one card per source row that saw
// it, with that row's own values and raw text, and the Cashcaval entry it is linked to. Values that
// disagree with the merged ones are marked on their card. The menu edits and ignores it.
class ExternalTransactionPage extends StatefulWidget {
  const ExternalTransactionPage({
    required this.externalTransactionPk,
    super.key,
  });

  final String externalTransactionPk;

  @override
  State<ExternalTransactionPage> createState() => _ExternalTransactionPageState();
}

class _ExternalTransactionPageState extends State<ExternalTransactionPage> {
  // An edited transaction can turn out to be another one of the list, which the page then goes on to show.
  late String pk = widget.externalTransactionPk;
  late Stream<ExternalTransaction?> stream = database.externalAccountsDao.watchTransaction(pk);

  void show(String other) {
    if (!mounted || other == pk) return;
    setState(() {
      pk = other;
      stream = database.externalAccountsDao.watchTransaction(pk);
    });
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<ExternalTransaction?>(
      stream: stream,
      builder: (context, snapshot) {
        ExternalTransaction? transaction = snapshot.data;
        if (transaction == null) {
          return PageFramework(
            title: "external-transaction-title".tr(),
            dragDownToDismiss: true,
            listWidgets: [
              if (snapshot.connectionState != ConnectionState.waiting)
                NoResults(message: "external-transaction-not-found".tr()),
            ],
          );
        }
        return _ExternalTransactionDetail(
          key: ValueKey(transaction.externalTransactionPk),
          transaction: transaction,
          onMoved: show,
        );
      },
    );
  }
}

// What the detail reads besides the transaction: the account and the sources by key.
class _DetailContext {
  const _DetailContext({required this.account, required this.sources});

  final ExternalAccount? account;
  final Map<String, ExternalSource> sources;
}

class _ExternalTransactionDetail extends StatefulWidget {
  const _ExternalTransactionDetail({required this.transaction, required this.onMoved, super.key});

  final ExternalTransaction transaction;
  // Called with the key of the external transaction that this one became part of.
  final void Function(String externalTransactionPk) onMoved;

  @override
  State<_ExternalTransactionDetail> createState() =>
      _ExternalTransactionDetailState();
}

class _ExternalTransactionDetailState
    extends State<_ExternalTransactionDetail> {
  ExternalAccountsDao get dao => database.externalAccountsDao;

  late final Future<_DetailContext> detailContext = loadContext();
  // The source rows with the imports that wrote them, for the statement badge and the file name.
  late final Stream<(List<ExternalSourceRow>, Map<String, ExternalImport>)>
  rows = dao
      .watchRowsOf(widget.transaction.externalTransactionPk)
      .asyncMap(
        (rows) async => (
          rows,
          await dao.importsByPk(
            rows.map((r) => r.externalImportFk).whereType<String>(),
          ),
        ),
      );

  // Loads what the menu offers and what the user edited, once for both and again after a change.
  Stream<_DetailMenu>? menuStream;

  Stream<_DetailMenu> menuOf(ExternalAccount account) =>
      menuStream ??= watchExternalLinks(database, () => loadMenu(account));

  Future<_DetailMenu> loadMenu(ExternalAccount account) async {
    String pk = widget.transaction.externalTransactionPk;
    ExternalMatchDecision? decision = await dao.decisionOf(pk);
    ExternalTransaction? x = await dao.getTransaction(pk);
    bool edited = !editedValuesOf(decision?.rejectedEntryRefs).isEmpty;
    AccountLinkState state = await loadLinkState(database, account);
    return _DetailMenu(
      ignored: decision?.kind == ExternalDecisionKind.ignored && !namesCounterpart(decision),
      deleted: isDeletedExternal(decision),
      inPair: await counterpartOf(database, pk) != null,
      canBePaired: x != null && await canBePaired(database, state, x),
      canBeSplit: (await dao.watchRowsOf(pk).first).length > 1,
      awaiting: state.isAwaiting(pk),
      values: edited ? await editableFrom(database, account, pk, decision) : null,
    );
  }

  Future<void> edit(ExternalAccount account) async {
    String? now = await openEditExternal(context, account, widget.transaction);
    if (now != null) widget.onMoved(now);
  }

  Future<_DetailContext> loadContext() async {
    String accountPk = widget.transaction.externalAccountFk;
    return _DetailContext(
      account: await dao.getAccount(accountPk),
      sources: {
        for (ExternalSource s in await dao.getSources(accountPk))
          s.externalSourcePk: s,
      },
    );
  }

  // Returns the import that wrote the transaction's statement row.
  ExternalImport? statementImportOf(
    (List<ExternalSourceRow>, Map<String, ExternalImport>)? loaded,
    Map<String, ExternalSource> sources,
  ) {
    for (ExternalSourceRow row in loaded?.$1 ?? const []) {
      if (sources[row.externalSourceFk]?.kind != ExternalSourceKind.statement)
        continue;
      ExternalImport? found = loaded!.$2[row.externalImportFk];
      if (found != null) return found;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<_DetailContext>(
      future: detailContext,
      builder: (context, loaded) {
        _DetailContext? details = loaded.data;
        return StreamBuilder<
          (List<ExternalSourceRow>, Map<String, ExternalImport>)
        >(
          stream: rows,
          builder: (context, snapshot) => StreamBuilder<_DetailMenu>(
            stream: details?.account == null ? null : menuOf(details!.account!),
            builder: (context, menu) => PageFramework(
              title: "external-transaction-title".tr(),
              dragDownToDismiss: true,
              horizontalPaddingConstrained: true,
              actions: [
                if (details?.account != null && menu.hasData && !menu.data!.deleted)
                  _DetailActions(
                    transaction: widget.transaction,
                    account: details!.account!,
                    menu: menu.data!,
                    onEdit: () => edit(details.account!),
                  ),
              ],
              listWidgets: details?.account == null
                  ? []
                  : [
                      ExternalMergedCard(
                        transaction: widget.transaction,
                        account: details!.account!,
                        statementExtension: statementExtensionOf(
                          statementImportOf(snapshot.data, details.sources),
                        ),
                        values: menu.data?.values,
                        deleted: menu.data?.deleted ?? false,
                        awaiting: menu.data?.awaiting ?? false,
                      ),
                      ExternalSectionHeader(title: "external-transaction-seen-by".tr()),
                      for (ExternalSourceRow row in snapshot.data?.$1 ?? const [])
                        ExternalSeenByCard(
                          key: ValueKey("seen-by-${row.externalSourceRowPk}"),
                          row: row,
                          transaction: widget.transaction,
                          account: details.account!,
                          kind: details.sources[row.externalSourceFk]?.kind,
                          statementImport:
                              snapshot.data?.$2[row.externalImportFk],
                          onEdit: () => edit(details.account!),
                        ),
                      ExternalInCashcavalSection(
                        transaction: widget.transaction,
                        account: details.account!,
                      ),
                      SizedBox(height: 20),
                    ],
            ),
          ),
        );
      },
    );
  }
}

// The merged values of an external transaction: the merchant and the amount, the original amount
// in another currency, the dates, the sources' badges, the status, that the statement doesn't list it yet, the raw text,
// and where the name comes from. A payment that only notifications or the user reported has no status, and a name that only
// the user typed comes from no merchant text.
class ExternalMergedCard extends StatelessWidget {
  const ExternalMergedCard({
    required this.transaction,
    required this.account,
    required this.statementExtension,
    this.values,
    this.deleted = false,
    this.awaiting = false,
    super.key,
  });

  final ExternalTransaction transaction;
  final ExternalAccount account;
  // Whether the user deleted it.
  final bool deleted;
  // The file type of the statement that listed it, for the statement badge.
  final String? statementExtension;

  // What it shows and what its sources say, when the user edited it.
  final EditableExternal? values;

  // Whether the last statement doesn't list it yet.
  final bool awaiting;

  @override
  Widget build(BuildContext context) {
    ExternalTransaction t = transaction;
    bool edited = values?.isEdited ?? false;
    bool typedName = edited && values!.edits.name != null;
    Color faint = getColor(context, "textLight");
    bool voided = t.status == ExternalRowStatus.voided || deleted;
    String name = externalTransactionName(t);
    String raw = (t.counterparty ?? "").trim();
    String dates = [
      externalDateText(t.eventDate, timeKnown: t.eventTimeKnown),
      if (t.bookingDate != null)
        "external-transaction-booked".tr(
          namedArgs: {"date": externalDateText(t.bookingDate!)},
        ),
      shadowAccountText(context, account),
    ].join(" · ");
    return ExternalCard(
      key: ValueKey("external-merged"),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ExternalAmountRow(
            leading: ExternalStruckText(
              text: name,
              struck: voided,
              fontSize: 19,
              fontWeight: FontWeight.bold,
              maxLines: 3,
            ),
            trailing: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                ExternalStruckText(
                  key: ValueKey("external-merged-amount"),
                  text: externalRowAmountText(context, t, account: account),
                  struck: voided,
                  fontSize: 19,
                  fontWeight: FontWeight.bold,
                  textAlign: TextAlign.end,
                  maxLines: 2,
                  textColor: externalRowAmountColor(context, t),
                ),
                if (t.amount != null &&
                    t.originalAmount != null &&
                    t.originalCurrency != null)
                  TextFont(
                    key: ValueKey("external-merged-original"),
                    text: externalOriginalAmountText(
                      context,
                      t.originalAmount!,
                      t.originalCurrency!,
                    ),
                    fontSize: 13,
                    textAlign: TextAlign.end,
                    maxLines: 2,
                    textColor: faint,
                  ),
              ],
            ),
          ),
          SizedBox(height: 4),
          AccountText(
            key: ValueKey("external-merged-dates"),
            text: dates,
            fontSize: 14,
            maxLines: 3,
            textColor: faint,
          ),
          SizedBox(height: 4),
          Wrap(
            runSpacing: 2,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              ExternalSourceBadges(
                sourceKinds: t.sourceKinds,
                statementExtension: statementExtension,
              ),
              if (edited)
                KeyedSubtree(
                  key: ValueKey("external-merged-edited"),
                  child: TransactionTag(
                    color: Theme.of(context).colorScheme.primary,
                    name: "external-edited".tr(),
                    margin: const EdgeInsetsDirectional.only(end: 4),
                  ),
                ),
              if (t.status != ExternalRowStatus.pending || pendingAtBank(t))
                KeyedSubtree(
                  key: ValueKey("external-merged-status"),
                  child: TransactionTag(
                    color: t.status == ExternalRowStatus.booked
                        ? getColor(context, "incomeAmount")
                        : Colors.grey,
                    name: externalStatusName(t.status),
                    margin: EdgeInsetsDirectional.zero,
                  ),
                ),
            ],
          ),
          if (awaiting) _NextStatement(transaction: t),
          // Without a rule, ExternalNameSource shows the raw text instead. A name that the user typed has none.
          if (raw.isNotEmpty && raw != name && (t.renameRuleFk != null || typedName))
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 6),
              child: TextFont(
                text: raw,
                fontSize: 13,
                maxLines: 3,
                textColor: faint,
              ),
            ),
          if ((t.note ?? "").trim().isNotEmpty)
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 4),
              child: TextFont(
                text: t.note!.trim(),
                fontSize: 13,
                maxLines: 5,
                textColor: faint,
              ),
            ),
          if (raw.isNotEmpty && !typedOnly(t) && !typedName)
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 8),
              child: ExternalNameSource(transaction: t),
            ),
        ],
      ),
    );
  }
}

// Says that the last statement doesn't list a payment yet, and by when the next one should (§7.7). Empty while nothing
// waits for it, such as before the clean slate. It watches the review queue, so it is only for a payment that awaits its
// statement.
class _NextStatement extends StatefulWidget {
  const _NextStatement({required this.transaction});

  final ExternalTransaction transaction;

  @override
  State<_NextStatement> createState() => _NextStatementState();
}

class _NextStatementState extends State<_NextStatement> {
  late final Stream<ReviewQueues> queues =
      ReviewStore.of(database).watch(accountPk: widget.transaction.externalAccountFk);

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<ReviewQueues>(
      stream: queues,
      initialData: ReviewStore.of(database).last(accountPk: widget.transaction.externalAccountFk),
      builder: (context, snapshot) {
        DateTime? next =
            snapshot.data?.queues.firstOrNull?.queue.nextStatementOf(widget.transaction.externalTransactionPk);
        if (next == null) return SizedBox.shrink();
        return Padding(
          padding: const EdgeInsetsDirectional.only(top: 6),
          child: TextFont(
            key: ValueKey("external-merged-next-statement"),
            text: "external-transaction-next-statement".tr(args: [externalDateText(next)]),
            fontSize: 13,
            maxLines: 3,
            textColor: getColor(context, "textLight"),
          ),
        );
      },
    );
  }
}

// Where the merchant's name comes from (RR-09): "Renamed by rule PATTERN → Name" with Edit Rule, or
// "Name from merchant text RAW" with Add a Rule. It follows the rules as they change.
class ExternalNameSource extends StatefulWidget {
  const ExternalNameSource({required this.transaction, super.key});

  final ExternalTransaction transaction;

  @override
  State<ExternalNameSource> createState() => _ExternalNameSourceState();
}

class _ExternalNameSourceState extends State<ExternalNameSource> {
  late final Stream<List<MerchantRenameRule>> rules =
      database.externalAccountsDao.watchRules();

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<MerchantRenameRule>>(
      stream: rules,
      builder: (context, snapshot) {
        if (!snapshot.hasData) return SizedBox.shrink();
        ExternalTransaction t = widget.transaction;
        MerchantRenameRule? rule = snapshot.data!
            .where((r) => r.merchantRenameRulePk == t.renameRuleFk)
            .firstOrNull;
        return Column(
          key: ValueKey("external-merged-rule"),
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            rule != null
                ? RenameRichText(
                    template: "external-transaction-rule-renamed".tr(),
                    parts: {
                      "pattern": patternSpan(wrappablePattern(rule.pattern)),
                      "name": boldSpan(rule.displayName),
                    },
                    fontSize: 13,
                  )
                : RenameRichText(
                    template: "external-transaction-rule-from-text".tr(),
                    parts: {
                      "raw": patternSpan((t.counterparty ?? "").trim()),
                    },
                    fontSize: 13,
                  ),
            RenameTextLink(
              key: ValueKey(
                rule != null ? "external-rule-edit" : "external-rule-add",
              ),
              label: rule != null
                  ? "external-transaction-rule-edit".tr()
                  : "external-transaction-rule-add".tr(),
              onTap: rule != null
                  ? () => pushRoute(
                      context,
                      EditRenameRulePage(rulePk: rule.merchantRenameRulePk),
                    )
                  : () => openMerchantRuleEditor(context, t, name: externalTransactionName(t)),
            ),
          ],
        );
      },
    );
  }
}

// One source row of an external transaction: its badge, dates, status and amount, the values that
// disagree with the merged ones, its raw text with the full payload behind Show Raw Data, and when
// it arrived. A row that the user inserted can be changed until a source reports the payment.
class ExternalSeenByCard extends StatefulWidget {
  const ExternalSeenByCard({
    required this.row,
    required this.transaction,
    required this.account,
    this.kind,
    this.statementImport,
    this.onEdit,
    super.key,
  });

  final ExternalSourceRow row;
  final ExternalTransaction transaction;
  final ExternalAccount account;
  // The kind of the row's source. Null when the source is gone.
  final ExternalSourceKind? kind;
  // The import that wrote a statement row, for its file type and name.
  final ExternalImport? statementImport;
  // Opens the form of a transaction that only the user reported. Null leaves Edit out.
  final VoidCallback? onEdit;

  @override
  State<ExternalSeenByCard> createState() => _ExternalSeenByCardState();
}

class _ExternalSeenByCardState extends State<ExternalSeenByCard> {
  bool showRaw = false;

  ExternalSourceRow get row => widget.row;
  ExternalTransaction get merged => widget.transaction;

  bool get amountDiffers =>
      row.amount != null &&
      merged.amount != null &&
      (row.amount! - merged.amount!).abs() >= 0.005;
  bool get dateDiffers => row.eventDate.justDay() != merged.eventDate.justDay();
  bool get typed => widget.kind == ExternalSourceKind.manual;
  // Neither a notification nor the user tells a payment's status, so their cards show none.
  bool get hasStatus => widget.kind != ExternalSourceKind.notification && !typed;
  bool get statusDiffers => hasStatus && row.status != merged.status;

  // The payload as indented JSON, or as it is when it isn't JSON.
  String get payload {
    String text = row.rawPayload ?? "";
    try {
      return const JsonEncoder.withIndent("  ").convert(jsonDecode(text));
    } catch (_) {
      return text;
    }
  }

  Widget textLink({required Key key, required String label, required VoidCallback onTap}) => Tappable(
        key: key,
        color: Colors.transparent,
        borderRadius: 8,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsetsDirectional.symmetric(vertical: 2),
          child: TextFont(
            text: label,
            fontSize: 13,
            fontWeight: FontWeight.bold,
            textColor: Theme.of(context).colorScheme.primary,
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    Color faint = getColor(context, "textLight");
    Color warning = getColor(context, "warningOrange");
    String dates = [
      externalDateText(row.eventDate, timeKnown: row.eventTimeKnown),
      if (row.bookingDate != null &&
          row.bookingDate!.justDay() != row.eventDate.justDay())
        "external-transaction-booked".tr(
          namedArgs: {"date": externalDateText(row.bookingDate!)},
        ),
      if (hasStatus && row.status != ExternalRowStatus.booked)
        externalStatusName(row.status),
    ].join(" · ");
    String raw = [
      row.counterparty,
      row.note,
    ].whereType<String>().where((text) => text.trim().isNotEmpty).join(" · ");
    String amount = row.amount != null
        ? externalAmountText(context, row.amount!, account: widget.account)
        : row.originalAmount != null && row.originalCurrency != null
        ? externalOriginalAmountText(
            context,
            row.originalAmount!,
            row.originalCurrency!,
          )
        : "–";
    List<String> differs = [
      if (amountDiffers) "external-transaction-amount-differs".tr(),
      if (dateDiffers) "external-transaction-date-differs".tr(),
      if (statusDiffers) "external-transaction-status-differs".tr(),
    ];
    String? fileName = widget.statementImport?.fileName;
    return ExternalCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ExternalAmountRow(
            leading: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (widget.kind != null)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(top: 2, end: 6),
                    child: ExternalSourceBadge(
                      kind: widget.kind!,
                      statementExtension: statementExtensionOf(
                        widget.statementImport,
                      ),
                    ),
                  ),
                Expanded(
                  child: TextFont(
                    text: dates,
                    fontSize: 14,
                    maxLines: 3,
                    textColor: dateDiffers || statusDiffers ? warning : null,
                  ),
                ),
              ],
            ),
            trailing: TextFont(
              key: ValueKey("seen-by-amount"),
              text: amount,
              fontSize: 15,
              fontWeight: FontWeight.bold,
              textAlign: TextAlign.end,
              maxLines: 2,
              textColor: amountDiffers ? warning : null,
            ),
          ),
          if (differs.isNotEmpty)
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 4),
              child: Wrap(
                key: ValueKey("seen-by-differs"),
                spacing: 4,
                runSpacing: 2,
                children: [
                  for (String label in differs)
                    TransactionTag(
                      color: warning,
                      name: label,
                      margin: EdgeInsetsDirectional.zero,
                    ),
                ],
              ),
            ),
          if (raw.isNotEmpty)
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 4),
              child: TextFont(
                text: raw,
                fontSize: 13,
                maxLines: 4,
                textColor: faint,
              ),
            ),
          if (showRaw && payload.isNotEmpty)
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 6),
              child: SelectableText(
                payload,
                key: ValueKey("seen-by-payload"),
                style: TextStyle(
                  fontFamily: "monospace",
                  fontSize: 12,
                  color: faint,
                ),
              ),
            ),
          SizedBox(height: 4),
          Wrap(
            spacing: 10,
            runSpacing: 2,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              TextFont(
                text:
                    (typed ? "external-transaction-inserted" : "external-transaction-arrived").tr(
                      namedArgs: {
                        "date": externalDateText(
                          row.firstSeen,
                          timeKnown: true,
                        ),
                      },
                    ) +
                    (fileName == null
                        ? ""
                        : " · " +
                              "external-transaction-from-file".tr(
                                namedArgs: {"file": fileName},
                              )),
                fontSize: 12,
                maxLines: 3,
                textColor: faint,
              ),
              if ((row.rawPayload ?? "").isNotEmpty)
                textLink(
                  key: ValueKey("seen-by-toggle-raw"),
                  label: showRaw
                      ? "external-transaction-hide-raw".tr()
                      : "external-transaction-show-raw".tr(),
                  onTap: () => setState(() => showRaw = !showRaw),
                ),
              if (typed && typedOnly(merged) && widget.onEdit != null)
                textLink(
                  key: ValueKey("seen-by-edit"),
                  label: "edit".tr(),
                  onTap: widget.onEdit!,
                ),
            ],
          ),
        ],
      ),
    );
  }
}

// What the In Cashcaval section shows about an external transaction.
class _InCashcaval {
  const _InCashcaval({
    this.decision,
    this.match,
    this.link,
    this.entry,
    this.transaction,
    this.items = const [],
    this.payers = const [],
    this.categories = const {},
    this.implausibleRate = false,
    this.fromPerson = false,
    this.counterpart,
    this.statementExtension,
  });

  final ExternalMatchDecision? decision;
  final ExternalMatch? match;
  final EffectiveLink? link;
  final ReviewEntry? entry;
  // The linked plain transaction.
  final Transaction? transaction;
  // The items of a linked composite, as lists show them.
  final List<Transaction> items;
  // For a purchase that several accounts paid, a row with what each of them paid and the key of its entry, its own account
  // first.
  final List<(Transaction, CashcavalEntryRef)> payers;
  final Map<String, TransactionCategory> categories;
  final bool implausibleRate;
  final bool fromPerson;
  // The refund that cancels a payment out, or the payment that a refund cancels out.
  final ExternalTransaction? counterpart;
  // The file type of the account's statements, for the badge of `counterpart`.
  final String? statementExtension;

  // A pair that no longer holds ignores nothing.
  bool get ignored =>
      decision?.kind == ExternalDecisionKind.ignored && !namesCounterpart(decision);
}

Future<_InCashcaval> _loadInCashcaval(FinanceDatabase db, ExternalTransaction x) async {
  String pk = x.externalTransactionPk;
  ExternalMatchDecision? decision = await db.externalAccountsDao.decisionOf(pk);
  ExternalMatch? match = await (db.select(db.externalMatches)
        ..where((m) => m.externalTransactionFk.equals(pk)))
      .getSingleOrNull();
  ExternalSourceRow? primary = await (db.select(db.externalSourceRows)
        ..where((r) => r.externalSourceRowPk.equals(x.primaryRowFk)))
      .getSingleOrNull();
  bool fromPerson = looksLikePerson(
    x.merchantKey ?? x.counterparty ?? "",
    counterparty: x.counterparty,
    kindHint: primary?.kindHint,
  );
  EffectiveLink? link = await linkOf(db, pk);
  if (link == null) {
    return _InCashcaval(
      counterpart: await counterpartOf(db, pk),
      statementExtension: await lastStatementExtension(db, x.externalAccountFk),
      decision: decision,
      match: match,
      fromPerson: fromPerson,
    );
  }
  ResolvedEntry? resolved = await resolveEntry(db, link.ref);
  List<Transaction> items = link.ref.compositePk == null ? const [] : await itemsOf(db, link.ref.compositePk!);
  double? price = purchasePrice(items);
  List<(Transaction, CashcavalEntryRef)> payers = [
    if (price != null && resolved!.total != 0)
      (
        withoutTransactionCurrency(items.first, amount: resolved.total).copyWith(income: false),
        link.ref,
      ),
    if (price != null)
      for (Transaction item in items)
        if (isMoneyFromAccount(item) && item.pairedTransactionFk != null)
          if (await db.tryGetTransactionFromPk(item.pairedTransactionFk!) case Transaction leg)
            (leg, CashcavalEntryRef(transactionPk: leg.transactionPk)),
  ];
  // The purchase stands there with its price, as in lists.
  if (price != null) {
    Transaction whole = (await mainTransaction(db, wholeCompositeKey(link.ref.compositePk!)))!;
    resolved = ResolvedEntry(
      date: resolved!.date,
      walletPk: resolved.walletPk,
      total: whole.amount,
      name: resolved.name,
      originalAmount: whole.originalAmount,
      originalCurrency: whole.originalCurrency,
      source: resolved.source,
    );
  }
  AllComposites composites = items.isEmpty ? const AllComposites.empty() : await loadAllComposites(db);
  Map<String, TransactionCategory> categories = {
    for (TransactionCategory c
        in await db.getAllCategories(includeSubCategories: true))
      c.categoryPk: c,
  };
  return _InCashcaval(
    decision: decision,
    match: match,
    link: link,
    entry: resolved == null ? null : ReviewEntry(ref: link.ref, resolved: resolved),
    payers: payers,
    transaction: link.ref.transactionPk == null
        ? null
        : await db.tryGetTransactionFromPk(link.ref.transactionPk!),
    items: [
      for (Transaction item in items)
        if (!composites.isNotItemized(item) && !(price != null && isMoneyFromAccount(item))) item,
    ],
    categories: categories,
    implausibleRate: await statementRateImplausible(db, x, link.ref),
    fromPerson: fromPerson,
  );
}

// The In Cashcaval section of the detail (EA-23): the linked entry, a transaction row or a composite's
// header with its items, and how it was linked, with Change and Unlink. A row without a link offers
// the actions of the review queue; an ignored row offers Stop Ignoring. For a payment and the refund that
// cancels it out, the section is about the other half (CP-04).
class ExternalInCashcavalSection extends StatefulWidget {
  const ExternalInCashcavalSection({
    required this.transaction,
    required this.account,
    super.key,
  });

  final ExternalTransaction transaction;
  final ExternalAccount account;

  @override
  State<ExternalInCashcavalSection> createState() => _ExternalInCashcavalSectionState();
}

class _ExternalInCashcavalSectionState extends State<ExternalInCashcavalSection> {
  late final Stream<_InCashcaval> state = watchExternalLinks(
    database,
    () => _loadInCashcaval(database, widget.transaction),
  );
  bool busy = false;

  ExternalTransaction get x => widget.transaction;
  ExternalAccount get account => widget.account;

  Future<void> act(Future<void> Function() action) async {
    if (busy) return;
    setState(() => busy = true);
    await runReviewAction(action);
    if (mounted) setState(() => busy = false);
  }

  // "Linked automatically: same amount, same day, names agree", "You linked it on Dec 3" or "You
  // added it on Dec 3".
  String howLinked(_InCashcaval data) {
    EffectiveLink link = data.link!;
    if (link.origin == LinkOrigin.automatic) {
      String words = matchReasonWords(
        MatchReason.decode(data.match?.reason),
        money: (amount) =>
            externalAmountText(context, amount, account: account, plus: false),
        estimate: comparedEstimate(context, data.match, data.entry),
        separator: ", ",
        capitalize: false,
      );
      return "external-transaction-linked-automatically".tr(args: [words]);
    }
    DateTime? when = data.decision?.dateTimeModified;
    String key = link.origin == LinkOrigin.created
        ? "external-transaction-you-added"
        : "external-transaction-you-linked";
    return when == null
        ? (key + "-undated").tr()
        : key.tr(args: [externalDateText(when)]);
  }

  Future<void> openEntry(_InCashcaval data, {String? itemPk}) async {
    if (data.link!.ref.compositePk != null) {
      await openCompositeEditor(context, data.link!.ref.compositePk!, itemPk: itemPk);
    } else if (data.transaction != null) {
      await openStoredTransaction(context, data.transaction!);
    }
  }

  Widget text(String value, {Key? key, Color? color}) => Padding(
    padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 4),
    child: TextFont(
      key: key,
      text: value,
      fontSize: 14,
      maxLines: 6,
      textColor: color ?? getColor(context, "textLight"),
    ),
  );

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<_InCashcaval>(
      stream: state,
      builder: (context, snapshot) {
        _InCashcaval? data = snapshot.data;
        String title = data?.counterpart == null
            ? "external-transaction-in-cashcaval"
            : (x.amount ?? 0) < 0
            ? "external-transaction-cancelled-out-by"
            : "external-transaction-cancels-out";
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ExternalSectionHeader(title: title.tr()),
            if (data != null) section(data),
          ],
        );
      },
    );
  }

  Widget section(_InCashcaval data) {
    if (data.counterpart != null) return pairSection(data, data.counterpart!);
    if (isDeletedExternal(data.decision)) return deletedSection(data);
    if (data.ignored) return ignoredSection(data);
    if (data.link == null || data.entry == null) return unlinkedSection(data);
    return linkedSection(data);
  }

  Widget pairSection(_InCashcaval data, ExternalTransaction other) {
    DateTime? when = data.decision?.dateTimeModified;
    return Column(
      key: const ValueKey("external-cancelled-pair"),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ExternalCard(
          child: PairedRow(
            key: const ValueKey("external-cancelled-pair-row"),
            transaction: other,
            account: account,
            statementExtension: data.statementExtension,
            details: [externalDateText(other.eventDate, timeKnown: other.eventTimeKnown)],
            onTap: () => pushRoute(
              context,
              ExternalTransactionPage(externalTransactionPk: other.externalTransactionPk),
            ),
          ),
        ),
        text(
          when == null
              ? "external-transaction-you-linked-pair-undated".tr()
              : "external-transaction-you-linked-pair".tr(args: [externalDateText(when)]),
        ),
        buttons([
          Button(
            key: const ValueKey("external-cancelled-pair-unlink"),
            label: "review-unlink".tr(),
            expandedLayout: true,
            disabled: busy,
            color: getColor(context, "lightDarkAccentHeavyLight"),
            textColor: getColor(context, "black"),
            onTap: () => act(() async {
              await unlinkPair(database, x.externalTransactionPk);
              reviewSnackbar(
                "review-unlinked".tr(),
                description: externalTransactionName(other),
              );
            }),
          ),
        ]),
      ],
    );
  }

  Widget ignoredSection(_InCashcaval data) {
    String? note = data.decision?.note;
    return Column(
      key: const ValueKey("external-in-cashcaval-ignored"),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        text(
          (note ?? "").trim().isEmpty
              ? "external-transaction-ignored".tr()
              : "external-transaction-ignored-because".tr(args: [note!.trim()]),
        ),
        buttons([
          Button(
            key: const ValueKey("external-in-cashcaval-unignore"),
            label: "external-transaction-stop-ignoring".tr(),
            expandedLayout: true,
            disabled: busy,
            onTap: () => act(() => unignoreExternal(database, x.externalTransactionPk)),
          ),
        ]),
      ],
    );
  }

  Widget deletedSection(_InCashcaval data) {
    return Column(
      key: const ValueKey("external-in-cashcaval-deleted"),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        text("external-transaction-deleted".tr(args: [externalDateText(deletedAtOf(data.decision)!)])),
        buttons([
          Button(
            key: const ValueKey("external-in-cashcaval-restore"),
            label: "restore".tr(),
            expandedLayout: true,
            disabled: busy,
            onTap: () => act(() => restoreExternals(context, [(x, account)])),
          ),
        ]),
      ],
    );
  }

  Widget unlinkedSection(_InCashcaval data) {
    return Column(
      key: const ValueKey("external-in-cashcaval-none"),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ExternalRowSuggestion(account: account, externalTransactionPk: x.externalTransactionPk),
        text("external-transaction-not-in-cashcaval".tr()),
        buttons([
          Button(
            key: const ValueKey("external-in-cashcaval-actions"),
            label: "external-transaction-add-or-link".tr(),
            expandedLayout: true,
            disabled: busy,
            onTap: () => act(
              () => openReviewRowActions(
                context,
                x,
                account,
                fromPerson: data.fromPerson,
                offerGoTo: false,
              ),
            ),
          ),
        ]),
      ],
    );
  }

  Widget linkedSection(_InCashcaval data) {
    ReviewEntry entry = data.entry!;
    Color secondary = getColor(context, "lightDarkAccentHeavyLight");
    return Column(
      key: const ValueKey("external-in-cashcaval-linked"),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ExternalCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ReviewEntryRow(
                key: const ValueKey("external-in-cashcaval-entry"),
                entry: entry,
                account: account,
                transaction: data.transaction,
                category: data.categories[data.transaction?.categoryFk],
                onTap: () => openEntry(data),
              ),
              for ((Transaction, CashcavalEntryRef) payer in data.payers)
                Padding(
                  key: ValueKey("external-in-cashcaval-payer-" + payer.$1.walletFk),
                  padding: const EdgeInsetsDirectional.only(start: 60, end: 4),
                  child: PayerLine(payer: payer.$1, entry: payer.$2),
                ),
              for (Transaction item in data.items)
                Padding(
                  padding: const EdgeInsetsDirectional.only(start: 20),
                  child: ReviewEntryRow(
                    key: ValueKey("external-in-cashcaval-item-" + item.transactionPk),
                    entry: ReviewEntry(
                      ref: CashcavalEntryRef(transactionPk: item.transactionPk),
                      resolved: resolvedTransaction(item),
                    ),
                    account: account,
                    transaction: item,
                    category: data.categories[item.categoryFk],
                    onTap: () => openEntry(data, itemPk: item.transactionPk),
                  ),
                ),
            ],
          ),
        ),
        text(howLinked(data), key: const ValueKey("external-in-cashcaval-how")),
        if (data.implausibleRate)
          text(
            "review-implausible-rate".tr(),
            key: const ValueKey("external-in-cashcaval-rate-note"),
            color: getColor(context, "warningOrange"),
          ),
        buttons([
          Button(
            key: const ValueKey("external-in-cashcaval-change"),
            label: "change".tr(),
            expandedLayout: true,
            disabled: busy,
            color: secondary,
            textColor: getColor(context, "black"),
            onTap: () => act(
              () => reviewLinkToExisting(
                context,
                x,
                account,
                replacing: data.link!.ref,
              ),
            ),
          ),
          Button(
            key: const ValueKey("external-in-cashcaval-unlink"),
            label: "review-unlink".tr(),
            expandedLayout: true,
            disabled: busy,
            color: secondary,
            textColor: getColor(context, "black"),
            onTap: () => act(() async {
              await unlinkExternal(database, x.externalTransactionPk);
              reviewSnackbar("review-unlinked".tr(), description: entry.resolved.name);
            }),
          ),
        ]),
      ],
    );
  }

  Widget buttons(List<Widget> children) => Padding(
    padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 6),
    child: ExternalButtonRow(children: children),
  );
}

// What the menu of the detail offers.
class _DetailMenu {
  const _DetailMenu({
    required this.ignored,
    required this.deleted,
    required this.inPair,
    required this.canBePaired,
    required this.canBeSplit,
    required this.awaiting,
    this.values,
  });
  // What it shows and what its sources say. Null when the user edited nothing.
  final EditableExternal? values;
  final bool ignored;
  // Whether the user deleted it. It then has no menu, only Restore.
  final bool deleted;
  final bool inPair;
  final bool canBePaired;
  // Whether several source rows belong to it.
  final bool canBeSplit;
  // Whether the last statement doesn't list it yet.
  final bool awaiting;
}

// The actions of the detail: Edit, Rename merchant, linking a payment and its refund, Split sources, Ignore or Stop
// ignoring, and Delete. Use Source Values is there for a payment that the user can't edit any more, because the bank
// connection reported it, and that still has the name or the note that they typed.
class _DetailActions extends StatefulWidget {
  const _DetailActions({
    required this.transaction,
    required this.account,
    required this.menu,
    required this.onEdit,
  });

  final ExternalTransaction transaction;
  final ExternalAccount account;
  final _DetailMenu menu;
  final VoidCallback onEdit;

  @override
  State<_DetailActions> createState() => _DetailActionsState();
}

class _DetailActionsState extends State<_DetailActions> {
  String get pk => widget.transaction.externalTransactionPk;

  // Closes the page once its transaction is gone. This widget can go before that, because the page then has
  // nothing to show.
  Future<void> delete() async {
    NavigatorState navigator = Navigator.of(context);
    ModalRoute<Object?>? page = ModalRoute.of(context);
    bool deleted = await openDeleteExternals(context, [(widget.transaction, widget.account)]);
    if (deleted && navigator.mounted && (page?.isCurrent ?? false)) navigator.pop();
  }

  @override
  Widget build(BuildContext context) {
    _DetailMenu menu = widget.menu;
    bool ignored = menu.ignored;
    return CustomPopupMenuButton(
      items: [
        if (canEditExternal(widget.transaction))
          DropdownItemMenu(
            id: "edit",
            label: "edit".tr(),
            icon: externalIcon(Icons.edit_outlined, Icons.edit_rounded),
            action: widget.onEdit,
          ),
        // A name that the user typed is no merchant's.
        if (!typedOnly(widget.transaction) && menu.values?.edits.name == null)
          DropdownItemMenu(
            id: "rename",
            label: "rename-prompt-rename-merchant".tr(),
            icon: externalIcon(
              Icons.drive_file_rename_outline_outlined,
              Icons.drive_file_rename_outline_rounded,
            ),
            action: () => renameMerchant(this.context, externalTransactionPk: pk),
          ),
        if (menu.canBePaired)
          DropdownItemMenu(
            id: "pair",
            label: ((widget.transaction.amount ?? 0) < 0
                    ? "review-action-pair-refund"
                    : "review-action-pair-payment")
                .tr(),
            icon: pairIcon(),
            action: () => runReviewAction(
              () => reviewPickPair(this.context, widget.transaction, widget.account),
            ),
          ),
        if (menu.canBeSplit)
          DropdownItemMenu(
            id: "split",
            label: "review-split-sources".tr(),
            icon: splitSourcesIcon(),
            action: () => runReviewAction(
              () => openSplitSources(this.context, widget.transaction, widget.account),
            ),
          ),
        if (!canEditExternal(widget.transaction) && (menu.values?.isEdited ?? false))
          DropdownItemMenu(
            id: "use-source",
            label: "external-edit-use-source".tr(),
            icon: externalIcon(Icons.undo_outlined, Icons.undo_rounded),
            action: () => runReviewAction(() => useSourceValues(widget.account, pk)),
          ),
        // Unlink takes a pair apart, and the row can be ignored after it.
        if (!menu.inPair)
          DropdownItemMenu(
            id: "ignore",
            label: ignored ? "external-transaction-stop-ignoring".tr() : "review-ignore".tr(),
            icon: ignored
                ? externalIcon(Icons.visibility_outlined, Icons.visibility_rounded)
                : externalIcon(Icons.visibility_off_outlined, Icons.visibility_off_rounded),
            action: () => runReviewAction(
              () => ignored
                  ? unignoreExternal(database, pk)
                  : reviewIgnore(this.context, widget.transaction, widget.account),
            ),
          ),
        DropdownItemMenu(
          id: "delete",
          label: "delete".tr(),
          icon: externalIcon(Icons.delete_outlined, Icons.delete_rounded),
          action: () => runReviewAction(delete),
        ),
      ],
    );
  }
}
