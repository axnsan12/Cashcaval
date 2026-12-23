import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart' show entryRefOf;
import 'package:budget/struct/external/linkState.dart';
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/postingDelay.dart';
import 'package:drift/drift.dart';

// Balance reconciliation of an external account (docs/features/external-accounts.md §7.5): the shown
// values and their offsets, the check that compares the bank's balance with Cashcaval's, and the
// statement checkpoints. The core works on plain inputs and never reads the database; the loader at
// the end of the file builds those inputs from synced rows.

// The most candidates the explanation search looks at: the ones nearest to the compared moment.
const int balanceCandidateLimit = 150;

// The largest set of candidates an explanation holds.
const int balanceExplanationSize = 4;

// How many sets of the same size the search collects before it stops looking for more.
const int balanceExplanationSetLimit = 12;
// The most same-size explanations the check lists. With more, so many combinations fit that none
// of them says anything, and the check reports no small explanation.
const int balanceListedExplanations = 3;

// How recent the unlinked rows of a timing result are, and how old a balance may be before the
// days after it can't be checked without a complete source.
const Duration balanceRecentWindow = Duration(days: 2);

DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);

// Returns the last moment of `d`'s day: a balance of a whole day is true then.
DateTime endOfDay(DateTime d) =>
    DateTime(d.year, d.month, d.day + 1).subtract(const Duration(milliseconds: 1));

DateTime _addDays(DateTime day, int days) => DateTime(day.year, day.month, day.day + days);

// Whether a balance of `type` holds a whole day: a booked closing or a statement's closing.
bool isDayBalance(ExternalBalanceType type) =>
    type == ExternalBalanceType.closingBooked || type == ExternalBalanceType.statementClosing;

// The bit of `type` in ExternalAccounts.offsetAppliesTo.
int balanceTypeBit(ExternalBalanceType type) => 1 << type.index;

// The types a card's offset applies to once it is linked: readings, app scans and the bank
// connection's available balance.
final int cardOffsetAppliesTo = balanceTypeBit(ExternalBalanceType.reading) |
    balanceTypeBit(ExternalBalanceType.appScreen) |
    balanceTypeBit(ExternalBalanceType.interimAvailable);

// The types that are shown values by default: readings and app scans, and on a card also the bank
// connection's available balance. In the balance mode there is no offset, so the bits only decide
// which values follow "Includes pending payments".
int defaultOffsetAppliesTo({required bool card}) => card
    ? cardOffsetAppliesTo
    : balanceTypeBit(ExternalBalanceType.reading) | balanceTypeBit(ExternalBalanceType.appScreen);

// The amount the bank's app adds from a day on: the credit limit, or another fixed amount.
class BalanceOffsetInput {
  const BalanceOffsetInput(this.effectiveFrom, this.amount);
  final DateTime effectiveFrom;
  final double amount;
}

// What the bank's app shows and how Cashcaval turns a shown value into the balance (§7.5.1). Nothing is
// stored converted, so a change of the limit history changes old balances at once.
class ShownBalance {
  ShownBalance({
    required this.mode,
    required this.appliesTo,
    required this.includesPendingSetting,
    List<BalanceOffsetInput> offsets = const [],
  }) : offsets = [...offsets]..sort((a, b) => b.effectiveFrom.compareTo(a.effectiveFrom));

  final ExternalShownBalanceMode mode;
  // Bits of the types whose values are shown values.
  final int appliesTo;
  // The account's shownIncludesPending.
  final bool includesPendingSetting;
  // The newest first.
  final List<BalanceOffsetInput> offsets;

  // Returns the amount in force on `day`: 0 in the balance mode and before the first offset.
  double offsetAt(DateTime day) {
    if (mode == ExternalShownBalanceMode.balance) return 0;
    DateTime d = _day(day);
    for (BalanceOffsetInput o in offsets) {
      if (!_day(o.effectiveFrom).isAfter(d)) return o.amount;
    }
    return 0;
  }

  bool isShownType(ExternalBalanceType type) => appliesTo & balanceTypeBit(type) != 0;

  // Returns the balance a row stands for: a shown value less the offset of its day, or the amount as
  // it is.
  double balanceOf(BalanceRowInput row) => isShownType(row.type)
      ? row.amount - offsetAt(row.referenceDate)
      : row.amount;

  // Returns what the app would show for `balance` on `day`, for a row of `type`.
  double shownOf(double balance, DateTime day, ExternalBalanceType type) =>
      isShownType(type) ? balance + offsetAt(day) : balance;

  // Whether a row's value already holds the payments that aren't booked yet.
  bool includesPending(BalanceRowInput row) =>
      row.type == ExternalBalanceType.expected ||
      row.type == ExternalBalanceType.interimAvailable ||
      (isShownType(row.type) && includesPendingSetting);
}

// A balance the user read or a source reported.
class BalanceRowInput {
  const BalanceRowInput({
    required this.key,
    required this.type,
    required this.amount,
    required this.referenceDate,
    this.enteredByUser = false,
    this.periodStart,
  });

  // The balance's primary key, or "import:<pk>" for the closing balance of a statement import.
  final String key;
  final ExternalBalanceType type;
  // As stored: a shown value for a type the offset applies to.
  final double amount;
  final DateTime referenceDate;
  final bool enteredByUser;
  // A statement's first day.
  final DateTime? periodStart;

  // When the value was true: the end of the day for a day balance, else its reference time.
  DateTime get time => isDayBalance(type) ? endOfDay(referenceDate) : referenceDate;
}

// An external transaction as the check reads it.
class ExternalRowInput {
  const ExternalRowInput({
    required this.key,
    required this.amount,
    required this.eventDate,
    this.bookingDate,
    this.status = ExternalRowStatus.booked,
    this.confirmed = false,
    this.onlyNotified = false,
    this.linkKey,
  });

  final String key;
  // In the account's currency. Null when only an amount in another currency is known.
  final double? amount;
  final DateTime eventDate;
  final DateTime? bookingDate;
  final ExternalRowStatus status;
  // A statement row or a booked bank row confirms it.
  final bool confirmed;
  // Only notifications reported it, so its status says nothing about the bank.
  final bool onlyNotified;
  // The stored ref of the Cashcaval entry it is linked to.
  final String? linkKey;

  // Whether the bank lists it as pending.
  bool get pending => status == ExternalRowStatus.pending && !onlyNotified;
  bool get counts => status != ExternalRowStatus.voided && amount != null;
}

// A Cashcaval transaction of the linked account.
class CashcavalRowInput {
  const CashcavalRowInput({
    required this.key,
    required this.entryKey,
    required this.amount,
    required this.date,
    this.paid = true,
    this.recurring = false,
    this.skipPaid = false,
  });

  final String key;
  // The stored ref of the entry it belongs to: the transaction, or its composite.
  final String entryKey;
  final double amount;
  final DateTime date;
  final bool paid;
  // An upcoming, subscription or repetitive transaction.
  final bool recurring;
  final bool skipPaid;
}

class BalanceCheckInput {
  const BalanceCheckInput({
    required this.shown,
    required this.matchFrom,
    this.decimals = 2,
    this.card = false,
    this.balances = const [],
    this.externals = const [],
    this.cashcaval = const [],
    this.periods = const [],
    this.postingDelay = defaultPostingDelay,
  });

  final ShownBalance shown;
  // Rows dated earlier are never candidates, and the anchor search stops there.
  final DateTime matchFrom;
  // The linked account's decimals, for the minor unit.
  final int decimals;
  final bool card;
  final List<BalanceRowInput> balances;
  final List<ExternalRowInput> externals;
  final List<CashcavalRowInput> cashcaval;
  // The account's applied, complete imports.
  final List<CompletePeriod> periods;
  final int postingDelay;

  BalanceCheckInput copyWith({List<BalanceRowInput>? balances, ShownBalance? shown}) =>
      BalanceCheckInput(
        shown: shown ?? this.shown,
        matchFrom: matchFrom,
        decimals: decimals,
        card: card,
        balances: balances ?? this.balances,
        externals: externals,
        cashcaval: cashcaval,
        periods: periods,
        postingDelay: postingDelay,
      );
}

// Both sides at one moment. Cashcaval's side leaves out the payments that the balance can't hold yet:
// those not posted by a statement's last day (§7.5.3), or the pending ones when the value doesn't
// include pending payments.
class BalancePoint {
  const BalancePoint({
    required this.time,
    required this.bank,
    required this.cashcaval,
    this.leftOut = 0,
    this.waiting = const [],
  });

  final DateTime time;
  final double bank;
  // Cashcaval's balance with `leftOut` taken out.
  final double cashcaval;
  // The sum of the Cashcaval transactions linked to `waiting`, as left out of Cashcaval's side.
  final double leftOut;
  // The external transactions the balance doesn't hold yet.
  final List<String> waiting;

  double get cashcavalWithAll => cashcaval + leftOut;
  double get difference => bank - cashcaval;
}

enum BalanceCandidateKind {
  // A bank row that no Cashcaval entry links: adding it.
  missingInCashcaval,
  // A Cashcaval entry that no bank row links: deleting it.
  notAtBank,
  // A linked pair whose amounts differ.
  amountDiffers,
  // A past-due recurring entry not marked paid: marking it paid.
  unpaid,
}

// One change that would move Cashcaval's balance by `effect`.
class BalanceCandidate {
  const BalanceCandidate({
    required this.kind,
    required this.effect,
    required this.minor,
    required this.date,
    this.externalKeys = const [],
    this.entryKey,
    this.transactionKey,
    this.bankAmount,
    this.cashcavalAmount,
  });

  final BalanceCandidateKind kind;
  final double effect;
  // The effect in minor units.
  final int minor;
  final DateTime date;
  final List<String> externalKeys;
  final String? entryKey;
  // The transaction to mark paid.
  final String? transactionKey;
  final double? bankAmount;
  final double? cashcavalAmount;
}

enum BalanceCheckKind { ok, timing, difference, cantCheck }

class BalanceCheck {
  const BalanceCheck({
    required this.kind,
    this.basis,
    this.basisBalance,
    this.carried = false,
    this.rowsSince = 0,
    this.comparedAt,
    this.bank,
    this.cashcaval,
    this.anchor,
    this.explanations = const [],
    this.timingRows = const [],
    this.mayMissRows = false,
    this.unmatchedExternals = 0,
    this.unmatchedCashcaval = 0,
    this.cantCheckSince,
  });

  final BalanceCheckKind kind;
  // The balance the check started from. Null when the account has none.
  final BalanceRowInput? basis;
  final double? basisBalance;
  // Whether the basis was carried forward to now with the rows seen since.
  final bool carried;
  final int rowsSince;
  final DateTime? comparedAt;
  final double? bank;
  final double? cashcaval;
  // The last moment both sides agreed. Null when they haven't since Match from.
  final DateTime? anchor;
  // The smallest sets of candidates that explain the difference: one, several of the same size,
  // or none.
  final List<List<BalanceCandidate>> explanations;
  // Timing: the recent unlinked rows that make up the difference.
  final List<String> timingRows;
  // No complete source covers the days after the anchor.
  final bool mayMissRows;
  // The bank rows and Cashcaval entries after the anchor that nothing links.
  final int unmatchedExternals;
  final int unmatchedCashcaval;
  // Can't check: the first day no complete source covers. Null when there is no balance at all.
  final DateTime? cantCheckSince;

  double get difference => (bank ?? 0) - (cashcaval ?? 0);

  // The candidates of every explanation, each once, in the order found.
  List<BalanceCandidate> get explanationCandidates {
    List<BalanceCandidate> all = [];
    for (List<BalanceCandidate> set in explanations) {
      for (BalanceCandidate c in set) {
        if (!all.contains(c)) all.add(c);
      }
    }
    return all;
  }
}

// A statement's closing balance against Cashcaval on its last day (§7.5.3).
class StatementCheckpoint {
  const StatementCheckpoint({required this.row, required this.point, required this.agrees});
  final BalanceRowInput row;
  final BalancePoint point;
  final bool agrees;

  String? get importPk => row.key.startsWith(statementCheckpointPrefix)
      ? row.key.substring(statementCheckpointPrefix.length)
      : null;
}

// The key prefix of a statement's closing balance read from its import.
const String statementCheckpointPrefix = "import:";

int _priority(ExternalBalanceType type) => switch (type) {
      ExternalBalanceType.closingBooked || ExternalBalanceType.statementClosing => 0,
      ExternalBalanceType.reading => 1,
      ExternalBalanceType.interimAvailable || ExternalBalanceType.expected => 2,
      ExternalBalanceType.apiBalance => 3,
      ExternalBalanceType.appScreen => 4,
      ExternalBalanceType.other => 5,
    };

// The check of §7.5.2 over one account's inputs at `now`.
class BalanceReconciler {
  BalanceReconciler(this.input, {DateTime? now}) : now = now ?? DateTime.now() {
    _prepare();
  }

  final BalanceCheckInput input;
  final DateTime now;

  ShownBalance get shown => input.shown;

  late final double _scale = pow(10, input.decimals).toDouble();
  final List<CashcavalRowInput> _paid = [];
  final List<double> _paidSums = [];
  final Map<String, List<CashcavalRowInput>> _entries = {};
  final Map<String, List<ExternalRowInput>> _linked = {};

  void _prepare() {
    _paid.addAll(input.cashcaval.where((k) => k.paid));
    _paid.sort((a, b) => a.date.compareTo(b.date));
    double sum = 0;
    for (CashcavalRowInput k in _paid) {
      sum += k.amount;
      _paidSums.add(sum);
    }
    for (CashcavalRowInput k in input.cashcaval) {
      _entries.putIfAbsent(k.entryKey, () => []).add(k);
    }
    for (ExternalRowInput x in input.externals) {
      if (x.linkKey != null) _linked.putIfAbsent(x.linkKey!, () => []).add(x);
    }
  }

  int minorOf(double value) => (value * _scale).round();

  bool agrees(double a, double b) => minorOf(a - b) == 0;

  // K(t): the sum of the paid transactions dated up to `t`.
  double cashcavalAt(DateTime t) {
    int low = 0;
    int high = _paid.length;
    while (low < high) {
      int mid = (low + high) >> 1;
      if (_paid[mid].date.isAfter(t)) {
        high = mid;
      } else {
        low = mid + 1;
      }
    }
    return low == 0 ? 0 : _paidSums[low - 1];
  }

  // Returns the newest balance: on the newest day, a day balance first, then a reading, then the
  // bank connection's balances, then an API's, then an app scan's. On a card with two bank balances
  // of opposite sign, the negative one.
  BalanceRowInput? newestBalance() {
    if (input.balances.isEmpty) return null;
    DateTime lastDay = input.balances
        .map((b) => _day(b.referenceDate))
        .reduce((a, b) => a.isAfter(b) ? a : b);
    List<BalanceRowInput> sameDay = [
      for (BalanceRowInput b in input.balances)
        if (_day(b.referenceDate) == lastDay) b,
    ];
    sameDay.sort((a, b) {
      int byPriority = _priority(a.type).compareTo(_priority(b.type));
      if (byPriority != 0) return byPriority;
      if (input.card && _priority(a.type) == 2 && (a.amount < 0) != (b.amount < 0)) {
        return a.amount < 0 ? -1 : 1;
      }
      int byTime = b.time.compareTo(a.time);
      return byTime != 0 ? byTime : a.key.compareTo(b.key);
    });
    return sameDay.first;
  }

  // Whether a statement's closing leaves `x` for a later statement: it wasn't posted by the last
  // day, either because a later row posted it after that day or because its posting window runs
  // past that day.
  bool _waitingFor(BalanceRowInput statement, ExternalRowInput x) {
    DateTime end = _day(statement.referenceDate);
    if (_day(x.eventDate).isAfter(end)) return false;
    if (x.confirmed) {
      return x.bookingDate != null && _day(x.bookingDate!).isAfter(end);
    }
    return _addDays(_day(x.eventDate), input.postingDelay).isAfter(end);
  }

  // Whether `b` doesn't hold `x` yet although `x` happened by `b`'s time: a payment that waits for
  // a later statement, or a payment not booked by then when `b` holds booked payments only. A payment
  // that only notifications reported counts as booked once its posting delay has passed.
  bool _notYetIn(BalanceRowInput b, ExternalRowInput x) {
    if (!x.counts || x.eventDate.isAfter(b.time)) return false;
    if (b.type == ExternalBalanceType.statementClosing) return _waitingFor(b, x);
    if (shown.includesPending(b)) return false;
    if (x.onlyNotified) {
      return _addDays(_day(x.eventDate), input.postingDelay).isAfter(_day(b.time));
    }
    return x.pending ||
        (x.bookingDate != null && _day(x.bookingDate!).isAfter(_day(b.time)));
  }

  // The Cashcaval entries linked to payments that `b` doesn't hold yet, and those payments.
  (Set<String>, List<String>) _leftOutOf(BalanceRowInput b) {
    Set<String> entries = {};
    List<String> waiting = [];
    for (ExternalRowInput x in input.externals) {
      if (!_notYetIn(b, x)) continue;
      waiting.add(x.key);
      if (x.linkKey != null) entries.add(x.linkKey!);
    }
    return (entries, waiting);
  }

  double _entryTotal(String entryKey, DateTime until) {
    double total = 0;
    for (CashcavalRowInput k in _entries[entryKey] ?? const <CashcavalRowInput>[]) {
      if (k.paid && !k.date.isAfter(until)) total += k.amount;
    }
    return total;
  }

  // Compares `b` with Cashcaval at `b`'s time.
  BalancePoint pointAt(BalanceRowInput b) {
    var (entries, waiting) = _leftOutOf(b);
    double leftOut = 0;
    for (String entry in entries) {
      leftOut += _entryTotal(entry, b.time);
    }
    return BalancePoint(
      time: b.time,
      bank: shown.balanceOf(b),
      cashcaval: cashcavalAt(b.time) - leftOut,
      leftOut: leftOut,
      waiting: waiting,
    );
  }

  // The statement checkpoints, the latest first.
  List<StatementCheckpoint> statementCheckpoints() {
    List<BalanceRowInput> statements = [
      for (BalanceRowInput b in input.balances)
        if (b.type == ExternalBalanceType.statementClosing) b,
    ]..sort((a, b) => b.time.compareTo(a.time));
    List<StatementCheckpoint> checkpoints = [];
    for (BalanceRowInput row in statements) {
      BalancePoint point = pointAt(row);
      checkpoints.add(StatementCheckpoint(
        row: row,
        point: point,
        agrees: minorOf(point.difference) == 0,
      ));
    }
    return checkpoints;
  }

  // Runs the check from the newest balance, or from `basis`. With `atBasis` the check compares at
  // the basis's time only and never reports that it can't check, as the Record Balance sheet shows
  // a value before it is saved.
  BalanceCheck check({BalanceRowInput? basis, bool atBasis = false}) {
    BalanceRowInput? b = basis ?? newestBalance();
    if (b == null) return const BalanceCheck(kind: BalanceCheckKind.cantCheck);
    DateTime t = b.time;
    bool carried = !atBasis &&
        (b.type == ExternalBalanceType.reading || periodsCover(input.periods, t, now));
    DateTime comparedAt = carried ? now : t;
    BalancePoint at = pointAt(b);
    double bank;
    double cashcaval;
    int rowsSince = 0;
    if (carried) {
      bank = at.bank;
      for (ExternalRowInput x in input.externals) {
        if (!x.counts) continue;
        if (x.eventDate.isAfter(t)) {
          bank += x.amount!;
          rowsSince++;
        } else if (_notYetIn(b, x)) {
          bank += x.amount!;
        }
      }
      cashcaval = cashcavalAt(now);
    } else {
      bank = at.bank;
      cashcaval = at.cashcaval;
    }
    BalanceCheck result(BalanceCheckKind kind, {
      DateTime? anchor,
      List<List<BalanceCandidate>> explanations = const [],
      List<String> timingRows = const [],
      bool mayMissRows = false,
      int unmatchedExternals = 0,
      int unmatchedCashcaval = 0,
      DateTime? cantCheckSince,
    }) =>
        BalanceCheck(
          kind: kind,
          basis: b,
          basisBalance: at.bank,
          carried: carried,
          rowsSince: rowsSince,
          comparedAt: comparedAt,
          bank: bank,
          cashcaval: cashcaval,
          anchor: anchor,
          explanations: explanations,
          timingRows: timingRows,
          mayMissRows: mayMissRows,
          unmatchedExternals: unmatchedExternals,
          unmatchedCashcaval: unmatchedCashcaval,
          cantCheckSince: cantCheckSince,
        );

    if (!atBasis && !carried && now.difference(t) > balanceRecentWindow) {
      return result(BalanceCheckKind.cantCheck, cantCheckSince: _day(t));
    }
    double d0 = bank - cashcaval;
    int target = minorOf(d0);
    if (target == 0) return result(BalanceCheckKind.ok);

    bool counted(ExternalRowInput x) =>
        x.counts && !x.eventDate.isAfter(comparedAt) && (carried || !_notYetIn(b, x));

    // Timing: the recent bank rows that nothing links make up the whole difference.
    DateTime recentFrom = comparedAt.subtract(balanceRecentWindow);
    DateTime firstDay = _day(input.matchFrom);
    List<ExternalRowInput> recent = [
      for (ExternalRowInput x in input.externals)
        if (x.linkKey == null &&
            counted(x) &&
            x.eventDate.isAfter(recentFrom) &&
            !x.eventDate.isBefore(firstDay))
          x,
    ];
    if (recent.isNotEmpty &&
        minorOf(recent.fold<double>(0, (sum, x) => sum + x.amount!)) == target) {
      return result(BalanceCheckKind.timing, timingRows: [for (ExternalRowInput x in recent) x.key]);
    }

    DateTime? anchor = _anchor(b, at, comparedAt);
    bool inWindow(DateTime d) =>
        !d.isBefore(firstDay) &&
        !d.isAfter(comparedAt) &&
        (anchor == null || d.isAfter(anchor));
    Set<String> leftOutEntries = carried ? const {} : _leftOutOf(b).$1;
    List<BalanceCandidate> candidates = _candidates(
      counted: counted,
      inWindow: inWindow,
      until: comparedAt,
      leftOutEntries: leftOutEntries,
    );
    int unmatchedExternals =
        candidates.where((c) => c.kind == BalanceCandidateKind.missingInCashcaval).length;
    int unmatchedCashcaval =
        candidates.where((c) => c.kind == BalanceCandidateKind.notAtBank).length;
    candidates.sort((a, b) {
      int byDistance = comparedAt
          .difference(a.date)
          .abs()
          .compareTo(comparedAt.difference(b.date).abs());
      return byDistance;
    });
    if (candidates.length > balanceCandidateLimit) {
      candidates = candidates.sublist(0, balanceCandidateLimit);
    }
    List<List<int>> sets = smallestExplanations(
      [for (BalanceCandidate c in candidates) c.minor],
      target,
      limit: balanceListedExplanations + 1,
    );
    if (sets.length > balanceListedExplanations) sets = [];
    DateTime coveredFrom = anchor == null
        ? firstDay
        : _day(anchor.add(const Duration(milliseconds: 1)));
    return result(
      BalanceCheckKind.difference,
      anchor: anchor,
      explanations: [
        for (List<int> set in sets) [for (int i in set) candidates[i]],
      ],
      mayMissRows: !periodsCover(input.periods, coveredFrom, comparedAt),
      unmatchedExternals: unmatchedExternals,
      unmatchedCashcaval: unmatchedCashcaval,
    );
  }

  // Returns the last moment both sides agreed, up to `until`: `b`'s own time, a day found walking
  // back from it to Match from, or another balance that agreed with Cashcaval at its own time.
  DateTime? _anchor(BalanceRowInput b, BalancePoint at, DateTime until) {
    DateTime t = b.time;
    DateTime? found;
    if (minorOf(at.difference) == 0) {
      found = t;
    } else {
      found = _walkBack(b, at);
    }
    for (BalanceRowInput r in input.balances) {
      if (r.key == b.key || r.time.isAfter(until)) continue;
      if (found != null && !r.time.isAfter(found)) continue;
      if (minorOf(pointAt(r).difference) == 0) found = r.time;
    }
    return found;
  }

  // Walks back day by day from the day before `b`'s, taking out of `b` the payments it holds that
  // were posted after each day, and returns the end of the latest day on which both sides agree.
  DateTime? _walkBack(BalanceRowInput b, BalancePoint at) {
    bool byEvent = shown.includesPending(b);
    DateTime posted(ExternalRowInput x) => byEvent ? x.eventDate : (x.bookingDate ?? x.eventDate);
    List<ExternalRowInput> held = [
      for (ExternalRowInput x in input.externals)
        if (x.counts && !x.eventDate.isAfter(b.time) && !_notYetIn(b, x)) x,
    ]..sort((x, y) => posted(y).compareTo(posted(x)));
    var (entries, _) = _leftOutOf(b);
    List<CashcavalRowInput> leftOutRows = [
      for (String entry in entries)
        for (CashcavalRowInput k in _entries[entry] ?? const <CashcavalRowInput>[])
          if (k.paid) k,
    ]..sort((x, y) => x.date.compareTo(y.date));
    DateTime stop = _day(input.matchFrom);
    DateTime day = _addDays(_day(b.time), -1);
    double removed = 0;
    int next = 0;
    while (!day.isBefore(stop)) {
      DateTime end = endOfDay(day);
      while (next < held.length && posted(held[next]).isAfter(end)) {
        removed += held[next].amount!;
        next++;
      }
      double leftOut = 0;
      for (CashcavalRowInput k in leftOutRows) {
        if (k.date.isAfter(end)) break;
        leftOut += k.amount;
      }
      if (minorOf((at.bank - removed) - (cashcavalAt(end) - leftOut)) == 0) return end;
      day = _addDays(day, -1);
    }
    return null;
  }

  List<BalanceCandidate> _candidates({
    required bool Function(ExternalRowInput x) counted,
    required bool Function(DateTime d) inWindow,
    required DateTime until,
    required Set<String> leftOutEntries,
  }) {
    List<BalanceCandidate> found = [];
    for (ExternalRowInput x in input.externals) {
      if (x.linkKey != null || !counted(x) || !inWindow(x.eventDate)) continue;
      found.add(BalanceCandidate(
        kind: BalanceCandidateKind.missingInCashcaval,
        effect: x.amount!,
        minor: minorOf(x.amount!),
        date: x.eventDate,
        externalKeys: [x.key],
        bankAmount: x.amount,
      ));
    }
    _entries.forEach((entryKey, rows) {
      List<ExternalRowInput>? links = _linked[entryKey];
      if (links != null) return;
      List<CashcavalRowInput> paid = [
        for (CashcavalRowInput k in rows)
          if (k.paid && !k.date.isAfter(until)) k,
      ];
      if (paid.isNotEmpty && paid.any((k) => inWindow(k.date))) {
        double total = paid.fold(0, (sum, k) => sum + k.amount);
        if (minorOf(total) != 0) {
          found.add(BalanceCandidate(
            kind: BalanceCandidateKind.notAtBank,
            effect: -total,
            minor: -minorOf(total),
            date: paid.map((k) => k.date).reduce((a, b) => a.isAfter(b) ? a : b),
            entryKey: entryKey,
            cashcavalAmount: total,
          ));
        }
      }
      for (CashcavalRowInput k in rows) {
        if (k.paid || !k.recurring || k.skipPaid) continue;
        if (!k.date.isBefore(now) || !inWindow(k.date)) continue;
        found.add(BalanceCandidate(
          kind: BalanceCandidateKind.unpaid,
          effect: k.amount,
          minor: minorOf(k.amount),
          date: k.date,
          entryKey: entryKey,
          transactionKey: k.key,
          cashcavalAmount: k.amount,
        ));
      }
    });
    _linked.forEach((entryKey, links) {
      if (leftOutEntries.contains(entryKey)) return;
      List<ExternalRowInput> xs = [for (ExternalRowInput x in links) if (counted(x)) x];
      List<CashcavalRowInput> rows = [
        for (CashcavalRowInput k in _entries[entryKey] ?? const <CashcavalRowInput>[])
          if (k.paid && !k.date.isAfter(until)) k,
      ];
      List<DateTime> dates = [
        for (ExternalRowInput x in xs) x.eventDate,
        for (CashcavalRowInput k in rows) k.date,
      ];
      if (!dates.any(inWindow)) return;
      double bankAmount = xs.fold(0, (sum, x) => sum + x.amount!);
      double cashcavalAmount = rows.fold(0, (sum, k) => sum + k.amount);
      int minor = minorOf(bankAmount) - minorOf(cashcavalAmount);
      if (minor == 0) return;
      // A bank row linked to a recurring entry that isn't marked paid: marking it paid.
      CashcavalRowInput? unpaid = rows.isNotEmpty
          ? null
          : (_entries[entryKey] ?? const <CashcavalRowInput>[])
              .where((k) => !k.paid && k.recurring && !k.skipPaid)
              .firstOrNull;
      found.add(BalanceCandidate(
        kind: unpaid != null ? BalanceCandidateKind.unpaid : BalanceCandidateKind.amountDiffers,
        transactionKey: unpaid?.key,
        effect: bankAmount - cashcavalAmount,
        minor: minor,
        date: dates.reduce((a, b) => a.isAfter(b) ? a : b),
        externalKeys: [for (ExternalRowInput x in xs) x.key],
        entryKey: entryKey,
        bankAmount: bankAmount,
        cashcavalAmount: cashcavalAmount,
      ));
    });
    return found;
  }
}

// Returns the smallest sets of up to four of `effects` (in minor units) that sum to `target`, as
// sorted index lists: every set of the smallest size found, up to the set limit, or none. Sizes 1
// and 2 are searched directly; sizes 3 and 4 by meet-in-the-middle over the sums of pairs.
List<List<int>> smallestExplanations(
  List<int> effects,
  int target, {
  int limit = balanceExplanationSetLimit,
}) {
  int n = effects.length;
  List<List<int>> sets = [];
  for (int i = 0; i < n && sets.length < limit; i++) {
    if (effects[i] == target) sets.add([i]);
  }
  if (sets.isNotEmpty) return sets;

  Map<int, List<int>> byEffect = {};
  for (int i = 0; i < n; i++) {
    byEffect.putIfAbsent(effects[i], () => []).add(i);
  }
  for (int i = 0; i < n && sets.length < limit; i++) {
    for (int j in byEffect[target - effects[i]] ?? const <int>[]) {
      if (j <= i) continue;
      sets.add([i, j]);
      if (sets.length >= limit) break;
    }
  }
  if (sets.isNotEmpty) return sets;

  // Every pair (i, j) with i < j, keyed by its sum. A set {a < b < c} is found once, as the pair
  // (a, b) and c; a set {a < b < c < d} once, as the pairs (a, b) and (c, d).
  Map<int, List<(int, int)>> pairs = {};
  for (int i = 0; i < n; i++) {
    for (int j = i + 1; j < n; j++) {
      pairs.putIfAbsent(effects[i] + effects[j], () => []).add((i, j));
    }
  }
  for (int k = 0; k < n && sets.length < limit; k++) {
    for ((int, int) pair in pairs[target - effects[k]] ?? const <(int, int)>[]) {
      if (pair.$2 >= k) continue;
      sets.add([pair.$1, pair.$2, k]);
      if (sets.length >= limit) break;
    }
  }
  if (sets.isNotEmpty) return sets;

  outer:
  for (MapEntry<int, List<(int, int)>> first in pairs.entries) {
    List<(int, int)>? seconds = pairs[target - first.key];
    if (seconds == null) continue;
    for ((int, int) a in first.value) {
      for ((int, int) b in seconds) {
        if (b.$1 <= a.$2) continue;
        sets.add([a.$1, a.$2, b.$1, b.$2]);
        if (sets.length >= limit) break outer;
      }
    }
  }
  return sets;
}

// Loading

// What the balance screens read about one account: the inputs, the check, the statement
// checkpoints, and the rows behind them by key for names and actions.
class BalanceCheckData {
  BalanceCheckData({
    required this.account,
    required this.input,
    required this.now,
    required this.linkState,
    required this.balanceRows,
    required this.statementImports,
    required this.cashcavalTransactions,
    required this.entryNames,
    required this.sourceKinds,
    required this.offsets,
  });

  final ExternalAccount account;
  final BalanceCheckInput input;
  final DateTime now;
  final AccountLinkState linkState;
  // The stored balances by key.
  final Map<String, ExternalBalance> balanceRows;
  // The statement imports whose closing balances are checkpoints, by checkpoint key.
  final Map<String, ExternalImport> statementImports;
  // The linked account's transactions by key.
  final Map<String, Transaction> cashcavalTransactions;
  // The name of each Cashcaval entry, by stored ref.
  final Map<String, String> entryNames;
  // The kind of each source, by key.
  final Map<String, ExternalSourceKind> sourceKinds;
  // The limit history, the newest first.
  final List<ExternalBalanceOffset> offsets;

  late final BalanceReconciler reconciler = BalanceReconciler(input, now: now);
  late final BalanceCheck check = reconciler.check();
  late final List<StatementCheckpoint> checkpoints = reconciler.statementCheckpoints();

  ExternalTransaction? external(String key) => linkState.transactions[key];

  // The kind of source that reported a balance, or null for a reading.
  ExternalSourceKind? sourceKindOf(BalanceRowInput row) {
    ExternalImport? import = statementImports[row.key];
    if (import != null) return sourceKinds[import.externalSourceFk];
    String? sourcePk = balanceRows[row.key]?.externalSourceFk;
    return sourcePk == null ? null : sourceKinds[sourcePk];
  }
}

const Set<TransactionSpecialType> _recurringTypes = {
  TransactionSpecialType.upcoming,
  TransactionSpecialType.subscription,
  TransactionSpecialType.repetitive,
};

// Returns the closing balances of the account's applied, complete statement imports as balance
// rows, keyed "import:<pk>". A statement whose closing a source already stored as a balance of the
// same day is left out.
List<(BalanceRowInput, ExternalImport)> statementClosingRows(
  List<ExternalImport> imports,
  Map<String, ExternalSourceKind> sourceKinds,
  List<ExternalBalance> stored,
) {
  Set<String> storedDays = {
    for (ExternalBalance b in stored)
      if (b.type == ExternalBalanceType.statementClosing)
        "${b.externalSourceFk}|${_day(b.referenceDate)}",
  };
  return [
    for (ExternalImport i in imports)
      if (i.status == ExternalImportStatus.applied &&
          i.complete &&
          i.closingBalance != null &&
          sourceKinds[i.externalSourceFk] == ExternalSourceKind.statement &&
          !storedDays.contains("${i.externalSourceFk}|${_day(i.periodEnd)}"))
        (
          BalanceRowInput(
            key: statementCheckpointPrefix + i.externalImportPk,
            type: ExternalBalanceType.statementClosing,
            amount: i.closingBalance!,
            referenceDate: _day(i.periodEnd),
            periodStart: _day(i.periodStart),
          ),
          i,
        ),
  ];
}

// Reads the account's balances, offsets, external transactions with their links, and the linked
// account's transactions, and builds the check's inputs.
Future<BalanceCheckData> loadBalanceCheck(
  FinanceDatabase db,
  ExternalAccount account, {
  DateTime? now,
  AccountLinkState? linkState,
}) async {
  String accountPk = account.externalAccountPk;
  AccountLinkState state = linkState ?? await loadLinkState(db, account);
  List<ExternalBalance> stored = await (db.select(db.externalBalances)
        ..where((b) => b.externalAccountFk.equals(accountPk)))
      .get();
  List<ExternalBalanceOffset> offsets = await (db.select(db.externalBalanceOffsets)
        ..where((o) => o.externalAccountFk.equals(accountPk))
        ..orderBy([(o) => OrderingTerm.desc(o.effectiveFrom)]))
      .get();
  Map<String, ExternalSourceKind> sourceKinds = {
    for (ExternalSource s in await db.externalAccountsDao.getSources(accountPk))
      s.externalSourcePk: s.kind,
  };
  List<ExternalImport> imports = await (db.select(db.externalImports)
        ..where((i) =>
            i.externalAccountFk.equals(accountPk) &
            i.status.equalsValue(ExternalImportStatus.applied)))
      .get();
  List<(BalanceRowInput, ExternalImport)> closings =
      statementClosingRows(imports, sourceKinds, stored);
  TransactionWallet? wallet = await (db.select(db.wallets)
        ..where((w) => w.walletPk.equals(account.walletFk)))
      .getSingleOrNull();
  List<Transaction> transactions = await (db.select(db.transactions)
        ..where((t) => t.walletFk.equals(account.walletFk)))
      .get();
  List<CompletePeriod> periods = await completePeriodsOf(db, accountPk);

  Map<String, String> entryNames = await _entryNames(db, transactions);
  List<ExternalRowInput> externals = [
    for (ExternalTransaction x in state.transactions.values)
      ExternalRowInput(
        key: x.externalTransactionPk,
        amount: x.amount,
        eventDate: x.eventDate,
        bookingDate: x.bookingDate,
        status: x.status,
        confirmed: confirmedByCompleteSource(x),
        onlyNotified: seenOnlyByNotifications(x),
        linkKey: state.links[x.externalTransactionPk]?.key,
      ),
  ];
  BalanceCheckInput input = BalanceCheckInput(
    shown: ShownBalance(
      mode: account.shownBalanceMode,
      appliesTo: account.offsetAppliesTo,
      includesPendingSetting: account.shownIncludesPending,
      offsets: [for (ExternalBalanceOffset o in offsets) BalanceOffsetInput(o.effectiveFrom, o.amount)],
    ),
    matchFrom: account.matchFrom,
    decimals: wallet?.decimals ?? 2,
    card: account.kind == ExternalAccountKind.card,
    balances: [
      for (ExternalBalance b in stored)
        BalanceRowInput(
          key: b.externalBalancePk,
          type: b.type,
          amount: b.amount,
          referenceDate: b.referenceDate,
          enteredByUser: b.enteredByUser,
        ),
      for ((BalanceRowInput, ExternalImport) c in closings) c.$1,
    ],
    externals: externals,
    cashcaval: [
      for (Transaction t in transactions)
        CashcavalRowInput(
          key: t.transactionPk,
          entryKey: entryKey(entryRefOf(t)),
          amount: t.amount,
          date: t.dateCreated,
          paid: t.paid,
          recurring: _recurringTypes.contains(t.type),
          skipPaid: t.skipPaid,
        ),
    ],
    periods: periods,
    postingDelay: state.postingDelay,
  );
  return BalanceCheckData(
    account: account,
    input: input,
    now: now ?? DateTime.now(),
    linkState: state,
    balanceRows: {for (ExternalBalance b in stored) b.externalBalancePk: b},
    statementImports: {for ((BalanceRowInput, ExternalImport) c in closings) c.$1.key: c.$2},
    cashcavalTransactions: {for (Transaction t in transactions) t.transactionPk: t},
    entryNames: entryNames,
    sourceKinds: sourceKinds,
    offsets: offsets,
  );
}

// Returns the name of each entry of `transactions`: a composite's name, else the transaction's
// title, else its category's name.
Future<Map<String, String>> _entryNames(
  FinanceDatabase db,
  List<Transaction> transactions,
) async {
  Set<String> compositePks = {
    for (Transaction t in transactions)
      if (t.compositeFk != null) t.compositeFk!,
  };
  Map<String, String> compositeNames = {
    if (compositePks.isNotEmpty)
      for (CompositeTransaction c in await (db.select(db.compositeTransactions)
            ..where((c) => c.compositePk.isIn(compositePks)))
          .get())
        c.compositePk: c.name,
  };
  Set<String> untitled = {
    for (Transaction t in transactions)
      if (t.compositeFk == null && t.name.trim().isEmpty) t.categoryFk,
  };
  Map<String, String> categoryNames = {
    if (untitled.isNotEmpty)
      for (TransactionCategory c in await (db.select(db.categories)
            ..where((c) => c.categoryPk.isIn(untitled)))
          .get())
        c.categoryPk: c.name,
  };
  return {
    for (Transaction t in transactions)
      entryKey(entryRefOf(t)): t.compositeFk != null
          ? (compositeNames[t.compositeFk!] ?? t.name)
          : (t.name.trim().isNotEmpty ? t.name.trim() : (categoryNames[t.categoryFk] ?? "")),
  };
}

// Emits the account's balance check, again whenever a table it reads changes, and null once the
// account is unlinked.
Stream<BalanceCheckData?> watchBalanceCheck(FinanceDatabase db, String accountPk) {
  return db
      .customSelect(
        "SELECT 1",
        readsFrom: {
          db.externalAccounts,
          db.externalSources,
          db.externalImports,
          db.externalSourceRows,
          db.externalTransactions,
          db.externalMatches,
          db.externalMatchDecisions,
          db.externalBalances,
          db.externalBalanceOffsets,
          db.transactions,
          db.compositeTransactions,
          db.wallets,
        },
      )
      .watch()
      .asyncMap((_) async {
    ExternalAccount? account = await db.externalAccountsDao.getAccount(accountPk);
    if (account == null) return null;
    return loadBalanceCheck(db, account);
  });
}
