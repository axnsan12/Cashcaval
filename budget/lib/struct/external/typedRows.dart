import 'package:budget/database/tables.dart';
import 'package:budget/struct/external/balanceLines.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/matchRunner.dart' show runMatchingForAccount;
import 'package:budget/struct/external/merge.dart' show dayGap;
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/slateStretch.dart';
import 'package:budget/struct/external/statementRates.dart' show linkOf;

// Transactions that the user inserts into an external account by hand (docs/features/external-accounts.md
// §5.11 and §7.9.7), for a payment that no source reported.

// What the user typed: a transaction to insert, or the values of one that they edit (editExternal.dart).
class TypedTransaction {
  const TypedTransaction({
    required this.amount,
    this.originalAmount,
    this.originalCurrency,
    required this.date,
    this.timeKnown = false,
    this.name = "",
    this.note = "",
  });

  // Returns what a row that the user inserted holds.
  factory TypedTransaction.of(ExternalSourceRow row) => TypedTransaction(
        amount: row.amount ?? 0,
        date: row.eventDate,
        timeKnown: row.eventTimeKnown,
        name: row.counterparty ?? "",
        note: row.note ?? "",
      );

  // Signed, in the account's currency: an expense is negative. Null when an edited transaction has only an amount in
  // another currency.
  final double? amount;
  // Signed, in the currency that a source named. Null for a transaction that the user inserts.
  final double? originalAmount;
  final String? originalCurrency;
  final DateTime date;
  final bool timeKnown;
  final String name;
  final String note;

  ParsedRow get _row => ParsedRow(
        eventDate: timeKnown ? date : DateTime(date.year, date.month, date.day),
        eventTimeKnown: timeKnown,
        amount: amount,
        counterparty: name.trim().isEmpty ? null : name.trim(),
        note: note.trim().isEmpty ? null : note.trim(),
      );
}

// Inserts what the user typed and runs the matching. Returns the key of the new external transaction.
Future<String> insertTypedTransaction(
  FinanceDatabase db,
  ExternalAccount account,
  TypedTransaction typed, {
  DateTime? now,
}) async {
  String pk = await ExternalImporter(db).insertTyped(account.externalAccountPk, typed._row, now: now);
  await runMatchingForAccount(db, account.externalAccountPk);
  return pk;
}

// Changes a row that the user inserted, and runs the matching again.
Future<void> updateTypedTransaction(
  FinanceDatabase db,
  ExternalAccount account,
  String rowPk,
  TypedTransaction typed,
) async {
  if (!await ExternalImporter(db).updateTyped(rowPk, typed._row)) return;
  await runMatchingForAccount(db, account.externalAccountPk);
}

// Returns the key of the external transaction that a source row belongs to.
Future<String?> externalOfRow(FinanceDatabase db, String rowPk) async => (await (db.select(db.externalSourceRows)
          ..where((r) => r.externalSourceRowPk.equals(rowPk)))
        .getSingleOrNull())
    ?.externalTransactionFk;

// Whether nothing in Cashcaval belongs to an external transaction yet, not even as a suggestion.
Future<bool> nothingMatches(FinanceDatabase db, String externalTransactionPk) async {
  if (await linkOf(db, externalTransactionPk) != null) return false;
  ExternalMatch? match = await (db.select(db.externalMatches)
        ..where((m) => m.externalTransactionFk.equals(externalTransactionPk)))
      .getSingleOrNull();
  return match == null || match.kind == ExternalMatchKind.none;
}

// Returns the transactions of `listed` that `typed` may repeat: those of the same amount at most a day
// apart, the nearest first.
List<ExternalTransaction> alreadyListed(
  List<ExternalTransaction> listed,
  TypedTransaction typed, {
  required double unit,
  String? except,
}) =>
    [
      for (ExternalTransaction x in listed)
        if (x.externalTransactionPk != except &&
            x.status != ExternalRowStatus.voided &&
            x.amount != null &&
            typed.amount != null &&
            (x.amount! - typed.amount!).abs() < unit &&
            dayGap(x.eventDate, typed.date).abs() <= 1)
          x,
    ]..sort((a, b) {
        int gap(ExternalTransaction x) => x.eventDate.difference(typed.date).abs().inMinutes;
        int byGap = gap(a).compareTo(gap(b));
        return byGap != 0 ? byGap : a.externalTransactionPk.compareTo(b.externalTransactionPk);
      });

// Returns the transaction that a line needs to match its balance: its amount, and a date between the two
// balances. The date is the last day that lies wholly between them, or without one the middle of the time
// between them.
TypedTransaction missingFrom(BalanceLine line) =>
    _between(line.previous!.time, line.row, amount: -line.gap);

// Returns where a transaction starts that the user inserts into the stretch before a clean slate when no balance
// tells what is missing: without an amount, on a day of the stretch.
TypedTransaction insertedInto(SlateStretch stretch) => _between(stretch.start?.time, stretch.slate.row);

TypedTransaction _between(DateTime? start, BalanceRowInput end, {double amount = 0}) {
  int last = dayNumber(end.time) - (end.wholeDay ? 0 : 1);
  bool dayBetween = start == null || last > dayNumber(start);
  return TypedTransaction(
    amount: amount,
    date: dayBetween
        ? DateTime(end.time.year, end.time.month, end.time.day - (end.wholeDay ? 0 : 1))
        : start.add(end.time.difference(start) ~/ 2),
    timeKnown: !dayBetween,
  );
}
