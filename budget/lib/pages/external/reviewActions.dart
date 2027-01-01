import 'dart:math';

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart'
    show
        MainAndSubcategory,
        addAssociatedTitles,
        deleteTransactionPopup,
        selectCategorySequence;
import 'package:budget/pages/addTransactionPage.dart' show AddTransactionPage;
import 'package:budget/widgets/accountText.dart';
import 'package:budget/widgets/transactionItems/itemActions.dart' show pickRestCategory;
import 'package:budget/widgets/transactionItems/pageItems.dart' show StartWithItems;
import 'package:budget/pages/editWalletsPage.dart' show selectWalletPopup;
import 'package:budget/pages/external/deleteExternalSheet.dart';
import 'package:budget/pages/external/addFromExternal.dart';
import 'package:budget/pages/external/cleanSlateSheet.dart';
import 'package:budget/pages/external/externalAccountCards.dart';
import 'package:budget/pages/external/externalTransactionPage.dart'
    show externalDateText;
import 'package:budget/pages/external/externalTransactionsPage.dart'
    show externalTransactionName;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/aiReconcileFlow.dart';
import 'package:budget/pages/external/goToTransaction.dart';
import 'package:budget/pages/external/newRowPrompt.dart';
import 'package:budget/pages/external/pairActions.dart';
import 'package:budget/pages/external/reviewQueuePage.dart'
    show ExternalMatchState, externalMatchStateColor, externalMatchStateLabel;
import 'package:budget/pages/external/typedTransactionSheet.dart' show openEditExternal;
import 'package:budget/struct/balanceTransfer.dart' show roundToDecimals;
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/editExternal.dart' show canEditExternal;
import 'package:budget/struct/external/cancelledPairs.dart' show pairPickerDays;
import 'package:budget/struct/external/cleanSlates.dart' show slateOf;
import 'package:budget/struct/external/duePayments.dart';
import 'package:budget/struct/external/reconcile.dart' show BalanceRowInput;
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/linkState.dart' show AccountLinkState, loadLinkState;
import 'package:budget/struct/external/merge.dart' show dayGap;
import 'package:budget/struct/external/newRowAsks.dart' show NewRowAsk;
import 'package:budget/struct/external/notificationRuntime.dart' show newRowAsks;
import 'package:budget/struct/external/entryNet.dart';
import 'package:budget/struct/external/openAmount.dart';
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/struct/ai/aiSettings.dart' show AiFeature, showsAiFeature;
import 'package:budget/struct/ai/categoryQuestion.dart' show CategoryAsk;
import 'package:budget/struct/ai/categorySuggester.dart' show CategorySuggester;
import 'package:budget/struct/merchantNames.dart' show textSimilarity;
import 'package:budget/struct/purchaseParts.dart' show deleteRow;
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/struct/transactionLinks.dart'
    show
        LinkCandidate,
        isTransferSide,
        isWholeComposite,
        lastBackOfTransferCategory,
        noCategoryPk,
        refundItemsDraft,
        refundableItemsOf,
        wholeCompositeKey;
import 'package:budget/struct/upcomingTransactionsFunctions.dart'
    show OccurrencePayment, markAsPaid, undoPayment;
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/linkPickerSheet.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/pickWithSuggestion.dart';
import 'package:budget/widgets/selectAmount.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/struct/textSearch.dart';
import 'package:budget/widgets/transactionPicker.dart';
import 'package:budget/widgets/util/longColumn.dart';
import 'package:drift/drift.dart' hide Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// The actions of the review queue that several screens share (EA-25, EA-27, EA-23): adding a bank
// row to Cashcaval, linking it to an entry, transfers, splits, refunds, settle-ups and ignoring. Each
// action awaits the decision functions, which run the matching engine before they return.

// How far from the bank row "Link to Existing…" looks at first, in days. Show Older adds a year each time, and a search
// looks at every day.
const int reviewLinkWindowDays = 30;

// How far from the bank row an entry that shares a word with it is a best match, whatever its amount. It is the shortest
// usual period of a series, so that one occurrence fits and not two.
const int reviewNamedMatchDays = 7;

// How many scheduled payments "Link to Existing…" lists before "Show 3 More". A single one more shows as well, because the
// button takes as much room.
const int reviewScheduledShown = 5;

// "Card fee · −12.50": a bank row's name and the amount that it shows.
String reviewRowTitle(
  BuildContext context,
  ExternalTransaction x,
  ExternalAccount account,
) => [
  externalTransactionName(x),
  if (externalRowAmount(x, account) != null) externalRowAmountText(context, x, account: account),
].join(" · ");

// "3 bank rows · −277.80": several bank rows of one account and their sum. Of several accounts, the
// count alone, and also when one has no amount in the account's currency.
String reviewRowsTitle(
  BuildContext context,
  List<(ExternalTransaction, ExternalAccount)> rows,
) {
  if (rows.length == 1) return reviewRowTitle(context, rows.single.$1, rows.single.$2);
  double? total = totalOfRows([for ((ExternalTransaction, ExternalAccount) r in rows) r.$1]);
  return [
    "external-chip-bank-rows".tr(args: [rows.length.toString()]),
    if (total != null &&
        rows.every((r) => r.$2.externalAccountPk == rows.first.$2.externalAccountPk))
      externalAmountText(context, total, account: rows.first.$2),
  ].join(" · ");
}

// Shows the snackbar of a review action. With `undo`, it says "Tap to undo", stays longer, and a tap
// runs `undo`.
void reviewSnackbar(
  String title, {
  String? description,
  IconData? icon,
  VoidCallback? undo,
}) {
  openSnackbar(
    SnackbarMessage(
      title: title,
      description: undo == null
          ? description
          : [
              if (description != null) description,
              "tap-to-undo".tr(),
            ].join(" · "),
      icon: icon ?? externalLinkIcon(),
      onTap: undo,
      timeout: Duration(milliseconds: undo == null ? 3500 : 6000),
    ),
  );
}

// Says that Cashcaval can't tell what bank rows in these currencies are worth.
void _sayNoRate(Set<String> currencies) => reviewSnackbar(
      "review-no-rate".tr(args: [currencies.map((c) => c.toUpperCase()).join(", ")]),
      icon: externalIcon(Icons.currency_exchange_outlined, Icons.currency_exchange_rounded),
    );

// Runs an action, and shows its error in a snackbar when it fails.
Future<void> runReviewAction(Future<void> Function() action) async {
  try {
    await action();
  } catch (e) {
    reviewSnackbar(
      "review-failed".tr(),
      description: e.toString(),
      icon: externalIcon(Icons.warning_outlined, Icons.warning_rounded),
    );
  }
}

// Lets the user pick one of `items` in a sheet titled `title`. With `padded` off, the items keep their own distance from
// the sides of the sheet. Returns null when the user closes the sheet.
Future<T?> reviewPickOne<T>(
  BuildContext context,
  String title,
  List<(T, Widget Function(VoidCallback))> items, {
  bool padded = true,
}) async {
  dynamic picked = await openBottomSheet(
    context,
    Builder(
      builder: (sheetContext) => PopupFramework(
        title: title,
        hasPadding: padded,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for ((T, Widget Function(VoidCallback)) item in items)
              item.$2(() => popRoute(sheetContext, item.$1)),
            SizedBox(height: 10),
          ],
        ),
      ),
    ),
  );
  return picked is T ? picked : null;
}

// Categories, amounts and the pending reimbursements account.

// Asks for a category for a bank row. Returns an empty choice when the user closes the sheet.
Future<MainAndSubcategory> pickReviewCategory(
  BuildContext context,
  ExternalTransaction x,
  ExternalAccount account,
) => pickWithSuggestion(
  CategoryAsk(
    title: externalTransactionName(x),
    amount: x.originalAmount ?? x.amount,
    currency: x.originalAmount == null ? account.currency : x.originalCurrency,
    income: cameIn([x]),
  ),
  (suggester) => selectCategorySequence(
    context,
    suggester: suggester,
    selectedCategory: null,
    setSelectedCategory: (_) {},
    selectedSubCategory: null,
    setSelectedSubCategory: (_) {},
    selectedIncomeInitial: cameIn([x]) ?? false,
    subtitle: reviewRowTitle(context, x, account),
  ),
);

// Asks for an amount in the currency of `walletPk`. Returns null when the user closes the sheet.
Future<double?> askReviewAmount(
  BuildContext context, {
  required String walletPk,
  required String title,
  double? initial,
}) async {
  double? entered = initial?.abs();
  bool confirmed = false;
  await openBottomSheet(
    context,
    fullSnap: true,
    PopupFramework(
      title: title,
      hasPadding: false,
      underTitleSpace: false,
      child: SelectAmount(
        padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
        walletPkForCurrency: walletPk,
        onlyShowCurrencyIcon: true,
        amountPassed: initial == null
            ? ""
            : removeTrailingZeroes(initial.abs().toString()),
        setSelectedAmount: (amount, _) => entered = amount,
        next: () {
          confirmed = true;
          popRoute(context);
        },
        nextLabel: "set-amount".tr(),
      ),
    ),
  );
  return confirmed ? entered : null;
}

// Returns the pending reimbursements account, asking for it once with a wallet picker and saving it
// in the app's settings (§5.6). Returns null when the user closes the picker, or when `walletPk`,
// the bank row's own account, is the pending reimbursements account.
Future<String?> ensurePendingReimbursementsWallet(
  BuildContext context, {
  required String walletPk,
}) async {
  AllWallets wallets = Provider.of<AllWallets>(context, listen: false);
  String? saved = appStateSettings["pendingReimbursementsWalletPk"];
  if (saved != null && wallets.indexedByPk[saved] != null) {
    if (saved != walletPk) return saved;
    reviewSnackbar(
      "review-pending-is-this-account".tr(),
      icon: externalIcon(Icons.info_outlined, Icons.info_rounded),
    );
    return null;
  }
  TransactionWallet? picked = await selectWalletPopup(
    context,
    title: "review-pending-account".tr(),
    subtitle: "review-pending-account-description".tr(),
    removeWalletPks: [walletPk],
    allowEditWallet: false,
    allowDeleteWallet: false,
  );
  if (picked == null) return null;
  await updateSettings(
    "pendingReimbursementsWalletPk",
    picked.walletPk,
    updateGlobalState: false,
  );
  return picked.walletPk;
}

// The pending reimbursements account's `accountName`, or null while it isn't set.
String? pendingReimbursementsWalletName(BuildContext context) {
  String? pk = appStateSettings["pendingReimbursementsWalletPk"];
  TransactionWallet? wallet =
      pk == null ? null : Provider.of<AllWallets>(context, listen: false).indexedByPk[pk];
  return wallet == null ? null : accountName(wallet);
}

// Add.

// Adds a bank row to Cashcaval with its renamed merchant and category, asking for a category when none
// is known. Returns whether it added the row.
Future<bool> reviewAdd(
  BuildContext context,
  ExternalTransaction x,
  ExternalAccount account,
) async {
  ExternalDraft? draft = await draftFromExternal(
    database,
    x.externalTransactionPk,
  );
  if (draft == null || !context.mounted) return false;
  String? categoryPk = draft.categoryPk;
  String? subCategoryPk = draft.subCategoryPk;
  TransactionCategory? picked;
  if (categoryPk == null) {
    MainAndSubcategory choice = await pickReviewCategory(context, x, account);
    if (choice.main == null) return false;
    picked = choice.main;
    categoryPk = choice.main!.categoryPk;
    subCategoryPk = choice.sub?.categoryPk;
  }
  return addRowInCategory(
    x,
    draft,
    categoryPk: categoryPk,
    subCategoryPk: subCategoryPk,
    picked: picked,
  );
}

// Adds a bank row as a transaction in a category and shows the snackbar with Undo. A category that
// the user `picked` is remembered for the row's title. Returns whether the row was added.
Future<bool> addRowInCategory(
  ExternalTransaction x,
  ExternalDraft draft, {
  required String categoryPk,
  String? subCategoryPk,
  TransactionCategory? picked,
}) async {
  ExternalMatchDecision? before =
      await database.externalAccountsDao.decisionOf(x.externalTransactionPk);
  String? pk = await quickAddExternal(
    database,
    x.externalTransactionPk,
    categoryPk: categoryPk,
    subCategoryPk: subCategoryPk,
  );
  if (pk == null) return false;
  if (picked != null && draft.title.isNotEmpty) {
    await addAssociatedTitles(draft.title, picked);
  }
  reviewSnackbar(
    "review-added".tr(),
    description: draft.title,
    icon: externalIcon(Icons.add_circle_outline, Icons.add_circle_rounded),
    undo: () => _undoAdded(x, pk, before),
  );
  return true;
}

// Deletes the transaction that an action added for a bank row, and puts the row back in the queue. `before` is the row's
// decision from before.
Future<void> _undoAdded(ExternalTransaction x, String pk, ExternalMatchDecision? before) =>
    runReviewAction(() async {
      await deleteRow(database, pk);
      await restoreDecision(database, x.externalTransactionPk, before);
    });

// Adds several bank rows: those whose category is known at once, then the others through the sheet of
// EA-47, one by one, with its "1 of 2". A row the user skips stays under Unmatched. Returns how many
// it added; a row that went to the add page isn't among them.
Future<int> reviewAddSeveral(
  BuildContext context,
  List<(ExternalTransaction, ExternalAccount)> rows,
) async {
  int added = 0;
  List<NewRowAsk> unknown = [];
  Set<String> withoutRate = {};
  for ((ExternalTransaction, ExternalAccount) row in rows) {
    if (await worthOf(database, row.$1, row.$2) == null) {
      withoutRate.add(row.$1.originalCurrency ?? "");
      continue;
    }
    ExternalDraft? draft = await draftFromExternal(
      database,
      row.$1.externalTransactionPk,
    );
    if (draft == null) continue;
    if (draft.categoryPk == null) {
      unknown.add(NewRowAsk(account: row.$2, row: row.$1, draft: draft));
      continue;
    }
    if (await quickAddExternal(database, row.$1.externalTransactionPk) != null) {
      added++;
    }
  }
  // One request for all the rows, before the first sheet.
  List<CategorySuggester> suggesters = CategorySuggester.together([
    for (NewRowAsk ask in unknown) categoryAskOfRow(ask),
  ]);
  for (int i = 0; i < unknown.length; i++) {
    // Another page is in front when the sheet closed for it, such as Edit Categories from its menu.
    if (!context.mounted || ModalRoute.of(context)?.isCurrent == false) break;
    NewRowAsk ask = unknown[i];
    if (await settledRowOf(database, ask.pk) != null) continue;
    if (!context.mounted) break;
    NewRowChoice choice = await openNewRowSheet(
      context,
      ask,
      position: i + 1,
      count: unknown.length,
      suggester: suggesters[i],
    );
    // Whatever the answer, the home screen doesn't ask about the row again.
    await newRowAsks.answered(ask.pk);
    if (await settledRowOf(database, ask.pk) != null) continue;
    if (choice.tapped == NewRowAnswer.editing) {
      if (context.mounted) await openAddFromExternal(context, ask.pk);
      continue;
    }
    TransactionCategory? category = choice.category.main;
    if (category == null) continue;
    String? pk = await quickAddExternal(
      database,
      ask.pk,
      categoryPk: category.categoryPk,
      subCategoryPk: choice.category.sub?.categoryPk,
    );
    if (pk == null) continue;
    added++;
    await addAssociatedTitles(externalTransactionName(ask.row), category);
  }
  for (CategorySuggester suggester in suggesters) {
    suggester.dispose();
  }
  if (added > 0) {
    reviewSnackbar(
      externalCount("review-added-several", added),
      icon: externalIcon(Icons.add_circle_outline, Icons.add_circle_rounded),
    );
  }
  if (withoutRate.isNotEmpty) _sayNoRate(withoutRate);
  return added;
}

// Link to existing.

// A Cashcaval entry the link picker offers, with the transaction that shows its category.
class ReviewEntryChoice {
  const ReviewEntryChoice(
    this.entry, {
    this.transaction,
    this.items = const [],
    this.pending = false,
    this.nearDue = false,
    this.sharesName = false,
    this.gap = 0,
    this.linked = false,
    this.open,
    this.net,
  });
  final ReviewEntry entry;
  // The plain transaction, for its category icon. Null for a composite.
  final Transaction? transaction;
  // The items of a composite, in order.
  final List<Transaction> items;
  // Whether linking a bank row marks it paid.
  final bool pending;
  // Whether a pending entry is due around the day of a bank row (isNearDue).
  final bool nearDue;
  // Whether the name shares a word with a bank row.
  final bool sharesName;
  // The days between the entry and the nearest bank row.
  final int gap;
  // Whether other bank rows are linked to it.
  final bool linked;
  // What those leave open for the bank rows (openAmount.dart). Null when they leave nothing.
  final double? open;
  // What a paid entry without rows comes to with its fees and the money that came back that day, or null without any
  // (entryNet.dart).
  final double? net;

  // Whether what is open is `amount`, alone or with the fees and what came back.
  bool hasOpen(double? amount) => amount != null && distanceTo(amount) < 0.005 && open != null;

  // How far `amount` is from what is open, or from the total when nothing is.
  double distanceTo(double amount) =>
      [open ?? entry.resolved.total, ?net].map((fits) => (fits - amount).abs()).reduce(min);

  // Whether the entry stands among the best matches for bank rows of `amount`: it has the same amount open, or its name
  // agrees and it is a few days away. An occurrence that is due much later has the name and the amount of the one before
  // it, so a pending entry also has to be due around the day of the rows.
  bool isBestFor(double? amount) =>
      open != null &&
      (!pending || nearDue) &&
      (hasOpen(amount) || sharesName && gap <= reviewNamedMatchDays);
}

// Returns the Cashcaval entries of the account's wallet within `days` of the bank rows, or of any day without `days`:
// the ones whose open amount is closest to their sum first, then nearest to one of their dates, and last the ones whose
// own bank rows leave nothing open. A row without an amount in the account's currency leaves the dates alone to sort
// by. Pending entries are among them, by due date, when the money goes the same way and one of the rows can pay them
// (canPayOn), however far the due date is. `except` holds entry keys to leave out. `search` keeps the entries whose
// name or note, or an item's, contains it, or whose amount starts with it. `links` are the links of the account, for a
// caller that has them.
Future<List<ReviewEntryChoice>> cashcavalEntriesNear(
  FinanceDatabase db,
  ExternalAccount account,
  List<ExternalTransaction> rows, {
  int? days = reviewLinkWindowDays,
  Set<String> except = const {},
  String search = "",
  AccountLinkState? links,
}) async {
  AccountLinkState state = links ?? await loadLinkState(db, account);
  Set<String> picked = {for (ExternalTransaction x in rows) x.externalTransactionPk};
  List<DateTime> dates = [for (ExternalTransaction x in rows) x.eventDate.justDay()]..sort();
  double? amount = totalOfRows(rows);
  bool? incoming = cameIn(rows);
  List<Transaction> paid =
      await (db.select(db.transactions)..where(
            (t) =>
                t.walletFk.equals(account.walletFk) &
                t.paid.equals(true) &
                (days == null
                    ? const Constant(true)
                    : t.dateCreated.isBiggerOrEqualValue(
                            dates.first.subtract(Duration(days: days)),
                          ) &
                          t.dateCreated.isSmallerThanValue(
                            dates.last.add(Duration(days: days + 1)),
                          )),
          ))
          .get();
  List<Transaction> pending = [
    for (Transaction t in await (db.select(db.transactions)..where(
          (t) => t.walletFk.equals(account.walletFk) & t.paid.equals(false) & t.type.isNotNull(),
        ))
        .get())
      if (isPendingEntry(t) && (days == null || dates.any((day) => canPayOn(t, day, days: days)))) t,
  ];
  // The transactions of each entry: one, or the items of a composite.
  Map<CashcavalEntryRef, List<Transaction>> parts = {};
  for (Transaction t in paid.followedBy(pending)) {
    CashcavalEntryRef ref = entryRefOf(t);
    if (!except.contains(entryKey(ref))) parts.putIfAbsent(ref, () => []).add(t);
  }
  Map<CashcavalEntryRef, ResolvedEntry> composites = await resolveEntries(db, {
    for (CashcavalEntryRef ref in parts.keys)
      if (ref.compositePk != null) ref,
  });
  Map<String, double> sums =
      await linkedSums(db, account.walletFk, linked: state.externalsByEntry.keys.toSet());
  SearchQuery query = SearchQuery(search);
  String rowText = [
    for (ExternalTransaction x in rows) ...[x.displayName, x.counterparty, x.note],
  ].nonNulls.join(" ");
  List<ReviewEntryChoice> found = [];
  parts.forEach((ref, items) {
    Transaction first = items.first;
    ResolvedEntry? resolved =
        ref.compositePk == null ? resolvedTransaction(first) : composites[ref];
    if (resolved == null) return;
    bool income = ref.compositePk == null ? first.income : resolved.income;
    if (!first.paid && (incoming ?? income) != income) return;
    if (!query.isEmpty &&
        !query.matchesAny([resolved.name, for (Transaction t in items) ...[t.name, t.note]]) &&
        !amountMatchesSearch([resolved.total, resolved.originalAmount], search)) {
      return;
    }
    // The rows that look for an entry don't count against the one that they are linked to now.
    List<ExternalTransaction> linked = [
      for (ExternalTransaction x in state.paymentsOf(entryKey(ref)))
        if (!picked.contains(x.externalTransactionPk)) x,
    ];
    double? sum = first.paid ? sums[entryKey(ref)] : null;
    double? net = sum == null ? null : resolved.total + sum;
    double? open = openAmountOf(
      resolved,
      linked,
      net: net,
      accepted: linked.any((x) => state.decisions[x.externalTransactionPk]?.acceptedDifference ?? false),
    );
    // Money that goes the other way can't fill what is open.
    if (linked.isNotEmpty && open != null && incoming != null && open > 0 != incoming) open = null;
    found.add(ReviewEntryChoice(
      ReviewEntry(ref: ref, resolved: resolved),
      transaction: ref.compositePk == null ? first : null,
      items: ref.compositePk == null
          ? const []
          : ([...items]..sort((a, b) => (a.compositeOrder ?? 0).compareTo(b.compositeOrder ?? 0))),
      pending: !first.paid,
      nearDue: !first.paid && dates.any((day) => isNearDue(first, day, days: reviewLinkWindowDays)),
      sharesName: textSimilarity(resolved.name, rowText) > 0,
      gap: [for (DateTime day in dates) dayGap(day, resolved.date).abs()].reduce(min),
      linked: linked.isNotEmpty,
      open: open,
      net: linked.isEmpty ? net : null,
    ));
  });
  return found..sort((a, b) {
    int byOpen = _yesFirst(a.open != null, b.open != null);
    if (byOpen != 0) return byOpen;
    int byAmount = amount == null
        ? 0
        : a.distanceTo(amount).compareTo(b.distanceTo(amount));
    if (byAmount != 0) return byAmount;
    int byGap = a.gap.compareTo(b.gap);
    return byGap != 0 ? byGap : a.entry.key.compareTo(b.entry.key);
  });
}

int _yesFirst(bool a, bool b) => (a ? 0 : 1).compareTo(b ? 0 : 1);

// Opens the picker of Cashcaval entries near bank rows of one account and returns the chosen one, or
// null.
Future<ReviewEntry?> pickCashcavalEntry(
  BuildContext context,
  List<ExternalTransaction> rows,
  ExternalAccount account, {
  Set<String> except = const {},
}) async {
  AccountLinkState links = await loadLinkState(database, account);
  List<ReviewEntryChoice> choices =
      await cashcavalEntriesNear(database, account, rows, except: except, links: links);
  Map<String, TransactionCategory> categories = {
    for (TransactionCategory c in await database.getAllCategories(
      includeSubCategories: true,
    ))
      c.categoryPk: c,
  };
  if (!context.mounted) return null;
  // Never disposed, because the sheet still builds rows with it while it slides out.
  ValueNotifier<ReviewEntryChoice?> chosen = ValueNotifier(null);
  dynamic picked = await openBottomSheet(
    context,
    _EntryPickerSheet(
      rows: rows,
      account: account,
      except: except,
      links: links,
      choices: choices,
      categories: categories,
      chosen: chosen,
    ),
    fullSnap: true,
    footer: (context) => PickerFooter(
      listenable: chosen,
      builder: (context) => Button(
        key: const ValueKey("review-link-confirm"),
        label: "link".tr(),
        expandedLayout: true,
        disabled: chosen.value == null,
        onTap: () => popRoute(context, chosen.value!.entry),
      ),
    ),
  );
  return picked is ReviewEntry ? picked : null;
}

// Links bank rows of one account to a Cashcaval entry, and shows the snackbar with Undo. A pending entry is
// marked paid with the bank's amount and date, and the snackbar then tells when it is due next. `asPayment` says that
// the user picked the rows to pay the entry. `unlink` holds rows of the entry that lose it. Returns whether it stored
// the change: when the rows can't pay the entry, the snackbar says why.
Future<bool> reviewLinkRows(
  List<String> pks,
  CashcavalEntryRef ref, {
  required String name,
  bool asPayment = false,
  List<String> unlink = const [],
}) async {
  Map<String, ExternalMatchDecision?> before = {
    for (String pk in [...pks, ...unlink]) pk: await database.externalAccountsDao.decisionOf(pk),
  };
  for (String pk in unlink) {
    await unlinkExternal(database, pk);
  }
  OccurrencePayment? made;
  PaymentMisfit? misfit = pks.isEmpty ? null : await linkRowsToEntry(
    database,
    pks,
    ref,
    asPayment: asPayment,
    markPaid: (due, amount, date) async => made = await markAsPaid(
      transaction: due,
      paidAmount: amount,
      paidDate: date,
      showMessage: false,
    ),
  );
  if (misfit != null) {
    reviewSnackbar(
      "review-not-linked".tr(),
      description: switch (misfit) {
        PaymentMisfit.account => "review-not-linked-account",
        PaymentMisfit.direction => "review-not-linked-direction",
      }.tr(),
      icon: externalIcon(Icons.link_off_outlined, Icons.link_off_rounded),
    );
    return false;
  }
  OccurrencePayment? payment = made;
  String? next = payment == null || payment.added.isEmpty
      ? payment?.message?.title
      : payment.message?.description;
  reviewSnackbar(
    (pks.isEmpty
            ? "review-unlinked"
            : payment == null
            ? "review-linked"
            : "review-marked-paid")
        .tr(),
    description: next ?? name,
    icon: payment == null
        ? null
        : externalIcon(Icons.check_circle_outline, Icons.check_circle_rounded),
    undo: () => runReviewAction(() async {
      // The entry is unpaid again before the engine runs, so the engine can't link the row to it.
      if (payment != null) await undoPayment(payment);
      for (MapEntry<String, ExternalMatchDecision?> d in before.entries) {
        await restoreDecision(database, d.key, d.value);
      }
    }),
  );
  return true;
}

// Links a bank row to an entry the user picks (Link to Existing…, Link to Another, Change).
// `replacing` is the entry it is linked to now, which the picker leaves out.
Future<bool> reviewLinkToExisting(
  BuildContext context,
  ExternalTransaction x,
  ExternalAccount account, {
  CashcavalEntryRef? replacing,
}) async {
  ReviewEntry? entry = await pickCashcavalEntry(
    context,
    [x],
    account,
    except: {if (replacing != null) entryKey(replacing)},
  );
  if (entry == null) return false;
  return reviewLinkRows(
    [x.externalTransactionPk],
    entry.ref,
    name: entry.resolved.name,
  );
}

// Links bank rows to one entry the user picks: Others on a suggestion, and Link to Existing on
// selected rows. Several rows link as a group, whose sum the picker compares with each entry. An
// entry belongs to one account, so rows of several accounts can't share one. `except` holds entry
// keys to leave out.
Future<bool> reviewLinkSeveral(
  BuildContext context,
  List<(ExternalTransaction, ExternalAccount)> rows, {
  Set<String> except = const {},
}) async {
  ExternalAccount account = rows.first.$2;
  if (rows.any((r) => r.$2.externalAccountPk != account.externalAccountPk)) {
    reviewSnackbar(
      "review-link-one-account".tr(),
      description: "review-link-one-account-description".tr(),
      icon: externalIcon(Icons.info_outlined, Icons.info_rounded),
    );
    return false;
  }
  ReviewEntry? entry = await pickCashcavalEntry(
    context,
    [for ((ExternalTransaction, ExternalAccount) r in rows) r.$1],
    account,
    except: except,
  );
  if (entry == null) return false;
  return reviewLinkRows(
    [for ((ExternalTransaction, ExternalAccount) r in rows) r.$1.externalTransactionPk],
    entry.ref,
    name: entry.resolved.name,
  );
}

class _EntryPickerSheet extends StatefulWidget {
  const _EntryPickerSheet({
    required this.rows,
    required this.account,
    required this.except,
    required this.links,
    required this.choices,
    required this.categories,
    required this.chosen,
  });

  final List<ExternalTransaction> rows;
  final ExternalAccount account;
  final Set<String> except;
  final AccountLinkState links;
  // What the list holds at first.
  final List<ReviewEntryChoice> choices;
  final Map<String, TransactionCategory> categories;
  final ValueNotifier<ReviewEntryChoice?> chosen;

  @override
  State<_EntryPickerSheet> createState() => _EntryPickerSheetState();
}

class _EntryPickerSheetState extends State<_EntryPickerSheet> {
  String search = "";
  PickerSort sort = PickerSort.of(PickerSort.entriesKey);
  late List<ReviewEntryChoice> choices = widget.choices;
  int days = reviewLinkWindowDays;
  // Whether the list shows all scheduled payments, not only the first ones.
  bool allScheduled = false;
  final PickerExpanded expanded = PickerExpanded();
  late final Listenable changes = Listenable.merge([widget.chosen, expanded]);
  // Counts the loads, so that only the newest one shows.
  int asked = 0;

  bool get searching => search.trim().isNotEmpty;

  @override
  void dispose() {
    expanded.dispose();
    super.dispose();
  }

  bool isListed(ReviewEntryChoice? choice) =>
      choice == null || choices.any((c) => c.entry.key == choice.entry.key);

  void choose(ReviewEntryChoice choice) {
    bool listed = isListed(widget.chosen.value);
    widget.chosen.value = choice;
    // A choice that the list doesn't hold stands above it, and goes when another one takes its place.
    if (!listed) setState(() {});
  }

  Future<void> reload() async {
    int turn = ++asked;
    List<ReviewEntryChoice> found = await cashcavalEntriesNear(
      database,
      widget.account,
      widget.rows,
      days: searching ? null : days,
      except: widget.except,
      search: search,
      links: widget.links,
    );
    if (mounted && turn == asked) setState(() => choices = found);
  }

  // The rows of an entry: its own, and those of its items while it is expanded. A tap on a composite chooses it and
  // shows its items, and the next taps hide them and show them again. A bank row is linked to a whole composite, so a
  // tap on an item chooses that.
  Widget rowsOf(ReviewEntryChoice choice, {bool sameAmount = false}) {
    String key = choice.entry.key;
    return PickerPart<(bool, bool)>(
      key: ValueKey("review-part-" + key),
      listenable: changes,
      value: () => (widget.chosen.value?.entry.key == key, expanded.contains(key)),
      builder: (context, now) => _rowsOf(choice, chosen: now.$1, open: now.$2, sameAmount: sameAmount),
    );
  }

  Widget _rowsOf(ReviewEntryChoice choice, {required bool chosen, required bool open, required bool sameAmount}) {
    String key = choice.entry.key;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ReviewEntryRow(
          key: ValueKey("review-entry-" + key),
          entry: choice.entry,
          account: widget.account,
          transaction: choice.transaction,
          pending: choice.pending,
          linkStatus: !choice.linked
              ? choice.net == null
                    ? null
                    : "links-net".tr(args: [
                        externalAmountText(context, choice.net!, account: widget.account),
                      ])
              : choice.open == null
              ? externalMatchStateLabel(ExternalMatchState.linked)
              : "review-linked-open".tr(args: [
                  externalAmountText(context, choice.open!, account: widget.account),
                ]),
          linkStatusColor: choice.linked || choice.net == null
              ? null
              : getColor(context, choice.net! < 0 ? "expenseAmount" : "incomeAmount"),
          category: widget.categories[choice.transaction?.categoryFk],
          sameAmount: sameAmount,
          control: choice.items.isEmpty
              ? PickerCheck(chosen)
              : PickerFoldCheck(key: ValueKey("review-expand-" + key), checked: chosen, expanded: open),
          onTap: () {
            if (choice.items.isNotEmpty) chosen ? expanded.toggle(key) : expanded.open(key);
            if (!chosen) choose(choice);
          },
        ),
        if (open)
          for (Transaction item in choice.items)
            PickerItem(
              child: ReviewEntryRow(
                key: ValueKey("review-item-" + item.transactionPk),
                entry: ReviewEntry(
                  ref: CashcavalEntryRef(transactionPk: item.transactionPk),
                  resolved: resolvedTransaction(item),
                ),
                account: widget.account,
                transaction: item,
                category: widget.categories[item.categoryFk],
                keepControlRoom: true,
                onTap: () => choose(choice),
              ),
            ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    ExternalAccount account = widget.account;
    TransactionWallet? wallet = Provider.of<AllWallets>(context).indexedByPk[account.walletFk];
    TextFont subtitle(String text) => TextFont(text: text, fontSize: 15, maxLines: 5);
    double? total = totalOfRows(widget.rows);
    bool sameAmount(ReviewEntryChoice c) => c.hasOpen(total);
    bool byMatch = sort.field == PickerSortField.bestMatch;
    // The best matches and the scheduled payments stand apart, as long as the list goes by the best match.
    bool isScheduled(ReviewEntryChoice c) => c.pending && c.open != null && !c.isBestFor(total);
    List<ReviewEntryChoice> best = byMatch
        ? ([
            for (ReviewEntryChoice c in choices)
              if (c.isBestFor(total)) c,
          ]..sort((a, b) => _compareBest(a, b, total)))
        : const [];
    List<ReviewEntryChoice> scheduled = byMatch
        ? ([
            for (ReviewEntryChoice c in choices)
              if (isScheduled(c)) c,
          ]..sort((a, b) => _compareScheduled(a, b, total)))
        : const [];
    List<ReviewEntryChoice> others = byMatch
        ? [
            for (ReviewEntryChoice c in choices)
              if (!c.isBestFor(total) && !isScheduled(c)) c,
          ]
        : sort.sorted(choices, date: (c) => c.entry.resolved.date, amount: (c) => c.entry.resolved.total);
    // The chosen entry stays in sight when the days or the search leave it out.
    ReviewEntryChoice? chosen = widget.chosen.value;
    List<ReviewEntryChoice> shownScheduled =
        allScheduled || searching || scheduled.length <= reviewScheduledShown + 1
        ? scheduled
        : [
            for ((int, ReviewEntryChoice) c in scheduled.indexed)
              if (c.$1 < reviewScheduledShown || c.$2.entry.key == chosen?.entry.key) c.$2,
          ];
    int hidden = scheduled.length - shownScheduled.length;
    return PopupFramework(
      title: "review-link-title".tr(),
      customSubtitleWidget: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          subtitle(reviewRowsTitle(context, [for (ExternalTransaction x in widget.rows) (x, account)])),
          if (wallet != null)
            AccountText(text: accountName(wallet), fontSize: 14, textColor: externalSecondaryText(context)),
          if (choices.any((c) => c.pending)) subtitle("review-link-marks-paid".tr()),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PickerSearchField(
            key: const ValueKey("review-link-search"),
            label: "link-search".tr(),
            onChanged: (value) {
              search = value;
              reload();
            },
          ),
          PickerSortChips(
            key: const ValueKey("review-link-sort"),
            sort: sort,
            settingsKey: PickerSort.entriesKey,
            onChanged: (value) => setState(() => sort = value),
          ),
          if (chosen != null && !isListed(chosen)) rowsOf(chosen, sameAmount: sameAmount(chosen)),
          if (choices.isEmpty)
            PickerEmpty(searching
                ? "external-transactions-no-match".tr()
                : "review-link-none".tr(args: [days.toString()])),
          LongColumn(
            children: [
              if (best.isNotEmpty) PickerSectionTitle("best-match".tr()),
              for (ReviewEntryChoice c in best) rowsOf(c, sameAmount: sameAmount(c)),
              if (scheduled.isNotEmpty) PickerSectionTitle("scheduled".tr()),
              for (ReviewEntryChoice c in shownScheduled) rowsOf(c, sameAmount: sameAmount(c)),
              if (hidden > 0)
                PickerShowMore(
                  buttonKey: const ValueKey("review-link-more-scheduled"),
                  text: "show-n-more".tr(args: [hidden.toString()]),
                  onTap: () => setState(() => allScheduled = true),
                ),
              if ((best.isNotEmpty || scheduled.isNotEmpty) && others.isNotEmpty)
                PickerSectionTitle("other-transactions".tr()),
              for (ReviewEntryChoice c in others) rowsOf(c, sameAmount: sameAmount(c)),
            ],
            end: searching
                ? null
                : PickerShowOlder(onTap: () {
                    days += 365;
                    reload();
                  }),
          ),
        ],
      ),
    );
  }
}

// Compares two best matches for bank rows of `amount`: the same amount first, then the nearest day.
int _compareBest(ReviewEntryChoice a, ReviewEntryChoice b, double? amount) {
  int byAmount = _yesFirst(a.hasOpen(amount), b.hasOpen(amount));
  if (byAmount != 0) return byAmount;
  int byGap = a.gap.compareTo(b.gap);
  return byGap != 0 ? byGap : a.entry.key.compareTo(b.entry.key);
}

// Compares two scheduled payments by how well bank rows of `amount` fit them: those that share a word with one first, then
// those of the same amount, then the one that is due nearest. Any other amount says little, because a bill can be scheduled
// at 0 or at a rough amount.
int _compareScheduled(ReviewEntryChoice a, ReviewEntryChoice b, double? amount) {
  int byName = _yesFirst(a.sharesName, b.sharesName);
  return byName != 0 ? byName : _compareBest(a, b, amount);
}

// A Cashcaval entry in a list: its category icon (a receipt for a composite), name, date and amount. A
// pending entry shows its due date, and its amount in light text.
class ReviewEntryRow extends StatelessWidget {
  const ReviewEntryRow({
    required this.entry,
    required this.account,
    this.transaction,
    this.pending,
    this.category,
    this.sameAmount = false,
    this.linkStatus,
    this.linkStatusColor,
    this.control,
    this.keepControlRoom = false,
    this.onTap,
    super.key,
  });

  final ReviewEntry entry;
  final ExternalAccount account;
  final Transaction? transaction;
  // Whether the entry waits to be paid. Null reads it from the transaction.
  final bool? pending;
  final TransactionCategory? category;
  final bool sameAmount;
  // Tells that bank rows are linked to the entry, or what it comes to with its fees and what came back. Null for neither.
  final String? linkStatus;
  // Null for the colour of a linked row.
  final Color? linkStatusColor;
  // Shows whether the row is chosen, in a list to choose from (PickerRow).
  final PickerControl? control;
  final bool keepControlRoom;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    double total = entry.resolved.total;
    String name = entry.resolved.name.trim() != ""
        ? entry.resolved.name.trim()
        : entry.isComposite
        ? "receipt".tr()
        : category?.name ?? entry.resolved.title;
    bool pending = this.pending ??
        (transaction != null && isPendingEntry(transaction!));
    String day = externalDateText(entry.resolved.date);
    return PickerRow(
      categoryPk: transaction?.categoryFk,
      category: category,
      title: name,
      meta: pending ? "review-due".tr(args: [day]).capitalizeFirst : day,
      highlight: sameAmount ? "same-amount".tr() : "",
      amount: entryAmountText(context, entry.resolved, account: account),
      amountColor: pending
          ? externalSecondaryText(context)
          : getColor(context, total < 0 ? "expenseAmount" : "incomeAmount"),
      amountNote: entryOriginalText(context, entry.resolved),
      status: linkStatus,
      statusColor: linkStatusColor ?? externalMatchStateColor(context, ExternalMatchState.linked),
      control: control,
      keepControlRoom: keepControlRoom,
      onTap: onTap,
    );
  }
}

// Transfers, settle-ups and splits.

// Asks for the other leg's amount when the other account has another currency. Returns the signed
// amount for the other account, null when both share a currency, or false when the user closed
// the sheet.
Future<Object?> _otherLegAmount(
  BuildContext context,
  ExternalTransaction x,
  ExternalAccount account,
  String otherWalletPk,
) async {
  AllWallets wallets = Provider.of<AllWallets>(context, listen: false);
  TransactionWallet? other = wallets.indexedByPk[otherWalletPk];
  if (other == null ||
      other.currency == wallets.indexedByPk[account.walletFk]?.currency) {
    return null;
  }
  // The bank names what the other account got, as for a cash withdrawal abroad.
  if (x.originalAmount != null && x.originalCurrency?.toLowerCase() == other.currency) {
    return -x.originalAmount!;
  }
  double? amount = await askReviewAmount(
    context,
    walletPk: otherWalletPk,
    title: "review-other-amount".tr(args: [other.name]),
  );
  if (amount == null) return false;
  return cameIn([x]) ?? false ? -amount.abs() : amount.abs();
}

// Records a bank row as a transfer with another Cashcaval account the user picks.
Future<bool> reviewTransfer(
  BuildContext context,
  ExternalTransaction x,
  ExternalAccount account,
) async {
  TransactionWallet? other = await selectWalletPopup(
    context,
    subtitle: "review-transfer-pick-account".tr(),
    removeWalletPks: [account.walletFk],
    allowEditWallet: false,
    allowDeleteWallet: false,
  );
  if (other == null || !context.mounted) return false;
  Object? otherAmount = await _otherLegAmount(
    context,
    x,
    account,
    other.walletPk,
  );
  if (otherAmount == false) return false;
  String? leg = await transferWithWallet(
    database,
    x.externalTransactionPk,
    otherWalletPk: other.walletPk,
    otherAmount: otherAmount as double?,
  );
  if (leg == null) return false;
  reviewSnackbar(
    "review-transferred".tr(),
    description: other.name,
    icon: externalIcon(Icons.compare_arrows_outlined, Icons.compare_arrows_rounded),
  );
  return true;
}

// Records a row from a person as a settle-up: a transfer with the pending reimbursements account.
Future<bool> reviewSettleUp(
  BuildContext context,
  ExternalTransaction x,
  ExternalAccount account,
) async {
  String? pending = await ensurePendingReimbursementsWallet(
    context,
    walletPk: account.walletFk,
  );
  if (pending == null || !context.mounted) return false;
  Object? otherAmount = await _otherLegAmount(context, x, account, pending);
  if (otherAmount == false) return false;
  String name = externalTransactionName(x);
  String? leg = otherAmount == null
      ? await settleUp(
          database,
          x.externalTransactionPk,
          pendingWalletPk: pending,
          title: name,
        )
      : await transferWithWallet(
          database,
          x.externalTransactionPk,
          otherWalletPk: pending,
          title: name,
          otherAmount: otherAmount as double,
        );
  if (leg == null) return false;
  reviewSnackbar(
    "review-settled-up".tr(),
    description: name,
    icon: externalIcon(Icons.handshake_outlined, Icons.handshake_rounded),
  );
  return true;
}

// Opens the composite editor on a new draft for a bank row: its total is the bank amount, kept
// while the user adds items. With `shared`, the draft starts with the user's share as an expense
// or income item and the others' share as a transfer item to the pending reimbursements account.
// Records the decision `created` with what the editor saved.
Future<bool> reviewSplit(
  BuildContext context,
  ExternalTransaction x,
  ExternalAccount account, {
  bool shared = false,
}) async {
  ExternalDraft? draft = await draftFromExternal(
    database,
    x.externalTransactionPk,
  );
  if (draft == null || !context.mounted) return false;
  String? pending;
  if (shared) {
    pending = await ensurePendingReimbursementsWallet(
      context,
      walletPk: account.walletFk,
    );
    if (pending == null || !context.mounted) return false;
  }
  int decimals =
      Provider.of<AllWallets>(
        context,
        listen: false,
      ).indexedByPk[account.walletFk]?.decimals ??
      2;
  if (draft.payment != null) decimals = 2;
  double total = draft.payment?.originalAmount ?? draft.amount;
  double mine = roundToDecimals(total / 2, decimals);
  CompositeDraft composite = CompositeDraft(
    name: draft.title,
    walletPk: account.walletFk,
    date: draft.date,
    total: total,
    currency: draft.payment,
    source: CompositeSource.external,
    categoryPk: draft.categoryPk,
    subCategoryPk: draft.subCategoryPk,
    items: pending == null
        ? []
        : [
            // The user's own half is what is not itemized.
            CompositeItemDraft(
              amount: roundToDecimals(total - mine, decimals),
              kind: CompositeItemKind.transfer,
              transferWalletPk: pending,
            ),
          ],
  );
  return _openCompositeFor(context, x, composite);
}

// Opens the add page on a bank row with the items of `draft`, whose total is the bank amount (TE-12). The page records
// the decision `created` with what it saved. A receipt scan there keeps that total.
Future<bool> _openCompositeFor(
  BuildContext context,
  ExternalTransaction x,
  CompositeDraft draft,
) async {
  ExternalAddSource? source =
      await loadExternalAddSource(database, x.externalTransactionPk);
  if (source == null || !context.mounted) return false;
  draft.ownTotal = draft.total;
  await pushRoute(
    context,
    AddTransactionPage.fromExternal(source,
        startWithItems: StartWithItems(draft: draft)),
  );
  ExternalMatchDecision? decision =
      await database.externalAccountsDao.decisionOf(x.externalTransactionPk);
  if (decision?.kind != ExternalDecisionKind.created) return false;
  reviewSnackbar(
    "review-added".tr(),
    description: draft.name,
    icon: externalIcon(Icons.call_split_outlined, Icons.call_split_rounded),
  );
  return true;
}

// Refunds, cashback and reimbursements.

// Adds a credit row as money back for the purchase the user picks in the linked plan's picker.
Future<bool> reviewRefund(
  BuildContext context,
  ExternalTransaction x,
  ExternalAccount account,
) async {
  ExternalDraft? draft = await draftFromExternal(
    database,
    x.externalTransactionPk,
  );
  if (draft == null || !context.mounted) return false;
  // The bank row as an unsaved transaction, which the picker finds purchases for.
  Transaction row = Transaction(
    transactionPk: x.externalTransactionPk,
    name: draft.title,
    amount: draft.amount.abs(),
    note: "",
    categoryFk: draft.categoryPk ?? noCategoryPk,
    walletFk: account.walletFk,
    dateCreated: draft.date,
    income: true,
    paid: true,
    skipPaid: false,
  );
  LinkPick? pick = await openLinkPicker(context, row: row);
  if (pick == null || !context.mounted) return false;
  TransactionLinkType type = pick.type ?? TransactionLinkType.refund;
  if (pick.target case Transaction target) {
    (String, String?)? category;
    if (isTransferSide(target) || target.income && !isWholeComposite(target)) {
      // A transfer and an income have no category to take over: the row's own counts, then that of the last one, then the
      // user's.
      category = draft.categoryPk != null
          ? (draft.categoryPk!, draft.subCategoryPk)
          : await lastBackOfTransferCategory(database);
      if (category == null && context.mounted) {
        MainAndSubcategory? picked = await pickRestCategory(context, income: true);
        if (picked == null) return false;
        category = (picked.main!.categoryPk, picked.sub?.categoryPk);
      }
    }
    return _addRefund(x, target.transactionPk, type, category: category);
  }
  if (pick.items.isNotEmpty) {
    return refundSeveralItems(context, x, account, pick.items, type);
  }
  return false;
}

// Adds a credit row as money back for the purchase of a refund suggestion. A composite purchase
// asks which of its items came back.
Future<bool> reviewRefundOf(
  BuildContext context,
  ExternalTransaction x,
  ExternalAccount account,
  CashcavalEntryRef purchase,
  TransactionLinkType type, {
  bool whole = false,
}) async {
  if (purchase.transactionPk != null) {
    return _addRefund(x, purchase.transactionPk!, type);
  }
  if (whole) return _addRefund(x, wholeCompositeKey(purchase.compositePk!), type);
  List<LinkCandidate> refundable = await refundableItemsOf(database, purchase.compositePk!);
  if (!context.mounted) return false;
  List<Transaction>? items = await openRefundItemsSheet(context, refundable);
  if (items == null || items.isEmpty || !context.mounted) return false;
  if (items.length == 1) return _addRefund(x, items.single.transactionPk, type);
  return refundSeveralItems(context, x, account, items, type);
}

Future<bool> _addRefund(
  ExternalTransaction x,
  String targetPk,
  TransactionLinkType type, {
  (String, String?)? category,
}) async {
  ExternalMatchDecision? before =
      await database.externalAccountsDao.decisionOf(x.externalTransactionPk);
  String? pk = await addRefundAndLink(
    database,
    x.externalTransactionPk,
    targetPk,
    type: type,
    category: category,
  );
  if (pk == null) return false;
  reviewSnackbar(
    "review-refund-added".tr(),
    description: linkTypeName(type),
    icon: linkTypeIcon(type),
    undo: () => _undoAdded(x, pk, before),
  );
  return true;
}

// Money back for several items of one receipt: a receipt with a linked item for each, whose total
// is what the bank row is worth. Opens the add page on it, and returns whether the user saved it.
Future<bool> refundSeveralItems(
  BuildContext context,
  ExternalTransaction x,
  ExternalAccount account,
  List<Transaction> items,
  TransactionLinkType type,
) async {
  CompositeDraft draft = await refundItemsDraft(
    database,
    items,
    name: externalTransactionName(x),
    type: type,
  );
  draft.walletPk = account.walletFk;
  draft.date = paymentTimeOf(x);
  double? worth = await worthOf(database, x, account);
  TransactionCurrency? payment = await paymentOf(database, x, account);
  if (draft.currency != null && worth != null) {
    // The items came back in the currency of the purchase. The bank row says what the account got for them.
    bool same = payment?.originalCurrency == draft.currency!.originalCurrency;
    draft.total = same ? payment!.originalAmount : draft.itemsSum;
    draft.currency = same
        ? payment
        : draft.currency!.withOriginalAmount(draft.itemsSum).withAccountAmount(worth);
  } else {
    draft.total = worth;
  }
  draft.source = CompositeSource.external;
  if (!context.mounted) return false;
  return _openCompositeFor(context, x, draft);
}

// Suggestion actions.

// Ignore.

// What the ignore sheet returns: the reason, and whether everything before the row goes too.
class ReviewIgnoreChoice {
  const ReviewIgnoreChoice({required this.reason, required this.before});
  final String reason;
  final bool before;

  String? get note => reason.trim().isEmpty ? null : reason.trim();
}

// Ignores a bank row, with an optional reason, or the row and everything before its day: that opens the clean
// slate sheet for the day, where the balance may stay empty. The snackbar offers Undo.
Future<bool> reviewIgnore(
  BuildContext context,
  ExternalTransaction x,
  ExternalAccount account,
) async {
  BalanceRowInput? slate = await slateOf(database, account.externalAccountPk);
  if (!context.mounted) return false;
  dynamic choice = await openBottomSheet(
    context,
    popupWithKeyboard: true,
    _IgnoreSheet(
      subtitle: reviewRowTitle(context, x, account),
      before: slate == null || !slate.includes(x.eventDate) ? x.eventDate : null,
    ),
  );
  if (choice is! ReviewIgnoreChoice) return false;
  String pk = x.externalTransactionPk;
  await ignoreExternal(database, pk, note: choice.note);
  IconData icon = externalIcon(
    Icons.visibility_off_outlined,
    Icons.visibility_off_rounded,
  );
  if (choice.before && context.mounted) {
    await openCleanSlateSheet(context, account, startOf: x.eventDate.justDay());
  }
  reviewSnackbar(
    "review-ignored".tr(),
    description: externalTransactionName(x),
    icon: icon,
    undo: () => runReviewAction(() => unignoreExternal(database, pk)),
  );
  return true;
}

// Ignores the selected bank rows, with one optional reason for all of them. The snackbar offers Undo.
Future<bool> reviewIgnoreSeveral(
  BuildContext context,
  List<(ExternalTransaction, ExternalAccount)> rows,
) async {
  if (rows.length == 1) return reviewIgnore(context, rows.single.$1, rows.single.$2);
  dynamic choice = await openBottomSheet(
    context,
    popupWithKeyboard: true,
    _IgnoreSheet(subtitle: reviewRowsTitle(context, rows)),
  );
  if (choice is! ReviewIgnoreChoice) return false;
  List<String> pks = [
    for ((ExternalTransaction, ExternalAccount) r in rows) r.$1.externalTransactionPk,
  ];
  await ignoreSeveral(database, pks, note: choice.note);
  reviewSnackbar(
    "review-ignored-several".tr(args: [pks.length.toString()]),
    icon: externalIcon(Icons.visibility_off_outlined, Icons.visibility_off_rounded),
    undo: () => runReviewAction(() => unignoreSeveral(database, pks)),
  );
  return true;
}

class _IgnoreSheet extends StatefulWidget {
  const _IgnoreSheet({required this.subtitle, this.before});

  final String subtitle;
  // The day of "Ignore everything before", or null to leave that option out.
  final DateTime? before;

  @override
  State<_IgnoreSheet> createState() => _IgnoreSheetState();
}

class _IgnoreSheetState extends State<_IgnoreSheet> {
  final TextEditingController reason = TextEditingController();

  @override
  void dispose() {
    reason.dispose();
    super.dispose();
  }

  void done(bool before) => popRoute(
    context,
    ReviewIgnoreChoice(reason: reason.text, before: before),
  );

  @override
  Widget build(BuildContext context) {
    DateTime? before = widget.before;
    return PopupFramework(
      title: "review-ignore".tr(),
      subtitle: widget.subtitle,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ExternalFact(
            key: const ValueKey("review-ignore-counts"),
            icon: externalIcon(Icons.account_balance_outlined, Icons.account_balance_rounded),
            color: externalSecondaryText(context),
            text: "review-ignore-counts".tr(),
          ),
          TextInput(
            key: const ValueKey("review-ignore-reason"),
            labelText: "review-ignore-reason".tr(),
            controller: reason,
            padding: EdgeInsetsDirectional.zero,
            onSubmitted: (_) => done(false),
          ),
          SizedBox(height: 12),
          Button(
            key: const ValueKey("review-ignore-confirm"),
            label: "review-ignore".tr(),
            expandedLayout: true,
            onTap: () => done(false),
          ),
          if (before != null) ...[
            SizedBox(height: 8),
            Button(
              key: const ValueKey("review-ignore-before"),
              label: "review-ignore-before".tr(
                args: [externalDateText(before)],
              ),
              expandedLayout: true,
              color: Theme.of(context).colorScheme.tertiaryContainer,
              textColor: Theme.of(context).colorScheme.onTertiaryContainer,
              onTap: () => done(true),
            ),
          ],
        ],
      ),
    );
  }
}

// Deletes.

// Deletes a Cashcaval entry after asking: a transaction through the app's delete, which asks about its
// composite, linked refunds and transfer pair; a composite with every item.
Future<void> reviewDeleteEntry(BuildContext context, ReviewEntry entry) async {
  if (entry.ref.transactionPk != null) {
    Transaction? t = await database.tryGetTransactionFromPk(
      entry.ref.transactionPk!,
    );
    if (t == null || !context.mounted) return;
    TransactionCategory? category = await database.getCategoryInstanceOrNull(
      t.categoryFk,
    );
    if (!context.mounted) return;
    await deleteTransactionPopup(
      context,
      transaction: t,
      category: category,
      routesToPopAfterDelete: RoutesToPopAfterDelete.None,
    );
    return;
  }
  DeletePopupAction? action = await openDeletePopup(
    context,
    title: "delete-transaction-question".tr(),
    subtitle: entry.resolved.name,
  );
  if (action != DeletePopupAction.Delete) return;
  await deleteComposite(database, entry.ref.compositePk!);
}

// The row actions sheet of Unmatched (EA-25).

enum ReviewRowAction {
  settleUp,
  sharedExpense,
  add,
  link,
  pair,
  transfer,
  split,
  refund,
  askAi,
  edit,
  goTo,
  ignore,
  delete,
}

// Opens the actions of an unmatched bank row and runs the one the user picks. Without `offerGoTo`, it leaves out
// Go to Transaction, and Edit, which the row's own detail page has in its menu.
Future<void> openReviewRowActions(
  BuildContext context,
  ExternalTransaction x,
  ExternalAccount account, {
  bool fromPerson = false,
  bool offerGoTo = true,
}) async {
  dynamic picked = await openBottomSheet(
    context,
    ReviewRowActionsSheet(
      x: x,
      account: account,
      fromPerson: fromPerson,
      offerGoTo: offerGoTo,
    ),
  );
  if (picked is! ReviewRowAction || !context.mounted) return;
  await runReviewAction(
    () => runReviewRowAction(context, picked, x, account),
  );
}

Future<void> runReviewRowAction(
  BuildContext context,
  ReviewRowAction action,
  ExternalTransaction x,
  ExternalAccount account,
) async {
  const Set<ReviewRowAction> adding = {
    ReviewRowAction.settleUp,
    ReviewRowAction.sharedExpense,
    ReviewRowAction.add,
    ReviewRowAction.transfer,
    ReviewRowAction.split,
    ReviewRowAction.refund,
  };
  if (adding.contains(action) && await worthOf(database, x, account) == null) {
    _sayNoRate({x.originalCurrency ?? ""});
    return;
  }
  if (!context.mounted) return;
  switch (action) {
    case ReviewRowAction.settleUp:
      await reviewSettleUp(context, x, account);
    case ReviewRowAction.sharedExpense:
      await reviewSplit(context, x, account, shared: true);
    case ReviewRowAction.add:
      await openAddFromExternal(context, x.externalTransactionPk);
    case ReviewRowAction.link:
      await reviewLinkToExisting(context, x, account);
    case ReviewRowAction.pair:
      await reviewPickPair(context, x, account);
    case ReviewRowAction.transfer:
      await reviewTransfer(context, x, account);
    case ReviewRowAction.split:
      await reviewSplit(context, x, account);
    case ReviewRowAction.refund:
      await reviewRefund(context, x, account);
    case ReviewRowAction.askAi:
      await askAiToReconcile(context, account, focusPk: x.externalTransactionPk);
    case ReviewRowAction.edit:
      await openEditExternal(context, account, x);
    case ReviewRowAction.goTo:
      await goToBankRow(context, x);
    case ReviewRowAction.ignore:
      await reviewIgnore(context, x, account);
    case ReviewRowAction.delete:
      await openDeleteExternals(context, [(x, account)]);
  }
}

class ReviewRowActionsSheet extends StatelessWidget {
  const ReviewRowActionsSheet({
    required this.x,
    required this.account,
    this.fromPerson = false,
    this.offerGoTo = true,
    super.key,
  });

  final ExternalTransaction x;
  final ExternalAccount account;
  final bool fromPerson;
  final bool offerGoTo;

  @override
  Widget build(BuildContext context) {
    AllWallets wallets = Provider.of<AllWallets>(context);
    String walletName = accountName(wallets.indexedByPk[account.walletFk]);
    String? pending = pendingReimbursementsWalletName(context);
    bool credit = cameIn([x]) ?? false;
    void pick(ReviewRowAction action) => popRoute(context, action);
    String settleUpDescription = pending == null
        ? "review-settle-up-description".tr()
        : credit
        ? "review-settle-up-in".tr(namedArgs: {"pending": pending, "account": walletName})
        : "review-settle-up-out".tr(namedArgs: {"pending": pending, "account": walletName});
    return PopupFramework(
      title: reviewRowTitle(context, x, account),
      subtitle: "review-row-subtitle".tr(
        namedArgs: {
          "date": externalDateText(x.eventDate, timeKnown: x.eventTimeKnown),
          "account": account.nameIn(wallets.indexedByPk),
        },
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (fromPerson) ...[
            ReviewOption(
              key: const ValueKey("review-action-settle-up"),
              icon: externalIcon(Icons.handshake_outlined, Icons.handshake_rounded),
              title: "review-action-settle-up".tr(),
              description: settleUpDescription,
              onTap: () => pick(ReviewRowAction.settleUp),
            ),
            ReviewOption(
              key: const ValueKey("review-action-shared-expense"),
              icon: externalIcon(Icons.groups_outlined, Icons.groups_rounded),
              title: "review-action-shared-expense".tr(),
              description: "review-action-shared-expense-description".tr(),
              onTap: () => pick(ReviewRowAction.sharedExpense),
            ),
          ],
          ReviewOption(
            key: const ValueKey("review-action-add"),
            icon: externalIcon(Icons.add_circle_outline, Icons.add_circle_rounded),
            title: "review-action-add".tr(),
            description: "review-action-add-description".tr(),
            onTap: () => pick(ReviewRowAction.add),
          ),
          ReviewOption(
            key: const ValueKey("review-action-link"),
            icon: externalLinkIcon(),
            title: "review-action-link".tr(),
            description: walletName,
            onTap: () => pick(ReviewRowAction.link),
          ),
          if ((x.amount ?? 0) != 0)
            ReviewOption(
              key: const ValueKey("review-action-pair"),
              icon: pairIcon(),
              title: (credit ? "review-action-pair-payment" : "review-action-pair-refund").tr(),
              description: "review-action-pair-description".tr(
                namedArgs: {
                  "amount": externalAmountText(context, -x.amount!, account: account),
                  "days": pairPickerDays.toString(),
                },
              ),
              onTap: () => pick(ReviewRowAction.pair),
            ),
          ReviewOption(
            key: const ValueKey("review-action-transfer"),
            icon: externalIcon(
              Icons.compare_arrows_outlined,
              Icons.compare_arrows_rounded,
            ),
            title: "review-action-transfer".tr(),
            onTap: () => pick(ReviewRowAction.transfer),
          ),
          if (!fromPerson)
            ReviewOption(
              key: const ValueKey("review-action-split"),
              icon: externalIcon(Icons.call_split_outlined, Icons.call_split_rounded),
              title: "review-action-split".tr(),
              description: "review-action-split-description".tr(),
              onTap: () => pick(ReviewRowAction.split),
            ),
          if (credit && !fromPerson)
            ReviewOption(
              key: const ValueKey("review-action-refund"),
              icon: externalIcon(Icons.undo_outlined, Icons.undo_rounded),
              title: "review-action-refund".tr(),
              description: "review-action-refund-description".tr(),
              onTap: () => pick(ReviewRowAction.refund),
            ),
          if (showsAiFeature(AiFeature.reconcile))
            ReviewOption(
              key: const ValueKey("review-action-ask-gemini"),
              icon: externalIcon(Icons.auto_awesome_outlined, Icons.auto_awesome_rounded),
              title: "review-action-ask-gemini".tr(),
              description: "review-action-ask-gemini-description".tr(),
              onTap: () => pick(ReviewRowAction.askAi),
            ),
          if (offerGoTo && canEditExternal(x))
            ReviewOption(
              key: const ValueKey("review-action-edit"),
              icon: externalIcon(Icons.edit_outlined, Icons.edit_rounded),
              title: "edit".tr(),
              description: "review-action-edit-description".tr(),
              onTap: () => pick(ReviewRowAction.edit),
            ),
          if (offerGoTo) goToBankRowOption(() => pick(ReviewRowAction.goTo)),
          ReviewOption(
            key: const ValueKey("review-action-ignore"),
            icon: externalIcon(
              Icons.visibility_off_outlined,
              Icons.visibility_off_rounded,
            ),
            title: "review-ignore".tr(),
            description: "review-ignore-counts".tr(),
            onTap: () => pick(ReviewRowAction.ignore),
          ),
          ReviewOption(
            key: const ValueKey("review-action-delete"),
            icon: externalIcon(Icons.delete_outlined, Icons.delete_rounded),
            title: "delete".tr(),
            description: "review-delete-counts".tr(),
            onTap: () => pick(ReviewRowAction.delete),
          ),
          SizedBox(height: 6),
        ],
      ),
    );
  }
}

// One option of a review sheet: an icon, a title, an optional description and trailing widget.
class ReviewOption extends StatelessWidget {
  const ReviewOption({
    required this.icon,
    required this.title,
    required this.onTap,
    this.description,
    this.trailing,
    super.key,
  });

  final IconData icon;
  final String title;
  // An `accountName` in it gets its circle.
  final String? description;
  final Widget? trailing;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tappable(
      onTap: onTap,
      color: Colors.transparent,
      borderRadius: 12,
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(
          horizontal: 4,
          vertical: 9,
        ),
        child: Row(
          children: [
            Icon(icon, size: 26, color: Theme.of(context).colorScheme.secondary),
            SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextFont(text: title, fontSize: 16, maxLines: 3),
                  if (description != null)
                    Padding(
                      padding: const EdgeInsetsDirectional.only(top: 2),
                      child: AccountText(
                        text: description!,
                        fontSize: 13,
                        maxLines: 4,
                        textColor: externalSecondaryText(context),
                      ),
                    ),
                ],
              ),
            ),
            if (trailing != null) ...[SizedBox(width: 8), trailing!],
          ],
        ),
      ),
    );
  }
}
