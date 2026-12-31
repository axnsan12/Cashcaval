import 'dart:math';

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart' show HorizontalBreak;
import 'package:budget/pages/external/externalAccountCards.dart' show externalSecondaryText;
import 'package:budget/struct/balanceTransfer.dart' show roundToDecimals;
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/compositeTransactions.dart'
    show AllComposites, CashcavalEntryRef, entryRefOf, itemsOf, sumOf;
import 'package:budget/struct/compositeSelection.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/linkedEdits.dart' show EditedMain, LinkedEdits, linkedKeyOf;
import 'package:budget/struct/linkedFollow.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/linkedEdits/linkedPage.dart' show openNewLinked;
import 'package:budget/widgets/linkPickerSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/nameAmountRow.dart' show textFontWidth;
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:budget/widgets/transactionItems/itemsBox.dart' show itemsBoxColor;
import 'package:budget/widgets/watchAllWallets.dart' show CategoryBuilder, allCompositesOf, knownCategory;
import 'package:collection/collection.dart' show IterableExtension, groupBy;
import 'package:drift/drift.dart' show Value;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// Opens the add page for a new transaction that gives money back for `target`, from the menu of a list. The page saves
// it at once. See refundDraft for what it starts with.
Future<void> openAddRefund(BuildContext context, Transaction target) =>
    _openAddLinked(context, target, TransactionLinkType.refund);

// The same for a new fee of `target` (feeDraft).
Future<void> openAddFee(BuildContext context, Transaction target) =>
    _openAddLinked(context, target, TransactionLinkType.fee);

// For what an account paid of a purchase, the fee or refund is one of the purchase, in that account.
Future<void> _openAddLinked(BuildContext context, Transaction row, TransactionLinkType type) async {
  Transaction? purchase = await purchaseOfPart(database, row);
  if (!context.mounted) return;
  Transaction target = purchase ?? row;
  await openNewLinked(context, EditedMain(target), target, type,
      held: false, part: purchase == null ? null : row);
}

// What a fee or a refund is for, below the types of its page and in the sheet of an item: the main transaction as in a
// list, with "Refund for" over its title. A tap chooses another one, and a long press opens it. Before one is chosen, an
// empty circle and "Tap to choose" take its place, at the same height.
class MainTransactionRow extends StatelessWidget {
  const MainTransactionRow({
    required this.type,
    required this.target,
    required this.onChoose,
    this.onOpen,
    this.loading = false,
    this.rowDate,
    this.margin = 22,
    super.key,
  });
  final TransactionLinkType type;
  final Transaction? target;
  // Whether the main transaction is chosen but not read yet. The row then keeps its place and says nothing.
  final bool loading;
  final VoidCallback onChoose;
  // Null while the page of the main transaction is under this one.
  final VoidCallback? onOpen;
  // The date of the fee or refund, for the month that it counts in.
  final DateTime? rowDate;
  final double margin;

  static const double _circle = 42;

  @override
  Widget build(BuildContext context) {
    Transaction? target = this.target;
    AllWallets wallets = Provider.of<AllWallets>(context);
    TransactionWallet? account = wallets.indexedByPk[target?.walletFk];
    ColorScheme colors = Theme.of(context).colorScheme;
    Color faint = externalSecondaryText(context);
    String title = target == null
        ? (loading ? "" : "tap-to-choose".tr())
        : target.name.trim() != ""
            ? target.name.trim()
            : knownCategory(context, target.subCategoryFk ?? target.categoryFk)?.name ?? "";
    return Tappable(
      key: const ValueKey("main-transaction"),
      color: Colors.transparent,
      onTap: onChoose,
      onLongPress: target == null ? null : onOpen,
      child: Padding(
        padding: EdgeInsetsDirectional.symmetric(horizontal: margin, vertical: 6),
        child: Row(
          children: [
            SizedBox(
              width: _circle,
              height: _circle,
              child: target != null
                  ? CategoryIcon(
                      category: knownCategory(context, target.categoryFk),
                      categoryPk: target.categoryFk,
                      size: 26,
                      sizePadding: _circle - 26,
                      borderRadius: _circle,
                      margin: EdgeInsetsDirectional.zero,
                      canEditByLongPress: false,
                    )
                  : DecoratedBox(
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(color: colors.secondary.withValues(alpha: 0.35), width: 1.5),
                      ),
                      child: Icon(linkTypeIcon(type), size: 20, color: colors.secondary.withValues(alpha: 0.5)),
                    ),
            ),
            SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextFont(
                    text: [
                      "link-for".tr(args: [linkTypeName(type)]),
                      if (target != null) ?_countsIn(type, target, rowDate),
                    ].join(" · "),
                    fontSize: 12.5,
                    maxLines: 2,
                    textColor: faint,
                  ),
                  TextFont(
                    text: title,
                    fontSize: 16,
                    maxLines: 2,
                    textColor: target == null ? faint : null,
                  ),
                ],
              ),
            ),
            if (target != null) ...[
              SizedBox(width: 8),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  TextFont(text: _dayOf(target), fontSize: 11, textColor: faint),
                  TextFont(
                    text: (hasEstimatedAmount(target) ? "≈ " : "") +
                        signOf(target.amount) +
                        convertToMoney(
                          wallets,
                          target.amount.abs(),
                          currencyKey: account?.currency,
                          decimals: account?.decimals,
                        ),
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    textColor: getColor(context, target.income ? "incomeAmount" : "expenseAmount"),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  // Returns "counts in March" for money that came back in another month than its purchase, while "Count with the Purchase"
  // is on. A fee always counts in its own month, and so does money that comes back for a transfer.
  static String? _countsIn(TransactionLinkType type, Transaction target, DateTime? rowDate) {
    DateTime day = target.dateCreated;
    if (rowDate == null ||
        type == TransactionLinkType.fee ||
        isTransferSide(target) ||
        !linkedCountsWithOriginal() ||
        rowDate.year == day.year && rowDate.month == day.month) return null;
    return "counts-in-month".tr(args: [DateFormat.MMMM(Intl.getCurrentLocale()).format(day)]);
  }
}

// The card "Fees and Refunds" of what is linked to a transaction or to a whole composite: one row for each linked
// transaction, a line under the title that adds them up, and the buttons that add another one.
class LinkedCard extends StatelessWidget {
  const LinkedCard({
    required this.target,
    required this.linked,
    required this.onOpen,
    this.onAdd,
    this.edits,
    this.itemNames = const {},
    this.margin = 13,
    super.key,
  });
  final double margin;
  final Transaction target;
  final List<Transaction> linked;
  // The edits that the page holds of them.
  final LinkedEdits? edits;
  // For a composite: the names of its items by key, for the rows that belong to one of them.
  final Map<String, String> itemNames;
  final void Function(Transaction row) onOpen;
  // Null leaves the buttons out.
  final void Function(TransactionLinkType type)? onAdd;

  @override
  Widget build(BuildContext context) => CardOfLinks(
        key: const ValueKey("refunds-card"),
        title: "fees-and-refunds".tr(),
        subtitle: LinkedSums(target: target, linked: linked),
        margin: margin,
        rows: [
          for (_CardLinked t in _inCardOrder(context, linked, edits: edits))
            _LinkedRow(
              row: t.row,
              target: target,
              itemNames: {
                for (MapEntry<String, String> item in itemNames.entries)
                  if (t.parts.any((part) => part.linkedTransactionFk == item.key)) item.value,
              },
              onTap: () => onOpen(t.row),
            ),
        ],
        below: onAdd == null ? null : AddLinkedButtons(onAdd: onAdd!),
      );
}

// The buttons "Add Fee" and "Add Refund", side by side. When a label doesn't fit on one line there, they stand below each
// other. The icon and the label stand in the middle of a button together.
class AddLinkedButtons extends StatelessWidget {
  const AddLinkedButtons({required this.onAdd, this.of = "linked", super.key});
  final void Function(TransactionLinkType type) onAdd;
  // Tells the buttons of an item from those of the page below its sheet.
  final String of;

  static const double _gap = 8;
  static const double _padding = 10;
  // What a Button takes for its icon.
  static const double _icon = 29;

  @override
  Widget build(BuildContext context) {
    ColorScheme colors = Theme.of(context).colorScheme;
    Widget button(String label, TransactionLinkType type) => Button(
          key: ValueKey("$of-$label"),
          label: label.tr(),
          icon: linkTypeIcon(type),
          iconColor: colors.onSecondaryContainer,
          flexibleLayout: true,
          padding: const EdgeInsetsDirectional.symmetric(horizontal: _padding, vertical: 15),
          color: colors.secondaryContainer,
          textColor: colors.onSecondaryContainer,
          onTap: () => onAdd(type),
        );
    List<Widget> buttons = [
      button("add-fee", TransactionLinkType.fee),
      button("add-refund", TransactionLinkType.refund),
    ];
    double longest = [
      for (String label in ["add-fee", "add-refund"]) textFontWidth(context, label.tr(), 15),
    ].reduce(max);
    return LayoutBuilder(
      builder: (context, constraints) => longest > (constraints.maxWidth - _gap) / 2 - 2 * _padding - _icon
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [buttons.first, SizedBox(height: _gap), buttons.last],
            )
          : Row(
              children: [
                Expanded(child: buttons.first),
                SizedBox(width: _gap),
                Expanded(child: buttons.last),
              ],
            ),
    );
  }
}

// The line that adds up a transaction and what is linked to it: "Paid 120.00 · fees 2.00 · back 40.00 · net 82.00". Below
// it stand the exchange difference of a purchase in another currency, and a warning when more came back than was paid.
class LinkedSums extends StatelessWidget {
  const LinkedSums({required this.target, required this.linked, super.key});
  final Transaction target;
  final List<Transaction> linked;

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
    // Money comes on top of an amount that came in too: on the side that receives a transfer, and on a receipt that comes
    // to an income although an item of it was bought and refunded.
    double takenOff(Transaction t, double amount) => t.income == target.income ? -amount.abs() : amount.abs();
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
        back += takenOff(t, t.amount) * ratio;
      }
    }
    bool transfer = isTransferSide(target);
    bool hasFees = linked.any(isFee);
    bool hasBack = linked.any((t) => !isFee(t));
    double paid = target.amount.abs();
    double? difference;
    bool moreBack = back > paid + 0.0049;
    if (!transfer &&
        back > 0 &&
        target.originalAmount != null &&
        hasBack &&
        linked.every((t) => isFee(t) || inCurrency(t))) {
      double original(Iterable<Transaction> rows) =>
          rows.fold(0.0, (sum, t) => sum + t.originalAmount!.abs());
      double paidOriginal = target.originalAmount!.abs();
      double backOriginal = original(linked.where((t) => !isFee(t)));
      // What the account got back less what it had paid for the same part of the purchase.
      difference = paidOriginal == 0
          ? null
          : (back - paid * backOriginal / paidOriginal) * (target.income ? -1 : 1);
      moreBack = backOriginal > paidOriginal + 0.0049;
    }
    if (inOriginal) {
      paid = target.originalAmount!.abs();
      back = fees = 0;
      for (Transaction t in linked) {
        if (isFee(t)) {
          fees += t.originalAmount!.abs();
        } else {
          back += takenOff(t, t.originalAmount!);
        }
      }
    }
    bool estimated = [target, ...linked.where((t) => !isFee(t))].any(hasEstimatedAmount);
    // Fees make a payment more and a receipt less.
    double net = paid + (target.income ? -fees : fees) - back;
    List<String> sums = [
      (target.income ? "links-received" : transfer ? "links-sent" : "links-paid").tr(args: [money(paid)]),
      if (hasFees) "links-fees".tr(args: [money(fees)]),
      if (hasBack) "links-back".tr(args: [money(back.abs())]),
      "links-net".tr(args: [money(net)]),
    ];
    Widget line(String text, {Key? key, Color? color}) => TextFont(
          key: key,
          text: text,
          fontSize: 13,
          maxLines: 3,
          textColor: color ?? externalSecondaryText(context),
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        line(sums.join(" · ")),
        if (difference != null && difference.abs() >= 0.005)
          line(
            "exchange-difference".tr(
              args: [
                (estimated ? "≈ " : "") +
                    signedMoneyText(wallets, difference,
                        currency: currency, decimals: account?.decimals ?? 2),
              ],
            ),
            key: const ValueKey("refunds-exchange-difference"),
          ),
        if (moreBack)
          Padding(
            padding: const EdgeInsetsDirectional.only(top: 4),
            child: line("more-back-than-paid".tr(), color: getColor(context, "warningOrange")),
          ),
      ],
    );
  }
}

// The frame of the cards about related transactions: a title and a subtitle over their rows. It has the width, the
// padding and the colour of the box of the items (TransactionItemsBox).
class CardOfLinks extends StatelessWidget {
  const CardOfLinks({
    required this.title,
    this.subtitle,
    this.rows = const [],
    this.below,
    this.margin = 13,
    super.key,
  });
  final String title;
  final Widget? subtitle;
  final List<Widget> rows;
  final Widget? below;
  // The space at the sides of the card.
  final double margin;

  // The space beside the content. The rows have it inside, so that the highlight of a row is as wide as the card.
  static const double _padding = 15;

  @override
  Widget build(BuildContext context) {
    Widget inset(Widget child) =>
        Padding(padding: const EdgeInsetsDirectional.symmetric(horizontal: _padding), child: child);
    return Padding(
      padding: EdgeInsetsDirectional.symmetric(
        horizontal: margin,
        vertical: 5,
      ),
      child: Container(
        padding: const EdgeInsetsDirectional.symmetric(vertical: 10),
        decoration: BoxDecoration(
          color: itemsBoxColor(context),
          borderRadius: BorderRadius.circular(15),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            inset(TextFont(text: title, fontSize: 17, fontWeight: FontWeight.bold)),
            if (subtitle != null) inset(subtitle!),
            SizedBox(height: 4),
            ...rows,
            if (below != null)
              Padding(
                padding: const EdgeInsetsDirectional.only(start: 10, end: 10, top: 6),
                child: below,
              ),
          ],
        ),
      ),
    );
  }
}

// The card that shows the other side of a transfer, with its fees and the money that came back, one row each, and the
// line under the title that adds them up. A tap opens the page of that side or of the linked transaction. Each side is
// changed on its own page.
class OtherSideCard extends StatelessWidget {
  const OtherSideCard({required this.side, required this.linked, required this.onOpen, super.key});
  final Transaction side;
  final List<Transaction> linked;
  final void Function(Transaction row) onOpen;

  @override
  Widget build(BuildContext context) {
    TransactionWallet? account = Provider.of<AllWallets>(context).indexedByPk[side.walletFk];
    return CardOfLinks(
      key: const ValueKey("other-side-card"),
      title: "other-side".tr(),
      subtitle: linked.isEmpty ? null : LinkedSums(target: side, linked: linked),
      rows: [
        _CardRow(
          key: const ValueKey("other-side-row"),
          icon: Icons.swap_horiz_rounded,
          title: account?.name ?? "",
          details: _dayOf(side),
          row: side,
          onTap: () => onOpen(side),
        ),
        for (_CardLinked t in _inCardOrder(context, linked))
          _LinkedRow(row: t.row, target: side, onTap: () => onOpen(t.row)),
      ],
    );
  }
}

// A row of a card: a linked transaction, or several items of one as one, with its title and what they add up to.
typedef _CardLinked = ({Transaction row, List<Transaction> parts});

// The rows of a card: oldest first, and at the same time the fees before the money that came back, as in the line that
// adds them up.
List<_CardLinked> _inCardOrder(BuildContext context, List<Transaction> linked, {LinkedEdits? edits}) {
  AllComposites composites = allCompositesOf(context);
  Map<(String, bool), List<Transaction>> byTransaction = groupBy(
    linked,
    (t) => (edits?.of(t)?.key ?? linkedKeyOf(t), isFee(t)),
  );
  return [
    for (MapEntry<(String, bool), List<Transaction>> entry in byTransaction.entries)
      if (entry.value.length == 1)
        (row: entry.value.single, parts: entry.value)
      else
        (
          row: _asOne(
            entry.key.$1,
            entry.value,
            name: edits?.of(entry.value.first)?.row.name ??
                composites.byPk[entry.value.first.compositeFk]?.name ??
                "",
          ),
          parts: entry.value,
        ),
  ].sorted((a, b) {
    int byDate = a.row.dateCreated.compareTo(b.row.dateCreated);
    return byDate != 0 ? byDate : (isFee(a.row) ? 0 : 1).compareTo(isFee(b.row) ? 0 : 1);
  });
}

// Returns several items of the transaction with the key `key` as one row, which opens that transaction.
Transaction _asOne(String key, List<Transaction> items, {required String name}) {
  double amount = roundAmount(sumOf(items.map((t) => t.amount)), 9);
  String? currency = items.first.originalCurrency;
  bool original = items.every((t) => t.originalAmount != null && t.originalCurrency == currency);
  return items.first.copyWith(
    transactionPk: key,
    name: name,
    amount: amount,
    income: amount > 0,
    originalAmount: Value(original ? roundAmount(sumOf(items.map((t) => t.originalAmount!)), 9) : null),
    originalCurrency: Value(original ? currency : null),
  );
}

String _dayOf(Transaction t) => getWordedDateShort(
      t.dateCreated,
      includeYear: t.dateCreated.year != DateTime.now().year,
      showTodayTomorrow: false,
    );

// A linked transaction in a card: its title, or its category without one, and below it the kind, the items that it is for
// unless the title says it, the day, and the account when that is another one than the main transaction's.
class _LinkedRow extends StatelessWidget {
  const _LinkedRow({required this.row, required this.target, required this.onTap, this.itemNames = const {}});
  final Transaction row;
  final Transaction target;
  final Set<String> itemNames;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    TransactionWallet? account =
        Provider.of<AllWallets>(context).indexedByPk[row.walletFk];
    TransactionLinkType type = row.linkType ?? TransactionLinkType.refund;
    String items = [
      for (String name in itemNames)
        if (name.trim() != "") name.trim(),
    ].join(", ");
    Widget named(String title) => _CardRow(
          key: ValueKey("refund-row-" + row.transactionPk),
          icon: linkTypeIcon(type),
          title: title,
          details: [
            linkTypeName(type),
            if (items != "" && items != title) items,
            _dayOf(row),
            if (row.walletFk != target.walletFk && account != null) account.name,
          ].join(" · "),
          row: row,
          onTap: onTap,
        );
    if (row.name.trim() != "") return named(row.name.trim());
    return CategoryBuilder(
      categoryPk: row.subCategoryFk ?? row.categoryFk,
      builder: (context, category) => named(category?.name ?? ""),
    );
  }
}

// A row of a card: an icon, a title with details below it, and the signed amount of `row`.
class _CardRow extends StatelessWidget {
  const _CardRow({
    required this.icon,
    required this.title,
    required this.details,
    required this.row,
    required this.onTap,
    super.key,
  });
  final IconData icon;
  final String title;
  final String details;
  final Transaction row;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    AllWallets wallets = Provider.of<AllWallets>(context);
    TransactionWallet? account = wallets.indexedByPk[row.walletFk];
    Color color =
        getColor(context, row.income ? "incomeAmount" : "expenseAmount");
    return Tappable(
      color: Colors.transparent,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(horizontal: CardOfLinks._padding, vertical: 6),
        child: Row(
          children: [
            Icon(icon, size: 20, color: color),
            SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextFont(text: title, fontSize: 15, maxLines: 2),
                  TextFont(
                    text: details,
                    fontSize: 12,
                    maxLines: 2,
                    textColor: externalSecondaryText(context),
                  ),
                ],
              ),
            ),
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
                    textColor: externalSecondaryText(context),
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

// Asks after a change of main transactions whether the linked ones on their old day change too, and changes them on
// "Update All". Each pair is a main transaction before and after the change; a whole composite is the one that
// wholeComposite makes. `except` are the keys of rows and of whole composites that changed already. `nameMains` shows which one each belongs to,
// for a change of several transactions at once.
Future<void> offerToUpdateLinked(
  BuildContext context,
  List<(Transaction, Transaction)> changes, {
  Set<String> except = const {},
  bool nameMains = false,
}) async {
  List<(Transaction, MainChange)> rows = [];
  Set<CashcavalEntryRef> seen = {};
  for ((Transaction, Transaction) pair in changes) {
    MainChange change = MainChange.between(pair.$1, pair.$2);
    if (change.isEmpty) continue;
    // Splitting and merging give the main transaction another key, and its links go with it.
    for (Transaction t in await linkedOnDay(database,
        {pair.$1.transactionPk, pair.$2.transactionPk}, pair.$1.dateCreated)) {
      if (except.contains(t.transactionPk) || except.contains(linkedKeyOf(t)) || !change.concerns(t)) continue;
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
              showLinkChip: nameMains,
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
    nameMains: keys.length > 1,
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
