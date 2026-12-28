import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalTransactionPage.dart' show externalDateText;
import 'package:budget/pages/external/externalTransactionsPage.dart' show externalTransactionName;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/aiReconcileFlow.dart';
import 'package:budget/pages/external/reviewActions.dart';
import 'package:budget/pages/external/reviewQueuePage.dart' show ReviewQueuePage;
import 'package:budget/pages/promptPreviewPage.dart' show aiSecondaryText;
import 'package:budget/struct/ai/aiSettings.dart' show aiModelLabel;
import 'package:budget/struct/compositeTransactions.dart'
    show CashcavalEntryRef, ResolvedEntry, entryRefOf, resolveEntry, resolvedTransaction;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/aiReconcile.dart';
import 'package:budget/struct/external/aiSuggestionActions.dart';
import 'package:budget/struct/external/aiSuggestionStore.dart';
import 'package:budget/struct/external/decisions.dart' show addRefundAndLink;
import 'package:budget/struct/external/linkState.dart' show existingEntryKeys, linkedEntryKeys;
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/reconcilePairs.dart';
import 'package:budget/struct/external/reviewQueue.dart' show ReviewEntry;
import 'package:budget/struct/transactionLinks.dart' show isWholeComposite, mainTransactions;
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Gemini's suggestions for one external account (EA-46, docs/features/external-accounts.md §5.6): what
// explains the balance difference, and a card for each combination of rows that Gemini is sure enough
// of. A card needs its own confirmation, and nothing is written before one. A rejected card never
// comes back. The page is apart from the review queue, and keeps its cards until the user clears them.

// What a card shows after the user acted on it.
enum SuggestionOutcome { linked, corrected, combined, refunded, ignored, transferred, moved, deleted, rejected }

String suggestionOutcomeLabel(SuggestionOutcome outcome) => switch (outcome) {
      SuggestionOutcome.linked => "gemini-suggestion-linked".tr(),
      SuggestionOutcome.corrected => "gemini-suggestion-corrected".tr(),
      SuggestionOutcome.combined => "gemini-suggestion-combined".tr(),
      SuggestionOutcome.refunded => "gemini-suggestion-refunded".tr(),
      SuggestionOutcome.ignored => "gemini-suggestion-ignored".tr(),
      SuggestionOutcome.transferred => "gemini-suggestion-transferred".tr(),
      SuggestionOutcome.moved => "gemini-suggestion-moved".tr(),
      SuggestionOutcome.deleted => "gemini-suggestion-deleted".tr(),
      SuggestionOutcome.rejected => "gemini-suggestion-rejected".tr(),
    };

String suggestionKindTitle(ReconcileKind kind) => switch (kind) {
      ReconcileKind.link => "gemini-kind-link".tr(),
      ReconcileKind.group => "gemini-kind-group".tr(),
      ReconcileKind.duplicate => "gemini-kind-duplicate".tr(),
      ReconcileKind.wrongAccount => "gemini-kind-wrong-account".tr(),
      ReconcileKind.split => "gemini-kind-split".tr(),
      ReconcileKind.refund => "gemini-kind-refund".tr(),
      ReconcileKind.cancelled => "gemini-kind-cancelled".tr(),
      ReconcileKind.passThrough => "gemini-kind-pass-through".tr(),
      ReconcileKind.transfer => "gemini-kind-transfer".tr(),
    };

// Returns what fits between the rows of `data`, in the words of the review queue: "Same amount · 1 day
// apart". `money` writes an amount of the account.
String suggestionReason(SuggestionCardData data, {required String Function(double amount) money}) {
  AiSuggestion s = data.suggestion;
  double gap = data.gap;
  String amount = amountsDiffer(gap, 0)
      ? data.oppositeSign
          ? "gemini-reason-opposite-sign".tr()
          : "review-reason-amount-differs".tr(args: [money(gap.abs())])
      : switch (s.kind) {
          ReconcileKind.group || ReconcileKind.split => "gemini-reason-same-total".tr(),
          ReconcileKind.cancelled || ReconcileKind.passThrough => "gemini-reason-cancels-out".tr(),
          _ => "review-reason-same-amount".tr(),
        };
  String days = s.daysApart == 0
      ? "review-reason-same-day".tr()
      : externalCount("review-reason-days-apart", s.daysApart);
  return amount.substring(0, 1).toUpperCase() + amount.substring(1) + " · " + days;
}

// A Cashcaval entry of a suggestion, as a card lists it.
class SuggestionEntry {
  const SuggestionEntry(this.entry,
      {this.otherAccount = false, this.linked = false, this.purchase = false, this.receipt});
  final ReviewEntry entry;
  // Linked to a bank row already.
  final bool linked;
  // Held by another account.
  final bool otherAccount;
  // Bought earlier, and given back.
  final bool purchase;
  // The name of the receipt that a purchase is an item of.
  final String? receipt;
}

// A suggestion with the rows it names, read from the database.
class SuggestionCardData {
  SuggestionCardData(
      {required this.suggestion, required this.banks, required this.entries, this.accounts = const {}});
  final AiSuggestion suggestion;
  final List<ExternalTransaction> banks;
  final List<SuggestionEntry> entries;
  // The accounts of the bank rows of a transfer, by key.
  final Map<String, ExternalAccount> accounts;
  SuggestionOutcome? outcome;

  double get _bank => banks.fold(0.0, (sum, x) => sum + (x.amount ?? 0));
  double get _entries => entries.fold(0.0, (sum, e) => sum + e.entry.resolved.total);

  // How much more the bank rows have than the entries, or than the price of what came back. 0 for the kinds whose rows
  // always agree.
  double get gap => switch (suggestion.kind) {
        ReconcileKind.link => _bank - _entries,
        ReconcileKind.refund => _bank + _entries,
        _ => 0,
      };

  // Whether an expense was entered as income, or the other way.
  bool get oppositeSign => suggestion.kind == ReconcileKind.link && !amountsDiffer(_bank, -_entries);

  // Whether the rows are linked already, so that only the amount changes.
  bool get alreadyLinked => corrects && entries.single.linked;

  // Whether linking changes the amount of the entry to the bank's.
  bool get corrects => suggestion.kind == ReconcileKind.link && amountsDiffer(gap, 0);
}

// Reads the rows of each suggestion. A suggestion whose rows are gone is left out.
Future<List<SuggestionCardData>> loadSuggestionCards(
  FinanceDatabase db,
  List<AiSuggestion> suggestions,
) async {
  List<SuggestionCardData> cards = [];
  Set<String> linked = suggestions.isEmpty ? const {} : await linkedEntryKeys(db);
  for (AiSuggestion s in suggestions) {
    List<ExternalTransaction> banks = [];
    for (String pk in s.externalPks) {
      ExternalTransaction? x = await db.externalAccountsDao.getTransaction(pk);
      if (x != null) banks.add(x);
    }
    List<SuggestionEntry> entries = [];
    List<String> keys = [?s.linkedKey, ...s.entryKeys, ...s.otherKeys];
    for (String key in keys) {
      ResolvedEntry? resolved = await resolveEntry(db, entryRefOfKey(key));
      if (resolved != null) {
        entries.add(SuggestionEntry(
          ReviewEntry(ref: entryRefOfKey(key), resolved: resolved),
          otherAccount: s.otherKeys.contains(key),
          linked: linked.contains(key),
        ));
      }
    }
    Map<String, Transaction> purchases = await mainTransactions(db, s.purchaseKeys);
    for (String key in s.purchaseKeys) {
      Transaction? bought = purchases[key];
      if (bought == null) continue;
      String? receiptPk = isWholeComposite(bought) ? null : bought.compositeFk;
      ResolvedEntry? receipt =
          receiptPk == null ? null : await resolveEntry(db, CashcavalEntryRef(compositePk: receiptPk));
      entries.add(SuggestionEntry(
        ReviewEntry(ref: entryRefOf(bought), resolved: resolvedTransaction(bought)),
        purchase: true,
        receipt: receipt?.title,
      ));
    }
    if (banks.length == s.externalPks.length && entries.length == keys.length + s.purchaseKeys.length) {
      cards.add(SuggestionCardData(
        suggestion: s,
        banks: banks,
        entries: entries,
        accounts: {
          if (s.kind == ReconcileKind.transfer)
            for (ExternalTransaction x in banks)
              x.externalAccountFk: ?await db.externalAccountsDao.getAccount(x.externalAccountFk),
        },
      ));
    }
  }
  return cards;
}

// What the page shows of one account.
class _AccountSuggestions {
  _AccountSuggestions({required this.account, required this.run, required this.cards, required this.missing});

  final ExternalAccount account;
  final ReconcileRun? run;
  final List<SuggestionCardData> cards;
  // How many bank rows that no suggestion covers still wait for an entry.
  int missing;
}

class AiSuggestionsPage extends StatefulWidget {
  const AiSuggestionsPage({required this.externalAccountPk, super.key});

  // The account that the page opens with. Null shows every account that has an answer.
  final String? externalAccountPk;

  @override
  State<AiSuggestionsPage> createState() => _AiSuggestionsPageState();
}

class _AiSuggestionsPageState extends State<AiSuggestionsPage> {
  // The account shown, or null for every one. An answer about all of them shows them all.
  late String? shown = widget.externalAccountPk;
  List<_AccountSuggestions> groups = [];
  bool loaded = false;
  // The card whose action is running, so a second tap doesn't start another.
  String? busy;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<_AccountSuggestions> read(ExternalAccount found) async {
    List<AiSuggestion> stored = await aiSuggestionStore.pending(found.externalAccountPk);
    List<AiSuggestion> fitting = await applicableSuggestions(database, found, stored);
    // Suggestions whose rows were linked or deleted meanwhile are neither shown nor kept.
    for (AiSuggestion s in stored) {
      if (!fitting.contains(s)) await aiSuggestionStore.confirm(s);
    }
    ReconcileRun? lastRun = await aiSuggestionStore.runOf(found.externalAccountPk);
    return _AccountSuggestions(
      account: found,
      run: lastRun,
      cards: await loadSuggestionCards(database, fitting),
      missing: await countOpenBankRows(database, found, lastRun?.missing ?? const []),
    );
  }

  Future<void> load() async {
    String? only = shown;
    List<_AccountSuggestions> read = [
      for (ExternalAccount account in await database.externalAccountsDao.getAccounts())
        if (only == null
            ? await aiSuggestionStore.runOf(account.externalAccountPk) != null
            : account.externalAccountPk == only)
          await this.read(account),
    ];
    if (!mounted) return;
    if (read.isEmpty) return popRoute(context);
    setState(() {
      groups = read;
      loaded = true;
    });
  }

  _AccountSuggestions groupOf(SuggestionCardData card) => groups.firstWhere((g) => g.cards.contains(card));

  Future<void> reject(SuggestionCardData card) async {
    await aiSuggestionStore.reject(card.suggestion);
    if (mounted) setState(() => card.outcome = SuggestionOutcome.rejected);
  }

  Future<void> finish(SuggestionCardData card, SuggestionOutcome outcome) async {
    await aiSuggestionStore.confirm(card.suggestion);
    if (mounted) setState(() => card.outcome = outcome);
  }

  // Runs the action of a card behind the busy flag, and shows its error as the queue's actions do.
  Future<void> guarded(SuggestionCardData card, Future<void> Function() action) async {
    if (busy != null) return;
    setState(() => busy = card.suggestion.fingerprint);
    try {
      await runReviewAction(action);
    } finally {
      if (mounted) setState(() => busy = null);
    }
  }

  Future<void> confirm(SuggestionCardData card) => guarded(card, () async {
        AiSuggestion s = card.suggestion;
        ExternalAccount a = groupOf(card).account;
        // The rows can change while the page is open, so they are checked again before writing.
        if ((await applicableSuggestions(database, a, [s])).isEmpty) {
          await aiSuggestionStore.confirm(s);
          if (mounted) setState(() => groupOf(card).cards.remove(card));
          reviewSnackbar("gemini-suggestion-out-of-date".tr());
          return;
        }
        switch (s.kind) {
          case ReconcileKind.link:
          case ReconcileKind.group:
            await confirmLinkSuggestion(database, s);
            await finish(card, card.corrects ? SuggestionOutcome.corrected : SuggestionOutcome.linked);
          case ReconcileKind.split:
            await confirmSplitSuggestion(database, s);
            await finish(card, SuggestionOutcome.combined);
          case ReconcileKind.refund:
            if (await confirmRefund(card)) await finish(card, SuggestionOutcome.refunded);
          case ReconcileKind.cancelled:
            await finish(
                card,
                await confirmCancelledSuggestion(database, s)
                    ? SuggestionOutcome.linked
                    : SuggestionOutcome.ignored);
          case ReconcileKind.passThrough:
            await confirmPassThroughSuggestion(database, s);
            await finish(card, SuggestionOutcome.ignored);
          case ReconcileKind.transfer:
            if (await confirmTransferSuggestion(database, s, title: "transferred-balance".tr())) {
              await finish(card, SuggestionOutcome.transferred);
            }
          case ReconcileKind.wrongAccount:
            await confirmWrongAccountSuggestion(database, s);
            await finish(card, SuggestionOutcome.moved);
          case ReconcileKind.duplicate:
            if (await confirmDuplicate(card)) await finish(card, SuggestionOutcome.deleted);
        }
      });

  // Adds the bank row as money back for the purchase. Several items make a receipt of their own, which the user sees and
  // saves on the add page. Returns whether it was added.
  Future<bool> confirmRefund(SuggestionCardData card) async {
    AiSuggestion s = card.suggestion;
    if (s.purchaseKeys.length == 1) {
      return await addRefundAndLink(database, s.externalPks.single, s.purchaseKeys.single) != null;
    }
    Map<String, Transaction> items = await mainTransactions(database, s.purchaseKeys);
    if (!mounted) return false;
    return refundSeveralItems(
      context,
      card.banks.single,
      groupOf(card).account,
      [for (String key in s.purchaseKeys) items[key]!],
      TransactionLinkType.refund,
    );
  }

  // Asks which of the two entries to delete, then deletes it after the app's own confirmation. Links
  // the bank row to the other one. When one is linked already, the other is the one to delete. Returns
  // whether an entry was deleted.
  Future<bool> confirmDuplicate(SuggestionCardData card) async {
    if (card.suggestion.linkedKey != null) {
      ReviewEntry spare = card.entries.firstWhere((e) => !e.linked).entry;
      await reviewDeleteEntry(context, spare);
      return !(await existingEntryKeys(database, [spare.key])).contains(spare.key);
    }
    List<ReviewEntry> twins = [for (SuggestionEntry e in card.entries) e.entry];
    dynamic picked = await openBottomSheet(
      context,
      fullSnap: true,
      _DeleteWhichSheet(entries: twins, account: groupOf(card).account),
    );
    if (picked is! ReviewEntry || !mounted) return false;
    await reviewDeleteEntry(context, picked);
    Set<String> left = await existingEntryKeys(database, [picked.key]);
    if (left.contains(picked.key)) return false;
    ReviewEntry kept = twins.firstWhere((e) => e.key != picked.key);
    await linkDuplicateSurvivor(database, card.suggestion, kept.key);
    return true;
  }

  // Opens the review queue, and counts the rows left over again afterwards.
  Future<void> openQueue(_AccountSuggestions group) async {
    await pushRoute(context, ReviewQueuePage(externalAccountPk: group.account.externalAccountPk));
    int open = await countOpenBankRows(database, group.account, group.run?.missing ?? const []);
    if (mounted) setState(() => group.missing = open);
  }

  // Removes the suggestions after the user agrees: another answer takes time and can cost money.
  Future<void> clear() async {
    dynamic agreed = await openPopup(
      context,
      icon: externalIcon(Icons.delete_sweep_outlined, Icons.delete_sweep_rounded),
      title: "ai-suggestions-clear-title".tr(),
      description: "ai-suggestions-clear-description".tr(),
      onCancel: () => popRoute(context, false),
      onCancelLabel: "cancel".tr(),
      onSubmit: () => popRoute(context, true),
      onSubmitLabel: "clear".tr(),
    );
    if (agreed != true) return;
    for (_AccountSuggestions group in groups) {
      await aiSuggestionStore.clear(group.account.externalAccountPk);
    }
    if (mounted) await load();
  }

  // A page of one account offers to ask about all of them. The page of every account asks about those that it shows.
  Future<void> askAgain() async {
    if (shown == null) {
      bool asked = await askAiAboutAccounts(context, [for (_AccountSuggestions g in groups) g.account]);
      if (asked && mounted) await load();
      return;
    }
    await askAiToReconcile(
      context,
      groups.single.account,
      onAnswer: (externalAccountPk) {
        if (!mounted) return;
        shown = externalAccountPk;
        load();
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    bool several = groups.length > 1;
    bool answered = groups.any((g) => g.run != null || g.cards.isNotEmpty);
    // The accounts of one question have the same advice.
    Set<String> advice = {for (_AccountSuggestions g in groups) ?g.run?.advice};
    return PageFramework(
      title: "gemini-suggestions".tr(),
      dragDownToDismiss: true,
      horizontalPaddingConstrained: true,
      listWidgets: [
        if (several)
          for (String text in advice) _AdviceCard(advice: text),
        for (_AccountSuggestions group in groups) ...[
          if (several) ExternalSectionHeader(title: group.account.name),
          _Header(account: group.account, run: group.run, cards: group.cards),
          if (group.run?.difference != null) _BreakdownCard(run: group.run!, account: group.account),
          if (!several)
            for (String text in advice) _AdviceCard(advice: text),
          for (SuggestionCardData card in group.cards)
            SuggestionCard(
              key: ValueKey("gemini-card-" + card.suggestion.fingerprint),
              data: card,
              account: group.account,
              busy: busy != null,
              onConfirm: () => confirm(card),
              onReject: () => reject(card),
            ),
          if (group.missing > 0) _MissingCard(count: group.missing, onOpen: () => openQueue(group)),
        ],
        if (groups.isNotEmpty)
          Padding(
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (groups.any((g) => g.cards.isNotEmpty))
                  TextFont(
                    text: "gemini-suggestions-footer".tr(),
                    fontSize: 13,
                    maxLines: 6,
                    textColor: aiSecondaryText(context),
                  ),
                SizedBox(height: 10),
                Button(
                  key: const ValueKey("gemini-ask-again"),
                  label: answered ? "gemini-ask-again".tr() : "ask-gemini".tr(),
                  expandedLayout: true,
                  color: Theme.of(context).colorScheme.tertiaryContainer,
                  textColor: Theme.of(context).colorScheme.onTertiaryContainer,
                  onTap: askAgain,
                ),
                if (answered) ...[
                  SizedBox(height: 8),
                  Button(
                    key: const ValueKey("ai-suggestions-clear"),
                    label: "ai-suggestions-clear".tr(),
                    expandedLayout: true,
                    disabled: busy != null,
                    color: Theme.of(context).colorScheme.errorContainer,
                    textColor: Theme.of(context).colorScheme.onErrorContainer,
                    onTap: clear,
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }
}

// What the suggestions come from: "7 bank rows · 7 transactions · 10 possible matches".
class _Header extends StatelessWidget {
  const _Header({required this.account, required this.run, required this.cards});

  final ExternalAccount account;
  final ReconcileRun? run;
  final List<SuggestionCardData> cards;

  @override
  Widget build(BuildContext context) {
    ReconcileRun? r = run;
    String text;
    if (r == null) {
      text = (cards.isEmpty ? "gemini-suggestions-not-asked" : "gemini-suggestions-saved")
          .tr(args: [account.name]);
    } else {
      text = [
        externalCount("gemini-suggestions-bank-rows", r.bankRows),
        externalCount("gemini-suggestions-transactions", r.cashcavalRows),
        if (r.asked == 0)
          "gemini-suggestions-nothing-fits".tr()
        else
          externalCount("gemini-suggestions-matches", r.asked),
        if (r.found == 0 || (r.found == null && r.asked > 0 && cards.isEmpty)) "gemini-suggestions-none".tr(),
      ].join(" · ");
    }
    return ExternalCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextFont(
            key: const ValueKey("gemini-suggestions-intro"),
            text: text,
            fontSize: 14,
            maxLines: 10,
          ),
          if (r?.model != null)
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 3),
              child: TextFont(
                key: const ValueKey("ai-suggestions-model"),
                text: aiModelLabel(r!.model!) + " · " + externalDateText(r.at),
                fontSize: 12,
                maxLines: 3,
                textColor: aiSecondaryText(context),
              ),
            ),
        ],
      ),
    );
  }
}

// Why the balances differed when Gemini was asked. Cashcaval adds up the rows itself, so each line is an
// exact sum.
class _BreakdownCard extends StatelessWidget {
  const _BreakdownCard({required this.run, required this.account});

  final ReconcileRun run;
  final ExternalAccount account;

  @override
  Widget build(BuildContext context) {
    double difference = run.difference!;
    ReconcileBreakdown breakdown = run.breakdown;
    double left = breakdown.unexplained(difference);
    String amount(double value, {bool plus = true}) =>
        externalAmountText(context, value, account: account, plus: plus);
    // A rest that rounds to nothing is explained.
    bool explained = amount(left.abs(), plus: false) == amount(0, plus: false);
    Widget line(String key, String label, double value, {bool strong = false}) => Padding(
          padding: const EdgeInsetsDirectional.only(top: 6),
          child: ExternalAmountRow(
            key: ValueKey("gemini-breakdown-" + key),
            leading: TextFont(
              text: label,
              fontSize: 14,
              fontWeight: strong ? FontWeight.bold : FontWeight.normal,
              maxLines: 3,
            ),
            trailing: TextFont(
              text: amount(value),
              fontSize: 14,
              fontWeight: FontWeight.bold,
              textAlign: TextAlign.end,
              maxLines: 2,
            ),
          ),
        );
    return ExternalCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextFont(
            key: const ValueKey("gemini-breakdown"),
            text: (difference < 0 ? "gemini-breakdown-less" : "gemini-breakdown-more")
                .tr(args: [amount(difference.abs(), plus: false)]),
            fontSize: 15,
            fontWeight: FontWeight.bold,
            maxLines: 4,
          ),
          for ((String, ReconcileShare) part in [
            ("duplicates", breakdown.duplicates),
            ("wrong-account", breakdown.wrongAccount),
            ("corrected", breakdown.corrected),
            ("refunds", breakdown.refunds),
            ("transfers", breakdown.transfers),
            ("gaps", breakdown.gaps),
            ("missing", breakdown.missing),
            ("extra", breakdown.extra),
            ("lacking", breakdown.lacking),
          ])
            if (part.$2.count > 0)
              line(part.$1, externalCount("gemini-breakdown-" + part.$1, part.$2.count), part.$2.amount),
          if (explained)
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 8),
              child: TextFont(
                key: const ValueKey("gemini-breakdown-explained"),
                text: "gemini-breakdown-explained".tr(),
                fontSize: 14,
                maxLines: 3,
              ),
            )
          else
            line("unexplained", "gemini-breakdown-unexplained".tr(), left, strong: true),
        ],
      ),
    );
  }
}

// What the model said beyond its findings, in its own words.
class _AdviceCard extends StatelessWidget {
  const _AdviceCard({required this.advice});

  final String advice;

  @override
  Widget build(BuildContext context) {
    return ExternalCard(
      key: const ValueKey("ai-suggestions-advice"),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const _AiTag(),
              SizedBox(width: 8),
              Expanded(
                child: TextFont(
                  text: "ai-suggestions-advice".tr(),
                  fontSize: 13,
                  maxLines: 2,
                  textColor: aiSecondaryText(context),
                ),
              ),
            ],
          ),
          SizedBox(height: 6),
          TextFont(text: advice, fontSize: 14, maxLines: 60),
        ],
      ),
    );
  }
}

// The bank rows that no suggestion covers, with the way to the review queue.
class _MissingCard extends StatelessWidget {
  const _MissingCard({required this.count, required this.onOpen});

  final int count;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    return ExternalCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextFont(
            key: const ValueKey("gemini-missing"),
            text: externalCount("gemini-missing", count),
            fontSize: 14,
            maxLines: 4,
          ),
          SizedBox(height: 8),
          Button(
            key: const ValueKey("gemini-open-queue"),
            label: "gemini-open-queue".tr(),
            expandedLayout: true,
            color: Theme.of(context).colorScheme.tertiaryContainer,
            textColor: Theme.of(context).colorScheme.onTertiaryContainer,
            onTap: onOpen,
          ),
        ],
      ),
    );
  }
}

// One suggestion: Gemini's tag, what the rows are and how sure Gemini is, the rows, what fits between
// them, and the actions.
class SuggestionCard extends StatelessWidget {
  const SuggestionCard({
    required this.data,
    required this.account,
    required this.onConfirm,
    required this.onReject,
    this.busy = false,
    super.key,
  });

  final SuggestionCardData data;
  final ExternalAccount account;
  final bool busy;
  final VoidCallback onConfirm;
  final VoidCallback onReject;

  String get confirmLabel => switch (data.suggestion.kind) {
        ReconcileKind.link => (data.alreadyLinked
                ? "review-use-bank-amount"
                : data.corrects
                    ? "gemini-action-correct"
                    : "gemini-action-link")
            .tr(),
        ReconcileKind.group => "gemini-action-link-all".tr(),
        ReconcileKind.duplicate => data.suggestion.linkedKey == null
            ? "gemini-action-delete-one".tr()
            : "gemini-action-delete-extra".tr(),
        ReconcileKind.wrongAccount => "gemini-action-move".tr(),
        ReconcileKind.split => "gemini-action-combine".tr(),
        ReconcileKind.refund => "gemini-action-refund".tr(),
        ReconcileKind.cancelled =>
          (data.banks.length == 2 ? "review-link-both" : "gemini-action-ignore-all").tr(),
        ReconcileKind.passThrough => "gemini-action-ignore-all".tr(),
        ReconcileKind.transfer => "gemini-action-transfer".tr(),
      };

  @override
  Widget build(BuildContext context) {
    AiSuggestion s = data.suggestion;
    SuggestionOutcome? outcome = data.outcome;
    Color faint = aiSecondaryText(context);
    Widget content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // The kind moves below the tag when both don't fit beside the confidence.
            Expanded(
              child: Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  const _AiTag(),
                  TextFont(
                    text: suggestionKindTitle(s.kind),
                    fontSize: 13,
                    maxLines: 3,
                    textColor: faint,
                  ),
                ],
              ),
            ),
            SizedBox(width: 8),
            Padding(
              // Lines the text up with the text of the tag.
              padding: const EdgeInsetsDirectional.symmetric(vertical: 2),
              child: TextFont(
                key: ValueKey("gemini-confidence-" + s.fingerprint),
                text: "gemini-confidence".tr(args: [s.percent.toString()]),
                fontSize: 12,
                maxLines: 1,
                textColor: faint,
              ),
            ),
          ],
        ),
        SizedBox(height: 6),
        for (ExternalTransaction x in data.banks)
          _PairLine(
            tag: data.accounts[x.externalAccountFk]?.name ?? "gemini-tag-bank".tr(),
            name: externalTransactionName(x),
            date: externalDateText(x.eventDate),
            amount: x.amount ?? x.originalAmount ?? 0,
            amountText: externalRowAmountText(context, x, account: account),
            account: account,
          ),
        for (SuggestionEntry e in data.entries)
          _PairLine(
            tag: e.purchase
                ? e.receipt ?? "gemini-tag-purchase".tr()
                : e.otherAccount
                ? "gemini-tag-other".tr()
                : e.linked
                    ? "gemini-tag-linked".tr()
                    : "gemini-tag-cashcaval".tr(),
            name: e.entry.resolved.title,
            date: externalDateText(e.entry.resolved.date),
            amount: e.entry.resolved.total,
            amountText: entryAmountText(context, e.entry.resolved, account: account),
            account: account,
          ),
        Padding(
          padding: const EdgeInsetsDirectional.only(top: 6, bottom: 2),
          child: TextFont(
            key: ValueKey("gemini-reason-" + s.fingerprint),
            text: suggestionReason(
              data,
              money: (amount) => externalAmountText(context, amount, account: account),
            ),
            fontSize: 14,
            maxLines: 6,
          ),
        ),
        SizedBox(height: 8),
        if (outcome == null)
          Row(
            children: [
              Expanded(
                child: Button(
                  key: ValueKey("gemini-confirm-" + s.fingerprint),
                  label: confirmLabel,
                  expandedLayout: true,
                  disabled: busy,
                  color: s.kind == ReconcileKind.duplicate
                      ? Theme.of(context).colorScheme.errorContainer
                      : null,
                  textColor: s.kind == ReconcileKind.duplicate
                      ? Theme.of(context).colorScheme.onErrorContainer
                      : null,
                  onTap: onConfirm,
                ),
              ),
              SizedBox(width: 8),
              Expanded(
                child: Button(
                  key: ValueKey("gemini-reject-" + s.fingerprint),
                  label: "gemini-action-reject".tr(),
                  expandedLayout: true,
                  disabled: busy,
                  color: Theme.of(context).colorScheme.tertiaryContainer,
                  textColor: Theme.of(context).colorScheme.onTertiaryContainer,
                  onTap: onReject,
                ),
              ),
            ],
          )
        else
          Row(
            key: ValueKey("gemini-outcome-" + s.fingerprint),
            children: [
              Icon(
                outcome == SuggestionOutcome.rejected
                    ? Icons.block_rounded
                    : Icons.check_circle_rounded,
                size: 20,
                color: outcome == SuggestionOutcome.rejected
                    ? faint
                    : getColor(context, "incomeAmount"),
              ),
              SizedBox(width: 8),
              Expanded(
                child: TextFont(
                  text: suggestionOutcomeLabel(outcome),
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                  maxLines: 2,
                  textColor: outcome == SuggestionOutcome.rejected ? faint : null,
                ),
              ),
            ],
          ),
      ],
    );
    return Opacity(
      opacity: outcome == null ? 1 : 0.65,
      child: ExternalCard(child: content),
    );
  }
}

class _AiTag extends StatelessWidget {
  const _AiTag();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.primaryContainer,
        borderRadius: BorderRadius.circular(8),
      ),
      child: TextFont(
        text: "AI",
        fontSize: 12,
        fontWeight: FontWeight.bold,
        textColor: Theme.of(context).colorScheme.onPrimaryContainer,
      ),
    );
  }
}

// One row of a card: its source tag, name and date, and amount.
class _PairLine extends StatelessWidget {
  const _PairLine({
    required this.tag,
    required this.name,
    required this.date,
    required this.amount,
    required this.amountText,
    required this.account,
  });

  final String tag;
  final String name;
  final String date;
  final double amount;
  final String amountText;
  final ExternalAccount account;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(vertical: 4),
      child: ExternalAmountRow(
        leading: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextFont(text: name, fontSize: 15, maxLines: 2),
            TextFont(
              text: tag + " · " + date,
              fontSize: 12,
              maxLines: 2,
              textColor: aiSecondaryText(context),
            ),
          ],
        ),
        trailing: TextFont(
          text: amountText,
          fontSize: 15,
          fontWeight: FontWeight.bold,
          textAlign: TextAlign.end,
          maxLines: 2,
          textColor: amount < 0 ? getColor(context, "expenseAmount") : getColor(context, "incomeAmount"),
        ),
      ),
    );
  }
}

// "Delete one…": asks which of a duplicate's two entries to delete. Pops the picked entry.
class _DeleteWhichSheet extends StatelessWidget {
  const _DeleteWhichSheet({required this.entries, required this.account});

  final List<ReviewEntry> entries;
  final ExternalAccount account;

  @override
  Widget build(BuildContext context) {
    return PopupFramework(
      title: "gemini-delete-which".tr(),
      subtitle: "gemini-delete-which-description".tr(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (ReviewEntry entry in entries)
            ReviewEntryRow(
              key: ValueKey("gemini-delete-" + entry.key),
              entry: entry,
              account: account,
              onTap: () => popRoute(context, entry),
            ),
          SizedBox(height: 8),
          Button(
            label: "cancel".tr(),
            expandedLayout: true,
            color: Theme.of(context).colorScheme.tertiaryContainer,
            textColor: Theme.of(context).colorScheme.onTertiaryContainer,
            onTap: () => popRoute(context),
          ),
        ],
      ),
    );
  }
}
