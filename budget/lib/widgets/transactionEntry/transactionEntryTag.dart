import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/openTransaction.dart' show openStoredTransaction;
import 'package:budget/pages/objectivesListPage.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/defaultPreferences.dart' show labelLineLayoutType;
import 'package:budget/struct/hashtags.dart' show tagSigil, personSigil;
import 'package:budget/struct/labels.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/widgets/transactionEntry/compositeRows.dart' show accountAcrossLabel;
import 'package:budget/widgets/watchAllWallets.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/transactionEntry/chipLine.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/infiniteRotationAnimation.dart';
import 'package:easy_localization/easy_localization.dart' hide TextDirection;
import 'package:flutter/material.dart';
import 'package:budget/colors.dart';
import 'package:budget/widgets/util/tabStreamBuilder.dart';
import 'package:provider/provider.dart';

/// Returns whether list rows show tags and people: in [layoutType], or in the layout from the settings.
bool listRowsShowLabels([int? layoutType]) =>
    (layoutType ?? appStateSettings["transactionEntryLayoutType"]) ==
    labelLineLayoutType;

/// Returns the chips of the second line of a list row: the transaction's tags, then its people.
List<Widget> labelChips(BuildContext context, String transactionPk) => [
      for (Tag tag
          in Provider.of<AllTags>(context).forTransaction(transactionPk))
        UserTagChip(tag: tag),
      if (appStateSettings["transactionEntryShowPeople"] != false)
        for (Person person
            in Provider.of<AllPeople>(context).forTransaction(transactionPk))
          UserPersonChip(person: person),
    ];

class TransactionEntryTag extends StatelessWidget {
  const TransactionEntryTag({
    required this.transaction,
    this.showObjectivePercentage = true,
    this.subCategory,
    this.budget,
    this.objective,
    this.objectiveLoan,
    this.showExcludedBudgetTag,
    this.shrinkWrap = false,
    this.receiptChip,
    this.nestedUnderTarget = false,
    this.namesItem = false,
    this.linkedPks = const [],
    this.categoryChip,
    this.layoutTypeOverride,
    super.key,
  });
  // Shows the chips of this layout instead of transactionEntryLayoutType.
  final int? layoutTypeOverride;
  // Whether the row hangs under its purchase in the list, so the purchase's chip would repeat it.
  final bool nestedUnderTarget;
  // Whether the purchase is an item of the composite above, whose chip then names it.
  final bool namesItem;
  // The keys of the linked rows that the list shows under this one. The chip of what came back leaves them out, because
  // their amounts are on the screen.
  final List<String> linkedPks;
  final Transaction transaction;
  // Sizes the tags to their content instead of the full width available.
  final bool shrinkWrap;
  // The category to name in a chip after the account's, on a row that shows no category icon.
  final TransactionCategory? categoryChip;
  // Labels a chip with a receipt icon, ahead of the other tags.
  final String? receiptChip;
  final bool showObjectivePercentage;
  final TransactionCategory? subCategory;
  final Budget? budget;
  final Objective? objective;
  final Objective? objectiveLoan;
  final bool Function(Transaction transaction)? showExcludedBudgetTag;

  // Returns the chips of the transaction's tags and people that the row shows.
  List<Widget> _labels(BuildContext context) =>
      listRowsShowLabels(layoutTypeOverride)
          ? labelChips(context, transaction.transactionPk)
          : const [];

  // Returns the purchase whose chip the row shows, or null.
  Transaction? _linkTarget(BuildContext context) =>
      nestedUnderTarget ? null : allLinksOf(context).targetOf(transaction);

  MoneyBack? _back(BuildContext context) =>
      allLinksOf(context).backWithout(transaction.transactionPk, linkedPks);

  // Returns the account at the other end of a transfer whose other side is not beside this row.
  TransactionWallet? _accountAcross(BuildContext context) => shrinkWrap || transaction.categoryFk != "0"
      ? null
      : Provider.of<AllWallets>(context)
          .indexedByPk[allCompositesOf(context).accountAcross[transaction.transactionPk]];

  // Returns which of the chips the row shows, in the order in which build makes them.
  List<bool> _shownTags(BuildContext context) => [
        appStateSettings["showAccountLabelTagInTransactionEntry"] == true, //0
        transaction.subCategoryFk != null, //1
        transaction.sharedReferenceBudgetPk != null, //2
        transaction.objectiveLoanFk != null, //3
        transaction.objectiveFk != null, //4
        transaction.budgetFksExclude != null &&
            showExcludedBudgetTag != null &&
            showExcludedBudgetTag!(transaction), //5
        receiptChip != null, //6
        _linkTarget(context) != null, //7
        _back(context) != null, //8
        categoryChip != null && transaction.subCategoryFk == null, //9
        _accountAcross(context) != null, //10
      ];

  bool get _showsSharedBudget =>
      transaction.sharedKey != null ||
      transaction.sharedStatus == SharedStatus.waiting;

  // Whether anything shows under the name of the transaction.
  bool hasChips(BuildContext context) =>
      _showsSharedBudget ||
      _shownTags(context).contains(true) ||
      _labels(context).isNotEmpty;

  @override
  Widget build(BuildContext context) {
    bool showObjectivePercentageCheck = showObjectivePercentage &&
        appStateSettings["transactionEntryShowObjectivePercentage"] != false;
    if (transaction.sharedReferenceBudgetPk != null ||
        transaction.subCategoryFk != null ||
        (objective != null && getIsDifferenceOnlyLoan(objective!)))
      showObjectivePercentageCheck = false;

    return Theme(
      data: withAppColorScheme(Theme.of(context)),
      child: Padding(
        padding: const EdgeInsetsDirectional.only(top: 1.0),
        child: Builder(builder: (context) {
          List<Widget> labels = _labels(context);
          Transaction? linkTarget = _linkTarget(context);
          MoneyBack? back = _back(context);
          List<bool> tagsToShow = _shownTags(context);
          List<Widget> tags = [
            // 0
            AccountTag(
              account: Provider.of<AllWallets>(context)
                  .indexedByPk[transaction.walletFk],
              name: Provider.of<AllWallets>(context)
                      .indexedByPk[transaction.walletFk]
                      ?.name ??
                  "",
              // A bank row links a composite as a whole, so its items show no link.
              entry: transaction.compositeFk == null
                  ? CashcavalEntryRef(transactionPk: transaction.transactionPk)
                  : null,
            ),
            // 1
            Builder(builder: (context) {
              if (subCategory != null) {
                return SubCategoryTag(category: subCategory!);
              } else {
                return CategoryBuilder(
                  categoryPk: transaction.subCategoryFk!,
                  builder: (context, category) =>
                      category == null ? SizedBox.shrink() : SubCategoryTag(category: category),
                );
              }
            }),
            // 2
            Builder(builder: (context) {
              if (budget != null) {
                return TransactionTag(
                  color: HexColor(budget?.colour,
                      defaultColor: Theme.of(context).colorScheme.primary),
                  name: budget?.name ?? "",
                );
              } else {
                return TabStreamBuilder<Budget>(
                  stream:
                      database.getBudget(transaction.sharedReferenceBudgetPk!),
                  builder: (context, snapshot) {
                    if (snapshot.hasData) {
                      Budget budget = snapshot.data!;
                      return TransactionTag(
                        color: HexColor(budget.colour,
                            defaultColor:
                                Theme.of(context).colorScheme.primary),
                        name: budget.name,
                      );
                    }
                    return Container();
                  },
                );
              }
            }),
            // 3
            Builder(builder: (context) {
              if (objectiveLoan != null) {
                return ObjectivePercentTag(
                  transaction: transaction,
                  objective: objectiveLoan!,
                  showObjectivePercentageCheck: showObjectivePercentageCheck,
                );
              }
              return TabStreamBuilder<Objective>(
                stream: database.getObjective(transaction.objectiveLoanFk!),
                builder: (context, snapshot) {
                  if (snapshot.hasData) {
                    if (snapshot.data == null) return Container();
                    Objective objective = snapshot.data!;
                    return ObjectivePercentTag(
                      transaction: transaction,
                      objective: objective,
                      showObjectivePercentageCheck:
                          showObjectivePercentageCheck,
                    );
                  }
                  return Container();
                },
              );
            }),
            // 4
            Builder(builder: (context) {
              if (objective != null) {
                return ObjectivePercentTag(
                  transaction: transaction,
                  objective: objective!,
                  showObjectivePercentageCheck: showObjectivePercentageCheck,
                );
              }
              return TabStreamBuilder<Objective>(
                stream: database.getObjective(transaction.objectiveFk!),
                builder: (context, snapshot) {
                  if (snapshot.hasData) {
                    Objective objective = snapshot.data!;
                    return ObjectivePercentTag(
                      transaction: transaction,
                      objective: objective,
                      showObjectivePercentageCheck:
                          showObjectivePercentageCheck,
                    );
                  }
                  return Container();
                },
              );
            }),
            // 5
            TransactionTag(
              color: Colors.grey,
              name: "excluded".tr(),
            ),
            // 6
            TransactionTag(
              color: Theme.of(context).colorScheme.tertiary,
              name: receiptChip ?? "",
              leading: Padding(
                padding: const EdgeInsetsDirectional.only(end: 2),
                child: Icon(
                  appStateSettings["outlinedIcons"]
                      ? Icons.receipt_long_outlined
                      : Icons.receipt_long_rounded,
                  size: 12,
                  color: getColor(context, "black").withOpacity(0.7),
                ),
              ),
            ),
          ];
          if (tagsToShow[7] || tagsToShow[8]) {
            tags.addAll(linkChips(context, linkTarget, back));
          } else {
            tags.addAll([SizedBox.shrink(), SizedBox.shrink()]);
          }
          // 9
          tags.add(TransactionTag(
            color: HexColor(categoryChip?.colour,
                defaultColor: Theme.of(context).colorScheme.primary),
            name: categoryChip?.name ?? "",
          ));
          // 10
          tags.add(TransactionTag(
            color: Theme.of(context).colorScheme.secondary,
            name: tagsToShow[10]
                ? accountAcrossLabel(_accountAcross(context)!.name, incoming: transaction.income)
                : "",
          ));
          // The receipt and link chips lead the row, but for a side of a transfer, whose two accounts come first.
          List<int> order =
              tagsToShow[10] ? [0, 10, 6, 7, 8, 9, 1, 2, 3, 4, 5] : [6, 7, 8, 0, 9, 1, 2, 3, 4, 5];
          List<Widget> chips = [
            for (int i in order)
              if (tagsToShow[i]) tags[i]
          ];
          return Column(
            mainAxisAlignment: MainAxisAlignment.start,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Widens the column to the room available, so the chips start at its start edge.
              if (shrinkWrap == false) SizedBox(width: double.infinity),
              ...chipLines(chips, labels),
              if (_showsSharedBudget)
                SharedBudgetLabel(transaction: transaction),
            ],
          );
        }),
      ),
    );
  }
}

// The text of the chip of a linked row: the day of `target`, its main transaction, as in "↩ Mar 28". It leaves out the
// title, which can be of any length. A fee has "%", because no money came back. A row that hangs under the items of
// its main transaction has the same day as that one, so with `namesItem` the chip names the item: "↩ Jacket".
String linkChipName(Transaction target, {bool fee = false, bool namesItem = false}) =>
    (fee ? "% " : "↩ ") +
    (namesItem && target.name.trim() != ""
        ? target.name.trim()
        : getWordedDateShort(target.dateCreated,
            includeYear: target.dateCreated.year != DateTime.now().year,
            showTodayTomorrow: false));

// The text of the chip on a purchase in `account` that money came back for: "↩ 40.00 back".
String backChipName(AllWallets wallets, MoneyBack back, TransactionWallet? account) =>
    "↩ " +
    "amount-back".tr(args: [
      convertToMoney(wallets, back.amount.abs(),
          currencyKey: back.currency ?? account?.currency,
          decimals: back.currency == null ? account?.decimals : 2),
    ]);

extension on TransactionEntryTag {
  // The chips of a link, in tag slots 7 and 8: on a refund, the day of the purchase it belongs to; on a purchase, what
  // came back. A tap on the refund's chip opens the purchase.
  List<Widget> linkChips(BuildContext context, Transaction? target, MoneyBack? back) {
    AllWallets wallets = Provider.of<AllWallets>(context);
    TransactionWallet? account = wallets.indexedByPk[transaction.walletFk];
    Color green = getColor(context, "incomeAmount");
    return [
      // 7
      target == null
          ? SizedBox.shrink()
          : GestureDetector(
              key: const ValueKey("link-chip"),
              onTap: () => openStoredTransaction(context, target),
              child: TransactionTag(
                color: isFee(transaction)
                    ? Theme.of(context).colorScheme.secondary
                    : green,
                name: linkChipName(target, fee: isFee(transaction), namesItem: namesItem),
              ),
            ),
      // 8
      back == null
          ? SizedBox.shrink()
          : KeyedSubtree(
              key: const ValueKey("back-chip"),
              child: TransactionTag(
                color: green,
                name: backChipName(wallets, back, account),
              ),
            ),
    ];
  }
}

/// Shows one of the user's tags in its colour, led by its icon, its emoji or `#`.
class UserTagChip extends StatelessWidget {
  const UserTagChip({required this.tag, super.key});
  final Tag tag;

  @override
  Widget build(BuildContext context) =>
      LabelChip(label: TagLabel(tag), sigil: tagSigil);
}

/// Shows one of the user's people the way a tag shows, with `@` where a tag has `#`.
class UserPersonChip extends StatelessWidget {
  const UserPersonChip({required this.person, super.key});
  final Person person;

  @override
  Widget build(BuildContext context) =>
      LabelChip(label: PersonLabel(person), sigil: personSigil);
}

/// The chip of a tag or a person on a transaction entry, in the label's colour. Its icon or emoji leads it
/// while tag icons are on. The sigil leads it otherwise, so a label without an icon doesn't look like the
/// chip of a category or an account.
class LabelChip extends StatelessWidget {
  const LabelChip({required this.label, required this.sigil, super.key});
  final Label label;
  final String sigil;

  @override
  Widget build(BuildContext context) {
    bool showIcon = appStateSettings["transactionEntryShowTagIcon"] != false;
    bool hasEmoji = showIcon && (label.emojiIconName ?? "") != "";
    bool hasIcon = showIcon && !hasEmoji && (label.iconName ?? "") != "";
    return TransactionTag(
      color: HexColor(label.colour,
          defaultColor: Theme.of(context).colorScheme.secondary),
      name: (hasEmoji ? label.emojiIconName! + " " : "") +
          (hasEmoji || hasIcon ? "" : sigil) +
          label.name,
      leading: hasIcon
          ? Padding(
              padding: const EdgeInsetsDirectional.only(end: 3),
              child: CategoryIcon(
                categoryPk: "-1",
                category: TransactionCategory(
                  categoryPk: "-1",
                  name: label.name,
                  colour: label.colour,
                  iconName: label.iconName,
                  dateCreated: label.dateCreated,
                  dateTimeModified: null,
                  order: 0,
                  income: false,
                  archived: false,
                ),
                size: 14,
                sizePadding: 1,
                noBackground: true,
                canEditByLongPress: false,
                margin: EdgeInsetsDirectional.zero,
              ),
            )
          : null,
    );
  }
}

/// Shows the account of a row in the account's colour. A small link follows the name while an external
/// transaction is linked to [entry].
class AccountTag extends StatelessWidget {
  const AccountTag({
    required this.account,
    required this.name,
    this.entry,
    super.key,
  });
  final TransactionWallet? account;
  final String name;
  final CashcavalEntryRef? entry;

  @override
  Widget build(BuildContext context) {
    bool linked = entry != null && isLinkedEntry(context, entry!);
    return TransactionTag(
      color: HexColor(account?.colour,
          defaultColor: Theme.of(context).colorScheme.primary),
      name: name,
      trailing: linked
          ? Padding(
              padding: const EdgeInsetsDirectional.only(start: 2),
              // Moves the icon level with the name. The chip keeps its height.
              child: Transform.translate(
                offset: Offset(
                    0, textFontIconOffset(context, TransactionTag.fontSize)),
                child: Icon(
                  appStateSettings["outlinedIcons"]
                      ? Icons.link_outlined
                      : Icons.link_rounded,
                  key: const ValueKey("account-tag-link"),
                  size: 12,
                  color: getColor(context, "black").withValues(alpha: 0.7),
                  semanticLabel: "transaction-linked-to-bank".tr(),
                ),
              ),
            )
          : null,
    );
  }
}

class SubCategoryTag extends StatelessWidget {
  const SubCategoryTag({required this.category, super.key});
  final TransactionCategory category;

  @override
  Widget build(BuildContext context) {
    return TransactionTag(
      color: HexColor(category.colour,
          defaultColor: Theme.of(context).colorScheme.primary),
      name: (category.emojiIconName != null
              ? ((category.emojiIconName ?? "") + " ")
              : "") +
          category.name,
      leading: category.emojiIconName != null
          ? null
          : Padding(
              padding: const EdgeInsetsDirectional.only(end: 3),
              child: CategoryIcon(
                categoryPk: "-1",
                category: category,
                size: 14,
                sizePadding: 1,
                noBackground: true,
                canEditByLongPress: false,
                margin: EdgeInsetsDirectional.zero,
              ),
            ),
    );
  }
}

class ObjectivePercentTag extends StatelessWidget {
  const ObjectivePercentTag(
      {required this.transaction,
      required this.objective,
      required this.showObjectivePercentageCheck,
      super.key});
  final Transaction transaction;
  final Objective objective;
  final bool showObjectivePercentageCheck;
  @override
  Widget build(BuildContext context) {
    if (getIsDifferenceOnlyLoan(objective)) {
      return TransactionTag(
        color: HexColor(objective.colour,
            defaultColor: Theme.of(context).colorScheme.primary),
        name: objective.name,
      );
    }
    return WatchTotalAndAmountOfObjective(
      objective: objective,
      builder: (objectiveAmount, totalAmount, percentageTowardsGoal) {
        return TransactionTag(
          color: HexColor(objective.colour,
              defaultColor: Theme.of(context).colorScheme.primary),
          name: objective.name +
              ": " +
              convertToPercent(percentageTowardsGoal * 100,
                  numberDecimals: 0, useLessThanZero: true),
          progress: percentageTowardsGoal,
        );
      },
    );
  }
}

class TransactionTag extends StatelessWidget {
  static const double fontSize = 11.5;

  final Color color;
  final String name;
  final EdgeInsetsDirectional margin;
  final EdgeInsetsDirectional padding;
  final Widget? leading;
  // Cashcaval: a widget after the name, such as the chevron of a receipt's items chip.
  final Widget? trailing;
  final double? progress;

  TransactionTag({
    required this.color,
    required this.name,
    this.margin = const EdgeInsetsDirectional.only(start: 3),
    this.padding =
        const EdgeInsetsDirectional.symmetric(horizontal: 4.5, vertical: 1.05),
    this.leading,
    this.trailing,
    this.progress,
  });

  @override
  Widget build(BuildContext context) {
    Widget tagWidget = Container(
      decoration: BoxDecoration(
        color: color.withOpacity(progress != null ? 0.15 : 0.25),
        borderRadius: BorderRadiusDirectional.circular(6),
      ),
      padding: padding,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          leading ?? SizedBox.shrink(),
          Flexible(
            child: TextFont(
              text: name,
              fontSize: fontSize,
              textColor: getColor(context, "black").withOpacity(0.7),
              maxLines:
                  appStateSettings["fadeTransactionNameOverflows"] == false
                      ? null
                      : 1,
              overflow:
                  appStateSettings["fadeTransactionNameOverflows"] == false
                      ? null
                      : TextOverflow.fade,
              softWrap:
                  appStateSettings["fadeTransactionNameOverflows"] == false
                      ? null
                      : false,
            ),
          ),
          if (trailing != null) trailing!,
        ],
      ),
    );
    if (progress != null)
      return LayoutBuilder(builder: (context, constraints) {
        return ConstrainedBox(
          constraints: BoxConstraints(maxWidth: constraints.maxWidth),
          child: Padding(
            padding: const EdgeInsetsDirectional.only(start: 3),
            child: ClipRRect(
              borderRadius: BorderRadiusDirectional.circular(6),
              child: Stack(
                children: [
                  tagWidget,
                  PositionedDirectional(
                    top: 0,
                    bottom: 0,
                    start: 0,
                    end: 0,
                    child: Stack(
                      children: [
                        FractionallySizedBox(
                          widthFactor: progress?.clamp(0, 1),
                          heightFactor: 1,
                          child: Container(
                            decoration: BoxDecoration(
                              color: color.withOpacity(0.2),
                              borderRadius: BorderRadiusDirectional.circular(6),
                            ),
                          ),
                        ),
                      ],
                    ),
                  )
                ],
              ),
            ),
          ),
        );
      });
    return Padding(padding: margin, child: tagWidget);
  }
}

class SharedBudgetLabel extends StatelessWidget {
  const SharedBudgetLabel({required this.transaction, super.key});
  final Transaction transaction;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(top: 1.0),
      child: Row(
        children: [
          transaction.sharedStatus == SharedStatus.waiting
              ? Padding(
                  padding: const EdgeInsetsDirectional.only(top: 2.0),
                  child: InfiniteRotationAnimation(
                    duration: Duration(milliseconds: 5000),
                    child: Icon(
                      transaction.sharedStatus == SharedStatus.waiting
                          ? appStateSettings["outlinedIcons"]
                              ? Icons.sync_outlined
                              : Icons.sync_rounded
                          : transaction.transactionOwnerEmail !=
                                  appStateSettings["currentUserEmail"]
                              ? appStateSettings["outlinedIcons"]
                                  ? Icons.arrow_circle_down_outlined
                                  : Icons.arrow_circle_down_rounded
                              : appStateSettings["outlinedIcons"]
                                  ? Icons.arrow_circle_up_outlined
                                  : Icons.arrow_circle_up_rounded,
                      size: 14,
                      color: getColor(context, "black").withOpacity(0.7),
                    ),
                  ),
                )
              : Padding(
                  padding: const EdgeInsetsDirectional.only(top: 2),
                  child: Icon(
                    transaction.transactionOwnerEmail !=
                            appStateSettings["currentUserEmail"]
                        ? appStateSettings["outlinedIcons"]
                            ? Icons.arrow_circle_down_outlined
                            : Icons.arrow_circle_down_rounded
                        : appStateSettings["outlinedIcons"]
                            ? Icons.arrow_circle_up_outlined
                            : Icons.arrow_circle_up_rounded,
                    size: 14,
                    color: getColor(context, "black").withOpacity(0.7),
                  ),
                ),
          SizedBox(width: 2),
          Expanded(
            child: Row(
              children: [
                transaction.sharedReferenceBudgetPk == null
                    ? SizedBox.shrink()
                    : Expanded(
                        child: TabStreamBuilder<Budget>(
                          stream: database
                              .getBudget(transaction.sharedReferenceBudgetPk!),
                          builder: (context, snapshot) {
                            if (snapshot.hasData) {
                              return TextFont(
                                overflow: TextOverflow.ellipsis,
                                text: (transaction.transactionOwnerEmail
                                                .toString() ==
                                            appStateSettings["currentUserEmail"]
                                        ? getMemberNickname(appStateSettings[
                                            "currentUserEmail"])
                                        : transaction.sharedStatus ==
                                                    SharedStatus.waiting &&
                                                (transaction.transactionOwnerEmail ==
                                                        appStateSettings[
                                                            "currentUserEmail"] ||
                                                    transaction
                                                            .transactionOwnerEmail ==
                                                        null)
                                            ? getMemberNickname(
                                                appStateSettings[
                                                    "currentUserEmail"])
                                            : getMemberNickname(transaction
                                                .transactionOwnerEmail
                                                .toString())) +
                                    " for " +
                                    snapshot.data!.name,
                                fontSize: 12.5,
                                textColor:
                                    getColor(context, "black").withOpacity(0.7),
                              );
                            }
                            return Container();
                          },
                        ),
                      ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
