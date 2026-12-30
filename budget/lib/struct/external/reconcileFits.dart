import 'dart:math';

import 'package:budget/struct/external/reconcileLookup.dart';
import 'package:budget/struct/external/reconcilePairs.dart' show reconcileDayLimit;

// Which rows of a reconciliation can belong together by their numbers, for the conversation with Gemini
// (docs/features/external-accounts.md §7.8, "What the app works out first"). The device calculates every pair,
// sum and refund that is possible, because a language model adds up badly. Gemini then judges the texts.

enum FindingKind {
  // Rows of both sides that are one payment: one and one, one bank row and several entries, or the other way.
  samePayment("same_payment"),
  // Two entries for one payment.
  duplicate("duplicate"),
  // A bank row and a transaction of another account.
  otherAccount("other_account"),
  // A bank row with money back, and what was bought.
  refund("refund"),
  // Bank rows of one account that add up to nothing: money that came in and went on, or a cancelled payment. The device
  // tells the two apart by itself (otherSides), because a model that has to name them finds fewer.
  passThrough("pass_through"),
  // Bank rows of two accounts that are one transfer, which Cashcaval doesn't have.
  transfer("transfer");

  const FindingKind(this.wireName);
  final String wireName;

  static FindingKind? ofWireName(Object? name) {
    for (FindingKind kind in values) {
      if (kind.wireName == name) return kind;
    }
    return null;
  }
}

// Why the numbers of some rows fit.
enum FitReason {
  sameAmount,
  oppositeSign,
  sameDigits,
  closeAmount,
  sum,
  refund,
  typedTwice,
  otherAccount,
  // The rows are linked, and their amounts differ.
  linkedGap,
  cancelsOut,
  betweenAccounts,
  // The text model named the rows, and the numbers alone didn't point at them.
  named,
}

class ReconcileFit {
  const ReconcileFit(this.kind, this.reason, this.banks, this.entries,
      {this.daysApart = 0, this.percentApart = 0, this.evidence = const []});

  final FindingKind kind;
  final FitReason reason;
  final List<LookupRow> banks;
  // The entries, the transaction of another account, or what was bought.
  final List<LookupRow> entries;
  final int daysApart;
  // How far two close amounts are apart.
  final int percentApart;

  // The other side of a row that passed through: a transfer that Cashcaval has, which stays as it is, or a bank row of
  // another account.
  final List<LookupRow> evidence;

  // The rows that a finding of this fit uses.
  Iterable<LookupRow> get rows => [...banks, ...entries];
  // Whether the numbers agree well enough to ask about it again when no finding uses its rows.
  // Several linked rows that don't add up are no finding by themselves: a row is missing among them, or one too many.
  bool get worthAsking =>
      reason != FitReason.closeAmount && !(reason == FitReason.linkedGap && banks.length > 1);
}

// The windows in days between two rows.
const int _nearDays = 5;
const int _closeAmountDays = 3;
const int _twiceDays = 3;
const int _groupDays = 10;
const int _alikeGroupDays = 31;
const int _splitDays = 3;
const int _passDays = 3;
const int _transferDays = 3;
const int _evidenceDays = 5;
// How near another payment at a shop has to be for the user to pay there often.
const int _oftenDays = 14;

// How far two amounts can be apart to count as close, such as a dinner and the same dinner with a tip.
const double _closeShare = 0.2;

// The usual tips, and the most that people add to pay a round sum, in percent of the bill.
const List<int> _tips = [5, 10, 12, 15];
const int _mostTip = 20;

const int _closePairLimit = 60;
const int _pairLimit = 200;
const int _sumsPerRow = 3;
const int _refundsPerRow = 4;
// The most rows that a sum of rows with one text has.
const int _alikeGroupRows = 8;
// How many rows with one text a sum is searched among, the closest ones.
const int _alikeRows = 20;
// Receipts with more items are searched for one or two that came back, not for three.
const int _itemsForThree = 20;

int _dayNumber(DateTime date) =>
    DateTime.utc(date.year, date.month, date.day).millisecondsSinceEpoch ~/ Duration.millisecondsPerDay;

// Orders rows by date, and those of one date by their number, so that a list is always the same.
int _byDate(LookupRow a, LookupRow b) {
  int byDate = a.date.compareTo(b.date);
  return byDate != 0 ? byDate : _number(a).compareTo(_number(b));
}

int _number(LookupRow row) => int.parse(row.id.substring(1));

int _apart(LookupRow a, LookupRow b) => (_dayNumber(a.date) - _dayNumber(b.date)).abs();

int _span(List<LookupRow> rows) {
  Iterable<int> days = rows.map((r) => _dayNumber(r.date));
  return days.reduce(max) - days.reduce(min);
}

String _digits(int amount) => (amount.abs().toString().split("")..sort()).join();

// Returns the largest of 1, 5, 10, 50, 100 and so on that divides `amount`, in the smallest unit. `whole` is a 1.
// Returns 0 for an amount that isn't whole.
int _roundTo(int amount, int whole) {
  if (amount == 0 || amount % whole != 0) return 0;
  int step = whole;
  for (int next = 5; amount % (step * next) == 0; next = next == 5 ? 2 : 5) {
    step *= next;
  }
  return step;
}

// Whether two numbers differ in one digit, or one of them has one digit more.
bool _oneDigitApart(String a, String b) {
  if (a.length < b.length) return _oneDigitApart(b, a);
  if (a.length == b.length) return [for (int i = 0; i < a.length; i++) if (a[i] != b[i]) i].length == 1;
  return a.length == b.length + 1 && [for (int i = 0; i < a.length; i++) a.replaceRange(i, i + 1, "")].contains(b);
}

// Whether a slip explains that the user typed `typed` for a payment of `paid`: digits in another order, a digit that is
// wrong, missing or too many, a rounded amount, or a tip that was left out. Both amounts are without their sign, in the
// smallest unit, and `whole` is a 1.
bool isSlip(int paid, int typed, {required int whole}) {
  // Whether `amount` is `other` rounded, such as 45 for 44.60 and 50 for 48.
  bool rounds(int amount, int other) {
    int step = _roundTo(amount, whole);
    return step > 0 && other % step != 0 && (amount - other).abs() < step;
  }

  // Whether `paid` is `typed` with a tip: a usual share of the bill, or what makes it a round sum.
  bool tipped() {
    int step = _roundTo(paid, whole);
    return _tips.any((tip) => (paid * 100 - typed * (100 + tip)).abs() <= 200) ||
        step >= 5 * whole && typed % step != 0 && paid > typed && paid * 100 <= typed * (100 + _mostTip);
  }

  return _digits(paid) == _digits(typed) || _oneDigitApart("$paid", "$typed") || rounds(typed, paid) || tipped();
}

// Whether `bank` and `entry`, whose amounts differ, are more likely two payments at one shop than one with a wrong
// amount. When both name the same shop, their texts fit each other whatever the amounts are, so no model can tell. At a
// shop where the user pays often, two rows of different days count as one payment only when a slip explains the
// difference. Most payments are typed with their own day, so a fee or a discount can be behind two rows of one day. A
// payment in another currency can have been typed at another rate.
bool areTwoPayments(ReconcileRows rows, LookupRow bank, LookupRow entry, int Function(LookupRow) units,
    {required int whole}) {
  if (bank.name.isEmpty || bank.name != entry.name || bank.foreign || _apart(bank, entry) == 0) return false;
  if (isSlip(units(bank).abs(), units(entry).abs(), whole: whole)) return false;
  bool again(List<LookupRow> all, LookupRow one) => all.any((row) =>
      row.id != one.id && row.accountPk == one.accountPk && row.name == one.name && _apart(row, one) <= _oftenDays);
  return again(rows.banks, bank) || again(rows.entries, entry);
}

// An entry and the bank rows that it is linked to, whose amounts differ.
typedef LinkedGap = ({List<LookupRow> banks, LookupRow entry});

// Returns every fit between the unlinked bank rows `banks` and the unlinked entries `entries`, and between them and
// the other rows of `rows`, the links of `gaps` first. The rows can be of several accounts. Only a transfer and a
// payment in the wrong account join two of them. `decimals` are those of the finest currency.
List<ReconcileFit> reconcileFits(
  ReconcileRows rows,
  List<LookupRow> banks,
  List<LookupRow> entries, {
  required int decimals,
  List<LinkedGap> gaps = const [],
}) {
  int scale = pow(10, decimals).toInt();
  int units(LookupRow row) => (row.amount * scale).round();
  bool twoPayments(LookupRow bank, LookupRow entry) => areTwoPayments(rows, bank, entry, units, whole: scale);
  List<ReconcileFit> found = [];
  Set<String?> accounts = {for (LookupRow row in [...banks, ...entries, for (LinkedGap g in gaps) g.entry]) row.accountPk};
  for (String? account in accounts) {
    List<LookupRow> of(List<LookupRow> all) => [for (LookupRow row in all) if (row.accountPk == account) row];
    List<LookupRow> x = of(banks), k = of(entries);
    found.addAll([
      for (LinkedGap gap in gaps)
        if (gap.entry.accountPk == account) ..._closings(gap, x, k, units),
      ..._pairs(x, k, units, twoPayments),
      ..._sums(x, k, units),
      ..._refunds(of(rows.entries), x, units),
      ..._typedTwice(of(rows.entries), x, k, units),
      ..._passing(rows, x, units),
    ]);
  }
  // A transfer past an account says where the money went, so its rows are neither a transfer, a payment of their own nor
  // money back.
  Set<String> passed = passedThrough(found);
  List<LookupRow> further = [for (LookupRow row in banks) if (!passed.contains(row.id)) row];
  return [
    for (ReconcileFit fit in found)
      if (fit.reason != FitReason.refund || !passed.contains(fit.banks.single.id)) fit,
    ..._transfers(further, units),
    for (LookupRow bank in further)
      for (LookupRow other in [...rows.others, ...entries])
        if (other.accountPk != bank.accountPk &&
            other.currency == bank.currency &&
            units(other) == units(bank) &&
            _apart(bank, other) <= reconcileDayLimit)
          ReconcileFit(FindingKind.otherAccount, FitReason.otherAccount, [bank], [other], daysApart: _apart(bank, other)),
  ];
}

// Returns the IDs of the bank rows whose money only passed through an account, by a transfer that Cashcaval has between
// two others.
Set<String> passedThrough(List<ReconcileFit> fits) => {
      for (ReconcileFit fit in fits)
        if (fit.reason == FitReason.cancelsOut && fit.evidence.any((row) => row.source != LookupSource.bank))
          for (LookupRow row in fit.banks) row.id,
    };

// Returns the other sides in other accounts of `passed`, bank rows of one account that add up to nothing: a transfer past
// this account that the user entered for one of the amounts, or else a bank row of another account with the opposite one.
List<LookupRow> otherSides(ReconcileRows rows, List<LookupRow> passed, int Function(LookupRow) units) {
  String? account = passed.first.accountPk;
  bool near(LookupRow row, bool Function(LookupRow part) fits) =>
      passed.any((part) => fits(part) && _apart(row, part) <= _evidenceDays);
  Iterable<LookupRow> transfers = {
    // An entry of a linked account also has a bank row, so it comes last and wins.
    for (LookupRow row in [...rows.others, ...rows.entries])
      if (row.route != null &&
          !row.route!.split(" → ").contains(passed.first.account) &&
          near(row, (part) => units(part).abs() == units(row).abs()))
        // Both sides of a transfer say the same.
        (row.route, units(row).abs()): row,
  }.values;
  if (transfers.isNotEmpty) return transfers.take(2).toList();
  return [
    for (LookupRow row in rows.banks)
      if (row.accountPk != account &&
          row.currency == passed.first.currency &&
          near(row, (part) => units(part) == -units(row)))
        row,
  ].take(2).toList();
}

// Returns the bank rows of one account that cancel out: one row, and one to three of the other direction that add up to
// it. They passed through when one of them has its other side in another account.
List<ReconcileFit> _passing(ReconcileRows rows, List<LookupRow> banks, int Function(LookupRow) units) {
  List<ReconcileFit> found = [];
  for (LookupRow whole in banks) {
    int total = units(whole);
    if (total == 0) continue;
    List<List<LookupRow>> parts = _addUpTo(
      [
        for (LookupRow row in banks)
          if ((units(row) < 0) != (total < 0) && _apart(row, whole) <= _passDays) row,
      ],
      total.abs(),
      units,
      near: whole,
      low: 1,
      high: 3,
    )..sort((a, b) => _span([whole, ...a]).compareTo(_span([whole, ...b])));
    for (List<LookupRow> set in parts.take(_sumsPerRow)) {
      // Two rows cancel each other out, and count once.
      if (set.length == 1 && _number(set.single) < _number(whole)) continue;
      List<LookupRow> passed = [whole, ...set]..sort(_byDate);
      List<LookupRow> sides = otherSides(rows, passed, units);
      found.add(ReconcileFit(
        FindingKind.passThrough,
        FitReason.cancelsOut,
        passed,
        const [],
        daysApart: _span(passed),
        evidence: sides,
      ));
    }
  }
  return found;
}

// Returns the bank rows of two accounts that can be the two sides of one transfer.
List<ReconcileFit> _transfers(List<LookupRow> banks, int Function(LookupRow) units) => [
      for (LookupRow out in banks)
        if (units(out) < 0)
          for (LookupRow into in banks)
            if (into.accountPk != out.accountPk &&
                into.currency == out.currency &&
                units(into) == -units(out) &&
                _apart(out, into) <= _transferDays)
              ReconcileFit(FindingKind.transfer, FitReason.betweenAccounts, [out, into], const [],
                  daysApart: _apart(out, into)),
    ];

// Returns a link whose amounts differ, and what would settle it: unlinked entries that make up the rest of the bank's
// amount, unlinked bank rows that make up the rest of the entry's, and an entry with exactly the amount of a bank row.
List<ReconcileFit> _closings(
    LinkedGap gap, List<LookupRow> banks, List<LookupRow> entries, int Function(LookupRow) units) {
  int rest = gap.banks.fold(0, (sum, row) => sum + units(row)) - units(gap.entry);
  List<LookupRow> near(List<LookupRow> rows, LookupRow to, int days) => [
        for (LookupRow row in rows)
          if (_apart(row, to) <= days) row,
      ];
  List<List<LookupRow>> toRest(List<LookupRow> rows, int total) => _addUpTo(
        [for (LookupRow row in rows) if ((units(row) < 0) == (total < 0)) row],
        total.abs(),
        units,
        near: gap.entry,
        low: 1,
        high: 3,
      ).take(_sumsPerRow).toList();
  return [
    ReconcileFit(FindingKind.samePayment, FitReason.linkedGap, gap.banks, [gap.entry],
        daysApart: _apart(gap.banks.first, gap.entry)),
    if (gap.banks.length == 1 && !isReceipt(gap.entry))
      for (List<LookupRow> further in toRest(
          [for (LookupRow row in near(entries, gap.banks.single, _splitDays)) if (!isReceipt(row)) row], rest))
        ReconcileFit(FindingKind.samePayment, FitReason.sum, gap.banks, [gap.entry, ...further..sort(_byDate)]),
    for (List<LookupRow> further in toRest(near(banks, gap.entry, _groupDays), -rest))
      ReconcileFit(FindingKind.samePayment, FitReason.sum, [...gap.banks, ...further..sort(_byDate)], [gap.entry]),
    for (LookupRow bank in gap.banks)
      for (LookupRow entry in near(entries, bank, reconcileDayLimit))
        if (units(entry) == units(bank))
          ReconcileFit(FindingKind.samePayment, FitReason.sameAmount, [bank], [entry], daysApart: _apart(bank, entry)),
  ];
}

// Returns the pairs that can be one payment by their amounts. `twoPayments` says which close amounts are not.
List<ReconcileFit> _pairs(List<LookupRow> banks, List<LookupRow> entries, int Function(LookupRow) units,
    bool Function(LookupRow bank, LookupRow entry) twoPayments) {
  List<ReconcileFit> exact = [];
  List<ReconcileFit> close = [];
  for (LookupRow bank in banks) {
    for (LookupRow entry in entries) {
      int x = units(bank), k = units(entry), days = _apart(bank, entry);
      ReconcileFit fit(FitReason reason, [int percent = 0]) =>
          ReconcileFit(FindingKind.samePayment, reason, [bank], [entry], daysApart: days, percentApart: percent);
      if (x == k) {
        exact.add(fit(FitReason.sameAmount));
      } else if (x == -k && days <= _nearDays) {
        exact.add(fit(FitReason.oppositeSign));
      } else if ((x < 0) != (k < 0)) {
        continue;
      } else if (days <= _nearDays && _digits(x) == _digits(k)) {
        exact.add(fit(FitReason.sameDigits));
      } else if (days <= _closeAmountDays) {
        double share = (x - k).abs() / max(x.abs(), k.abs());
        if (share <= _closeShare && !twoPayments(bank, entry)) {
          close.add(fit(FitReason.closeAmount, max(1, (share * 100).round())));
        }
      }
    }
  }
  exact.sort((a, b) => a.daysApart.compareTo(b.daysApart));
  close.sort((a, b) => a.percentApart.compareTo(b.percentApart));
  return [...exact.take(_pairLimit), ...close.take(_closePairLimit)];
}

// The most sets that one search for a sum returns, and the most steps that it takes. It runs before the Ask AI sheet opens.
const int sumSetLimit = 300;
const int sumStepLimit = 50000;

// Searches for the sets of `low` to `high` of `rows` whose amounts, without their sign, add up to `total`. Rows with one
// amount and one text, such as bus tickets, can stand in for each other, so a set has those of them that are the closest
// to `near`. `steps` counts the rows that the search tried.
({List<List<LookupRow>> sets, int steps}) searchSums(
  List<LookupRow> rows,
  int total,
  int Function(LookupRow) units, {
  required LookupRow near,
  required int low,
  required int high,
}) {
  int compare(LookupRow a, LookupRow b) => [
        units(b).abs().compareTo(units(a).abs()),
        a.text.compareTo(b.text),
        _apart(a, near).compareTo(_apart(b, near)),
      ].firstWhere((order) => order != 0, orElse: () => _byDate(a, b));
  List<LookupRow> sorted = [...rows]..sort(compare);
  List<int> amounts = [for (LookupRow row in sorted) units(row).abs()];
  // Whether a row can stand in for the one before it.
  List<bool> again = [
    for (int i = 0; i < sorted.length; i++)
      i > 0 && amounts[i] == amounts[i - 1] && sorted[i].text == sorted[i - 1].text,
  ];
  // What the rows from each position on add up to, which ends a search that can't reach the total any more.
  List<int> rest = List.filled(amounts.length + 1, 0);
  for (int i = amounts.length - 1; i >= 0; i--) {
    rest[i] = rest[i + 1] + amounts[i];
  }
  List<List<LookupRow>> found = [];
  int steps = 0;
  void search(int from, int left, List<int> picked) {
    if (left == 0) {
      if (picked.length >= low) found.add([for (int i in picked) sorted[i]]);
      return;
    }
    if (picked.length == high) return;
    for (int i = from; i < amounts.length && rest[i] >= left; i++) {
      if (found.length == sumSetLimit || steps == sumStepLimit) return;
      if (i > from && again[i]) continue;
      steps++;
      if (amounts[i] > 0 && amounts[i] <= left) search(i + 1, left - amounts[i], [...picked, i]);
    }
  }

  search(0, total, const []);
  return (sets: found, steps: steps);
}

List<List<LookupRow>> _addUpTo(
  List<LookupRow> rows,
  int total,
  int Function(LookupRow) units, {
  required LookupRow near,
  required int low,
  required int high,
}) =>
    searchSums(rows, total, units, near: near, low: low, high: high).sets;

// Returns the pairs of `rows` in which one takes a part of the other back, and that come to `total` together.
List<List<LookupRow>> _netOf(List<LookupRow> rows, int total, int Function(LookupRow) units) => [
      for (LookupRow most in rows)
        if ((units(most) < 0) == (total < 0) && units(most).abs() > total.abs())
          for (LookupRow back in rows)
            if (units(most) + units(back) == total && _apart(most, back) <= _passDays) [most, back],
    ];

// Returns the rows of one side that add up to one row of the other. Several bank rows with the same text, such as the
// rides of a trip, can be many and weeks apart. Without a text in common only two or three count, because more of
// them add up to anything by chance.
List<ReconcileFit> _sums(List<LookupRow> banks, List<LookupRow> entries, int Function(LookupRow) units) {
  List<LookupRow> around(LookupRow whole, List<LookupRow> parts, int days, {bool anySign = false}) => [
        for (LookupRow part in parts)
          if (_apart(part, whole) <= days &&
              (anySign ||
                  (units(part) < 0) == (units(whole) < 0) && units(part).abs() < units(whole).abs()))
            part,
      ];
  bool alike(List<LookupRow> rows) => rows.every((r) => r.text == rows.first.text);
  List<List<LookupRow>> best(List<List<LookupRow>> sets) {
    sets.sort((a, b) {
      int byText = (alike(a) ? 0 : 1).compareTo(alike(b) ? 0 : 1);
      return byText != 0 ? byText : _span(a).compareTo(_span(b));
    });
    return [
      for (List<LookupRow> set in sets.take(_sumsPerRow)) set..sort(_byDate),
    ];
  }

  List<ReconcileFit> found = [];
  for (LookupRow entry in entries) {
    int total = units(entry).abs();
    if (total == 0) continue;
    Map<String, List<LookupRow>> byText = {};
    for (LookupRow part in around(entry, banks, _alikeGroupDays)) {
      (byText[part.text] ??= []).add(part);
    }
    for (List<LookupRow> parts in best([
      for (List<LookupRow> set
          in _addUpTo(around(entry, banks, _groupDays), total, units, near: entry, low: 2, high: 3))
        if (_span(set) <= _groupDays) set,
      for (List<LookupRow> same in byText.values)
        if (same.length > 3)
          ..._addUpTo(
              (same..sort((a, b) => _apart(a, entry).compareTo(_apart(b, entry)))).take(_alikeRows).toList(), total, units,
              near: entry, low: 4, high: _alikeGroupRows),
      ..._netOf(around(entry, banks, _nearDays, anySign: true), units(entry), units),
    ])) {
      found.add(ReconcileFit(FindingKind.samePayment, FitReason.sum, parts, [entry]));
    }
  }
  for (LookupRow bank in banks) {
    int total = units(bank).abs();
    if (total == 0) continue;
    // A receipt can't become an item of another one.
    List<LookupRow> single = [for (LookupRow entry in entries) if (!isReceipt(entry)) entry];
    for (List<LookupRow> parts
        in best(_addUpTo(around(bank, single, _splitDays), total, units, near: bank, low: 2, high: 4))) {
      found.add(ReconcileFit(FindingKind.samePayment, FitReason.sum, [bank], parts));
    }
  }
  return found;
}

// Returns the earlier purchases, and the items of receipts, that cost exactly what a bank row brought in.
List<ReconcileFit> _refunds(List<LookupRow> entries, List<LookupRow> banks, int Function(LookupRow) units) {
  List<ReconcileFit> found = [];
  for (LookupRow bank in banks) {
    int back = units(bank);
    if (back <= 0) continue;
    List<List<LookupRow>> purchases = [];
    for (LookupRow entry in entries.reversed) {
      if (purchases.length >= _refundsPerRow) break;
      // Money that the user moved was never a purchase.
      if (_dayNumber(entry.date) > _dayNumber(bank.date) || entry.route != null) continue;
      if (units(entry) == -back) purchases.add([entry]);
      if (entry.items.isEmpty) continue;
      List<LookupRow> bought = [for (LookupRow item in entry.items) if (units(item) < 0) item];
      for (List<LookupRow> items in _addUpTo(bought, back, units,
          near: bank, low: 1, high: bought.length > _itemsForThree ? 2 : min(3, entry.items.length - 1))) {
        purchases.add(items..sort(_byDate));
      }
    }
    for (List<LookupRow> purchase in purchases.take(_refundsPerRow)) {
      found.add(ReconcileFit(FindingKind.refund, FitReason.refund, [bank], purchase,
          daysApart: _apart(bank, purchase.first)));
    }
  }
  return found;
}

// Returns the pairs of entries that can be one payment typed twice: an unlinked one next to a linked one of the same
// amount, and two unlinked ones when the bank has fewer unlinked rows of the amount than Cashcaval has entries.
List<ReconcileFit> _typedTwice(
    List<LookupRow> all, List<LookupRow> banks, List<LookupRow> entries, int Function(LookupRow) units) {
  Map<int, List<LookupRow>> open = {};
  for (LookupRow entry in entries) {
    (open[units(entry)] ??= []).add(entry);
  }
  ReconcileFit twice(LookupRow a, LookupRow b) =>
      ReconcileFit(FindingKind.duplicate, FitReason.typedTwice, const [], [a, b], daysApart: _apart(a, b));
  return [
    for (LookupRow twin in all)
      if (twin.linkedTo.isNotEmpty)
        for (LookupRow entry in open[units(twin)] ?? const [])
          if (_apart(twin, entry) <= _twiceDays) twice(twin, entry),
    for (MapEntry<int, List<LookupRow>> same in open.entries)
      if (same.value.length > banks.where((b) => units(b) == same.key).length)
        for (int i = 0; i < same.value.length; i++)
          for (int j = i + 1; j < same.value.length; j++)
            if (_apart(same.value[i], same.value[j]) <= 1) twice(same.value[i], same.value[j]),
  ];
}
