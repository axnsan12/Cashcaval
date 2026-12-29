import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart' show ResolvedEntry;
import 'package:budget/struct/external/decisions.dart' show totalOfRows;

// What the bank rows of a Cashcaval entry leave open (docs/features/external-accounts.md §5.6). The pickers compare a bank
// row with it: an entry of 47 with a row of 20 fits one of 27, and an entry whose rows add up fits none.

// Amounts closer than this are the same.
const double _sameAmount = 0.005;

// Returns the part of an entry's total that its `linked` rows don't cover, signed like an amount, or its total when it has
// none. Returns null when nothing is open: the rows add up, the user `accepted` that they don't, or a row has no amount to
// compare. Rows that name what they paid in the entry's own currency count by that. `net` is what the entry comes to with
// its fees and what came back (entryNet.dart), and rows that add up to it leave nothing open either.
double? openAmountOf(ResolvedEntry entry, List<ExternalTransaction> linked, {bool accepted = false, double? net}) {
  if (linked.isEmpty) return entry.total;
  if (accepted) return null;
  double? original = entry.originalAmount;
  if (original != null &&
      original != 0 &&
      linked.every((x) =>
          x.originalAmount != null && x.originalCurrency?.toLowerCase() == entry.originalCurrency?.toLowerCase())) {
    double open = linked.fold(original, (open, x) => open - x.originalAmount!);
    return open.abs() < _sameAmount ? null : entry.total * (open / original);
  }
  double? paid = totalOfRows(linked);
  if (paid == null || net != null && (net - paid).abs() < _sameAmount) return null;
  double open = entry.total - paid;
  return open.abs() < _sameAmount ? null : open;
}
