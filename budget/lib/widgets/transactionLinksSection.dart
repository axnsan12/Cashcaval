import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/compositeTransactionPage.dart' show openStoredTransaction;
import 'package:budget/struct/balanceTransfer.dart' show roundToDecimals;
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/compositeTransactions.dart'
    show CashcavalEntryRef, balanceCorrectionCategoryPk, entryRefOf, itemsOf;
import 'package:budget/struct/compositeSelection.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/linkedFollow.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/linkPickerSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/linkChip.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// Opens the add page for a new transaction that gives money back for `target`: the amount still
// open, the target's title, category and account, today's date, and the link as a refund.
Future<void> openAddRefund(BuildContext context, Transaction target) async {
  Transaction draft = await refundDraft(database, target, date: DateTime.now());
  await pushRoute(
    context,
    AddTransactionPage(
      templateTransaction: draft,
      linkTarget: target,
      routesToPopAfterDelete: RoutesToPopAfterDelete.None,
    ),
  );
}

// Opens the add page for a new fee of `target`: an expense in its account, on its day and with its schedule, with
// the link. The category is the one of the newest fee, or left to pick.
Future<void> openAddFee(BuildContext context, Transaction target) async {
  Transaction draft = await feeDraft(database, target);
  if (!context.mounted) return;
  await pushRoute(
    context,
    AddTransactionPage(
      templateTransaction: draft,
      linkTarget: target,
      linkType: TransactionLinkType.fee,
      routesToPopAfterDelete: RoutesToPopAfterDelete.None,
    ),
  );
}

// Describes a link for a row: "Refund · Running shoes, Mar 28". A row dated `rowDate` in another
// month than its target adds the month it counts in, while "Count with the Purchase" is on. A fee always counts
// in its own month.
String describeLink(
  TransactionLinkType type,
  Transaction target, {
  DateTime? rowDate,
}) {
  DateTime day = target.dateCreated;
  bool elsewhere =
      rowDate != null &&
      type != TransactionLinkType.fee &&
      linkedCountsWithOriginal() &&
      (rowDate.year != day.year || rowDate.month != day.month);
  return linkTypeName(type) +
      " · " +
      (target.name.trim() == "" ? "" : target.name.trim() + ", ") +
      getWordedDateShort(
        day,
        includeYear: day.year != DateTime.now().year,
        showTodayTomorrow: false,
      ) +
      (elsewhere
          ? " · " +
                "counts-in-month".tr(
                  args: [DateFormat.MMMM(Intl.getCurrentLocale()).format(day)],
                )
          : "");
}

// The add page's "Linked To" row: the transaction this one gives money back for, or None.
class LinkedToRow extends StatelessWidget {
  const LinkedToRow({
    required this.target,
    required this.type,
    required this.onTap,
    this.rowDate,
    super.key,
  });
  final Transaction? target;
  final TransactionLinkType type;
  final VoidCallback onTap;
  // The date of the row being edited, for the month it counts in.
  final DateTime? rowDate;

  @override
  Widget build(BuildContext context) {
    bool outlined = appStateSettings["outlinedIcons"] == true;
    return LinkChip(
      key: const ValueKey("linked-to-row"),
      linked: target != null,
      icon: outlined ? Icons.link_outlined : Icons.link_rounded,
      title: "linked-to".tr(),
      description: target == null
          ? "none".tr()
          : describeLink(type, target!, rowDate: rowDate),
      onTap: onTap,
    );
  }
}

// The card of what is linked to a transaction or to a whole composite: one row for each linked transaction, a line
// that adds them up, and the buttons that add another one. It is "Refunds and Returns" for money that came back,
// "Fees" for fees, and "Fees and Refunds" for both.
class LinkedCard extends StatelessWidget {
  const LinkedCard({required this.target, required this.linked, this.itemNames = const {}, super.key});
  final Transaction target;
  final List<Transaction> linked;
  // For a whole composite: the names of its items by key, for the rows that belong to one of them.
  final Map<String, String> itemNames;

  @override
  Widget build(BuildContext context) {
    AllWallets wallets = Provider.of<AllWallets>(context);
    TransactionWallet? account = wallets.indexedByPk[target.walletFk];
    String? currency = account?.currency;
    bool inCurrency(Transaction t) =>
        t.originalAmount != null && t.originalCurrency == target.originalCurrency;
    // A purchase in another currency counts in it while everything that is linked to it is in it too. A fee in the
    // account's currency makes the whole card count in that.
    bool inOriginal = target.originalAmount != null && linked.any((t) => !isFee(t)) && linked.every(inCurrency);
    String money(double amount) => convertToMoney(
      wallets,
      amount,
      currencyKey: inOriginal ? target.originalCurrency : currency,
      decimals: inOriginal ? 2 : account?.decimals,
    );
    double back = 0;
    double fees = 0;
    for (Transaction t in linked) {
      String? rowCurrency = wallets.indexedByPk[t.walletFk]?.currency;
      double ratio = rowCurrency == null || currency == null
          ? 1
          : todaysRatio(rowCurrency, currency);
      if (isFee(t)) {
        fees += t.amount.abs() * ratio;
      } else {
        back += t.amount.abs() * ratio;
      }
    }
    bool transfer = target.categoryFk == balanceCorrectionCategoryPk;
    bool hasFees = linked.any(isFee);
    bool hasBack = linked.any((t) => !isFee(t));
    double paid = target.amount.abs();
    double? difference;
    bool moreBack = back > paid + 0.0049;
    if (target.originalAmount != null && hasBack && linked.every((t) => isFee(t) || inCurrency(t))) {
      double original(Iterable<Transaction> rows) =>
          rows.fold(0.0, (sum, t) => sum + t.originalAmount!.abs());
      double paidOriginal = target.originalAmount!.abs();
      double backOriginal = original(linked.where((t) => !isFee(t)));
      // What the account got back less what it had paid for the same part of the purchase.
      difference = paidOriginal == 0
          ? null
          : (back - paid * backOriginal / paidOriginal) * (target.income ? -1 : 1);
      moreBack = backOriginal > paidOriginal + 0.0049;
      if (inOriginal) {
        paid = paidOriginal;
        back = backOriginal;
        fees = original(linked.where(isFee));
      }
    }
    bool estimated = [target, ...linked.where((t) => !isFee(t))].any(hasEstimatedAmount);
    // Fees make a payment more and a receipt less.
    double net = target.income ? paid - fees - back : paid + fees - back;
    List<String> sums = [
      (transfer && !target.income
              ? "links-sent"
              : target.income && (transfer || hasFees)
              ? "links-received"
              : "links-paid")
          .tr(args: [money(paid)]),
      if (hasFees) "links-fees".tr(args: [money(fees)]),
      if (hasBack) "links-back".tr(args: [money(back)]),
      (transfer && !target.income ? "links-total" : "links-net").tr(args: [money(net)]),
    ];
    bool outlined = appStateSettings["outlinedIcons"] == true;
    return CardOfLinks(
      key: const ValueKey("refunds-card"),
      title: (hasFees && hasBack
              ? "fees-and-refunds"
              : hasFees
              ? "fees"
              : "refunds-and-returns")
          .tr(),
      children: [
        for (Transaction t in linked)
          _LinkedRow(row: t, target: target, itemName: itemNames[t.linkedTransactionFk]),
        SizedBox(height: 6),
        TextFont(
          text: sums.join(" · "),
          fontSize: 14,
          maxLines: 3,
          textColor: getColor(context, "textLight"),
        ),
        if (difference != null && difference.abs() >= 0.005)
          TextFont(
            key: const ValueKey("refunds-exchange-difference"),
            text: "exchange-difference".tr(
              args: [
                (estimated ? "≈ " : "") +
                    signedMoneyText(wallets, difference,
                        currency: currency, decimals: account?.decimals ?? 2),
              ],
            ),
            fontSize: 14,
            maxLines: 3,
            textColor: getColor(context, "textLight"),
          ),
        if (moreBack)
          Padding(
            padding: const EdgeInsetsDirectional.only(top: 4),
            child: TextFont(
              text: "more-back-than-paid".tr(),
              fontSize: 14,
              maxLines: 3,
              textColor: getColor(context, "warningOrange"),
            ),
          ),
        if (hasFees && canHaveFee(target))
          Padding(
            padding: const EdgeInsetsDirectional.only(top: 10),
            child: Button(
              key: const ValueKey("linked-add-fee"),
              label: "add-fee".tr(),
              icon: outlined ? Icons.add_outlined : Icons.add_rounded,
              flexibleLayout: true,
              color: Theme.of(context).colorScheme.secondaryContainer,
              textColor: Theme.of(context).colorScheme.onSecondaryContainer,
              onTap: () => openAddFee(context, target),
            ),
          ),
        if (hasBack && canAddRefund(target))
          Padding(
            padding: const EdgeInsetsDirectional.only(top: 10),
            child: Button(
              key: const ValueKey("refunds-add-refund"),
              label: "add-refund".tr(),
              icon: outlined ? Icons.undo_outlined : Icons.undo_rounded,
              flexibleLayout: true,
              color: Theme.of(context).colorScheme.secondaryContainer,
              textColor: Theme.of(context).colorScheme.onSecondaryContainer,
              onTap: () => openAddRefund(context, target),
            ),
          ),
      ],
    );
  }
}

// The frame of the cards about related transactions: a title over their rows.
class CardOfLinks extends StatelessWidget {
  const CardOfLinks({required this.title, required this.children, super.key});
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(
        horizontal: 22,
        vertical: 5,
      ),
      child: Container(
        padding: const EdgeInsetsDirectional.all(14),
        decoration: BoxDecoration(
          color: getColor(context, "lightDarkAccentHeavyLight"),
          borderRadius: BorderRadius.circular(15),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextFont(text: title, fontSize: 16, fontWeight: FontWeight.bold),
            SizedBox(height: 6),
            ...children,
          ],
        ),
      ),
    );
  }
}

// The card that shows the other side of a transfer, with the number and the sum of its fees. A tap opens the page of
// that side. Each side is changed on its own page.
class OtherSideCard extends StatelessWidget {
  const OtherSideCard({required this.side, required this.fees, super.key});
  final Transaction side;
  final List<Transaction> fees;

  @override
  Widget build(BuildContext context) {
    AllWallets wallets = Provider.of<AllWallets>(context);
    TransactionWallet? account = wallets.indexedByPk[side.walletFk];
    double sum = 0;
    for (Transaction t in fees) {
      String? currency = wallets.indexedByPk[t.walletFk]?.currency;
      sum += t.amount.abs() *
          (currency == null || account?.currency == null
              ? 1
              : todaysRatio(currency, account!.currency!));
    }
    return CardOfLinks(
      key: const ValueKey("other-side-card"),
      title: "other-side".tr(),
      children: [
        _CardRow(
          key: const ValueKey("other-side-row"),
          icon: Icons.swap_horiz_rounded,
          label: (account?.name ?? "") +
              " · " +
              getWordedDateShort(
                side.dateCreated,
                includeYear: side.dateCreated.year != DateTime.now().year,
                showTodayTomorrow: false,
              ),
          row: side,
        ),
        if (fees.isNotEmpty)
          TextFont(
            text: (fees.length == 1 ? "fee-count-one" : "fee-count").tr(args: [
              if (fees.length > 1) fees.length.toString(),
              convertToMoney(wallets, sum,
                  currencyKey: account?.currency, decimals: account?.decimals),
            ]),
            fontSize: 14,
            maxLines: 2,
            textColor: getColor(context, "textLight"),
          ),
      ],
    );
  }
}

class _LinkedRow extends StatelessWidget {
  const _LinkedRow({required this.row, required this.target, this.itemName});
  final Transaction row;
  final Transaction target;
  final String? itemName;

  @override
  Widget build(BuildContext context) {
    TransactionWallet? account =
        Provider.of<AllWallets>(context).indexedByPk[row.walletFk];
    TransactionLinkType type = row.linkType ?? TransactionLinkType.refund;
    return _CardRow(
      key: ValueKey("refund-row-" + row.transactionPk),
      icon: linkTypeIcon(type),
      label: [
        linkTypeName(type),
        if (itemName != null && itemName!.trim() != "") itemName!.trim(),
        getWordedDateShort(
          row.dateCreated,
          includeYear: row.dateCreated.year != DateTime.now().year,
          showTodayTomorrow: false,
        ),
        if (row.walletFk != target.walletFk && account != null) account.name,
      ].join(" · "),
      row: row,
    );
  }
}

// A row of a card: an icon and a label, with the signed amount of `row`, which a tap opens.
class _CardRow extends StatelessWidget {
  const _CardRow({required this.icon, required this.label, required this.row, super.key});
  final IconData icon;
  final String label;
  final Transaction row;

  @override
  Widget build(BuildContext context) {
    AllWallets wallets = Provider.of<AllWallets>(context);
    TransactionWallet? account = wallets.indexedByPk[row.walletFk];
    Color color =
        getColor(context, row.income ? "incomeAmount" : "expenseAmount");
    return Tappable(
      color: Colors.transparent,
      borderRadius: 10,
      onTap: () => openStoredTransaction(context, row),
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(vertical: 6),
        child: Row(
          children: [
            Icon(icon, size: 20, color: color),
            SizedBox(width: 10),
            Expanded(child: TextFont(text: label, fontSize: 15, maxLines: 2)),
            SizedBox(width: 8),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                TextFont(
                  text:
                      (hasEstimatedAmount(row) ? "≈ " : "") +
                      signOf(row.amount) +
                      convertToMoney(
                        wallets,
                        row.amount.abs(),
                        currencyKey: account?.currency,
                        decimals: account?.decimals,
                      ),
                  fontSize: 15,
                  fontWeight: FontWeight.bold,
                  textColor: color,
                ),
                if (row.originalAmount != null)
                  TextFont(
                    text: signOf(row.originalAmount!) +
                        convertToMoney(
                          wallets,
                          row.originalAmount!.abs(),
                          currencyKey: row.originalCurrency,
                          decimals: 2,
                        ),
                    fontSize: 12,
                    textColor: getColor(context, "textLight"),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

// The Refunds group of the Transactions settings: "Count with the Purchase", and a row that explains
// how linked refunds count.
class LinkedTransactionsSettings extends StatelessWidget {
  const LinkedTransactionsSettings({super.key});

  @override
  Widget build(BuildContext context) {
    bool outlined = appStateSettings["outlinedIcons"] == true;
    return Column(
      children: [
        SettingsContainerSwitch(
          key: const ValueKey("count-with-purchase"),
          title: "count-with-purchase".tr(),
          description: "count-with-purchase-description".tr(),
          initialValue: linkedCountsWithOriginal(),
          icon: outlined ? Icons.undo_outlined : Icons.undo_rounded,
          onSwitched: (value) => updateSettings(
            "linkedCountWithOriginal",
            value,
            updateGlobalState: true,
          ),
        ),
        SettingsContainer(
          key: const ValueKey("how-refunds-count"),
          title: "how-refunds-count".tr(),
          icon: outlined ? Icons.info_outlined : Icons.info_rounded,
          onTap: () => openPopup(
            context,
            title: "how-refunds-count".tr(),
            description: "how-refunds-count-description".tr(),
            icon: outlined ? Icons.info_outlined : Icons.info_rounded,
            onSubmit: () => popRoute(context),
            onSubmitLabel: "ok".tr(),
          ),
        ),
      ],
    );
  }
}

// Asks, after a category change, whether the rows linked to `targetPks` follow their purchases to
// `category`, and moves them on Yes. The rows of `movedAlready` changed along with the purchases.
Future<void> offerToMoveLinkedRows(
  BuildContext context, {
  required Iterable<String> targetPks,
  required TransactionCategory category,
  List<Transaction> movedAlready = const [],
}) async {
  List<Transaction> rows = await linkedRowsOutOfStep(
    database,
    targetPks,
    except: {for (Transaction t in movedAlready) t.transactionPk},
  );
  if (rows.isEmpty || !context.mounted) return;
  bool? move = await openPopup<bool>(
    context,
    icon: appStateSettings["outlinedIcons"] == true
        ? Icons.category_outlined
        : Icons.category_rounded,
    title: rows.length == 1
        ? "move-linked-question-one".tr(args: [category.name])
        : "move-linked-question".tr(
            args: [rows.length.toString(), category.name],
          ),
    onCancelLabel: "no".tr(),
    onCancel: () => popRoute(context, false),
    onSubmitLabel: "yes".tr(),
    onSubmit: () => popRoute(context, true),
  );
  if (move == true) {
    await moveToTargetsCategory(database, rows, movedAlready: movedAlready);
  }
}

// The button "Add Fee" or "Add Refund" among More Options.
class AddLinkedButton extends StatelessWidget {
  const AddLinkedButton({required this.target, required this.fee, super.key});
  final Transaction target;
  final bool fee;

  @override
  Widget build(BuildContext context) {
    bool outlined = appStateSettings["outlinedIcons"] == true;
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 22, end: 22, bottom: 8, top: 5),
      child: Button(
        key: ValueKey(fee ? "add-fee" : "add-refund"),
        flexibleLayout: true,
        icon: fee
            ? (outlined ? Icons.add_outlined : Icons.add_rounded)
            : (outlined ? Icons.undo_outlined : Icons.undo_rounded),
        label: (fee ? "add-fee" : "add-refund").tr(),
        onTap: () => fee ? openAddFee(context, target) : openAddRefund(context, target),
        color: Theme.of(context).colorScheme.secondaryContainer,
        textColor: Theme.of(context).colorScheme.onSecondaryContainer,
      ),
    );
  }
}

// Asks after a change of main transactions whether the linked ones on their old day change too, and changes them on
// "Update All". Each pair is a main transaction before and after the change; a whole composite is the one that
// wholeComposite makes. `except` are the keys of rows that changed already.
Future<void> offerToUpdateLinked(
  BuildContext context,
  List<(Transaction, Transaction)> changes, {
  Set<String> except = const {},
}) async {
  List<(Transaction, MainChange)> rows = [];
  Set<CashcavalEntryRef> seen = {};
  for ((Transaction, Transaction) pair in changes) {
    MainChange change = MainChange.between(pair.$1, pair.$2);
    if (change.isEmpty) continue;
    // Splitting and merging give the main transaction another key, and its links go with it.
    for (Transaction t in await linkedOnDay(database,
        {pair.$1.transactionPk, pair.$2.transactionPk}, pair.$1.dateCreated)) {
      if (except.contains(t.transactionPk) || !change.concerns(t)) continue;
      if (seen.add(entryRefOf(t))) rows.add((t, change));
    }
  }
  if (rows.isEmpty || !context.mounted) return;
  List<Transaction> shown = [
    for ((Transaction, MainChange) row in rows)
      await mainTransaction(database, row.$1.compositeFk == null
              ? null
              : wholeCompositeKey(row.$1.compositeFk!)) ??
          row.$1
  ];
  if (!context.mounted) return;
  bool? update = await openPopup<bool>(
    context,
    title: "update-linked-question".tr(),
    description: rows.length == 1
        ? "update-linked-description-one".tr()
        : "update-linked-description".tr(args: [rows.length.toString()]),
    descriptionWidget: IgnorePointer(
      child: Column(
        children: [
          HorizontalBreak(padding: EdgeInsetsDirectional.only(top: 15, bottom: 10)),
          for (Transaction t in shown)
            TransactionEntry(
              useHorizontalPaddingConstrained: false,
              openPage: Container(),
              transaction: t,
              containerColor: Colors.transparent,
              customPadding: EdgeInsetsDirectional.zero,
            ),
        ],
      ),
    ),
    onCancelLabel: "only-current".tr(),
    onCancel: () => popRoute(context, false),
    onSubmitLabel: "update-all".tr(),
    onSubmit: () => popRoute(context, true),
  );
  if (update != true) return;
  for ((Transaction, MainChange) row in rows) {
    await row.$2.applyTo(database, row.$1);
  }
}

// Runs `change`, which gives the selected `rows` another day or account, and then offers to change what is linked to
// them. The rows of the selection that are linked to each other have changed already.
Future<void> changeWithLinked(
  BuildContext context,
  List<Transaction> rows,
  Future<void> Function() change,
) async {
  CompositeSelection selection = await readSelection(database, rows);
  List<String> keys = [
    for (Transaction t in selection.plain) t.transactionPk,
    for (String pk in selection.composites) wholeCompositeKey(pk),
  ];
  Set<String> changed = {
    for (Transaction t in rows) t.transactionPk,
    for (String pk in selection.composites)
      for (Transaction item in await itemsOf(database, pk)) item.transactionPk,
  };
  Map<String, Transaction> before = await mainTransactions(database, keys);
  await change();
  Map<String, Transaction> after = await mainTransactions(database, keys);
  if (!context.mounted) return;
  await offerToUpdateLinked(
    context,
    [
      for (String key in keys)
        if (before[key] != null && after[key] != null) (before[key]!, after[key]!)
    ],
    except: changed,
  );
}

// Asks about what stays linked to the transactions of a deletion: the ones linked to `plainPks` and to the composites
// that go as a whole. `deleted` are the keys of all rows that go, and `several` says that the user selected more than
// one. Returns the linked ones to delete too, or null when the user cancels. Asks nothing when there are none.
Future<List<Transaction>?> askAboutLinkedOfDeletion(
  BuildContext context, {
  required Set<String> deleted,
  required Iterable<String> plainPks,
  required Iterable<String> compositePks,
  required String title,
  String? subtitle,
  bool several = false,
}) async {
  Map<String, Transaction> linked = {
    for (String key in [...plainPks, for (String pk in compositePks) wholeCompositeKey(pk)])
      for (Transaction t in await linkedRowsOf(database, key))
        if (!deleted.contains(t.transactionPk)) t.transactionPk: t
  };
  if (linked.isEmpty) return [];
  if (!context.mounted) return null;
  TargetDeleteChoice? choice = await openTargetDeletePopup(
    context,
    linked: linked.values.toList(),
    title: title,
    subtitle: subtitle,
    walletPk: linked.values.first.walletFk,
    several: several,
  );
  if (choice == null) return null;
  return choice == TargetDeleteChoice.all ? linked.values.toList() : [];
}

enum TargetDeleteChoice { onlyThis, all }

// Asks how to delete transactions that others outside the deletion are linked to: keep those without their link, or
// delete them too. `linked` are the linked ones, and `walletPk` is the account whose currency their net is in.
// `several` says that more than one transaction goes without them. Returns null on cancel.
Future<TargetDeleteChoice?> openTargetDeletePopup(
  BuildContext context, {
  required List<Transaction> linked,
  required String title,
  required String walletPk,
  String? subtitle,
  bool several = false,
}) async {
  AllWallets wallets = Provider.of<AllWallets>(context, listen: false);
  TransactionWallet? account = wallets.indexedByPk[walletPk];
  double net = 0;
  for (Transaction t in linked) {
    String? currency = wallets.indexedByPk[t.walletFk]?.currency;
    net += t.amount *
        (currency == null || account?.currency == null
            ? 1
            : todaysRatio(currency, account!.currency!));
  }
  net = roundToDecimals(net, account?.decimals ?? 2);
  String amount = signOf(net) +
      convertToMoney(
        wallets,
        net.abs(),
        currencyKey: account?.currency,
        decimals: account?.decimals,
      );
  int count = {for (Transaction t in linked) entryRefOf(t)}.length;
  dynamic result = await openPopup(
    context,
    icon: appStateSettings["outlinedIcons"] == true
        ? Icons.delete_outlined
        : Icons.delete_rounded,
    title: title,
    subtitle: subtitle,
    description: count == 1
        ? "linked-count-one".tr(args: [amount])
        : "linked-count".tr(args: [count.toString(), amount]),
    // Both answers delete, so both have the colour of Delete.
    onExtraLabel: (several ? "delete-only-these" : "delete-only-this").tr(),
    onExtra: () => popRoute(context, TargetDeleteChoice.onlyThis),
    onSubmitLabel: "delete-all".tr(),
    onSubmit: () => popRoute(context, TargetDeleteChoice.all),
    onExtraLabel2: "cancel".tr(),
    onExtra2: () => popRoute(context),
  );
  return result is TargetDeleteChoice ? result : null;
}
