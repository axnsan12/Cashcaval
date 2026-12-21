import 'package:budget/database/tables.dart';

/// Says how an entry of a day's list renders when transfers are grouped.
enum TransferRole {
  /// A transaction on its own row.
  single,

  /// The first leg of a transfer: the pair's header, then this leg's row.
  first,

  /// The second leg of a transfer: only this leg's row, under the first.
  second,
}

/// One entry of a day's list after grouping.
class TransferGroupedItem<T> {
  const TransferGroupedItem(this.item, this.role, {this.partner});
  final T item;
  final TransferRole role;
  // The other leg, for both legs of a pair.
  final T? partner;
}

/// Reorders a group of entries, one day of a list or a whole flat list, so the
/// two legs of each transfer sit together: the outgoing leg first, at the
/// position of whichever leg came first.
///
/// Two Balance Correction transactions (category "0") with opposite directions
/// form a pair when one names the other in `pairedTransactionFk`. Legs without
/// that link pair up when they share the type and lie at most one second
/// apart. A leg whose partner is missing from the list stays a single row.
List<TransferGroupedItem<T>> groupTransferPairs<T>(
  List<T> day,
  Transaction Function(T item) transactionOf,
) {
  Map<String, int> indexByPk = {
    for (int i = 0; i < day.length; i++) transactionOf(day[i]).transactionPk: i
  };
  List<int?> partnerOf = List.filled(day.length, null);

  bool canPair(int a, int b) {
    if (a == b || partnerOf[a] != null || partnerOf[b] != null) return false;
    Transaction ta = transactionOf(day[a]);
    Transaction tb = transactionOf(day[b]);
    return ta.categoryFk == "0" &&
        tb.categoryFk == "0" &&
        ta.income != tb.income;
  }

  for (int i = 0; i < day.length; i++) {
    String? pairedPk = transactionOf(day[i]).pairedTransactionFk;
    if (pairedPk == null) continue;
    int? j = indexByPk[pairedPk];
    if (j != null && canPair(i, j)) {
      partnerOf[i] = j;
      partnerOf[j] = i;
    }
  }

  for (int i = 0; i < day.length; i++) {
    if (partnerOf[i] != null || transactionOf(day[i]).categoryFk != "0") {
      continue;
    }
    Transaction ti = transactionOf(day[i]);
    int? best;
    int bestGap = 1001;
    for (int j = 0; j < day.length; j++) {
      if (!canPair(i, j)) continue;
      Transaction tj = transactionOf(day[j]);
      if (tj.type != ti.type) continue;
      int gap = tj.dateCreated.difference(ti.dateCreated).inMilliseconds.abs();
      if (gap <= 1000 && gap < bestGap) {
        best = j;
        bestGap = gap;
      }
    }
    if (best != null) {
      partnerOf[i] = best;
      partnerOf[best] = i;
    }
  }

  List<TransferGroupedItem<T>> out = [];
  Set<int> emitted = {};
  for (int i = 0; i < day.length; i++) {
    if (emitted.contains(i)) continue;
    int? j = partnerOf[i];
    if (j == null) {
      out.add(TransferGroupedItem(day[i], TransferRole.single));
      emitted.add(i);
      continue;
    }
    bool iIsOutgoing = transactionOf(day[i]).income == false;
    int outgoing = iIsOutgoing ? i : j;
    int incoming = iIsOutgoing ? j : i;
    out.add(TransferGroupedItem(day[outgoing], TransferRole.first,
        partner: day[incoming]));
    out.add(TransferGroupedItem(day[incoming], TransferRole.second,
        partner: day[outgoing]));
    emitted.addAll([i, j]);
  }
  return out;
}
