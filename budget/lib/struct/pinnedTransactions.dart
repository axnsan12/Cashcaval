import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/transferBalancePage.dart';
import 'package:budget/struct/balanceTransfer.dart' show TransferFee;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/navBarIconsData.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/settingsTables.dart';
import 'package:budget/struct/transactionLinks.dart' show linkedRowsOf;
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/selectedTransactionsAppBar.dart';
import 'package:budget/widgets/transactionEntry/transactionLabel.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

/// The ways to show pinned and frequent transactions. The index is the value
/// of `pinnedTransactionsDisplayType`, in the order of Cashew's dropdown.
enum PinnedTransactionsDisplay { chips, rows, full }

/// Reads `pinnedTransactionsDisplayType`, falling back to chips for unknown
/// values.
PinnedTransactionsDisplay pinnedTransactionsDisplay(
    [Map<String, dynamic>? settings]) {
  dynamic value = (settings ?? appStateSettings)["pinnedTransactionsDisplayType"];
  if (value is int &&
      value >= 0 &&
      value < PinnedTransactionsDisplay.values.length) {
    return PinnedTransactionsDisplay.values[value];
  }
  return PinnedTransactionsDisplay.chips;
}

/// Returns the stored pins as transaction keys, in their stored order.
List<String> storedPins([Map<String, dynamic>? settings]) {
  dynamic stored = (settings ?? appStateSettings)["pinnedTransactionPks"];
  if (stored is! List) return [];
  return [
    for (dynamic pk in stored)
      if (pk != null) pk.toString(),
  ];
}

/// Returns [stored] with [transactionPk] added at the end. A key that is
/// already pinned keeps its place.
List<String> pinsAfterPin(List<String> stored, String transactionPk) {
  if (stored.contains(transactionPk)) return [...stored];
  return [...stored, transactionPk];
}

/// Returns [stored] without [transactionPk].
List<String> pinsAfterUnpin(List<String> stored, String transactionPk) {
  return stored.where((pk) => pk != transactionPk).toList();
}

/// Returns [pins] with the pin at [from] moved so that it ends up at index
/// [to]. Out-of-range indices return the list unchanged.
List<String> pinsAfterMove(List<String> pins, int from, int to) {
  if (from < 0 || from >= pins.length || to < 0 || to >= pins.length) {
    return [...pins];
  }
  List<String> moved = [...pins];
  String pk = moved.removeAt(from);
  moved.insert(to, pk);
  return moved;
}

/// Drops the keys of transactions that no longer exist, and repeated keys.
List<String> prunePins(List<String> stored, Set<String> existingPks) {
  Set<String> seen = {};
  return [
    for (String pk in stored)
      if (existingPks.contains(pk) && seen.add(pk)) pk,
  ];
}

/// The entries of a pinned transactions list: the pins in their stored order,
/// then the frequent transactions.
class PinnedAndFrequent {
  const PinnedAndFrequent({required this.pinned, required this.frequent});

  final List<Transaction> pinned;
  final List<Transaction> frequent;

  bool get isEmpty => pinned.isEmpty && frequent.isEmpty;

  List<Transaction> get all => [...pinned, ...frequent];
}

/// Orders [pinned] by [pinnedPks] and adds the [frequent] entries after them.
/// Pins without a transaction are skipped. A frequent entry whose key is
/// pinned is dropped; other transactions with the same title and category
/// stay. With [includeFrequent] false, only the pins are returned.
PinnedAndFrequent combinePinnedAndFrequent({
  required List<String> pinnedPks,
  required List<Transaction> pinned,
  required List<Transaction> frequent,
  bool includeFrequent = true,
}) {
  Map<String, Transaction> pinnedByPk = {
    for (Transaction transaction in pinned)
      transaction.transactionPk: transaction,
  };
  List<String> orderedPks = prunePins(pinnedPks, pinnedByPk.keys.toSet());
  Set<String> pinnedSet = orderedPks.toSet();
  return PinnedAndFrequent(
    pinned: [for (String pk in orderedPks) pinnedByPk[pk]!],
    frequent: includeFrequent
        ? frequent
            .where((transaction) =>
                pinnedSet.contains(transaction.transactionPk) == false)
            .toList()
        : [],
  );
}

/// Stores [pins] in the pinned transactions table, dropping keys of deleted
/// transactions, and refreshes the home page.
Future<void> savePins(List<String> pins) async {
  Set<String> existingPks = (await database.getTransactionsFromPk(pins))
      .map((transaction) => transaction.transactionPk)
      .toSet();
  await savePinnedTransactions(database, prunePins(pins, existingPks));
  await loadTableBackedSettings(pagesNeedingRefresh: [0]);
}

Future<void> pinTransaction(String transactionPk) async {
  await savePins(pinsAfterPin(storedPins(), transactionPk));
}

Future<void> unpinTransaction(String transactionPk) async {
  await savePins(pinsAfterUnpin(storedPins(), transactionPk));
}

/// Moves a pin within [shownPks], the pins as the list shows them, and stores
/// the result. [to] is the index the pin ends up at.
Future<void> movePin(List<String> shownPks, int from, int to) async {
  List<String> moved = pinsAfterMove(shownPks, from, to);
  // Sets the order before the first await, so the list redraws in its new
  // order without a jump.
  appStateSettings["pinnedTransactionPks"] = moved;
  await savePins(moved);
}

/// Adds a copy of [transaction] dated now.
///
/// With [editFirst], opens the add page filled with the transaction, and
/// nothing is saved until the page's button is pressed. Otherwise saves the
/// copy at once and shows a snackbar. A leg of a transfer between accounts
/// opens the transfer sheet with both accounts, the amount and the title
/// instead, so both legs get created.
Future<void> addFromPin(
  BuildContext? context,
  Transaction transaction, {
  required bool editFirst,
}) async {
  if (transaction.categoryFk == "0") {
    Transaction? otherLeg = await database
        .getCloselyRelatedBalanceCorrectionTransaction(transaction);
    if (otherLeg != null) {
      await openTransferFromLegs(transaction, otherLeg);
      return;
    }
  }
  if (editFirst) {
    pushRoute(
      context,
      AddTransactionPage(
        routesToPopAfterDelete: RoutesToPopAfterDelete.None,
        templateTransaction: transaction,
      ),
    );
    return;
  }
  await duplicateTransaction(
    context ?? navigatorKey.currentContext!,
    transaction.transactionPk,
    showDuplicatedMessage: false,
    useCurrentDate: true,
  );
  TransactionCategory? category =
      await database.getCategoryInstanceOrNull(transaction.categoryFk);
  openSnackbar(
    SnackbarMessage(
      icon: navBarIconsData["transactions"]!.iconData,
      title: "created-transaction".tr(),
      description: getTransactionLabelSync(transaction, category),
    ),
  );
}

// The fees and the money that came back which are linked to a leg of a transfer, for a new transfer like it.
Future<List<TransferFee>> _feesOf(Transaction leg) async => [
      for (Transaction t in await linkedRowsOf(database, leg.transactionPk))
        if (t.walletFk == leg.walletFk)
          TransferFee(
            amount: t.amount.abs(),
            categoryPk: t.categoryFk,
            subCategoryPk: t.subCategoryFk,
            type: t.linkType ?? TransactionLinkType.fee,
          )
    ];

/// Opens the Transfer Balance page prefilled from the two legs of an earlier
/// transfer: the leg with the negative amount gives the source account, and
/// the two amounts give the transfer's rate. Its fees come along.
Future<void> openTransferFromLegs(Transaction leg, Transaction otherLeg) async {
  BuildContext? context = navigatorKey.currentContext;
  if (context == null) return;
  AllWallets allWallets = Provider.of<AllWallets>(context, listen: false);
  Transaction source = leg.amount <= 0 ? leg : otherLeg;
  Transaction destination = leg.amount <= 0 ? otherLeg : leg;
  // Generated leg titles name one account, so they are not reused.
  bool generatedTitle = [
    for (Transaction t in [source, destination])
      for (String direction in ["transfer-out", "transfer-in"])
        (allWallets.indexedByPk[t.walletFk]?.name ?? "") +
            " " +
            direction.tr(),
  ].contains(source.name);
  await openTransferBalancePage(
    context,
    walletFrom: allWallets.indexedByPk[source.walletFk],
    initialWalletTo: allWallets.indexedByPk[destination.walletFk],
    initialAmount: source.amount.abs(),
    initialRate: source.amount == 0
        ? null
        : destination.amount.abs() / source.amount.abs(),
    initialTitle: generatedTitle ? null : source.name,
    initialSourceFees: await _feesOf(source),
    initialDestinationFees: await _feesOf(destination),
  );
}
