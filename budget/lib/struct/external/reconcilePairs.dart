import 'dart:math';

import 'package:budget/struct/external/aiReconcile.dart';
import 'package:budget/struct/external/matching.dart' show exactFarDays;

// What the suggestions of a reconciliation explain (docs/features/external-accounts.md §7.8): the rows that belong
// together, and the sums that a balance difference is made of. reconcileFits.dart finds which rows can fit, and
// reconcileConversation.dart holds the conversation about them.

// How many days a bank row and an entry can be apart: as far as the matcher looks for an exact amount.
const int reconcileDayLimit = exactFarDays;

// How sure Gemini must be of a combination to suggest it.
const double reconcileCertainty = 0.5;

// Rows whose amounts and dates let them be what `kind` says.
class ReconcileCandidate {
  const ReconcileCandidate(this.kind, this.rows);

  final ReconcileKind kind;
  // The bank rows first, then the entries. A duplicate's last entry is the one to spare, when the other is
  // linked.
  final List<ReconcileRow> rows;

  Iterable<ReconcileRow> get banks => rows.where((r) => r.side == ReconcileSide.bank);
  Iterable<ReconcileRow> get entries => rows.where((r) => r.side != ReconcileSide.bank);

  // Whether a bank row stands behind one of the rows, in the combination or through a link.
  bool get hasBankRow =>
      rows.any((r) => r.side == ReconcileSide.bank || r.side == ReconcileSide.linked);

  // The days between the first and the last of the rows.
  int get daysApart {
    List<int> days = [for (ReconcileRow r in rows) _dayNumber(r.date)];
    return days.reduce(max) - days.reduce(min);
  }
}

// Calendar days, counted in UTC so a clock change doesn't shorten one.
int _dayNumber(DateTime date) =>
    DateTime.utc(date.year, date.month, date.day).millisecondsSinceEpoch ~/ Duration.millisecondsPerDay;

// A combination and how sure Gemini is of it, from 0 to 1.
typedef JudgedCandidate = ({ReconcileCandidate candidate, double certainty});

// Some rows of one kind, and how far they move Cashcaval's balance toward the bank's.
class ReconcileShare {
  const ReconcileShare(this.count, this.amount);

  final int count;
  final double amount;

  Map<String, Object?> toJson() => {"count": count, "amount": amount};

  static ReconcileShare fromJson(Object? json) =>
      json is Map && json["count"] is int && json["amount"] is num
          ? ReconcileShare(json["count"] as int, (json["amount"] as num).toDouble())
          : const ReconcileShare(0, 0);
}

// Why the bank's balance and Cashcaval's differ, as far as the rows tell. Each share is an exact sum.
class ReconcileBreakdown {
  const ReconcileBreakdown({
    required this.duplicates,
    required this.wrongAccount,
    required this.missing,
    required this.extra,
    this.corrected = const ReconcileShare(0, 0),
    this.refunds = const ReconcileShare(0, 0),
    this.gaps = const ReconcileShare(0, 0),
    this.transfers = const ReconcileShare(0, 0),
    this.lacking = const ReconcileShare(0, 0),
  });

  // Entries that the suggestions call entered twice, one of each pair.
  final ReconcileShare duplicates;
  // Bank rows whose entry is in another account.
  final ReconcileShare wrongAccount;
  // Bank rows that no suggestion finds an entry for.
  final ReconcileShare missing;
  // Entries that no suggestion finds a bank row for.
  final ReconcileShare extra;
  // Entries whose amount the bank row they belong to corrects.
  final ReconcileShare corrected;
  // Bank rows with money that came back for an earlier purchase.
  final ReconcileShare refunds;
  // Links whose amounts differ, and that no suggestion changes.
  final ReconcileShare gaps;
  // Bank rows that are one side of a transfer to or from another account.
  final ReconcileShare transfers;
  // What the bank's balances moved by without a row in its list.
  final ReconcileShare lacking;

  List<ReconcileShare> get shares =>
      [duplicates, wrongAccount, corrected, refunds, transfers, gaps, missing, extra, lacking];

  // Returns the part of `difference` that the shares don't explain.
  double unexplained(double difference) =>
      shares.fold(difference, (left, share) => left - share.amount);

  Map<String, Object?> toJson() => {
        "duplicates": duplicates.toJson(),
        "wrongAccount": wrongAccount.toJson(),
        "missing": missing.toJson(),
        "extra": extra.toJson(),
        "corrected": corrected.toJson(),
        "refunds": refunds.toJson(),
        "gaps": gaps.toJson(),
        "transfers": transfers.toJson(),
        "lacking": lacking.toJson(),
      };

  static ReconcileBreakdown? fromJson(Object? json) => json is! Map
      ? null
      : ReconcileBreakdown(
          duplicates: ReconcileShare.fromJson(json["duplicates"]),
          wrongAccount: ReconcileShare.fromJson(json["wrongAccount"]),
          missing: ReconcileShare.fromJson(json["missing"]),
          extra: ReconcileShare.fromJson(json["extra"]),
          corrected: ReconcileShare.fromJson(json["corrected"]),
          refunds: ReconcileShare.fromJson(json["refunds"]),
          gaps: ReconcileShare.fromJson(json["gaps"]),
          transfers: ReconcileShare.fromJson(json["transfers"]),
          lacking: ReconcileShare.fromJson(json["lacking"]),
        );
}

// Returns what the entries that no picked combination uses add after the last balance, by the entry's key.
// They wait for a newer balance, so they explain nothing.
Map<String, double> waitingEntries(ReconcileInput input, Iterable<ReconcileCandidate> picked) {
  Set<String> used = {
    for (ReconcileCandidate p in picked)
      for (ReconcileRow row in p.rows)
        if (row.side == ReconcileSide.cashcaval) row.key,
  };
  return {
    for (MapEntry<String, double> e in input.newer.entries)
      if (!used.contains(e.key)) e.key: e.value,
  };
}

// Returns what the picked combinations and the rows they leave out explain. A combination can also hold rows of another
// account, which count in the difference of that one.
ReconcileBreakdown reconcileBreakdown(ReconcileInput input, Iterable<ReconcileCandidate> picked) {
  Set<ReconcileRow> used = {for (ReconcileCandidate p in picked) ...p.rows};
  Map<String, double> waiting = waitingEntries(input, picked);
  // What the entry adds up to the last balance.
  double settled(ReconcileRow c) => c.amount - (waiting[c.key] ?? 0);
  Set<ReconcileRow> own = {
    ...input.banks,
    ...input.cashcaval,
    for (ReconcileGap gap in input.gaps) ...[...gap.banks, gap.entry],
  };
  Iterable<ReconcileCandidate> of(ReconcileKind kind) =>
      picked.where((p) => p.kind == kind && p.rows.any(own.contains));
  // The bank rows that stay linked to the entry of a gap. A suggestion that uses the entry settles the gap.
  Iterable<ReconcileRow> left(ReconcileGap gap) => gap.banks.where((x) => !used.contains(x));
  List<ReconcileGap> open = [
    for (ReconcileGap gap in input.gaps)
      if (!used.contains(gap.entry)) gap,
  ];
  ReconcileShare share(Iterable<double> amounts) =>
      ReconcileShare(amounts.length, amounts.fold(0.0, (sum, a) => sum + a));
  return ReconcileBreakdown(
    duplicates: share([for (ReconcileCandidate p in of(ReconcileKind.duplicate)) -p.rows.last.amount]),
    wrongAccount: share([for (ReconcileCandidate p in of(ReconcileKind.wrongAccount)) p.rows.last.amount]),
    missing: share([
      for (ReconcileRow x in input.banks)
        if (!used.contains(x)) x.amount,
    ]),
    extra: share([
      for (ReconcileRow c in input.cashcaval)
        if (!used.contains(c) && settled(c).abs() >= input.unit) -settled(c),
      // The entry of a link whose bank rows all belong to other entries.
      for (ReconcileGap gap in open)
        if (left(gap).isEmpty) -gap.entry.amount,
      // The entry that stays of a duplicate without a bank row has no bank row either.
      for (ReconcileCandidate p in of(ReconcileKind.duplicate))
        if (!p.hasBankRow) -p.rows.last.amount,
    ]),
    corrected: share([
      for (ReconcileCandidate p in of(ReconcileKind.link))
        if ((p.rows.first.amount - p.rows.last.amount).abs() >= input.unit)
          p.rows.first.amount - p.rows.last.amount,
    ]),
    refunds: share([for (ReconcileCandidate p in of(ReconcileKind.refund)) p.rows.first.amount]),
    transfers: share([
      for (ReconcileCandidate p in of(ReconcileKind.transfer))
        for (ReconcileRow row in p.rows)
          if (own.contains(row)) row.amount,
    ]),
    lacking: share([if (input.rowsOffBy.abs() >= input.unit) -input.rowsOffBy]),
    gaps: share([
      for (ReconcileGap gap in open)
        if (left(gap).fold(-gap.entry.amount, (sum, x) => sum + x.amount) case double rest
            when left(gap).isNotEmpty && rest.abs() >= input.unit)
          rest,
    ]),
  );
}
