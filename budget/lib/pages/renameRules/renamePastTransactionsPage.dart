import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalTransactionPage.dart'
    show externalDateText;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/renameRules/renameRuleLabels.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/renameRuleService.dart';
import 'package:budget/struct/renameRules.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/saveBottomButton.dart' show AddGradientOnTop;
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// Opens the preview of past transactions a rule would rename (RR-12) and renames the ticked ones.
// With `saveFirst`, the button reads "Save and rename N" and runs it first; a false result stops
// the rename. Returns the rename, or null when nothing was renamed. After a rename, a snackbar
// offers Undo for all of it.
Future<PastRename?> openRenamePastTransactions(
  BuildContext context, {
  required RenameRule rule,
  required RenameRuleData data,
  Future<bool> Function()? saveFirst,
}) async {
  Map<String, String> accountNames = await loadExternalAccountNames(database);
  if (!context.mounted) return null;
  dynamic result = await pushRoute(
    context,
    RenamePastTransactionsPage(
      rule: rule,
      titles: data.pastTitles(rule),
      saveFirst: saveFirst,
      accountNames: accountNames,
    ),
  );
  if (result is! PastRename || result.count == 0) return null;
  showPastRenameUndo(result);
  return result;
}

// Shows "Renamed N transactions" with Undo for all of them.
void showPastRenameUndo(PastRename rename) {
  openSnackbar(
    SnackbarMessage(
      title: externalCount("rename-past-renamed", rename.count),
      description: "tap-to-undo".tr(),
      icon: appStateSettings["outlinedIcons"] == true
          ? Icons.drive_file_rename_outline_outlined
          : Icons.drive_file_rename_outline_rounded,
      onTap: () => undoPastRename(database, rename),
    ),
  );
}

// Opens the preview to pick past transactions without renaming them (RR-02's Show). The rows in
// `ticked` start ticked, every row without it. The button reads "Use These" and returns the ticked
// rows; going back returns null.
Future<Set<String>?> pickRenamePastTransactions(
  BuildContext context, {
  required RenameRule rule,
  required List<PastTitle> titles,
  Set<String>? ticked,
}) async {
  Map<String, String> accountNames = await loadExternalAccountNames(database);
  if (!context.mounted) return null;
  dynamic result = await pushRoute(
    context,
    RenamePastTransactionsPage(
      rule: rule,
      titles: titles,
      accountNames: accountNames,
      pickOnly: true,
      initialTicked: ticked,
    ),
  );
  return result is Set<String> ? result : null;
}

// What the preview shows: the transactions behind the titles, newest first, and the categories by
// key.
class _PastData {
  const _PastData(this.transactions, this.categories);

  final List<Transaction> transactions;
  final Map<String, TransactionCategory> categories;
}

// The preview of past transactions a rule would rename (RR-12). Every listed title is ticked at
// first, or those in `initialTicked`. It pops the PastRename once the ticked ones are renamed. With
// `pickOnly`, it renames nothing and pops the ticked primary keys.
class RenamePastTransactionsPage extends StatefulWidget {
  const RenamePastTransactionsPage({
    required this.rule,
    required this.titles,
    this.saveFirst,
    this.accountNames = const {},
    this.pickOnly = false,
    this.initialTicked,
    super.key,
  });

  final RenameRule rule;
  // The raw-looking titles the rule would rename (RenameRuleData.pastTitles).
  final List<PastTitle> titles;
  final Future<bool> Function()? saveFirst;
  final Map<String, String> accountNames;
  final bool pickOnly;
  final Set<String>? initialTicked;

  @override
  State<RenamePastTransactionsPage> createState() =>
      _RenamePastTransactionsPageState();
}

class _RenamePastTransactionsPageState
    extends State<RenamePastTransactionsPage> {
  late final Future<_PastData> loaded = load();
  late final Set<String> ticked = {
    for (PastTitle t in widget.titles)
      if (widget.initialTicked?.contains(t.pk) ?? true) t.pk,
  };
  bool working = false;

  RenameRule get rule => widget.rule;

  Future<_PastData> load() async {
    List<Transaction> transactions = await database.getTransactionsFromPk([
      for (PastTitle t in widget.titles) t.pk,
    ]);
    transactions.sort((a, b) => b.dateCreated.compareTo(a.dateCreated));
    return _PastData(transactions, {
      for (TransactionCategory c in await database.getAllCategories(
        includeSubCategories: true,
      ))
        c.categoryPk: c,
    });
  }

  Future<void> rename() async {
    if (widget.pickOnly) {
      popRoute(context, Set<String>.of(ticked));
      return;
    }
    if (working || ticked.isEmpty) return;
    setState(() => working = true);
    if (widget.saveFirst != null && !await widget.saveFirst!()) {
      if (mounted) setState(() => working = false);
      return;
    }
    PastRename result = await renamePastTransactions(database, rule, ticked);
    if (mounted) popRoute(context, result);
  }

  // Returns the name of the rule's category, its subcategory's when it has one.
  String? ruleCategoryName(Map<String, TransactionCategory> categories) {
    String? pk = rule.subCategoryFk ?? rule.categoryFk;
    return pk == null ? null : categories[pk]?.name;
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<_PastData>(
      future: loaded,
      builder: (context, snapshot) {
        _PastData? data = snapshot.data;
        List<Transaction> transactions = data?.transactions ?? const [];
        return PageFramework(
          title: "rename-past-title".tr(),
          dragDownToDismiss: true,
          horizontalPaddingConstrained: true,
          staticOverlay: data == null ? null : bottomActions(),
          listWidgets: [
            PastRuleCard(
              rule: rule,
              count: widget.titles.length,
              categoryName: data == null
                  ? null
                  : ruleCategoryName(data.categories),
              accountNames: widget.accountNames,
            ),
            for (Transaction t in transactions)
              PastTransactionRow(
                key: ValueKey("rename-past-row-" + t.transactionPk),
                transaction: t,
                ticked: ticked.contains(t.transactionPk),
                categoryChange: categoryChange(t, data!.categories),
                onTap: () => setState(() {
                  if (!ticked.remove(t.transactionPk)) {
                    ticked.add(t.transactionPk);
                  }
                }),
              ),
            Padding(
              padding: const EdgeInsetsDirectional.symmetric(
                horizontal: 18,
                vertical: 10,
              ),
              child: TextFont(
                key: ValueKey("rename-past-footer"),
                text: "rename-past-footer".tr(),
                fontSize: 13,
                maxLines: 4,
                textColor: getColor(context, "textLight"),
              ),
            ),
            SizedBox(height: 130 * MediaQuery.textScalerOf(context).scale(1)),
          ],
        );
      },
    );
  }

  // Returns "Other → Transport" when the rule sets a category that the transaction doesn't have.
  String? categoryChange(
    Transaction t,
    Map<String, TransactionCategory> categories,
  ) {
    if (rule.categoryFk == null) return null;
    if (t.categoryFk == rule.categoryFk &&
        t.subCategoryFk == rule.subCategoryFk) {
      return null;
    }
    String from = categories[t.subCategoryFk ?? t.categoryFk]?.name ?? "";
    String to = ruleCategoryName(categories) ?? "";
    return from + " → " + to;
  }

  // Cancel, and Rename N or Save and Rename N.
  Widget bottomActions() {
    int count = ticked.length;
    List<Widget> buttons = [
      Button(
        key: ValueKey("rename-past-cancel"),
        label: "cancel".tr(),
        expandedLayout: true,
        color: Theme.of(context).colorScheme.tertiaryContainer,
        textColor: Theme.of(context).colorScheme.onTertiaryContainer,
        onTap: () => popRoute(context),
      ),
      Button(
        key: ValueKey("rename-past-rename"),
        label: widget.pickOnly
            ? "rename-prompt-use-these".tr()
            : (widget.saveFirst == null
                      ? "rename-past-rename"
                      : "rename-past-save-and-rename")
                  .tr(namedArgs: {"count": count.toString()}),
        expandedLayout: true,
        disabled: !widget.pickOnly && (working || count == 0),
        onTap: rename,
      ),
    ];
    bool stacked = MediaQuery.textScalerOf(context).scale(14) / 14 > 1.35;
    return Align(
      alignment: AlignmentDirectional.bottomCenter,
      child: AddGradientOnTop(
        child: Padding(
          padding: EdgeInsetsDirectional.only(
            start: 13,
            end: 13,
            bottom: 10 + MediaQuery.viewPaddingOf(context).bottom,
          ),
          child: stacked
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [buttons[1], SizedBox(height: 8), buttons[0]],
                )
              : Row(
                  children: [
                    Expanded(child: buttons[0]),
                    SizedBox(width: 10),
                    Expanded(child: buttons[1]),
                  ],
                ),
        ),
      ),
    );
  }
}

// The rule at the top of the preview: pattern → name, its account, and what each ticked title
// becomes.
class PastRuleCard extends StatelessWidget {
  const PastRuleCard({
    required this.rule,
    required this.count,
    this.categoryName,
    this.accountNames = const {},
    super.key,
  });

  final RenameRule rule;
  final int count;
  final String? categoryName;
  final Map<String, String> accountNames;

  @override
  Widget build(BuildContext context) {
    Color faint = getColor(context, "textLight");
    String becomes = categoryName == null
        ? "rename-past-becomes".tr(namedArgs: {"name": rule.displayName})
        : "rename-past-becomes-category".tr(
            namedArgs: {"name": rule.displayName, "category": categoryName!},
          );
    return ExternalCard(
      key: ValueKey("rename-past-rule"),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          RenameRuleLine(pattern: rule.pattern, name: rule.displayName),
          SizedBox(height: 2),
          TextFont(
            text: renameRuleAccountName(rule, accountNames),
            fontSize: 13,
            maxLines: 2,
            textColor: faint,
          ),
          SizedBox(height: 6),
          TextFont(
            key: ValueKey("rename-past-summary"),
            text: count == 0
                ? "rename-past-none".tr()
                : externalCount("rename-past-count", count) + " " + becomes,
            fontSize: 14,
            maxLines: 6,
            textColor: getColor(context, "black").withValues(alpha: 0.75),
          ),
        ],
      ),
    );
  }
}

// One past transaction: a tick, its title, date, account and the category change, and its amount
// flush right.
class PastTransactionRow extends StatelessWidget {
  const PastTransactionRow({
    required this.transaction,
    required this.ticked,
    required this.onTap,
    this.categoryChange,
    super.key,
  });

  final Transaction transaction;
  final bool ticked;
  final VoidCallback onTap;
  // "Other → Transport" when the rename changes the category.
  final String? categoryChange;

  @override
  Widget build(BuildContext context) {
    Transaction t = transaction;
    AllWallets wallets = Provider.of<AllWallets>(context);
    TransactionWallet? wallet = wallets.indexedByPk[t.walletFk];
    Color faint = getColor(context, "textLight");
    String meta = [
      externalDateText(t.dateCreated),
      if (wallet != null) wallet.name,
      if (categoryChange != null) categoryChange!,
    ].join(" · ");
    String amount =
        (t.amount < 0 ? "−" : "+") +
        convertToMoney(
          wallets,
          t.amount.abs(),
          currencyKey: wallet?.currency,
          decimals: wallet?.decimals,
        );
    return Tappable(
      color: Colors.transparent,
      borderRadius: 12,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(
          horizontal: 13,
          vertical: 6,
        ),
        child: Row(
          children: [
            SizedBox(
              width: 36,
              child: Icon(
                ticked
                    ? Icons.check_box_rounded
                    : Icons.check_box_outline_blank_rounded,
                key: ValueKey(
                  ticked ? "rename-past-ticked" : "rename-past-unticked",
                ),
                size: 24,
                color: ticked ? Theme.of(context).colorScheme.primary : faint,
              ),
            ),
            SizedBox(width: 6),
            Expanded(
              child: ExternalAmountRow(
                leading: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextFont(text: t.name, fontSize: 15, maxLines: 3),
                    TextFont(
                      text: meta,
                      fontSize: 13,
                      maxLines: 4,
                      textColor: faint,
                    ),
                  ],
                ),
                trailing: TextFont(
                  key: ValueKey("rename-past-amount"),
                  text: amount,
                  fontSize: 15,
                  fontWeight: FontWeight.bold,
                  textAlign: TextAlign.end,
                  maxLines: 2,
                  textColor: t.amount < 0
                      ? getColor(context, "expenseAmount")
                      : getColor(context, "incomeAmount"),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
