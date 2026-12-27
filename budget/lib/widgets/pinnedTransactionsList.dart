import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/pinnedTransactions.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/outlinedButtonStacked.dart';
import 'package:budget/widgets/selectChips.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:budget/widgets/transactionEntry/transactionLabel.dart';
import 'package:budget/widgets/util/tabStreamBuilder.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

/// Returns a chip label for a pinned or frequent transaction:
/// `title • signed amount`, in the transaction's account currency.
String pinnedTransactionLabel(AllWallets allWallets, Transaction transaction,
    TransactionCategory? category) {
  TransactionWallet? wallet = allWallets.indexedByPk[transaction.walletFk];
  return getTransactionLabelSync(transaction, category) +
      " • " +
      convertToMoney(
        allWallets,
        transaction.amount,
        currencyKey: wallet?.currency,
        decimals: wallet?.decimals,
      );
}

/// Shows pinned and frequent transactions in one of three ways:
///
/// - chips: pins and frequent entries wrapped together;
/// - rows: a scrolling row of pins and a scrolling row of frequent entries;
/// - full: transaction tiles in outlined cards, with a labelled divider
///   before the frequent entries.
class PinnedTransactionsList extends StatelessWidget {
  const PinnedTransactionsList({
    required this.entries,
    required this.categoriesIndexed,
    required this.display,
    required this.onTap,
    required this.onLongPress,
    this.horizontalPadding = 13,
    super.key,
  });

  final PinnedAndFrequent entries;
  final Map<String, TransactionCategory> categoriesIndexed;
  final PinnedTransactionsDisplay display;
  final void Function(Transaction transaction) onTap;
  final void Function(Transaction transaction) onLongPress;
  final double horizontalPadding;

  @override
  Widget build(BuildContext context) {
    switch (display) {
      case PinnedTransactionsDisplay.chips:
        return chips(context, entries.all, wrapped: true);
      case PinnedTransactionsDisplay.rows:
        return Column(
          children: [
            if (entries.pinned.isNotEmpty)
              chips(context, entries.pinned,
                  wrapped: false, key: ValueKey("pinned")),
            if (entries.frequent.isNotEmpty)
              chips(context, entries.frequent,
                  wrapped: false, key: ValueKey("frequent")),
          ],
        );
      case PinnedTransactionsDisplay.full:
        return Padding(
          padding:
              EdgeInsetsDirectional.symmetric(horizontal: horizontalPadding),
          child: Column(
            children: [
              for (Transaction transaction in entries.pinned)
                tile(context, transaction),
              if (entries.frequent.isNotEmpty)
                LabeledHorizontalBreak(
                  label: "frequent-transactions".tr(),
                  padding: EdgeInsetsDirectional.only(
                      top: entries.pinned.isEmpty ? 0 : 6, bottom: 6),
                ),
              for (Transaction transaction in entries.frequent)
                tile(context, transaction),
            ],
          ),
        );
    }
  }

  Widget chips(BuildContext context, List<Transaction> items,
      {required bool wrapped, Key? key}) {
    return SelectChips<Transaction>(
      key: key,
      wrapped: wrapped,
      padding: EdgeInsetsDirectional.symmetric(horizontal: horizontalPadding),
      items: items,
      maxLabelWidth: 230,
      getSelected: (_) => false,
      onSelected: onTap,
      onLongPress: onLongPress,
      getLabel: (Transaction transaction) => pinnedTransactionLabel(
        Provider.of<AllWallets>(context),
        transaction,
        categoriesIndexed[transaction.categoryFk],
      ),
      getCustomBorderColor: (Transaction transaction) {
        return dynamicPastel(
          context,
          lightenPastel(
            HexColor(
              categoriesIndexed[transaction.categoryFk]?.colour,
              defaultColor: Theme.of(context).colorScheme.primary,
            ),
            amount: 0.3,
          ),
          amount: 0.4,
        );
      },
      getAvatar: (Transaction transaction) {
        return LayoutBuilder(builder: (context, constraints) {
          return CategoryIcon(
            categoryPk: "-1",
            category: categoriesIndexed[transaction.categoryFk],
            emojiSize: constraints.maxWidth * 0.73,
            emojiScale: 1.2,
            size: constraints.maxWidth,
            sizePadding: 0,
            noBackground: true,
            canEditByLongPress: false,
            margin: EdgeInsetsDirectional.zero,
          );
        });
      },
    );
  }

  Widget tile(BuildContext context, Transaction transaction) {
    return Padding(
      key: ValueKey(transaction.transactionPk),
      padding: const EdgeInsetsDirectional.symmetric(vertical: 3),
      child: OutlinedContainer(
        child: TransactionEntry(
          openPage: Container(),
          transaction: transaction,
          category: categoriesIndexed[transaction.categoryFk],
          listID: "pinnedTransactions",
          allowSelect: false,
          useHorizontalPaddingConstrained: false,
          containerColor: Colors.transparent,
          customPadding: EdgeInsetsDirectional.zero,
          onTap: () => onTap(transaction),
          onLongPress: () => onLongPress(transaction),
        ),
      ),
    );
  }
}

/// Watches the pins and, when `pinnedTransactionsShowFrequent` is on, the
/// frequent transactions, and passes both to [builder]. The builder's
/// `loaded` argument stays false until both lists arrive.
class PinnedAndFrequentBuilder extends StatefulWidget {
  const PinnedAndFrequentBuilder({required this.builder, super.key});

  final Widget Function(
    BuildContext context,
    PinnedAndFrequent entries,
    Map<String, TransactionCategory> categoriesIndexed,
    bool loaded,
  ) builder;

  @override
  State<PinnedAndFrequentBuilder> createState() =>
      _PinnedAndFrequentBuilderState();
}

class _PinnedAndFrequentBuilderState extends State<PinnedAndFrequentBuilder> {
  late final Stream<Map<String, TransactionCategory>> categoriesStream =
      database.watchAllCategoriesIndexed();
  Set<String>? watchedPins;
  bool? watchedShowFrequent;
  late Stream<List<Transaction>> pinnedStream;
  late Stream<List<TransactionWithCount>> frequentStream;

  // Recreates the streams on the first build and after a pin is added or
  // removed or the frequent switch changes. A new order keeps them: the
  // order comes from the settings on each build.
  void updateStreams(List<String> pins, bool showFrequent) {
    if (watchedPins != null &&
        setEquals(watchedPins, pins.toSet()) &&
        watchedShowFrequent == showFrequent) return;
    watchedPins = pins.toSet();
    watchedShowFrequent = showFrequent;
    pinnedStream =
        pins.isEmpty ? Stream.value([]) : database.watchTransactionsByPks(pins);
    frequentStream = showFrequent
        ? database.getCommonTransactions(excludePks: pins)
        : Stream.value([]);
  }

  @override
  Widget build(BuildContext context) {
    List<String> pins = storedPins();
    bool showFrequent =
        appStateSettings["pinnedTransactionsShowFrequent"] != false;
    updateStreams(pins, showFrequent);
    return TabStreamBuilder<Map<String, TransactionCategory>>(
      stream: categoriesStream,
      builder: (context, categoriesSnapshot) {
        return TabStreamBuilder<List<Transaction>>(
          stream: pinnedStream,
          builder: (context, pinnedSnapshot) {
            return TabStreamBuilder<List<TransactionWithCount>>(
              stream: frequentStream,
              builder: (context, frequentSnapshot) {
                PinnedAndFrequent entries = combinePinnedAndFrequent(
                  pinnedPks: pins,
                  pinned: pinnedSnapshot.data ?? [],
                  frequent: [
                    for (TransactionWithCount entry
                        in frequentSnapshot.data ?? [])
                      entry.transaction
                  ],
                  includeFrequent: showFrequent,
                );
                return widget.builder(
                  context,
                  entries,
                  categoriesSnapshot.data ?? {},
                  pinnedSnapshot.hasData && frequentSnapshot.hasData,
                );
              },
            );
          },
        );
      },
    );
  }
}
