import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/transferPairs.dart';

/// Says how an entry of a list renders after grouping.
enum ListEntryRole {
  /// A transaction on its own row.
  single,

  /// The first leg of a transfer: the pair's header, then this leg's row.
  transferFirst,

  /// The second leg of a transfer, under the first.
  transferSecond,

  /// The first listed item of a composite: the composite's header, then this item's row.
  compositeHeader,

  /// A later item of a composite, under its header.
  compositeItem,

  /// The leg of a transfer item, right after its composite's items.
  compositeLeg,

  /// A linked row, such as a refund, right under the row it is linked to.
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
    this.lastItem = false,
  });
  final T item;
  final ListEntryRole role;

  /// The other leg of a grouped transfer.
  final T? partner;

  /// The composite the entry belongs to: as an item, as a leg, or, for a single row, as the one item
  /// of it that the list shows.
  final String? compositePk;

  /// For a composite's entries, the items of it that the list shows, in the composite's order.
  final List<T> listedItems;

  /// Whether this is the last listed item of its composite, or the last linked row under its target.
  final bool lastItem;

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
///   items follow them;
/// - a composite with only one item in the list shows it as a single row, as is a leg whose
///   composite is not grouped;
/// - with [groupTransfers], the remaining transfer legs pair up as `groupTransferPairs` pairs them.
///   Transfer items and their legs never pair as transfers;
/// - a linked row whose target is a single row of the same list moves right under it, as a
///   [ListEntryRole.linkedChild].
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
    for (int k = 0; k < items.length; k++) {
      out.add(ListGroupedEntry(
        entries[items[k]],
        k == 0 ? ListEntryRole.compositeHeader : ListEntryRole.compositeItem,
        compositePk: compositePk,
        listedItems: listed,
        lastItem: k == items.length - 1,
      ));
    }
    for (int j = 0; j < n; j++) {
      if (isLeg[j] && compositeOf[j] == compositePk) {
        out.add(ListGroupedEntry(entries[j], ListEntryRole.compositeLeg,
            compositePk: compositePk, listedItems: listed));
      }
    }
  }
  return _nestLinkedRows(out, transactionOf);
}

// Moves each single linked row right under its target when the target is a single row of the list,
// keeping the linked rows of one target in list order.
List<ListGroupedEntry<T>> _nestLinkedRows<T>(
    List<ListGroupedEntry<T>> entries, Transaction Function(T item) transactionOf) {
  Set<String> singlePks = {
    for (ListGroupedEntry<T> e in entries)
      if (e.role == ListEntryRole.single) transactionOf(e.item).transactionPk
  };
  Map<String, List<ListGroupedEntry<T>>> children = {};
  for (ListGroupedEntry<T> e in entries) {
    Transaction t = transactionOf(e.item);
    if (e.role != ListEntryRole.single || t.linkedTransactionFk == null) continue;
    if (!singlePks.contains(t.linkedTransactionFk)) continue;
    children.putIfAbsent(t.linkedTransactionFk!, () => []).add(ListGroupedEntry(
          e.item,
          ListEntryRole.linkedChild,
          compositePk: e.compositePk,
        ));
  }
  if (children.isEmpty) return entries;
  for (List<ListGroupedEntry<T>> list in children.values) {
    ListGroupedEntry<T> last = list.removeLast();
    list.add(ListGroupedEntry(last.item, ListEntryRole.linkedChild,
        compositePk: last.compositePk, lastItem: true));
  }
  Set<String> moved = {
    for (List<ListGroupedEntry<T>> list in children.values)
      for (ListGroupedEntry<T> e in list) transactionOf(e.item).transactionPk
  };
  return [
    for (ListGroupedEntry<T> e in entries)
      if (!moved.contains(transactionOf(e.item).transactionPk)) ...[
        e,
        ...?children[transactionOf(e.item).transactionPk],
      ],
  ];
}
