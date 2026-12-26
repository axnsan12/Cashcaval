import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/compositeTransactionPage.dart' show openStoredTransaction;
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/linkPickerSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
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

// Describes a link for a row: "Refund · Running shoes, Mar 28". A row dated `rowDate` in another
// month than its target adds the month it counts in, while "Count with the Purchase" is on.
String describeLink(
  TransactionLinkType type,
  Transaction target, {
  DateTime? rowDate,
}) {
  DateTime day = target.dateCreated;
  bool elsewhere =
      rowDate != null &&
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
    return SettingsContainer(
      key: const ValueKey("linked-to-row"),
      title: "linked-to".tr(),
      description: target == null
          ? "none".tr()
          : describeLink(type, target!, rowDate: rowDate),
      icon: outlined ? Icons.link_outlined : Icons.link_rounded,
      onTap: onTap,
    );
  }
}

// The "Refunds and Returns" card of a purchase that has linked rows: one row per linked transaction,
// what was paid, what came back and the net, and Add Refund.
class RefundsCard extends StatelessWidget {
  const RefundsCard({required this.target, required this.linked, super.key});
  final Transaction target;
  final List<Transaction> linked;

  @override
  Widget build(BuildContext context) {
    AllWallets wallets = Provider.of<AllWallets>(context);
    TransactionWallet? account = wallets.indexedByPk[target.walletFk];
    String? currency = account?.currency;
    // A purchase in another currency counts in it while everything that came back is in it too.
    bool inOriginal = target.originalAmount != null &&
        linked.every((t) => t.originalAmount != null && t.originalCurrency == target.originalCurrency);
    String money(double amount) => convertToMoney(
      wallets,
      amount,
      currencyKey: inOriginal ? target.originalCurrency : currency,
      decimals: inOriginal ? 2 : account?.decimals,
    );
    double back = 0;
    for (Transaction t in linked) {
      String? rowCurrency = wallets.indexedByPk[t.walletFk]?.currency;
      double ratio = rowCurrency == null || currency == null
          ? 1
          : todaysRatio(rowCurrency, currency);
      back += t.amount.abs() * ratio;
    }
    double paid = target.amount.abs();
    double? difference;
    if (inOriginal) {
      double paidOriginal = target.originalAmount!.abs();
      double backOriginal = linked.fold(0.0, (sum, t) => sum + t.originalAmount!.abs());
      // What the account got back less what it had paid for the same part of the purchase.
      difference = paidOriginal == 0 ? null : (back - paid * backOriginal / paidOriginal) * (target.income ? -1 : 1);
      paid = paidOriginal;
      back = backOriginal;
    }
    bool estimated = [target, ...linked].any(hasEstimatedAmount);
    bool outlined = appStateSettings["outlinedIcons"] == true;
    return Padding(
      key: const ValueKey("refunds-card"),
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
            TextFont(
              text: "refunds-and-returns".tr(),
              fontSize: 16,
              fontWeight: FontWeight.bold,
            ),
            SizedBox(height: 6),
            for (Transaction t in linked) _LinkedRow(row: t, target: target),
            SizedBox(height: 6),
            TextFont(
              text: "paid-back-net".tr(
                args: [money(paid), money(back), money(paid - back)],
              ),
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
            if (back > paid + 0.0049)
              Padding(
                padding: const EdgeInsetsDirectional.only(top: 4),
                child: TextFont(
                  text: "more-back-than-paid".tr(),
                  fontSize: 14,
                  maxLines: 3,
                  textColor: getColor(context, "warningOrange"),
                ),
              ),
            if (canAddRefund(target)) SizedBox(height: 10),
            if (canAddRefund(target))
              Button(
                key: const ValueKey("refunds-add-refund"),
                label: "add-refund".tr(),
                icon: outlined ? Icons.undo_outlined : Icons.undo_rounded,
                flexibleLayout: true,
                color: Theme.of(context).colorScheme.secondaryContainer,
                textColor: Theme.of(context).colorScheme.onSecondaryContainer,
                onTap: () => openAddRefund(context, target),
              ),
          ],
        ),
      ),
    );
  }
}

class _LinkedRow extends StatelessWidget {
  const _LinkedRow({required this.row, required this.target});
  final Transaction row;
  final Transaction target;

  @override
  Widget build(BuildContext context) {
    AllWallets wallets = Provider.of<AllWallets>(context);
    TransactionWallet? account = wallets.indexedByPk[row.walletFk];
    TransactionLinkType type = row.linkType ?? TransactionLinkType.refund;
    String label =
        linkTypeName(type) +
        " · " +
        getWordedDateShort(
          row.dateCreated,
          includeYear: row.dateCreated.year != DateTime.now().year,
          showTodayTomorrow: false,
        ) +
        (row.walletFk != target.walletFk && account != null
            ? " · " + account.name
            : "");
    return Tappable(
      key: ValueKey("refund-row-" + row.transactionPk),
      color: Colors.transparent,
      borderRadius: 10,
      onTap: () => openStoredTransaction(context, row),
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(vertical: 6),
        child: Row(
          children: [
            Icon(
              linkTypeIcon(type),
              size: 20,
              color: getColor(context, "incomeAmount"),
            ),
            SizedBox(width: 10),
            Expanded(child: TextFont(text: label, fontSize: 15, maxLines: 2)),
            SizedBox(width: 8),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                TextFont(
                  text:
                      (hasEstimatedAmount(row) ? "≈ " : "") +
                      (row.amount < 0 ? "−" : "+") +
                      convertToMoney(
                        wallets,
                        row.amount.abs(),
                        currencyKey: account?.currency,
                        decimals: account?.decimals,
                      ),
                  fontSize: 15,
                  fontWeight: FontWeight.bold,
                  textColor: row.amount < 0
                      ? getColor(context, "expenseAmount")
                      : getColor(context, "incomeAmount"),
                ),
                if (row.originalAmount != null)
                  TextFont(
                    text: (row.originalAmount! < 0 ? "−" : "+") +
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

enum TargetDeleteChoice { keepLinked, deleteAll }

// Asks how to delete purchases that refunds outside the deletion are linked to: keep the refunds as
// plain income, or delete them too. `linked` are those refunds; `single` names the one purchase
// being deleted. Returns null on cancel.
Future<TargetDeleteChoice?> openTargetDeletePopup(
  BuildContext context, {
  required List<Transaction> linked,
  required String title,
  String? subtitle,
  Transaction? single,
}) async {
  AllWallets wallets = Provider.of<AllWallets>(context, listen: false);
  String description;
  if (single != null) {
    TransactionWallet? account = wallets.indexedByPk[single.walletFk];
    double back = await amountBack(database, single.transactionPk);
    String amount =
        "+" +
        convertToMoney(
          wallets,
          back,
          currencyKey: account?.currency,
          decimals: account?.decimals,
        );
    description = linked.length == 1
        ? "target-delete-description-one".tr(args: [amount])
        : "target-delete-description".tr(
            args: [linked.length.toString(), amount],
          );
  } else {
    description = linked.length == 1
        ? "targets-delete-description-one".tr()
        : "targets-delete-description".tr(args: [linked.length.toString()]);
  }
  if (!context.mounted) return null;
  dynamic result = await openPopup(
    context,
    icon: appStateSettings["outlinedIcons"] == true
        ? Icons.delete_outlined
        : Icons.delete_rounded,
    title: title,
    subtitle: subtitle,
    description: description,
    onCancelLabel: linked.length == 1
        ? "keep-refund".tr()
        : "keep-refunds".tr(),
    onCancel: () => popRoute(context, TargetDeleteChoice.keepLinked),
    onSubmitLabel: linked.length == 1 && single != null
        ? "delete-both".tr()
        : "delete-all".tr(),
    onSubmit: () => popRoute(context, TargetDeleteChoice.deleteAll),
    onExtraLabel2: "cancel".tr(),
    onExtra2: () => popRoute(context),
  );
  return result is TargetDeleteChoice ? result : null;
}
