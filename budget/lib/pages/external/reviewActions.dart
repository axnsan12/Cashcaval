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
import 'package:budget/pages/compositeTransactionPage.dart';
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
import 'package:budget/struct/balanceTransfer.dart' show roundToDecimals;
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/cancelledPairs.dart' show pairPickerDays;
import 'package:budget/struct/external/cleanSlates.dart' show slateOf;
import 'package:budget/struct/external/reconcile.dart' show BalanceRowInput;
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/merge.dart' show dayGap;
import 'package:budget/struct/external/newRowAsks.dart' show NewRowAsk;
import 'package:budget/struct/external/notificationRuntime.dart' show newRowAsks;
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/struct/transactionLinks.dart' show refundItemsDraft;
import 'package:budget/struct/upcomingTransactionsFunctions.dart'
    show OccurrencePayment, markAsPaid, undoPayment;
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/linkPickerSheet.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/selectAmount.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:drift/drift.dart' hide Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// The actions of the review queue that several screens share (EA-25, EA-27, EA-23): adding a bank
// row to Cashcaval, linking it to an entry, transfers, splits, refunds, settle-ups and ignoring. Each
// action awaits the decision functions, which run the matching engine before they return.

// How far from the bank row "Link to Existing…" looks, in days.
const int reviewLinkWindowDays = 30;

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

// "Card, within 30 days, closest amount first": what the list of Link to Existing… holds for bank rows, and
// how it is sorted. Without a sum of the rows, the dates alone sort it.
String reviewLinkSubtitle(List<ExternalTransaction> rows, String walletName) =>
    (totalOfRows(rows) == null ? "review-link-subtitle-by-date" : "review-link-subtitle")
        .tr(args: [walletName]);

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

// Categories, amounts and the pending reimbursements account.

// Asks for a category for a bank row. Returns an empty choice when the user closes the sheet.
Future<MainAndSubcategory> pickReviewCategory(
  BuildContext context,
  ExternalTransaction x,
  ExternalAccount account,
) => selectCategorySequence(
  context,
  selectedCategory: null,
  setSelectedCategory: (_) {},
  selectedSubCategory: null,
  setSelectedSubCategory: (_) {},
  selectedIncomeInitial: cameIn([x]) ?? false,
  subtitle: reviewRowTitle(context, x, account),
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

// The pending reimbursements account's name, or null while it isn't set.
String? pendingReimbursementsWalletName(BuildContext context) {
  String? pk = appStateSettings["pendingReimbursementsWalletPk"];
  return pk == null
      ? null
      : Provider.of<AllWallets>(context, listen: false).indexedByPk[pk]?.name;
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
    // Undo deletes the added transaction and puts the row back in the queue.
    undo: () => runReviewAction(() async {
      await database.deleteTransaction(pk);
      await restoreDecision(database, x.externalTransactionPk, before);
    }),
  );
  return true;
}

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
  const ReviewEntryChoice(this.entry, {this.transaction, this.pending = false});
  final ReviewEntry entry;
  // The plain transaction, for its category icon. Null for a composite.
  final Transaction? transaction;
  // Whether linking a bank row marks it paid.
  final bool pending;
}

// Returns the Cashcaval entries of the account's wallet within `days` of the bank rows, closest to
// their summed amount first, then nearest to one of their dates. A row without an amount in the account's
// currency leaves the dates alone to sort by. Pending entries are among them, by due date, when the money
// goes the same way. `except` holds entry keys to leave out.
Future<List<ReviewEntryChoice>> cashcavalEntriesNear(
  FinanceDatabase db,
  ExternalAccount account,
  List<ExternalTransaction> rows, {
  int days = reviewLinkWindowDays,
  Set<String> except = const {},
}) async {
  List<DateTime> dates = [for (ExternalTransaction x in rows) x.eventDate.justDay()]..sort();
  double? amount = totalOfRows(rows);
  bool? incoming = cameIn(rows);
  List<Transaction> transactions =
      await (db.select(db.transactions)..where(
            (t) =>
                t.walletFk.equals(account.walletFk) &
                (t.paid.equals(true) | t.type.isNotNull()) &
                t.dateCreated.isBiggerOrEqualValue(
                  dates.first.subtract(Duration(days: days)),
                ) &
                t.dateCreated.isSmallerThanValue(
                  dates.last.add(Duration(days: days + 1)),
                ),
          ))
          .get();
  Map<String, ReviewEntryChoice> found = {};
  for (Transaction t in transactions) {
    if (!t.paid && !isPendingEntry(t)) continue;
    CashcavalEntryRef ref = entryRefOf(t);
    String key = entryKey(ref);
    if (found.containsKey(key) || except.contains(key)) continue;
    ResolvedEntry? composite = ref.compositePk == null ? null : await resolveEntry(db, ref);
    if (ref.compositePk != null && composite == null) continue;
    bool income = composite == null ? t.income : composite.income;
    if (!t.paid && (incoming ?? income) != income) continue;
    if (composite != null) {
      found[key] = ReviewEntryChoice(ReviewEntry(ref: ref, resolved: composite), pending: !t.paid);
    } else {
      found[key] = ReviewEntryChoice(
        ReviewEntry(
          ref: ref,
          resolved: resolvedTransaction(t),
        ),
        transaction: t,
        pending: !t.paid,
      );
    }
  }
  int gapOf(ReviewEntryChoice c) => [
    for (ExternalTransaction x in rows) dayGap(x.eventDate, c.entry.resolved.date).abs(),
  ].reduce(min);
  return found.values.toList()..sort((a, b) {
    int byAmount = amount == null
        ? 0
        : (a.entry.resolved.total - amount).abs().compareTo(
            (b.entry.resolved.total - amount).abs(),
          );
    if (byAmount != 0) return byAmount;
    int byGap = gapOf(a).compareTo(gapOf(b));
    return byGap != 0 ? byGap : a.entry.key.compareTo(b.entry.key);
  });
}

// Opens the picker of Cashcaval entries near bank rows of one account and returns the chosen one, or
// null.
Future<ReviewEntry?> pickCashcavalEntry(
  BuildContext context,
  List<ExternalTransaction> rows,
  ExternalAccount account, {
  Set<String> except = const {},
}) async {
  List<ReviewEntryChoice> choices = await cashcavalEntriesNear(
    database,
    account,
    rows,
    except: except,
  );
  Map<String, TransactionCategory> categories = {
    for (TransactionCategory c in await database.getAllCategories(
      includeSubCategories: true,
    ))
      c.categoryPk: c,
  };
  if (!context.mounted) return null;
  dynamic picked = await openBottomSheet(
    context,
    _EntryPickerSheet(
      rows: rows,
      account: account,
      choices: choices,
      categories: categories,
    ),
    fullSnap: true,
  );
  return picked is ReviewEntry ? picked : null;
}

// Links bank rows of one account to a Cashcaval entry, and shows the snackbar with Undo. A pending entry is
// marked paid with the bank's amount and date, and the snackbar then tells when it is due next. `replacing`
// is the entry that a single row is linked to now, which it turns down first. `asPayment` says that the
// user picked the rows to pay the entry. Returns whether it linked them: when they can't pay the entry, the
// snackbar says why.
Future<bool> reviewLinkRows(
  List<String> pks,
  CashcavalEntryRef ref, {
  required String name,
  CashcavalEntryRef? replacing,
  bool asPayment = false,
}) async {
  Map<String, ExternalMatchDecision?> before = {
    for (String pk in pks) pk: await database.externalAccountsDao.decisionOf(pk),
  };
  OccurrencePayment? made;
  PaymentMisfit? misfit = await linkRowsToEntry(
    database,
    pks,
    ref,
    replacing: replacing,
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
    (payment == null ? "review-linked" : "review-marked-paid").tr(),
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
// `replacing` is the entry it is linked to now, which it turns down first.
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
    replacing: replacing,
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

class _EntryPickerSheet extends StatelessWidget {
  const _EntryPickerSheet({
    required this.rows,
    required this.account,
    required this.choices,
    required this.categories,
  });

  final List<ExternalTransaction> rows;
  final ExternalAccount account;
  final List<ReviewEntryChoice> choices;
  final Map<String, TransactionCategory> categories;

  @override
  Widget build(BuildContext context) {
    String? walletName = Provider.of<AllWallets>(
      context,
    ).indexedByPk[account.walletFk]?.name;
    double? total = totalOfRows(rows);
    bool anyPending = choices.any((c) => c.pending);
    return PopupFramework(
      title: "review-link-title".tr(),
      subtitle: [
        reviewRowsTitle(context, [for (ExternalTransaction x in rows) (x, account)]),
        reviewLinkSubtitle(rows, walletName ?? account.name),
        if (anyPending) "review-link-marks-paid".tr(),
      ].join("\n"),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (choices.isEmpty)
            Padding(
              padding: const EdgeInsetsDirectional.symmetric(vertical: 16),
              child: TextFont(
                text: "review-link-none".tr(
                  args: [walletName ?? account.name],
                ),
                fontSize: 14,
                maxLines: 4,
                textAlign: TextAlign.center,
                textColor: getColor(context, "textLight"),
              ),
            ),
          for (ReviewEntryChoice choice in choices)
            ReviewEntryRow(
              key: ValueKey("review-entry-" + choice.entry.key),
              entry: choice.entry,
              account: account,
              transaction: choice.transaction,
              pending: choice.pending,
              category: categories[choice.transaction?.categoryFk],
              sameAmount:
                  total != null && (choice.entry.resolved.total - total).abs() < 0.005,
              onTap: () => popRoute(context, choice.entry),
            ),
          SizedBox(height: 10),
        ],
      ),
    );
  }
}

// A Cashcaval entry in a list: its category icon (a receipt for a composite), name, date and amount. A
// pending entry shows its due date, and its amount in light text.
class ReviewEntryRow extends StatelessWidget {
  // The size of the icon and of the room around it, the same for a category and a receipt.
  static const double _iconSize = 22;
  static const double _iconPadding = 14;

  const ReviewEntryRow({
    required this.entry,
    required this.account,
    this.transaction,
    this.pending,
    this.category,
    this.sameAmount = false,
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
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    double total = entry.resolved.total;
    String name = entry.resolved.name.trim() != ""
        ? entry.resolved.name.trim()
        : entry.isComposite
        ? "receipt".tr()
        : category?.name ?? "";
    bool pending = this.pending ??
        (transaction != null && isPendingEntry(transaction!));
    String day = externalDateText(entry.resolved.date);
    String meta = [
      pending ? "review-due".tr(args: [day]).capitalizeFirst : day,
      if (sameAmount) "same-amount".tr(),
    ].join(" · ");
    return Tappable(
      color: Colors.transparent,
      borderRadius: 12,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(
          horizontal: 4,
          vertical: 6,
        ),
        child: Row(
          children: [
            transaction != null
                ? CategoryIcon(
                    categoryPk: transaction!.categoryFk,
                    category: category,
                    size: _iconSize,
                    sizePadding: _iconPadding,
                    margin: EdgeInsetsDirectional.zero,
                    borderRadius: 100,
                    canEditByLongPress: false,
                    onTap: onTap,
                  )
                : Container(
                    width: _iconSize + _iconPadding,
                    height: _iconSize + _iconPadding,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Theme.of(context).colorScheme.secondaryContainer,
                    ),
                    child: Icon(
                      externalIcon(
                        Icons.receipt_long_outlined,
                        Icons.receipt_long_rounded,
                      ),
                      size: _iconSize,
                      color: Theme.of(context).colorScheme.onSecondaryContainer,
                    ),
                  ),
            SizedBox(width: 10),
            Expanded(
              child: ExternalAmountRow(
                leading: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextFont(text: name, fontSize: 15, maxLines: 2),
                    TextFont(
                      text: meta,
                      fontSize: 12,
                      maxLines: 2,
                      textColor: getColor(context, "textLight"),
                    ),
                  ],
                ),
                trailing: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    TextFont(
                      text: entryAmountText(context, entry.resolved, account: account),
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                      textAlign: TextAlign.end,
                      maxLines: 2,
                      textColor: pending
                          ? externalSecondaryText(context)
                          : total < 0
                          ? getColor(context, "expenseAmount")
                          : getColor(context, "incomeAmount"),
                    ),
                    if (entryOriginalText(context, entry.resolved) case String original)
                      TextFont(
                        text: original,
                        fontSize: 12,
                        textAlign: TextAlign.end,
                        maxLines: 2,
                        textColor: getColor(context, "textLight"),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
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
            CompositeItemDraft(
              amount: mine,
              kind: total < 0
                  ? CompositeItemKind.expense
                  : CompositeItemKind.income,
              categoryPk: draft.categoryPk,
              subCategoryPk: draft.subCategoryPk,
            ),
            CompositeItemDraft(
              amount: roundToDecimals(total - mine, decimals),
              kind: CompositeItemKind.transfer,
              transferWalletPk: pending,
            ),
          ],
  );
  return _openCompositeFor(context, x, composite);
}

// Opens the composite editor on `draft`, whose total is the bank amount, and records the decision `created`
// with what it saved. A receipt scan in the editor keeps that total.
Future<bool> _openCompositeFor(
  BuildContext context,
  ExternalTransaction x,
  CompositeDraft draft,
) async {
  draft.ownTotal = draft.total;
  dynamic saved = await pushRoute(
    context,
    CompositeTransactionPage(draft: draft, showAdded: false),
  );
  if (saved is! CashcavalEntryRef) return false;
  await recordCreated(database, x.externalTransactionPk, saved);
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
    categoryFk: draft.categoryPk ?? "-1",
    walletFk: account.walletFk,
    dateCreated: draft.date,
    income: true,
    paid: true,
    skipPaid: false,
  );
  LinkPick? pick = await openLinkPicker(context, row: row);
  if (pick == null || pick.remove || !context.mounted) return false;
  TransactionLinkType type = pick.type ?? TransactionLinkType.refund;
  if (pick.target != null) {
    return _addRefund(x, pick.target!.transactionPk, type);
  }
  if (pick.items.isNotEmpty) {
    return _refundSeveral(context, x, account, pick.items, type);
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
  TransactionLinkType type,
) async {
  if (purchase.transactionPk != null) {
    return _addRefund(x, purchase.transactionPk!, type);
  }
  List<Transaction>? items = await openRefundItemsSheet(
    context,
    purchase.compositePk!,
  );
  if (items == null || items.isEmpty || !context.mounted) return false;
  if (items.length == 1) return _addRefund(x, items.single.transactionPk, type);
  return _refundSeveral(context, x, account, items, type);
}

Future<bool> _addRefund(
  ExternalTransaction x,
  String targetPk,
  TransactionLinkType type,
) async {
  String? pk = await addRefundAndLink(
    database,
    x.externalTransactionPk,
    targetPk,
    type: type,
  );
  if (pk == null) return false;
  reviewSnackbar(
    "review-refund-added".tr(),
    description: linkTypeName(type),
    icon: linkTypeIcon(type),
  );
  return true;
}

// Money back for several items of one receipt: a receipt with a linked item for each, whose total
// is what the bank row is worth.
Future<bool> _refundSeveral(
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
  goTo,
  ignore,
  delete,
}

// Opens the actions of an unmatched bank row and runs the one the user picks. `offerGoTo` leaves out
// Go to Transaction on the row's own detail page.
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
    String walletName = wallets.indexedByPk[account.walletFk]?.name ?? "";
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
          "account": account.name,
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
            description: reviewLinkSubtitle([x], walletName),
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
          ReviewOption(
            key: const ValueKey("review-action-ask-gemini"),
            icon: externalIcon(Icons.auto_awesome_outlined, Icons.auto_awesome_rounded),
            title: "review-action-ask-gemini".tr(),
            description: "review-action-ask-gemini-description".tr(),
            onTap: () => pick(ReviewRowAction.askAi),
          ),
          if (offerGoTo) goToBankRowOption(() => pick(ReviewRowAction.goTo)),
          ReviewOption(
            key: const ValueKey("review-action-ignore"),
            icon: externalIcon(
              Icons.visibility_off_outlined,
              Icons.visibility_off_rounded,
            ),
            title: "review-ignore".tr(),
            description: "review-action-ignore-description".tr(
              args: [externalDateText(x.eventDate)],
            ),
            onTap: () => pick(ReviewRowAction.ignore),
          ),
          ReviewOption(
            key: const ValueKey("review-action-delete"),
            icon: externalIcon(Icons.delete_outlined, Icons.delete_rounded),
            title: "delete".tr(),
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
                      child: TextFont(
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
