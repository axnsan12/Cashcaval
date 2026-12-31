import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/transactionLinks.dart' show isLinked, mainKeyOf, wholeCompositeKey;
import 'package:budget/struct/transferPairs.dart';
import 'package:flutter/foundation.dart' show listEquals;

/// Says how an entry of a list renders after grouping.
enum ListEntryRole {
  /// A transaction on its own row.
  single,

  /// The first leg of a transfer: the pair's header, then this leg's row.
  transferFirst,

  /// The second leg of a transfer, under the first and what is linked to it.
  transferSecond,

  /// A fee of a grouped transfer, or money that came back for it, under the leg that it is linked to.
  transferLinked,

  /// The first shown item of a composite: the composite's header, then this item's row.
  compositeHeader,

  /// A later item of a composite, under its header.
  compositeItem,

  /// The leg of a transfer item, right after its composite's items.
  compositeLeg,

  /// A linked row, such as a refund, under the row that it is linked to, or under the items of its composite.
  linkedChild,
}

/// One entry of a list after grouping.
class ListGroupedEntry<T> {
  const ListGroupedEntry(
    this.item,
    this.role, {
    this.partner,
    this.compositePk,
    this.listedItems = const [],
    this.shownItems = const [],
    this.payers = const [],
    this.lastItem = false,
    this.linkedPks = const [],
    this.namesItem = false,
  });
  final T item;
  final ListEntryRole role;

  /// The other leg of a grouped transfer.
  final T? partner;

  /// The composite the entry belongs to: as an item, as a leg, or, for a single row, as the one item
  /// of it that the list shows.
  final String? compositePk;

  /// For a composite's entries, the items of it that the list holds, in the composite's order.
  final List<T> listedItems;

  /// The ones of them that have a row under the header. What is not itemized has none, and neither has the money that
  /// other accounts brought in for a purchase. Without any, the header stands alone.
  final List<T> shownItems;

  /// For the header of a purchase, what the other accounts paid, as the rows of those accounts in the order of the
  /// composite. The header shows them.
  final List<T> payers;

  /// Whether this is the last listed item of its composite, the last row of its transfer, or the last linked
  /// row under its main transaction.
  final bool lastItem;

  /// The keys of the linked rows that the list shows under this row, or for a composite's entries under its items.
  final List<String> linkedPks;

  /// Whether this is a linked row under a composite that is linked to one of its items.
  final bool namesItem;

  @override
  bool operator ==(Object other) =>
      other is ListGroupedEntry<T> &&
      other.item == item &&
      other.role == role &&
      other.partner == partner &&
      other.compositePk == compositePk &&
      listEquals(other.listedItems, listedItems) &&
      listEquals(other.shownItems, shownItems) &&
      listEquals(other.payers, payers) &&
      other.lastItem == lastItem &&
      listEquals(other.linkedPks, linkedPks) &&
      other.namesItem == namesItem;

  @override
  int get hashCode => Object.hash(item, role, compositePk);

  bool get linkedBelow => linkedPks.isNotEmpty;

  bool get isTransferRow =>
      role == ListEntryRole.transferFirst ||
      role == ListEntryRole.transferSecond ||
      role == ListEntryRole.transferLinked;

  ListGroupedEntry<T> _with({ListEntryRole? role, bool? lastItem, List<String>? linkedPks, bool? namesItem}) =>
      ListGroupedEntry(
        item,
        role ?? this.role,
        partner: partner,
        compositePk: compositePk,
        listedItems: listedItems,
        shownItems: shownItems,
        payers: payers,
        lastItem: lastItem ?? this.lastItem,
        linkedPks: linkedPks ?? this.linkedPks,
        namesItem: namesItem ?? this.namesItem,
      );

  bool get isCompositeRow =>
      role == ListEntryRole.compositeHeader || role == ListEntryRole.compositeItem;

  /// A single row that is a lone item or a leg of a composite carries a receipt chip.
  bool get showsReceiptChip =>
      compositePk != null &&
      (role == ListEntryRole.single || role == ListEntryRole.compositeLeg);
}

/// Groups a list, one day or a whole flat list, for display:
/// - the items of a composite gather under one header at the place of the item that comes first,
///   in the composite's order, when the list shows at least two of them; the legs of its transfer
///   items follow them. What is not itemized has no row of its own;
/// - the header of a purchase that several accounts paid takes over what each of them paid, when the list has all of its
///   items;
/// - a composite with only one item in the list shows it as a single row, as is a leg whose
///   composite is not grouped;
/// - with [groupTransfers], the remaining transfer legs pair up as `groupTransferPairs` pairs them.
///   Transfer items and their legs never pair as transfers;
/// - a linked row moves under its main transaction when that is in the same list: under a single row or the
///   items of a grouped composite as a [ListEntryRole.linkedChild], and under a leg of a grouped transfer as a
///   [ListEntryRole.transferLinked].
List<ListGroupedEntry<T>> groupListEntries<T>(
  List<T> entries,
  Transaction Function(T item) transactionOf,
  AllComposites composites, {
  bool groupTransfers = true,
}) {
  int n = entries.length;
  List<String?> compositeOf = List.filled(n, null);
  List<bool> isLeg = List.filled(n, false);
  Map<String, List<int>> itemsByComposite = {};
  for (int i = 0; i < n; i++) {
    Transaction t = transactionOf(entries[i]);
    if (t.compositeFk != null) {
      compositeOf[i] = t.compositeFk;
      itemsByComposite.putIfAbsent(t.compositeFk!, () => []).add(i);
    } else {
      Transaction? item = composites.itemByLegPk[t.transactionPk];
      if (item?.compositeFk != null) {
        compositeOf[i] = item!.compositeFk;
        isLeg[i] = true;
      }
    }
  }
  bool grouped(String? compositePk) =>
      compositePk != null && (itemsByComposite[compositePk]?.length ?? 0) >= 2;

  List<int> pairable = [
    for (int i = 0; i < n; i++)
      if (compositeOf[i] == null) i
  ];
  List<TransferGroupedItem<int>> pairs = groupTransfers
      ? groupTransferPairs<int>(pairable, (i) => transactionOf(entries[i]))
      : [for (int i in pairable) TransferGroupedItem(i, TransferRole.single)];
  int nextPair = 0;

  List<ListGroupedEntry<T>> out = [];
  Set<String> emitted = {};
  for (int i = 0; i < n; i++) {
    String? compositePk = compositeOf[i];
    if (compositePk == null) {
      // A pair takes the place of its first leg with both legs, so one later place of a pairable
      // row stays empty.
      if (nextPair >= pairs.length) continue;
      TransferGroupedItem<int> pair = pairs[nextPair++];
      out.add(ListGroupedEntry(
        entries[pair.item],
        switch (pair.role) {
          TransferRole.single => ListEntryRole.single,
          TransferRole.first => ListEntryRole.transferFirst,
          TransferRole.second => ListEntryRole.transferSecond,
        },
        partner: pair.partner == null ? null : entries[pair.partner!],
      ));
      if (pair.role == TransferRole.first) {
        TransferGroupedItem<int> second = pairs[nextPair++];
        out.add(ListGroupedEntry(
          entries[second.item],
          ListEntryRole.transferSecond,
          partner: entries[pair.item],
        ));
      }
      continue;
    }
    if (!grouped(compositePk)) {
      out.add(ListGroupedEntry(entries[i], ListEntryRole.single,
          compositePk: compositePk));
      continue;
    }
    if (!emitted.add(compositePk)) continue;
    List<int> items = [...itemsByComposite[compositePk]!]
      ..sort((a, b) {
        int order = (transactionOf(entries[a]).compositeOrder ?? 0)
            .compareTo(transactionOf(entries[b]).compositeOrder ?? 0);
        return order != 0 ? order : a.compareTo(b);
      });
    List<T> listed = [for (int index in items) entries[index]];
    bool purchase = composites.prices.containsKey(compositePk) &&
        items.length == composites.itemCounts[compositePk];
    bool isPaidPart(T item) => purchase && isMoneyFromAccount(transactionOf(item));
    List<T> shown = [
      for (T item in listed)
        if (!isPaidPart(item) && !composites.isNotItemized(transactionOf(item))) item,
    ];
    List<T> payers = [];
    List<T> legs = [];
    for (int j = 0; j < n; j++) {
      if (!isLeg[j] || compositeOf[j] != compositePk) continue;
      bool pays = purchase && !transactionOf(entries[j]).income;
      (pays ? payers : legs).add(entries[j]);
    }
    int orderOf(T leg) => composites.itemByLegPk[transactionOf(leg).transactionPk]?.compositeOrder ?? 0;
    payers.sort((a, b) => orderOf(a).compareTo(orderOf(b)));
    // A header without items stands for what was bought. The row fades out alone when the list leaves the purchase out.
    T bought = listed.firstWhere((item) => !isPaidPart(item), orElse: () => listed.first);
    for (int k = 0; k == 0 || k < shown.length; k++) {
      out.add(ListGroupedEntry(
        shown.isEmpty ? bought : shown[k],
        k == 0 ? ListEntryRole.compositeHeader : ListEntryRole.compositeItem,
        compositePk: compositePk,
        listedItems: listed,
        shownItems: shown,
        payers: k == 0 ? payers : const [],
        lastItem: k >= shown.length - 1,
      ));
    }
    for (T leg in legs) {
      out.add(ListGroupedEntry(leg, ListEntryRole.compositeLeg,
          compositePk: compositePk, listedItems: listed));
    }
  }
  return _nestLinkedRows(out, transactionOf);
}

// Moves each single linked row under its main transaction when the list has that one too: a single row, a leg of
// a grouped transfer, or a grouped composite, which stands for its items too. The linked rows of one main
// transaction keep the order of the list.
List<ListGroupedEntry<T>> _nestLinkedRows<T>(
    List<ListGroupedEntry<T>> entries, Transaction Function(T item) transactionOf) {
  // The place where the linked rows of each main transaction go: the key of a row, or of a whole composite.
  Map<String, String> places = {};
  Set<String> legs = {};
  for (ListGroupedEntry<T> e in entries) {
    Transaction t = transactionOf(e.item);
    if (e.isCompositeRow) {
      String whole = wholeCompositeKey(e.compositePk!);
      places[whole] = whole;
      for (T item in e.listedItems) places[transactionOf(item).transactionPk] = whole;
    } else if (e.isTransferRow) {
      places[t.transactionPk] = t.transactionPk;
      legs.add(t.transactionPk);
    } else if (e.role == ListEntryRole.single && !isLinked(t)) {
      places[t.transactionPk] = t.transactionPk;
    }
  }
  Map<String, List<ListGroupedEntry<T>>> children = {};
  Set<String> moved = {};
  for (ListGroupedEntry<T> e in entries) {
    Transaction t = transactionOf(e.item);
    String? place = e.role == ListEntryRole.single ? places[mainKeyOf(t)] : null;
    if (place == null) continue;
    moved.add(t.transactionPk);
    children.putIfAbsent(place, () => []).add(e._with(
          role: legs.contains(place) ? ListEntryRole.transferLinked : ListEntryRole.linkedChild,
          namesItem: place != t.linkedTransactionFk && t.linkedTransactionFk != null,
        ));
  }
  List<ListGroupedEntry<T>> under(String key) {
    List<ListGroupedEntry<T>> rows = children[key] ?? [];
    return [
      for (int i = 0; i < rows.length; i++)
        rows[i].role == ListEntryRole.linkedChild
            ? rows[i]._with(lastItem: i == rows.length - 1)
            : rows[i]
    ];
  }

  List<String> keysOf(List<ListGroupedEntry<T>> rows) =>
      [for (ListGroupedEntry<T> e in rows) transactionOf(e.item).transactionPk];

  List<ListGroupedEntry<T>> out = [];
  for (ListGroupedEntry<T> e in entries) {
    String pk = transactionOf(e.item).transactionPk;
    if (moved.contains(pk)) continue;
    if (e.isCompositeRow) {
      List<ListGroupedEntry<T>> linked = under(wholeCompositeKey(e.compositePk!));
      out.add(e._with(linkedPks: keysOf(linked)));
      if (e.lastItem) out.addAll(linked);
      continue;
    }
    List<ListGroupedEntry<T>> linked = under(pk);
    out.add(e._with(linkedPks: keysOf(linked)));
    out.addAll(linked);
    if (e.role == ListEntryRole.transferSecond) out.add(out.removeLast()._with(lastItem: true));
  }
  return out;
}
