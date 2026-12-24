import 'package:budget/database/tables.dart' show ExternalBalanceType, ExternalShownBalanceMode;
import 'package:budget/struct/external/merge.dart' show softAmountTolerance;
import 'package:budget/struct/external/reconcile.dart';

// The balance lines of an external account (docs/features/external-accounts.md §7.9): each balance
// checked against the external transactions since the balance before it, and the two sums of the balance
// card that come from them. Works on the check's plain inputs and never reads the database.

// The most rows that a line moves to its other side to match, and how many it looks at.
const int balanceLineMoves = 3;
const int balanceLineMovable = 12;

// How a line compares with the line before it.
enum BalanceLineStatus {
  matches,
  differs,
  // Nothing checks it: the first line from Match from on, or a line whose transactions have no known
  // amount in the account's currency.
  unchecked,
  // Dated before Match from.
  before,
}

// One balance among the external transactions.
class BalanceLine {
  const BalanceLine({
    required this.row,
    required this.balance,
    required this.status,
    this.previous,
    this.gap = 0,
    this.rows = const [],
    this.released = const {},
    this.moved = const [],
    this.estimated = false,
    this.withoutAmount = 0,
  });

  final BalanceRowInput row;
  // The balance it stands for, with the offset of its day taken out.
  final double balance;
  final BalanceLineStatus status;
  // The line it is checked against. Null for the first one, and for the first one from Match from on.
  final BalanceLine? previous;
  // What its transactions add up to minus what the balance moved. Within the tolerance of estimated
  // amounts it can be other than 0 while the line matches.
  final double gap;
  // The external transactions that count between the two lines, the oldest first.
  final List<ExternalRowInput> rows;
  // The keys of those that the line before held and this one doesn't, such as the payments that a
  // statement leaves for the next one.
  final Set<String> released;
  // Those that count on the other side of the line than their date says, because the bank gave no
  // time or only a booking date.
  final List<ExternalRowInput> moved;
  // Whether an amount among `rows` is converted at the day's rate.
  final bool estimated;
  // How many of `rows` have no amount in the account's currency.
  final int withoutAmount;

  DateTime get time => row.time;

  // What a row adds on the way from the line before to this one.
  double effectOf(ExternalRowInput x) =>
      released.contains(x.key) ? -(x.sumAmount ?? 0) : x.sumAmount ?? 0;

  // What the line before and the rows add up to. Equals `balance` when the line matches.
  double get addedUp => balance + gap;
}

// The lines of an account and what they add up to.
class BalanceLines {
  const BalanceLines({
    this.lines = const [],
    this.expected,
    this.expectedEstimated = false,
    this.expectedTolerance = 0,
    this.since = const [],
    required this.transactions,
    this.transactionsEstimated = false,
    this.offBy = 0,
  });

  // The oldest first.
  final List<BalanceLine> lines;
  // The last line's balance and the external transactions it doesn't hold. Null without a balance.
  final double? expected;
  final bool expectedEstimated;
  // How far `expected` may be off because of estimated amounts.
  final double expectedTolerance;
  // The external transactions that the last line doesn't hold, the oldest first.
  final List<ExternalRowInput> since;
  // The balance on Match from and the external transactions since.
  final double transactions;
  final bool transactionsEstimated;
  // How far `transactions` is off because of the lines that don't match. 0 when they cancel out.
  final double offBy;

  BalanceLine? get last => lines.lastOrNull;

  // The lines that don't match, the oldest first.
  Iterable<BalanceLine> get differing =>
      lines.where((line) => line.status == BalanceLineStatus.differs);
}

// What may explain a line that doesn't match, when one change explains the whole gap.
enum BalanceLineCauseKind {
  // One of its rows is extra: it never happened, or is there twice.
  extraRow,
  // The balance itself is wrong, because the next line is off by as much the other way.
  mistyped,
  // The amount that the bank's app adds, such as the credit limit, changed.
  offsetChanged,
}

class BalanceLineCause {
  const BalanceLineCause(this.kind, {this.row, this.twice = false});
  final BalanceLineCauseKind kind;
  final ExternalRowInput? row;
  // Whether the line has another row of the same amount and day as `row`.
  final bool twice;
}

// Returns the most likely cause of a line that doesn't match, or null when no single change explains it.
// `confirmed` tells whether the bank or a statement reported a row: one that did is the last to be taken
// for an extra one.
BalanceLineCause? balanceLineCause(
  BalanceReconciler reconciler,
  BalanceLine line, {
  required bool Function(String key) confirmed,
}) {
  if (line.status != BalanceLineStatus.differs) return null;
  int gap = reconciler.minorOf(line.gap);
  List<(int, ExternalRowInput, bool)> extra = [
    for (ExternalRowInput x in line.rows.reversed)
      if (!line.released.contains(x.key) && reconciler.minorOf(x.sumAmount ?? 0) == gap)
        () {
          bool twice = line.rows.any((other) =>
              other.key != x.key &&
              reconciler.minorOf(other.sumAmount ?? 0) == gap &&
              dayNumber(other.eventDate) == dayNumber(x.eventDate));
          return ((confirmed(x.key) ? 2 : 0) + (twice ? 0 : 1), x, twice);
        }(),
  ];
  if (extra.isNotEmpty) {
    (int, ExternalRowInput, bool) best = extra.reduce((a, b) => b.$1 < a.$1 ? b : a);
    return BalanceLineCause(BalanceLineCauseKind.extraRow, row: best.$2, twice: best.$3);
  }
  List<BalanceLine> lines = reconciler.lines.lines;
  int at = lines.indexWhere((other) => other.row.key == line.row.key);
  BalanceLine? next = at >= 0 && at + 1 < lines.length ? lines[at + 1] : null;
  if (line.row.enteredByUser &&
      next?.status == BalanceLineStatus.differs &&
      reconciler.minorOf(next!.gap) == -gap) {
    return const BalanceLineCause(BalanceLineCauseKind.mistyped);
  }
  ShownBalance shown = reconciler.shown;
  if (shown.isShownType(line.row.type) &&
      shown.mode != ExternalShownBalanceMode.balance &&
      gap % reconciler.minorOf(100) == 0) {
    return const BalanceLineCause(BalanceLineCauseKind.offsetChanged);
  }
  return null;
}

// Builds the lines from the reconciler's balances and external transactions.
BalanceLines balanceLinesOf(BalanceReconciler reconciler) => _LineBuilder(reconciler).build();

// A line while the builder works: its balance, with what the comparisons ask about it worked out once, and
// which rows were put on the other side of it.
class _Line {
  _Line(this.row, ShownBalance shown)
      : time = row.time,
        day = dayNumber(row.time),
        wholeDay = row.wholeDay,
        includesPending = shown.includesPending(row);

  final BalanceRowInput row;
  final DateTime time;
  final int day;
  final bool wholeDay;
  final bool includesPending;
  bool get statement => row.type == ExternalBalanceType.statementClosing;
  // Whether it holds every row of the days before it: a statement and a balance of booked payments leave
  // some for later.
  bool get holdsAllBefore => includesPending && !statement;
  // Whether it holds a row, for the rows that were moved.
  final Map<int, bool> moved = {};
}

class _LineBuilder {
  _LineBuilder(this.reconciler)
      : rows = [
          for (ExternalRowInput x in reconciler.input.externals)
            if (!x.voided) x,
        ]..sort((a, b) {
            int byDate = a.eventDate.compareTo(b.eventDate);
            return byDate != 0 ? byDate : a.key.compareTo(b.key);
          });

  // The days before a balance on which a row that isn't in it yet may lie. Older ones are listed in
  // `slow`.
  static const int _usualPosting = 45;

  final BalanceReconciler reconciler;
  // The external transactions, the oldest first, and the day of each.
  final List<ExternalRowInput> rows;
  late final List<int> days = [for (ExternalRowInput x in rows) dayNumber(x.eventDate)];
  late final List<int?> bookingDays = [
    for (ExternalRowInput x in rows) x.bookingDate == null ? null : dayNumber(x.bookingDate!),
  ];
  final List<_Line> kept = [];
  // The kept line from which on a row dated later counts as held, because a line took it in.
  final Map<int, int> heldFrom = {};

  BalanceCheckInput get input => reconciler.input;
  late final DateTime start = dayOfTime(input.matchFrom);
  late final int startDay = dayNumber(input.matchFrom);

  // The rows that a balance long after them may not hold: pending ones, and those booked late.
  late final List<int> slow = [
    for (int i = 0; i < rows.length; i++)
      if (rows[i].pending ||
          (bookingDays[i] != null && bookingDays[i]! - days[i] > _usualPosting))
        i,
  ];

  int minorOf(ExternalRowInput x) => reconciler.minorOf(x.sumAmount ?? 0);
  int toleranceOf(ExternalRowInput x) =>
      x.estimated ? (minorOf(x).abs() * softAmountTolerance).floor() : 0;

  // Whether a line holds a row as far as the data says, and whether the data can't tell for sure.
  (bool, bool) _side(_Line line, int row) {
    ExternalRowInput x = rows[row];
    int later = days[row] - line.day;
    if (later > 0) {
      return (
        false,
        x.dateFromBooking && later <= input.postingDelay && line.includesPending,
      );
    }
    bool notBooked = reconciler.notBookedOn(
      line.day,
      statement: line.statement,
      includesPending: line.includesPending,
      x: x,
      eventDay: days[row],
      bookingDay: bookingDays[row],
    );
    if (notBooked) return (false, false);
    if (later < 0 || isDayBalance(line.row.type)) return (true, false);
    if (line.wholeDay || !x.timeKnown) return (true, true);
    return (!x.eventDate.isAfter(line.time), false);
  }

  bool _holds(int line, int row) =>
      kept[line].moved[row] ??
      ((heldFrom[row] ?? kept.length) <= line || _side(kept[line], row).$1);

  bool _unsure(int line, int row) => _side(kept[line], row).$2;

  // Whether a row lies before Match from.
  bool _beforeStart(int row) => days[row] < startDay;

  // The index of the first row dated from `day` on.
  int _firstFrom(int day) {
    int low = 0;
    int high = rows.length;
    while (low < high) {
      int mid = (low + high) >> 1;
      if (days[mid] < day) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low;
  }

  // The rows whose side can differ between a balance of the day `from` and one of the day `to`, by
  // index. Every other row is held by both, or by neither. `complete` balances hold every row of the days
  // before `from`.
  List<int> _around(int from, int? to, {required bool complete}) {
    int first = _firstFrom(complete ? from : from - _usualPosting);
    int end = to == null ? rows.length : _firstFrom(to + input.postingDelay + 1);
    return [
      if (!complete)
        for (int i in slow)
          if (i < first) i,
      for (int i = first; i < end; i++) i,
    ];
  }

  // The same between a line and the one before it.
  List<int> _aroundLine(int at) => _around(
        kept[at - 1].day,
        kept[at].day,
        complete: kept[at - 1].holdsAllBefore && kept[at].holdsAllBefore,
      );

  // The balances that can get a line, the oldest first: every one the user typed, and of those that
  // sources reported, one per day. A reading replaces a reported balance of the same moment.
  List<_Line> _candidates() {
    Map<int, _Line> reported = {};
    List<_Line> typed = [];
    for (BalanceRowInput b in input.balances) {
      _Line line = _Line(b, input.shown);
      if (b.enteredByUser) {
        typed.add(line);
        continue;
      }
      _Line? other = reported[line.day];
      if (other == null || reconciler.compareOfDay(b, other.row) < 0) reported[line.day] = line;
    }
    Set<DateTime> typedAt = {for (_Line line in typed) line.time};
    return [
      ...typed,
      for (_Line line in reported.values)
        if (!typedAt.contains(line.time)) line,
    ]..sort((a, b) {
        int byTime = a.time.compareTo(b.time);
        return byTime != 0 ? byTime : a.row.key.compareTo(b.row.key);
      });
  }

  // Moves unsure rows of the line `at` to the other side when that makes it match: one, then two, then
  // three at a time, the nearest to the line's time first. Returns the gap left.
  int _move(int at, int gap, int tolerance) {
    DateTime time = kept[at].time;
    List<int> movable = [
      for (int i in _aroundLine(at))
        if (!_holds(at - 1, i) && _unsure(at, i) && rows[i].sumAmount != null) i,
    ]..sort((a, b) {
        int byDistance = rows[a]
            .eventDate
            .difference(time)
            .abs()
            .compareTo(rows[b].eventDate.difference(time).abs());
        return byDistance != 0 ? byDistance : rows[a].key.compareTo(rows[b].key);
      });
    if (movable.length > balanceLineMovable) movable = movable.sublist(0, balanceLineMovable);
    // What moving each row adds to the gap, and to what estimated amounts may hide.
    List<int> effects = [
      for (int i in movable) _holds(at, i) ? -minorOf(rows[i]) : minorOf(rows[i]),
    ];
    List<int> loosens = [
      for (int i in movable) _holds(at, i) ? -toleranceOf(rows[i]) : toleranceOf(rows[i]),
    ];
    List<int>? find(int size, int from, int gap, int tolerance) {
      if (size == 0) return gap.abs() <= tolerance ? [] : null;
      for (int i = from; i <= movable.length - size; i++) {
        List<int>? rest = find(size - 1, i + 1, gap + effects[i], tolerance + loosens[i]);
        if (rest != null) return [i, ...rest];
      }
      return null;
    }

    for (int size = 1; size <= balanceLineMoves; size++) {
      List<int>? found = find(size, 0, gap, tolerance);
      if (found == null) continue;
      for (int i in found) {
        int row = movable[i];
        bool holds = !_holds(at, row);
        kept[at].moved[row] = holds;
        if (holds) heldFrom[row] = at;
        gap += effects[i];
      }
      return gap;
    }
    return gap;
  }

  // The rows that exactly one of the two sides holds, the oldest first. The other side of the first
  // line is Match from.
  List<int> _between(int at, {required bool fromStart}) => [
        for (int i in fromStart
            ? _around(startDay, kept[at].day, complete: kept[at].holdsAllBefore)
            : _aroundLine(at))
          if (_holds(at, i) != (fromStart ? _beforeStart(i) : _holds(at - 1, i))) i,
      ];

  BalanceLines build() {
    List<_Line> candidates = _candidates();
    List<BalanceLine> lines = [];
    for (int c = 0; c < candidates.length; c++) {
      BalanceRowInput b = candidates[c].row;
      double balance = input.shown.balanceOf(b);
      bool before = candidates[c].time.isBefore(start);
      int at = kept.length;
      kept.add(candidates[c]);
      BalanceLine? previous = lines.lastOrNull;
      bool first = previous == null || (!before && previous.status == BalanceLineStatus.before);
      int gap = 0;
      List<int> between = before && first ? const [] : _between(at, fromStart: first);
      if (!first) {
        int moved = reconciler.minorOf(balance) - reconciler.minorOf(previous.balance);
        int sum = 0;
        int tolerance = 0;
        for (int i in between) {
          sum += _holds(at, i) ? minorOf(rows[i]) : -minorOf(rows[i]);
          tolerance += toleranceOf(rows[i]);
        }
        gap = sum - moved;
        if (gap.abs() > tolerance && between.every((i) => rows[i].sumAmount != null)) {
          gap = _move(at, gap, tolerance);
          between = _between(at, fromStart: false);
          tolerance = between.fold(0, (t, i) => t + toleranceOf(rows[i]));
        }
        // A reported balance that says nothing new gets no line, unless it is the newest.
        if (gap == 0 && between.isEmpty && !b.enteredByUser && c < candidates.length - 1) {
          kept.removeLast();
          continue;
        }
        lines.add(_line(at, balance, previous, gap, between, gap.abs() <= tolerance, before));
      } else {
        lines.add(_line(at, balance, null, 0, between, null, before));
      }
    }
    return _sums(lines);
  }

  BalanceLine _line(int at, double balance, BalanceLine? previous, int gap, List<int> between,
      bool? matches, bool before) {
    int withoutAmount = between.where((i) => rows[i].sumAmount == null).length;
    return BalanceLine(
      row: kept[at].row,
      balance: balance,
      status: before
          ? BalanceLineStatus.before
          : matches == null || withoutAmount > 0
              ? BalanceLineStatus.unchecked
              : matches
                  ? BalanceLineStatus.matches
                  : BalanceLineStatus.differs,
      previous: previous,
      gap: reconciler.ofMinor(gap),
      rows: [for (int i in between) rows[i]],
      released: {
        if (previous != null)
          for (int i in between)
            if (!_holds(at, i)) rows[i].key,
      },
      moved: [for (int i in kept[at].moved.keys) rows[i]],
      estimated: between.any((i) => rows[i].estimated),
      withoutAmount: withoutAmount,
    );
  }

  BalanceLines _sums(List<BalanceLine> lines) {
    if (lines.isEmpty) {
      // Nothing to work the start back from: Cashcaval's own balance on Match from stands in.
      List<ExternalRowInput> since = rows.sublist(_firstFrom(startDay));
      return BalanceLines(
        since: since,
        transactions: reconciler.cashcavalAt(start.subtract(const Duration(milliseconds: 1))) +
            since.fold(0, (sum, x) => sum + (x.sumAmount ?? 0)),
        transactionsEstimated: since.any((x) => x.estimated),
      );
    }
    int last = kept.length - 1;
    List<ExternalRowInput> since = [
      for (int i in _around(kept[last].day, null, complete: kept[last].holdsAllBefore))
        if (!_holds(last, i)) rows[i],
    ];
    double expected = since.fold(lines.last.balance, (sum, x) => sum + (x.sumAmount ?? 0));
    // Transactions ± starts at the first line from Match from on, so it differs from the expected
    // balance by the gaps of the lines after that one.
    int gaps = 0;
    int off = 0;
    bool estimated = since.any((x) => x.estimated);
    for (BalanceLine line in lines) {
      if (line.previous == null ||
          line.status == BalanceLineStatus.before ||
          line.status == BalanceLineStatus.unchecked) continue;
      int gap = reconciler.minorOf(line.gap);
      gaps += gap;
      if (line.status == BalanceLineStatus.differs) off += gap;
      estimated = estimated || line.estimated;
    }
    return BalanceLines(
      lines: lines,
      expected: expected,
      expectedEstimated: since.any((x) => x.estimated),
      expectedTolerance:
          reconciler.ofMinor(since.fold(0, (sum, x) => sum + toleranceOf(x))),
      since: since,
      transactions: expected + reconciler.ofMinor(gaps),
      transactionsEstimated: estimated,
      offBy: reconciler.ofMinor(off),
    );
  }
}
