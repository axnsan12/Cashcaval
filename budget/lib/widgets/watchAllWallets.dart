import 'dart:async';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/exchangeRateHistory.dart';
import 'package:budget/struct/exchangeRateUpdates.dart' show latestRatesRevision;
import 'package:budget/struct/settings.dart';
import 'package:flutter/material.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/external/linkState.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:provider/provider.dart';

// Provider.of<AllWallets>(context).list
// Provider.of<AllWallets>(context).indexedByPk

// Examples: Get the current selected wallets decimals
// Provider.of<AllWallets>(context).indexedByPk[appStateSettings["selectedWalletPk"]]?.decimals

class WatchAllWallets extends StatelessWidget {
  const WatchAllWallets({required this.child, super.key});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: latestRatesRevision,
      builder: (context, _, child) => StreamProvider<AllWallets>.value(
        initialData: AllWallets(list: [], indexedByPk: {}),
        value: database.watchAllWalletsIndexed(),
        child: child,
      ),
      child: child,
    );
  }
}

// Provider.of<DatedRates>(context): the exchange rate cache and custom rate history in memory. Widgets
// that read it rebuild when rates arrive.
class WatchDatedRates extends StatelessWidget {
  const WatchDatedRates({required this.child, super.key});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return StreamProvider<DatedRates>.value(
      initialData: currentDatedRates,
      value: watchDatedRates(database),
      child: child,
    );
  }
}

// Returns the rates and rebuilds the calling widget when they change. Where no WatchDatedRates is
// above, it returns currentDatedRates.
DatedRates watchDatedRatesOf(BuildContext context) {
  try {
    return Provider.of<DatedRates>(context);
  } on ProviderNotFoundException {
    return currentDatedRates;
  }
}

// Provider.of<AllTags>(context).forTransaction(transactionPk)
class WatchAllTags extends StatelessWidget {
  const WatchAllTags({required this.child, super.key});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return StreamProvider<AllTags>.value(
      initialData: AllTags(list: [], byTransactionPk: {}),
      value: database.watchAllTagsIndexed(),
      child: child,
    );
  }
}

// Provider.of<AllPeople>(context).forTransaction(transactionPk)
class WatchAllPeople extends StatelessWidget {
  const WatchAllPeople({required this.child, super.key});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return StreamProvider<AllPeople>.value(
      initialData: AllPeople(list: [], byTransactionPk: {}),
      value: database.watchAllPeopleIndexed(),
      child: child,
    );
  }
}

// Provides AllComposites, what lists need to group the items of composite transactions.
class WatchAllComposites extends StatelessWidget {
  const WatchAllComposites({required this.child, super.key});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return StreamProvider<AllComposites>.value(
      initialData: AllComposites.empty(),
      value: watchAllCompositesIndexed(database),
      child: child,
    );
  }
}

// Provides AllLinks, what lists need to label refunds and the purchases they belong to.
class WatchAllLinks extends StatelessWidget {
  const WatchAllLinks({required this.child, super.key});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return StreamProvider<AllLinks>.value(
      initialData: const AllLinks.empty(),
      value: watchAllLinks(database),
      child: child,
    );
  }
}

// The links from the provider, or none when no provider is above `context`.
AllLinks allLinksOf(BuildContext context, {bool listen = true}) {
  try {
    return Provider.of<AllLinks>(context, listen: listen);
  } on ProviderNotFoundException {
    return const AllLinks.empty();
  }
}

// Provides LinkedEntries, what lists need to mark the transactions that a bank row links.
class WatchLinkedEntries extends StatelessWidget {
  const WatchLinkedEntries({required this.child, super.key});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return StreamProvider<LinkedEntries>.value(
      initialData: const LinkedEntries({}),
      value: watchLinkedEntries(database),
      child: child,
    );
  }
}

// Returns whether a bank row links `entry`, and rebuilds the calling widget when that changes. False when no
// provider is above `context`.
bool isLinkedEntry(BuildContext context, CashcavalEntryRef entry) {
  try {
    return context.select<LinkedEntries, bool>((linked) => linked.contains(entry));
  } on ProviderNotFoundException {
    return false;
  }
}

// The composites from the provider, or none when no provider is above `context`, as in tests that
// build a single widget.
AllComposites allCompositesOf(BuildContext context, {bool listen = true}) {
  try {
    return Provider.of<AllComposites>(context, listen: listen);
  } on ProviderNotFoundException {
    return AllComposites.empty();
  }
}

final selectedWalletPkController = StreamController<SelectedWalletPk>();

class WatchSelectedWalletPk extends StatelessWidget {
  const WatchSelectedWalletPk({required this.child, super.key});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return StreamProvider<SelectedWalletPk>.value(
      initialData: SelectedWalletPk(
          selectedWalletPk: appStateSettings["selectedWalletPk"] ?? "0"),
      value: selectedWalletPkController.stream,
      child: child,
    );
  }
}
