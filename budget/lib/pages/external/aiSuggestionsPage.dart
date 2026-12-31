import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalTransactionPage.dart' show externalDateText;
import 'package:budget/pages/external/externalTransactionsPage.dart' show externalTransactionName;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/aiReconcileFlow.dart';
import 'package:budget/pages/external/goToTransaction.dart';
import 'package:budget/pages/external/reviewActions.dart';
import 'package:budget/pages/external/reviewQueuePage.dart'
    show ExternalMatchState, ReviewQueuePage, externalMatchStateLabel;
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
import 'package:budget/struct/external/merge.dart' show dayGap;
import 'package:budget/struct/external/reconcilePairs.dart';
import 'package:budget/struct/external/reviewQueue.dart' show ReviewEntry;
import 'package:budget/struct/transactionLinks.dart' show isWholeComposite, mainTransactions;
import 'package:budget/widgets/accountText.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/externalMatchCard.dart' show ReviewCardButtons;
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionPicker.dart' show PickerRow;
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
  String amount = data.fitsNet
      ? "links-net".tr(args: [money(data.net!)])
      : amountsDiffer(gap, 0)
      ? data.oppositeSign
          ? "gemini-reason-opposite-sign".tr()
          : "review-reason-amount-differs".tr(args: [money(gap.abs())])
      : switch (s.kind) {
          ReconcileKind.group || ReconcileKind.split => "gemini-reason-same-total".tr(),
          ReconcileKind.cancelled || ReconcileKind.passThrough => "gemini-reason-cancels-out".tr(),
          _ => "review-reason-same-amount".tr(),
        };
  int apart = data.daysApart;
  String days = apart == 0
      ? "review-reason-same-day".tr()
      : externalCount("review-reason-days-apart", apart);
  String text = [if (!data.inTwoCurrencies) amount, days].join(" · ");
  return text.substring(0, 1).toUpperCase() + text.substring(1);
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
  SuggestionCardData({
    required this.suggestion,
    required this.accountPk,
    required this.banks,
    required this.entries,
    this.net,
    this.accounts = const {},
  });
  final AiSuggestion suggestion;
  // The account that the card is shown for. A transfer can come from an answer about the other one.
  final String accountPk;
  final List<ExternalTransaction> banks;
  final List<SuggestionEntry> entries;
  // What the entry of a link comes to with its fees and what came back, or null without any (entryNet.dart).
  final double? net;
  // The accounts of the bank rows of a transfer, by key.
  final Map<String, ExternalAccount> accounts;
  SuggestionOutcome? outcome;

  double get _bank => banks.fold(0.0, (sum, x) => sum + (x.amount ?? 0));
  double get _entries => entries.fold(0.0, (sum, e) => sum + e.entry.resolved.total);

  // How much more the bank rows have than the entries, or than the price of what came back. 0 for the kinds whose rows
  // always agree.
  double get gap => switch (suggestion.kind) {
        ReconcileKind.link => fitsNet ? 0 : _bank - _entries,
        ReconcileKind.refund => _bank + _entries,
        _ => 0,
      };

  // Whether the bank row has the entry's net, and not its own amount.
  bool get fitsNet => net != null && amountsDiffer(_bank, _entries) && !amountsDiffer(_bank, net!);

  // The days between the first and the last of the rows, as they are now.
  int get daysApart {
    List<DateTime> dates = [
      for (ExternalTransaction x in banks) x.eventDate,
      for (SuggestionEntry e in entries) e.entry.resolved.date,
    ]..sort();
    return dates.isEmpty ? 0 : dayGap(dates.first, dates.last);
  }

  // Whether an expense was entered as income, or the other way.
  bool get oppositeSign => suggestion.kind == ReconcileKind.link && !amountsDiffer(_bank, -_entries);

  // Whether the rows are linked already, so that only the amount changes.
  bool get alreadyLinked => corrects && entries.single.linked;

  // Whether linking changes the amount of the entry to the bank's.
  bool get corrects => suggestion.kind == ReconcileKind.link && amountsDiffer(gap, 0);

  // Whether the accounts of a transfer have different currencies, so that its amounts don't compare.
  bool get inTwoCurrencies => {for (ExternalAccount a in accounts.values) a.currency}.length > 1;

  // The bank row of the other account of a transfer.
  ExternalTransaction? get otherLeg => suggestion.kind == ReconcileKind.transfer
      ? banks.lastWhere((x) => x.externalAccountFk != accountPk, orElse: () => banks.last)
      : null;

  // The bank rows that "Go to Transaction" can open.
  List<ExternalTransaction> get ownBanks => [
        for (ExternalTransaction x in banks)
          if (x.externalTransactionPk != otherLeg?.externalTransactionPk) x,
      ];

  // The entries that "Go to Candidate" can open. Two items of one receipt open the same receipt, which counts once.
  List<ReviewEntry> get candidates =>
      {for (SuggestionEntry e in entries.reversed) e.entry.key: e.entry}.values.toList().reversed.toList();
}

// Reads the rows of each suggestion, for a page that shows them for `accountPk`. A suggestion whose rows are gone is left
// out. Of a transfer, the row of that account comes first.
Future<List<SuggestionCardData>> loadSuggestionCards(
  FinanceDatabase db,
  String accountPk,
  List<AiSuggestion> suggestions,
) async {
  List<SuggestionCardData> cards = [];
  Set<String> linked = suggestions.isEmpty ? const {} : await linkedEntryKeys(db);
  for (AiSuggestion s in suggestions) {
    List<ExternalTransaction> banks = [];
    for (String pk in s.externalPks) {
      ExternalTransaction? x = await db.externalAccountsDao.getTransaction(pk);
      if (x == null) continue;
      bool first = s.kind == ReconcileKind.transfer && x.externalAccountFk == accountPk;
      banks.insert(first ? 0 : banks.length, x);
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
      double? linked = s.kind == ReconcileKind.link
          ? await linkedSumOf(db, banks.single, entries.single.entry.ref)
          : null;
      cards.add(SuggestionCardData(
        suggestion: s,
        accountPk: accountPk,
        banks: banks,
        entries: entries,
        net: linked == null ? null : entries.single.entry.resolved.total + linked,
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
  List<SuggestionCardData> cards;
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
  // Whether the cards have to be read again once that action is done.
  bool outdated = false;

  @override
  void initState() {
    super.initState();
    load();
  }

  // Reads what the store holds of an account. Suggestions that no longer fit, such as one whose row was linked
  // meanwhile, are not shown. With `forget`, the store loses them too. The page of one account also has the transfers that
  // an answer about another account found. The page of every account shows those there.
  Future<_AccountSuggestions> read(ExternalAccount found, {bool forget = true}) async {
    List<AiSuggestion> stored = shown == null
        ? await aiSuggestionStore.pending(found.externalAccountPk)
        : await suggestionsAbout(database, found.externalAccountPk);
    List<AiSuggestion> fitting = await applicableSuggestions(database, found, stored);
    for (AiSuggestion s in stored) {
      if (forget && !fitting.contains(s)) await aiSuggestionStore.confirm(s);
    }
    ReconcileRun? lastRun = await aiSuggestionStore.runOf(found.externalAccountPk);
    return _AccountSuggestions(
      account: found,
      run: lastRun,
      cards: await loadSuggestionCards(database, found.externalAccountPk, fitting),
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

  Future<void> reject(SuggestionCardData card) => guarded(card, () async {
        await aiSuggestionStore.reject(card.suggestion);
        if (mounted) setState(() => card.outcome = SuggestionOutcome.rejected);
      });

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
    if (outdated) await refresh();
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

  Future<void> openQueue(_AccountSuggestions group) async {
    await pushRoute(context, ReviewQueuePage(externalAccountPk: group.account.externalAccountPk));
    await refresh();
  }

  // The ⋮ sheet of a card: Go to Transaction and Go to Candidate, as in the review queue. When the card has several
  // rows on that side, a second sheet asks for one of them.
  Future<void> more(SuggestionCardData card) async {
    ExternalAccount account = groupOf(card).account;
    dynamic picked = await openBottomSheet(context, _GoToSheet(card: card, account: account));
    if (picked is! ReviewGoTo) return;
    await runReviewAction(() async {
      if (picked == ReviewGoTo.bankRow) {
        ExternalTransaction? x = await pickOne(
          "review-pick-row".tr(),
          card.ownBanks,
          (x, onTap) => PickerRow(
            key: ValueKey("gemini-go-to-" + x.externalTransactionPk),
            title: externalTransactionName(x),
            meta: externalDateText(x.eventDate),
            amount: externalRowAmountText(context, x, account: account),
            amountColor: externalRowAmountColor(context, x),
            onTap: onTap,
          ),
        );
        if (x == null || !mounted) return;
        await goToBankRow(context, x);
      } else if (card.otherLeg case ExternalTransaction other) {
        await goToBankRow(context, other);
      } else {
        Set<String> linked = {
          for (SuggestionEntry e in card.entries)
            if (e.linked) e.entry.key,
        };
        Map<String, Transaction> transactions = {
          for (ReviewEntry e in card.candidates)
            if (e.ref.transactionPk case String pk) e.key: ?await database.tryGetTransactionFromPk(pk),
        };
        ReviewEntry? entry = await pickOne(
          "review-pick-entry".tr(),
          card.candidates,
          (entry, onTap) => ReviewEntryRow(
            key: ValueKey("gemini-go-to-" + entry.key),
            entry: entry,
            account: account,
            transaction: transactions[entry.key],
            linkStatus: linked.contains(entry.key) ? externalMatchStateLabel(ExternalMatchState.linked) : null,
            onTap: onTap,
          ),
        );
        if (entry == null || !mounted) return;
        await goToEntry(context, entry);
      }
      await refresh();
    });
  }

  // Asks for one of `rows` in a sheet. Returns the only one without asking.
  Future<T?> pickOne<T>(
    String title,
    List<T> rows,
    Widget Function(T row, VoidCallback onTap) rowOf,
  ) async {
    if (rows.length == 1) return rows.single;
    if (!mounted) return null;
    return reviewPickOne<T>(context, title, [
      for (T row in rows) (row, (onTap) => rowOf(row, onTap)),
    ]);
  }

  // Reads the cards that wait for the user again, and counts the rows left over. On the pages that this one opens, the
  // user can edit, link or delete the rows, and answer or clear the suggestions too. The store keeps a card that no
  // longer fits until the page opens the next time, because the user can still undo what they did.
  Future<void> refresh() async {
    outdated = false;
    for (_AccountSuggestions group in groups) {
      _AccountSuggestions now = await read(group.account, forget: false);
      if (!mounted) return;
      if (busy != null) {
        outdated = true;
        return;
      }
      // Another page asked again, or cleared the answer.
      if (now.run?.at != group.run?.at) return load();
      Map<String, SuggestionCardData> waiting = {
        for (SuggestionCardData card in now.cards) card.suggestion.fingerprint: card,
      };
      setState(() {
        group.cards = [
          for (SuggestionCardData card in group.cards)
            if (card.outcome != null) card else ?waiting[card.suggestion.fingerprint],
        ];
        group.missing = now.missing;
      });
    }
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
      await aiSuggestionStore.clear(group.account.externalAccountPk, further: [
        for (SuggestionCardData card in group.cards) card.suggestion,
      ]);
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
          if (several) ExternalSectionHeader(title: shadowAccountName(context, group.account)),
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
              onMore: () => more(card),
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
          .tr(args: [shadowAccountText(context, account)]);
    } else {
      text = [
        externalCount("gemini-suggestions-bank-rows", r.bankRows),
        externalCount("gemini-suggestions-transactions", r.cashcavalRows),
        if (r.asked == 0)
          "gemini-suggestions-nothing-fits".tr()
        else
          externalCount("gemini-suggestions-matches", r.asked),
        // An answer about another account can have found a transfer.
        if (cards.isEmpty && (r.found == 0 || (r.found == null && r.asked > 0))) "gemini-suggestions-none".tr(),
      ].join(" · ");
    }
    return ExternalCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AccountText(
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
    required this.onMore,
    this.busy = false,
    super.key,
  });

  final SuggestionCardData data;
  final ExternalAccount account;
  final bool busy;
  final VoidCallback onConfirm;
  final VoidCallback onReject;
  final VoidCallback onMore;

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
            tag: switch (data.accounts[x.externalAccountFk]) {
              ExternalAccount a => shadowAccountName(context, a),
              null => "gemini-tag-bank".tr(),
            },
            name: externalTransactionName(x),
            date: externalDateText(x.eventDate),
            amount: x.amount ?? x.originalAmount ?? 0,
            amountText: externalRowAmountText(context, x, account: data.accounts[x.externalAccountFk] ?? account),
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
          ReviewCardButtons(
            buttons: [
              (ValueKey("gemini-confirm-" + s.fingerprint), confirmLabel, onConfirm),
              (ValueKey("gemini-reject-" + s.fingerprint), "gemini-action-reject".tr(), onReject),
            ],
            onMore: onMore,
            busy: busy,
            deletes: s.kind == ReconcileKind.duplicate,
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

// The ⋮ sheet of a card. Pops which side of the card to go to.
class _GoToSheet extends StatelessWidget {
  const _GoToSheet({required this.card, required this.account});

  final SuggestionCardData card;
  final ExternalAccount account;

  @override
  Widget build(BuildContext context) {
    return PopupFramework(
      title: card.ownBanks.isEmpty
          ? suggestionKindTitle(card.suggestion.kind)
          : reviewRowsTitle(context, [for (ExternalTransaction x in card.ownBanks) (x, account)]),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // A duplicate can name two entries without a bank row.
          if (card.ownBanks.isNotEmpty) goToBankRowOption(() => popRoute(context, ReviewGoTo.bankRow)),
          if (card.otherLeg != null || card.candidates.isNotEmpty)
            goToEntryOption(
              () => popRoute(context, ReviewGoTo.entry),
              linked: card.entries.length == 1 && card.entries.single.linked,
              bankRow: card.otherLeg != null,
            ),
          SizedBox(height: 6),
        ],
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
