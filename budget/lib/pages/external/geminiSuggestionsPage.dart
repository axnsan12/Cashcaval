import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart' show MainAndSubcategory;
import 'package:budget/pages/external/externalTransactionPage.dart' show externalDateText;
import 'package:budget/pages/external/externalTransactionsPage.dart' show externalTransactionName;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/geminiReconcileFlow.dart';
import 'package:budget/pages/external/reviewActions.dart';
import 'package:budget/struct/compositeTransactions.dart' show ResolvedEntry, resolveEntry;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/geminiReconcile.dart';
import 'package:budget/struct/external/geminiReconcileDiagnostics.dart';
import 'package:budget/struct/external/geminiSuggestionActions.dart';
import 'package:budget/struct/external/geminiSuggestionStore.dart';
import 'package:budget/struct/external/linkState.dart' show existingEntryKeys;
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/reviewQueue.dart' show ReviewEntry;
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Gemini's suggestions for one external account (EA-46, docs/features/external-accounts.md §5.6): a
// card for each suggestion that passed Cashcaval's checks. A card needs its own confirmation, and
// nothing is written before one. A rejected card never comes back.

// What a card shows after the user acted on it.
enum SuggestionOutcome { linked, added, moved, deleted, rejected }

String suggestionOutcomeLabel(SuggestionOutcome outcome) => switch (outcome) {
      SuggestionOutcome.linked => "gemini-suggestion-linked".tr(),
      SuggestionOutcome.added => "gemini-suggestion-added".tr(),
      SuggestionOutcome.moved => "gemini-suggestion-moved".tr(),
      SuggestionOutcome.deleted => "gemini-suggestion-deleted".tr(),
      SuggestionOutcome.rejected => "gemini-suggestion-rejected".tr(),
    };

String suggestionKindTitle(ReconcileKind kind) => switch (kind) {
      ReconcileKind.link => "gemini-kind-link".tr(),
      ReconcileKind.group => "gemini-kind-group".tr(),
      ReconcileKind.duplicate => "gemini-kind-duplicate".tr(),
      ReconcileKind.missing => "gemini-kind-missing".tr(),
      ReconcileKind.wrongAccount => "gemini-kind-wrong-account".tr(),
    };

// A Cashcaval entry of a suggestion, as a card lists it.
class SuggestionEntry {
  const SuggestionEntry(this.entry, {this.otherAccount = false});
  final ReviewEntry entry;
  // Held by another account.
  final bool otherAccount;
}

// A suggestion with the rows it names, read from the database.
class SuggestionCardData {
  SuggestionCardData({required this.suggestion, required this.banks, required this.entries});
  final GeminiSuggestion suggestion;
  final List<ExternalTransaction> banks;
  final List<SuggestionEntry> entries;
  SuggestionOutcome? outcome;
}

// Reads the rows of each suggestion. A suggestion whose rows are gone is left out.
Future<List<SuggestionCardData>> loadSuggestionCards(
  FinanceDatabase db,
  List<GeminiSuggestion> suggestions,
) async {
  List<SuggestionCardData> cards = [];
  for (GeminiSuggestion s in suggestions) {
    List<ExternalTransaction> banks = [];
    for (String pk in s.externalPks) {
      ExternalTransaction? x = await db.externalAccountsDao.getTransaction(pk);
      if (x != null) banks.add(x);
    }
    List<SuggestionEntry> entries = [];
    for (String key in [...s.entryKeys, ...s.otherKeys]) {
      ResolvedEntry? resolved = await resolveEntry(db, entryRefOfKey(key));
      if (resolved != null) {
        entries.add(SuggestionEntry(
          ReviewEntry(ref: entryRefOfKey(key), resolved: resolved),
          otherAccount: s.otherKeys.contains(key),
        ));
      }
    }
    if (banks.length == s.externalPks.length && entries.length == s.entryKeys.length + s.otherKeys.length) {
      cards.add(SuggestionCardData(suggestion: s, banks: banks, entries: entries));
    }
  }
  return cards;
}

class GeminiSuggestionsPage extends StatefulWidget {
  const GeminiSuggestionsPage({required this.externalAccountPk, super.key});

  final String externalAccountPk;

  @override
  State<GeminiSuggestionsPage> createState() => _GeminiSuggestionsPageState();
}

class _GeminiSuggestionsPageState extends State<GeminiSuggestionsPage> {
  ExternalAccount? account;
  ReconcileRun? run;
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
    List<GeminiSuggestion> stored = await geminiSuggestionStore.pending(found.externalAccountPk);
    List<GeminiSuggestion> fitting = await applicableSuggestions(database, found, stored);
    // Suggestions whose rows were linked or deleted meanwhile are neither shown nor kept.
    for (GeminiSuggestion s in stored) {
      if (!fitting.contains(s)) await geminiSuggestionStore.confirm(s);
    }
    List<SuggestionCardData> data = await loadSuggestionCards(database, fitting);
    ReconcileRun? lastRun = await geminiSuggestionStore.runOf(found.externalAccountPk);
    if (!mounted) return;
    setState(() {
      account = found;
      cards = data;
      run = lastRun;
      loaded = true;
    });
  }

  Future<void> reject(SuggestionCardData card) async {
    await geminiSuggestionStore.reject(card.suggestion);
    if (mounted) setState(() => card.outcome = SuggestionOutcome.rejected);
  }

  Future<void> finish(SuggestionCardData card, SuggestionOutcome outcome) async {
    await geminiSuggestionStore.confirm(card.suggestion);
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
        GeminiSuggestion s = card.suggestion;
        ExternalAccount a = account!;
        // The rows can change while the page is open, so they are checked again before writing.
        if ((await applicableSuggestions(database, a, [s])).isEmpty) {
          await geminiSuggestionStore.confirm(s);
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
          case ReconcileKind.missing:
            if (await confirmMissing(card)) await finish(card, SuggestionOutcome.added);
          case ReconcileKind.duplicate:
            if (await confirmDuplicate(card)) await finish(card, SuggestionOutcome.deleted);
        }
      });

  // Adds the missing row, asking for a category when none is known.
  Future<bool> confirmMissing(SuggestionCardData card) async {
    GeminiSuggestion s = card.suggestion;
    if (await confirmMissingSuggestion(database, s)) return true;
    if (!mounted) return false;
    MainAndSubcategory choice = await pickReviewCategory(context, card.banks.single, account!);
    if (choice.main == null) return false;
    return confirmMissingSuggestion(database, s,
        categoryPk: choice.main!.categoryPk, subCategoryPk: choice.sub?.categoryPk);
  }

  // Asks which of the two entries to delete, then deletes it after the app's own confirmation. Links
  // the bank row to the other one. Returns whether an entry was deleted.
  Future<bool> confirmDuplicate(SuggestionCardData card) async {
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

  Future<void> askAgain() async {
    bool asked = await askGeminiToReconcile(context, account!, showSuggestions: false);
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
          for (SuggestionCardData card in cards)
            SuggestionCard(
              key: ValueKey("gemini-card-" + card.suggestion.fingerprint),
              data: card,
              account: a,
              difference: run?.difference,
              busy: busy != null,
              onConfirm: () => confirm(card),
              onReject: () => reject(card),
            ),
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
                    textColor: getColor(context, "textLight"),
                  ),
                SizedBox(height: 10),
                Button(
                  key: const ValueKey("gemini-ask-again"),
                  label: "gemini-ask-again".tr(),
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

class _Header extends StatelessWidget {
  const _Header({required this.account, required this.run, required this.cards});

  final ExternalAccount account;
  final ReconcileRun? run;
  final List<SuggestionCardData> cards;

  @override
  Widget build(BuildContext context) {
    ReconcileRun? r = run;
    bool any = cards.isNotEmpty;
    String intro = r == null
        ? "gemini-suggestions-saved".tr(args: [account.name])
        : "gemini-suggestions-intro".tr(namedArgs: {
            "bank": r.bankRows.toString(),
            "cashcaval": r.cashcavalRows.toString(),
            "account": account.name,
          });
    return ExternalCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextFont(
            key: const ValueKey("gemini-suggestions-intro"),
            text: any ? intro + " " + "gemini-suggestions-checked".tr() : "gemini-suggestions-none".tr(),
            fontSize: 14,
            maxLines: 10,
          ),
          if (r?.summary != null)
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextFont(
                    text: "gemini-suggestions-summary".tr(),
                    fontSize: 13,
                    fontWeight: FontWeight.bold,
                    maxLines: 2,
                  ),
                  const SizedBox(height: 2),
                  TextFont(
                    key: const ValueKey("gemini-suggestions-summary"),
                    text: r!.summary!,
                    fontSize: 14,
                    maxLines: 30,
                  ),
                  const SizedBox(height: 2),
                  TextFont(
                    text: "gemini-suggestions-summary-unchecked".tr(),
                    fontSize: 12,
                    maxLines: 4,
                    textColor: getColor(context, "textLight"),
                  ),
                ],
              ),
            ),
          if (r != null && r.dropped > 0)
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 6),
              child: TextFont(
                key: const ValueKey("gemini-suggestions-dropped"),
                text: externalCount("gemini-suggestions-dropped", r.dropped),
                fontSize: 13,
                maxLines: 3,
                textColor: getColor(context, "warningOrange"),
              ),
            ),
          // Offered while the latest request of this session is still in memory.
          if (r != null &&
              r.dropped > 0 &&
              (reconcileAttempts.of(account.externalAccountPk)?.hasProblem ?? false))
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton(
                key: const ValueKey("gemini-send-diagnostics"),
                onPressed: () => sendReconcileToDevelopers(context, account.externalAccountPk),
                child: TextFont(
                  text: "diagnostics-send-to-developers".tr(),
                  fontSize: 13,
                  maxLines: 2,
                  textColor: Theme.of(context).colorScheme.primary,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// One suggestion: Gemini's tag and what it found, the rows it names, Gemini's reason and the actions.
class SuggestionCard extends StatelessWidget {
  const SuggestionCard({
    required this.data,
    required this.account,
    required this.onConfirm,
    required this.onReject,
    this.difference,
    this.busy = false,
    super.key,
  });

  final SuggestionCardData data;
  final ExternalAccount account;
  final double? difference;
  final bool busy;
  final VoidCallback onConfirm;
  final VoidCallback onReject;

  String get confirmLabel => switch (data.suggestion.kind) {
        ReconcileKind.link => "gemini-action-link".tr(),
        ReconcileKind.group => "gemini-action-link-all".tr(),
        ReconcileKind.duplicate => "gemini-action-delete-one".tr(),
        ReconcileKind.missing => "gemini-action-add".tr(),
        ReconcileKind.wrongAccount => "gemini-action-move".tr(),
      };

  @override
  Widget build(BuildContext context) {
    GeminiSuggestion s = data.suggestion;
    SuggestionOutcome? outcome = data.outcome;
    Color faint = getColor(context, "textLight");
    double? explains = s.explains;
    String title = suggestionKindTitle(s.kind);
    if (explains != null && difference != null) {
      title = "gemini-explains".tr(namedArgs: {
        "amount": externalAmountText(context, explains.abs(), account: account, plus: false),
        "difference": externalAmountText(context, difference!.abs(), account: account, plus: false),
      });
    }
    Widget content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const _GeminiTag(),
            SizedBox(width: 8),
            Expanded(child: TextFont(text: title, fontSize: 13, maxLines: 3, textColor: faint)),
          ],
        ),
        SizedBox(height: 6),
        for (ExternalTransaction x in data.banks)
          _PairLine(
            tag: "gemini-tag-bank".tr(),
            name: externalTransactionName(x),
            date: externalDateText(x.eventDate),
            amount: x.amount ?? 0,
            account: account,
          ),
        for (SuggestionEntry e in data.entries)
          _PairLine(
            tag: e.otherAccount ? "gemini-tag-other".tr() : "gemini-tag-cashcaval".tr(),
            name: e.entry.resolved.name.trim().isEmpty ? "receipt".tr() : e.entry.resolved.name.trim(),
            date: externalDateText(e.entry.resolved.date),
            amount: e.entry.resolved.total,
            account: account,
          ),
        if (s.reason.isNotEmpty)
          Padding(
            padding: const EdgeInsetsDirectional.only(top: 6, bottom: 2),
            child: TextFont(
              key: ValueKey("gemini-reason-" + s.fingerprint),
              text: s.reason,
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

class _GeminiTag extends StatelessWidget {
  const _GeminiTag();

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
    required this.account,
  });

  final String tag;
  final String name;
  final String date;
  final double amount;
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
              textColor: getColor(context, "textLight"),
            ),
          ],
        ),
        trailing: TextFont(
          text: externalAmountText(context, amount, account: account),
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
