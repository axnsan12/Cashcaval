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
import 'package:budget/struct/compositeTransactions.dart' show ResolvedEntry, resolveEntry;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/aiReconcile.dart';
import 'package:budget/struct/external/aiSuggestionActions.dart';
import 'package:budget/struct/external/aiSuggestionStore.dart';
import 'package:budget/struct/external/linkState.dart' show existingEntryKeys;
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/reconcilePairs.dart';
import 'package:budget/struct/external/reviewQueue.dart' show ReviewEntry;
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Gemini's suggestions for one external account (EA-46, docs/features/external-accounts.md §5.6): what
// explains the balance difference, and a card for each combination of rows that Gemini is sure enough
// of. A card needs its own confirmation, and nothing is written before one. A rejected card never
// comes back.

// What a card shows after the user acted on it.
enum SuggestionOutcome { linked, moved, deleted, rejected }

String suggestionOutcomeLabel(SuggestionOutcome outcome) => switch (outcome) {
      SuggestionOutcome.linked => "gemini-suggestion-linked".tr(),
      SuggestionOutcome.moved => "gemini-suggestion-moved".tr(),
      SuggestionOutcome.deleted => "gemini-suggestion-deleted".tr(),
      SuggestionOutcome.rejected => "gemini-suggestion-rejected".tr(),
    };

String suggestionKindTitle(ReconcileKind kind) => switch (kind) {
      ReconcileKind.link => "gemini-kind-link".tr(),
      ReconcileKind.group => "gemini-kind-group".tr(),
      ReconcileKind.duplicate => "gemini-kind-duplicate".tr(),
      ReconcileKind.wrongAccount => "gemini-kind-wrong-account".tr(),
    };

// Returns what fits between the rows of `s`, in the words of the review queue: "Same amount · 1 day
// apart".
String suggestionReason(AiSuggestion s) {
  String amount = s.kind == ReconcileKind.group
      ? "gemini-reason-same-total".tr()
      : "review-reason-same-amount".tr();
  String days = s.daysApart == 0
      ? "review-reason-same-day".tr()
      : externalCount("review-reason-days-apart", s.daysApart);
  return amount.substring(0, 1).toUpperCase() + amount.substring(1) + " · " + days;
}

// A Cashcaval entry of a suggestion, as a card lists it.
class SuggestionEntry {
  const SuggestionEntry(this.entry, {this.otherAccount = false, this.linked = false});
  final ReviewEntry entry;
  // Linked to a bank row already.
  final bool linked;
  // Held by another account.
  final bool otherAccount;
}

// A suggestion with the rows it names, read from the database.
class SuggestionCardData {
  SuggestionCardData({required this.suggestion, required this.banks, required this.entries});
  final AiSuggestion suggestion;
  final List<ExternalTransaction> banks;
  final List<SuggestionEntry> entries;
  SuggestionOutcome? outcome;
}

// Reads the rows of each suggestion. A suggestion whose rows are gone is left out.
Future<List<SuggestionCardData>> loadSuggestionCards(
  FinanceDatabase db,
  List<AiSuggestion> suggestions,
) async {
  List<SuggestionCardData> cards = [];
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
          linked: key == s.linkedKey,
        ));
      }
    }
    if (banks.length == s.externalPks.length && entries.length == keys.length) {
      cards.add(SuggestionCardData(suggestion: s, banks: banks, entries: entries));
    }
  }
  return cards;
}

class AiSuggestionsPage extends StatefulWidget {
  const AiSuggestionsPage({required this.externalAccountPk, super.key});

  final String externalAccountPk;

  @override
  State<AiSuggestionsPage> createState() => _AiSuggestionsPageState();
}

class _AiSuggestionsPageState extends State<AiSuggestionsPage> {
  ExternalAccount? account;
  ReconcileRun? run;
  // How many bank rows that no suggestion covers still wait for an entry.
  int missing = 0;
  List<SuggestionCardData> cards = [];
  bool loaded = false;
  // The card whose action is running, so a second tap doesn't start another.
  String? busy;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    ExternalAccount? found = await database.externalAccountsDao.getAccount(widget.externalAccountPk);
    if (found == null) {
      if (mounted) popRoute(context);
      return;
    }
    List<AiSuggestion> stored = await aiSuggestionStore.pending(found.externalAccountPk);
    List<AiSuggestion> fitting = await applicableSuggestions(database, found, stored);
    // Suggestions whose rows were linked or deleted meanwhile are neither shown nor kept.
    for (AiSuggestion s in stored) {
      if (!fitting.contains(s)) await aiSuggestionStore.confirm(s);
    }
    List<SuggestionCardData> data = await loadSuggestionCards(database, fitting);
    ReconcileRun? lastRun = await aiSuggestionStore.runOf(found.externalAccountPk);
    int open = await countOpenBankRows(database, found, lastRun?.missing ?? const []);
    if (!mounted) return;
    setState(() {
      account = found;
      cards = data;
      run = lastRun;
      missing = open;
      loaded = true;
    });
  }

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
        ExternalAccount a = account!;
        // The rows can change while the page is open, so they are checked again before writing.
        if ((await applicableSuggestions(database, a, [s])).isEmpty) {
          await aiSuggestionStore.confirm(s);
          if (mounted) setState(() => cards.remove(card));
          reviewSnackbar("gemini-suggestion-out-of-date".tr());
          return;
        }
        switch (s.kind) {
          case ReconcileKind.link:
          case ReconcileKind.group:
            await confirmLinkSuggestion(database, s);
            await finish(card, SuggestionOutcome.linked);
          case ReconcileKind.wrongAccount:
            await confirmWrongAccountSuggestion(database, s);
            await finish(card, SuggestionOutcome.moved);
          case ReconcileKind.duplicate:
            if (await confirmDuplicate(card)) await finish(card, SuggestionOutcome.deleted);
        }
      });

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
      _DeleteWhichSheet(entries: twins, account: account!),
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
  Future<void> openQueue() async {
    await pushRoute(context, ReviewQueuePage(externalAccountPk: widget.externalAccountPk));
    int open = await countOpenBankRows(database, account!, run?.missing ?? const []);
    if (mounted) setState(() => missing = open);
  }

  Future<void> askAgain() async {
    bool asked = await askAiToReconcile(context, account!, showSuggestions: false);
    if (asked && mounted) await load();
  }

  @override
  Widget build(BuildContext context) {
    ExternalAccount? a = account;
    return PageFramework(
      title: "gemini-suggestions".tr(),
      dragDownToDismiss: true,
      horizontalPaddingConstrained: true,
      listWidgets: [
        if (a != null) ...[
          _Header(account: a, run: run, cards: cards),
          if (run?.difference != null) _BreakdownCard(run: run!, account: a),
          for (SuggestionCardData card in cards)
            SuggestionCard(
              key: ValueKey("gemini-card-" + card.suggestion.fingerprint),
              data: card,
              account: a,
              busy: busy != null,
              onConfirm: () => confirm(card),
              onReject: () => reject(card),
            ),
          if (missing > 0) _MissingCard(count: missing, onOpen: openQueue),
          Padding(
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (cards.isNotEmpty)
                  TextFont(
                    text: "gemini-suggestions-footer".tr(),
                    fontSize: 13,
                    maxLines: 6,
                    textColor: aiSecondaryText(context),
                  ),
                SizedBox(height: 10),
                Button(
                  key: const ValueKey("gemini-ask-again"),
                  label: run == null && cards.isEmpty ? "ask-gemini".tr() : "gemini-ask-again".tr(),
                  expandedLayout: true,
                  color: Theme.of(context).colorScheme.tertiaryContainer,
                  textColor: Theme.of(context).colorScheme.onTertiaryContainer,
                  onTap: askAgain,
                ),
              ],
            ),
          ),
        ] else if (loaded)
          SizedBox.shrink(),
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
        if (r.asked > 0 && cards.isEmpty) "gemini-suggestions-none".tr(),
      ].join(" · ");
    }
    return ExternalCard(
      child: TextFont(
        key: const ValueKey("gemini-suggestions-intro"),
        text: text,
        fontSize: 14,
        maxLines: 10,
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
            ("missing", breakdown.missing),
            ("extra", breakdown.extra),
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
        ReconcileKind.link => "gemini-action-link".tr(),
        ReconcileKind.group => "gemini-action-link-all".tr(),
        ReconcileKind.duplicate => data.suggestion.linkedKey == null
            ? "gemini-action-delete-one".tr()
            : "gemini-action-delete-extra".tr(),
        ReconcileKind.wrongAccount => "gemini-action-move".tr(),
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
            tag: "gemini-tag-bank".tr(),
            name: externalTransactionName(x),
            date: externalDateText(x.eventDate),
            amount: x.amount ?? x.originalAmount ?? 0,
            amountText: externalRowAmountText(context, x, account: account),
            account: account,
          ),
        for (SuggestionEntry e in data.entries)
          _PairLine(
            tag: e.otherAccount
                ? "gemini-tag-other".tr()
                : e.linked
                    ? "gemini-tag-linked".tr()
                    : "gemini-tag-cashcaval".tr(),
            name: e.entry.resolved.name.trim().isEmpty ? "receipt".tr() : e.entry.resolved.name.trim(),
            date: externalDateText(e.entry.resolved.date),
            amount: e.entry.resolved.total,
            amountText: entryAmountText(context, e.entry.resolved, account: account),
            account: account,
          ),
        Padding(
          padding: const EdgeInsetsDirectional.only(top: 6, bottom: 2),
          child: TextFont(
            key: ValueKey("gemini-reason-" + s.fingerprint),
            text: suggestionReason(s),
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
        text: "Gemini",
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
