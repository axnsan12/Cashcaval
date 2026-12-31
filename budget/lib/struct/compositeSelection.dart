import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeCategory.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/struct/transactionLinks.dart' show wholeCompositeKey, mainTransaction;
import 'package:drift/drift.dart';

// What a selection of rows holds: plain rows, items of composites, and legs of transfer items.
// Bulk edits, duplicate and delete use it to treat items and legs through their composites.
class CompositeSelection {
  CompositeSelection({
    required this.plain,
    required this.itemsByComposite,
    required this.legs,
    required this.itemOfLeg,
    required this.itemCounts,
    required this.headers,
  });

  // Rows that are neither items nor legs.
  final List<Transaction> plain;
  // The selected items, by composite.
  final Map<String, List<Transaction>> itemsByComposite;
  // The selected legs, by key.
  final Map<String, Transaction> legs;
  // The transfer item of each selected leg, by the leg's key.
  final Map<String, Transaction> itemOfLeg;
  // How many items each touched composite has in all.
  final Map<String, int> itemCounts;
  final Map<String, CompositeTransaction> headers;

  bool get touchesComposites => itemsByComposite.isNotEmpty || legs.isNotEmpty;

  // Every composite the selection reaches, through its items or its legs.
  Set<String> get composites => {
        ...itemsByComposite.keys,
        for (Transaction item in itemOfLeg.values) item.compositeFk!,
      };

  // The composites of which the selection holds some items but not all.
  List<String> get partialComposites => [
        for (MapEntry<String, List<Transaction>> e in itemsByComposite.entries)
          if (e.value.length < (itemCounts[e.key] ?? 0)) e.key
      ];

  // Selected legs whose transfer item is not selected.
  List<Transaction> get loneLegs => [
        for (MapEntry<String, Transaction> e in legs.entries)
          if (!(itemsByComposite[itemOfLeg[e.key]?.compositeFk] ?? [])
              .any((t) => t.transactionPk == itemOfLeg[e.key]?.transactionPk))
            e.value
      ];

  // Transfer items and legs, which Category, Budget, Goal and Income or Expense leave alone.
  bool isTransferPart(Transaction t) =>
      legs.containsKey(t.transactionPk) ||
      (t.compositeFk != null && t.categoryFk == balanceCorrectionCategoryPk);
}

Future<CompositeSelection> readSelection(
    FinanceDatabase db, List<Transaction> rows) async {
  List<Transaction> plain = [];
  Map<String, List<Transaction>> itemsByComposite = {};
  Map<String, Transaction> legs = {};
  Map<String, Transaction> itemOfLegs = {};
  for (Transaction t in rows) {
    if (t.compositeFk != null) {
      itemsByComposite.putIfAbsent(t.compositeFk!, () => []).add(t);
      continue;
    }
    Transaction? item = t.categoryFk == balanceCorrectionCategoryPk
        ? await itemOfLeg(db, t.transactionPk)
        : null;
    if (item != null) {
      legs[t.transactionPk] = t;
      itemOfLegs[t.transactionPk] = item;
    } else {
      plain.add(t);
    }
  }
  Set<String> composites = {
    ...itemsByComposite.keys,
    for (Transaction item in itemOfLegs.values) item.compositeFk!,
  };
  Map<String, int> counts = {};
  Map<String, CompositeTransaction> headers = {};
  for (String pk in composites) {
    counts[pk] = (await itemsOf(db, pk)).length;
    CompositeTransaction? header = await (db.select(db.compositeTransactions)
          ..where((c) => c.compositePk.equals(pk)))
        .getSingleOrNull();
    if (header != null) headers[pk] = header;
  }
  return CompositeSelection(
    plain: plain,
    itemsByComposite: itemsByComposite,
    legs: legs,
    itemOfLeg: itemOfLegs,
    itemCounts: counts,
    headers: headers,
  );
}

// The rows a change of a shared field (the date or Include Amount) applies to: the plain rows, and
// every item of each composite that the selection reaches, legs included through their items. Run
// repairComposites after the change so the legs follow their items.
Future<List<Transaction>> rowsForSharedChange(
    FinanceDatabase db, CompositeSelection selection) async {
  return [
    ...selection.plain,
    for (String compositePk in selection.composites)
      ...await itemsOf(db, compositePk),
  ];
}

// The rows an account change moves, or a translation key that says why it can't: the plain rows,
// every item of each composite whose items are selected, and the selected legs on their own. A
// transfer item can't go to the receipt's own account, so the move refuses to bring a composite to
// the account of one of its legs, or a leg to its composite's account.
Future<(List<Transaction>, String?)> rowsForAccountChange(FinanceDatabase db,
    CompositeSelection selection, String toWalletPk) async {
  List<Transaction> rows = [...selection.plain];
  for (String compositePk in selection.itemsByComposite.keys) {
    List<Transaction> items = await itemsOf(db, compositePk);
    for (Transaction item in items) {
      if (item.pairedTransactionFk == null) continue;
      Transaction? leg = await db.tryGetTransactionFromPk(item.pairedTransactionFk!);
      if (leg?.walletFk == toWalletPk) return (<Transaction>[], "transfer-item-own-account");
    }
    rows.addAll(items);
  }
  for (Transaction leg in selection.loneLegs) {
    if (selection.itemOfLeg[leg.transactionPk]?.walletFk == toWalletPk) {
      return (<Transaction>[], "transfer-item-own-account");
    }
    rows.add(leg);
  }
  return (rows, null);
}

// Gives `category` to each composite that has a chosen category and whose expense and income items are
// all among `items`, the rows that just got `category`, as they were before. A composite that keeps another
// item keeps its category, and one without a chosen category follows its items anyway.
//
// What is not itemized always has the category of the composite, so a composite moves with that row alone.
Future<void> setCategoryOfWholeComposites(FinanceDatabase db,
    Iterable<Transaction> items, CategoryChoice category) async {
  await _moveCompositesWithOpenRow(db, items);
  for (String compositePk in (await _wholeComposites(db, items)).keys) {
    await _replaceChosenCategory(db, compositePk, category);
  }
}

// Does the same after `items` each got a category of its own, such as refunds that followed their
// purchases: the composite takes the category that holds the most of its items' value now.
Future<void> moveWholeCompositesWithItems(
    FinanceDatabase db, Iterable<Transaction> items) async {
  await _moveCompositesWithOpenRow(db, items);
  for (MapEntry<String, List<Transaction>> entry
      in (await _wholeComposites(db, items)).entries) {
    CategoryChoice? largest = largestCategory([
      for (Transaction t in entry.value)
        ((categoryPk: t.categoryFk, subCategoryPk: t.subCategoryFk), t.amount),
    ]);
    if (largest != null) await _replaceChosenCategory(db, entry.key, largest);
  }
}

// The composites whose expense and income items are all among `items`, with those items as stored.
Future<Map<String, List<Transaction>>> _wholeComposites(
    FinanceDatabase db, Iterable<Transaction> items) async {
  Map<String, Set<String>> changed = {};
  for (Transaction t in items) {
    if (t.compositeFk == null) continue;
    changed.putIfAbsent(t.compositeFk!, () => {}).add(t.transactionPk);
  }
  Map<String, List<Transaction>> whole = {};
  for (MapEntry<String, Set<String>> entry in changed.entries) {
    List<Transaction> flows = [
      for (Transaction t in await itemsOf(db, entry.key))
        if (t.categoryFk != balanceCorrectionCategoryPk) t,
    ];
    if (flows.every((t) => entry.value.contains(t.transactionPk))) {
      whole[entry.key] = flows;
    }
  }
  return whole;
}

// Gives each composite whose row for what is not itemized is among `items` the category that this row has now.
Future<void> _moveCompositesWithOpenRow(FinanceDatabase db, Iterable<Transaction> items) async {
  Map<String, Transaction> before = {
    for (Transaction t in items)
      if (t.compositeFk != null) t.transactionPk: t,
  };
  for (String compositePk in {for (Transaction t in before.values) t.compositeFk!}) {
    CompositeTransaction? header = await (db.select(db.compositeTransactions)
          ..where((c) => c.compositePk.equals(compositePk)))
        .getSingleOrNull();
    List<Transaction> stored = await itemsOf(db, compositePk);
    List<Transaction> rows = [for (Transaction t in stored) before[t.transactionPk] ?? t];
    String? open = openRowOf(header, rows, rootCategoryOf(header, rows))?.transactionPk;
    if (!before.containsKey(open)) continue;
    Transaction now = stored.firstWhere((t) => t.transactionPk == open);
    await _writeCategory(db, compositePk, (categoryPk: now.categoryFk, subCategoryPk: now.subCategoryFk));
  }
}

Future<void> _writeCategory(FinanceDatabase db, String compositePk, CategoryChoice category) =>
    (db.update(db.compositeTransactions)..where((c) => c.compositePk.equals(compositePk)))
        .write(CompositeTransactionsCompanion(
      categoryFk: Value(category.categoryPk),
      subCategoryFk: Value(category.subCategoryPk),
      dateTimeModified: Value(DateTime.now()),
    ));

Future<void> _replaceChosenCategory(
    FinanceDatabase db, String compositePk, CategoryChoice category) async {
  await (db.update(db.compositeTransactions)
        ..where(
            (c) => c.compositePk.equals(compositePk) & c.categoryFk.isNotNull()))
      .write(CompositeTransactionsCompanion(
    categoryFk: Value(category.categoryPk),
    subCategoryFk: Value(category.subCategoryPk),
    dateTimeModified: Value(DateTime.now()),
  ));
}

// Gives the selected rows an amount the size of `amount`. Plain rows change as a bulk edit does.
// Items change through their composite: with Keep Total on, the rest absorbs the change unless the
// rest itself is selected, which changes the total. A transfer item's leg follows it. A selected
// leg sets its item's amount in one currency, and its own amount across currencies.
Future<void> changeAmountOfSelection(
    FinanceDatabase db, CompositeSelection selection, double amount) async {
  double size = amount.abs();
  if (selection.plain.isNotEmpty) {
    await db.changeTransactionsAmount(selection.plain, size);
  }
  for (String compositePk in selection.composites) {
    CompositeDraft? draft = await loadCompositeDraft(db, compositePk);
    if (draft == null) continue;
    Set<String> selectedItems = {
      for (Transaction t in selection.itemsByComposite[compositePk] ?? [])
        t.transactionPk
    };
    TransactionWallet? account = await db.getWalletInstanceOrNull(draft.walletPk);
    // The size is what the account pays. A receipt in another currency gets it at its rate.
    double itemSize = size;
    if (draft.payment case TransactionCurrency payment when payment.rate != 0) {
      itemSize = roundAmount(size / payment.rate, 2);
      if (!payment.isEstimate) draft.currency = payment.withTypedRate(payment.rate);
    }
    for (CompositeItemDraft item in draft.items) {
      if (selectedItems.contains(item.transactionPk)) {
        item.amount = item.isTransfer
            ? (item.income ? itemSize : -itemSize)
            : signedForKind(itemSize, item.kind);
        // With both sides selected, both get the amount.
        if (item.unevenSides && selection.legs.containsKey(item.legPk)) item.legAmount = size;
        continue;
      }
      Transaction? leg = selection.legs[item.legPk];
      if (leg == null) continue;
      TransactionWallet? other = await db.getWalletInstanceOrNull(leg.walletFk);
      // A side that differs from its item changes alone.
      if (item.unevenSides) {
        item.legAmount = size;
        continue;
      }
      if (account != null && other != null && account.currency == other.currency) {
        item.amount = leg.income ? -itemSize : itemSize;
        selectedItems.add(item.transactionPk!);
      } else if (other != null && draft.currency?.originalCurrency == other.currency) {
        item.amount = leg.income ? -size : size;
        selectedItems.add(item.transactionPk!);
      } else {
        item.legAmount = size;
      }
    }
    if (draft.keepTotal) {
      int? rest = draft.restIndex;
      if (rest == null || selectedItems.contains(draft.items[rest].transactionPk)) {
        draft.total = draft.itemsSum;
      } else {
        applyKeepTotal(draft, null);
      }
    }
    await saveComposite(db, draft);
  }
}

// Copies a whole composite, dated on `date` when it is given, and returns the key of the copy. The links of the original
// stay with it.
Future<String?> duplicateWholeComposite(FinanceDatabase db, String compositePk, {DateTime? date}) async {
  var result = await duplicateCompositesOfSelection(
      db, await readSelection(db, await itemsOf(db, compositePk)),
      date: date);
  String? copy = result.copies[wholeCompositeKey(compositePk)];
  return copy == null ? null : (await mainTransaction(db, copy))?.compositeFk;
}

// Copies the composites that a selection reaches through its items: all items of a composite copy
// the composite, two or more of its items copy into a new composite with the same name, date,
// account and note and Keep Total off, and one item copies as a plain transaction. Transfer items
// get new legs. Returns the keys of the rows left to the ordinary duplicate, plain rows and legs
// selected without their item, and the key of each copy by the key of its original, for linkCopies.
Future<({List<String> rest, Map<String, String> copies})> duplicateCompositesOfSelection(
  FinanceDatabase db,
  CompositeSelection selection, {
  DateTime? date,
}) async {
  Map<String, String> copies = {};
  for (MapEntry<String, List<Transaction>> e in selection.itemsByComposite.entries) {
    CompositeDraft? draft = await loadCompositeDraft(db, e.key);
    if (draft == null) continue;
    Set<String> selected = {for (Transaction t in e.value) t.transactionPk};
    bool whole = selected.length == draft.items.length;
    List<CompositeItemDraft> items = [];
    List<String> originals = [];
    for (CompositeItemDraft item in draft.items) {
      if (!selected.contains(item.transactionPk)) continue;
      originals.add(item.transactionPk!);
      items.add(item.copy()
        ..clearLink()
        ..transactionPk = null
        ..legPk = null
        ..legAmount = item.savedLegAmount?.abs()
        ..savedAmount = null
        ..savedLegAmount = null);
    }
    CompositeDraft copy = CompositeDraft(
      name: draft.name,
      note: draft.note,
      tagPks: [...draft.tagPks],
      personPks: [...draft.personPks],
      offWords: {...draft.offWords},
      walletPk: draft.walletPk,
      date: date ?? draft.date,
      paid: draft.paid,
      skipPaid: draft.skipPaid,
      methodAdded: draft.methodAdded,
      total: whole ? draft.total : null,
      source: draft.source,
      items: items,
      categoryPk: draft.categoryPk,
      subCategoryPk: draft.subCategoryPk,
      exchangeRate: draft.exchangeRate,
      exchangeRateCurrency: draft.exchangeRateCurrency,
      exchangeRateOrigin: draft.exchangeRateOrigin,
      schedule: draft.schedule,
      currency: draft.currency,
    );
    toRateOfItsDay(copy, await db.getWalletInstanceOrNull(draft.walletPk), copied: true);
    String? pk = await saveComposite(db, copy);
    // Saving gives the items their keys.
    for (int i = 0; i < originals.length; i++) {
      if (items[i].transactionPk != null) copies[originals[i]] = items[i].transactionPk!;
    }
    if (whole && pk != null) copies[wholeCompositeKey(e.key)] = wholeCompositeKey(pk);
  }
  return (
    rest: [
      for (Transaction t in selection.plain) t.transactionPk,
      for (Transaction leg in selection.loneLegs) leg.transactionPk,
    ],
    copies: copies,
  );
}

// One line of the delete popup for a composite that keeps some of its items: how many it loses, and what
// happens to its total. It loses none when only its Not itemized amount is selected (deletableItems). A
// composite that goes whole has no line.
class PartialDelete {
  const PartialDelete({
    required this.compositePk,
    required this.name,
    required this.walletPk,
    required this.count,
    required this.amount,
    required this.keptTotal,
    required this.loweredTotal,
    this.currency,
    this.price,
  });
  final String compositePk;
  final String name;
  final String walletPk;
  final int count;
  // The sum of the items it loses.
  final double amount;
  // The total that stays, or null when the total follows the items or can't stay (takeItemsOff).
  final double? keptTotal;
  // The total when it becomes the sum of the items left.
  final double loweredTotal;
  // The currency of the amounts when it isn't the account's.
  final String? currency;
  // Set when what another account paid of a purchase goes: the price before, the one without that part, and what the
  // purchase's own account pays when the price stays instead.
  final ({double before, double after, double ownPart})? price;
}

// Describes what deleting a selection does to each composite that keeps some of its items.
Future<List<PartialDelete>> partialDeletesOf(
    FinanceDatabase db, CompositeSelection selection) async {
  List<PartialDelete> result = [];
  Map<String, Set<String>> deleted = {};
  for (MapEntry<String, List<Transaction>> e in selection.itemsByComposite.entries) {
    deleted[e.key] = {for (Transaction t in e.value) t.transactionPk};
  }
  for (Transaction item in selection.itemOfLeg.values) {
    deleted.putIfAbsent(item.compositeFk!, () => {}).add(item.transactionPk);
  }
  for (MapEntry<String, Set<String>> e in deleted.entries) {
    CompositeDraft? draft = await loadCompositeDraft(db, e.key);
    if (draft == null || e.value.length >= draft.items.length) continue;
    Set<String> gone = deletableItems(draft, e.value);
    double amountOf(bool taken) => sumOf([
          for (CompositeItemDraft item in draft.items)
            if (gone.contains(item.transactionPk) == taken) item.amount,
        ]);
    double amount = amountOf(true), left = amountOf(false);
    double? total = draft.total;
    double paid = total ?? draft.itemsSum;
    double others = sumOf(draft.moneyFromAccounts.map((item) => item.amount));
    double gonePart = sumOf([
      if (draft.isPurchaseOfSeveral)
        for (CompositeItemDraft item in draft.moneyFromAccounts)
          if (gone.contains(item.transactionPk)) item.amount,
    ]);
    result.add(PartialDelete(
      price: gonePart == 0
          ? null
          : (
              before: sumOf([paid, -others]),
              after: sumOf([paid, -others, gonePart]),
              ownPart: sumOf([paid, -gonePart]),
            ),
      currency: draft.currency?.originalCurrency,
      compositePk: e.key,
      name: draft.name,
      walletPk: draft.walletPk,
      count: gone.length,
      amount: amount,
      keptTotal: gone.isEmpty || takeItemsOff(draft, gone) ? total : null,
      loweredTotal: left,
    ));
  }
  return result;
}

// Deletes a selection: plain rows as they are, items and legs through their composites. Composites that
// keep their total still do, unless `lowerTotal` is set, and with `keepPaid` the others keep theirs as well.
Future<void> deleteSelection(FinanceDatabase db, CompositeSelection selection,
    {bool lowerTotal = false, bool keepPaid = false}) async {
  if (selection.plain.isNotEmpty) {
    await db.deleteTransactions([for (Transaction t in selection.plain) t.transactionPk]);
  }
  List<String> compositeRows = [
    for (List<Transaction> items in selection.itemsByComposite.values)
      for (Transaction t in items) t.transactionPk,
    ...selection.legs.keys,
  ];
  if (compositeRows.isNotEmpty) {
    await deleteItems(db, compositeRows, lowerTotal: lowerTotal, keepPaid: keepPaid);
  }
}

// How many items of receipts a category holds, for the delete-category popup.
Future<int> itemCountInCategory(FinanceDatabase db, String categoryPk) async {
  Expression<int> count = db.transactions.transactionPk.count();
  TypedResult row = await (db.selectOnly(db.transactions)
        ..addColumns([count])
        ..where(db.transactions.compositeFk.isNotNull() &
            (db.transactions.categoryFk.equals(categoryPk) |
                db.transactions.subCategoryFk.equals(categoryPk))))
      .getSingle();
  return row.read(count) ?? 0;
}

// The keys of the items of receipts in a main category. Deleting the category deletes them through
// their composites first, so the receipts' totals follow.
Future<List<String>> itemPksInCategory(FinanceDatabase db, String categoryPk) async {
  List<Transaction> rows = await (db.select(db.transactions)
        ..where((t) => t.compositeFk.isNotNull() & t.categoryFk.equals(categoryPk)))
      .get();
  return [for (Transaction t in rows) t.transactionPk];
}
