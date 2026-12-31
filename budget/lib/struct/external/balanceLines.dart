import 'package:budget/database/tables.dart' show ExternalBalanceType, ExternalShownBalanceMode;
import 'package:budget/struct/external/cashcavalLines.dart' show CashcavalLineEntry;
import 'package:budget/struct/external/firstBalance.dart' show FirstStart;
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
  // Nothing checks it: a line whose transactions have no known amount in the account's currency. For the bank's transactions
  // alone, also the first line of all and the first one after a clean slate without a balance.
  unchecked,
  // The clean slate that applies.
  start,
  // Older than the clean slate that applies, other clean slates included.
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
    this.workedBackFrom,
    this.listed = false,
    this.start,
    this.cashcaval,
    this.byCashcaval = false,
    this.entries = const [],
    this.entriesBefore,
    this.notBooked = const [],
  });

  final BalanceRowInput row;
  // The balance it stands for, with the offset of its day taken out.
  final double balance;
  final BalanceLineStatus status;
  // The line it is checked against. Null for a clean slate and for the first line of all.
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
  // The line that gave a clean slate without a balance its balance. Null when there is none, and for every
  // other line.
  final BalanceLine? workedBackFrom;
  // Whether it is a first balance although a source lists everything before it (firstBalance.dart). It starts from `start`,
  // which is null when nothing ever happened before it.
  final bool listed;
  final FirstStart? start;
  // What Cashcaval had by such a balance. Null for every other line.
  final double? cashcaval;
  // Whether Cashcaval's transactions check it, because no source lists all of the bank's (cashcavalLines.dart). `gap` is
  // then what they add up to minus what the balance moved, and `rows` is empty.
  final bool byCashcaval;
  // What moved Cashcaval's balance since the line before, or for the first balance everything until then, the oldest first.
  final List<CashcavalLineEntry> entries;
  // How many Cashcaval entries a clean slate holds that is the first balance of the account. Null for any other line, and
  // where the bank's transactions do the checks.
  final int? entriesBefore;
  // The payments that this balance doesn't have yet, although their date says so (latePayments.dart). They count in the
  // line after it.
  final List<CashcavalLineEntry> notBooked;
  double get notBookedSum => notBooked.fold(0.0, (sum, e) => sum + e.amount);

  DateTime get time => row.time;

  // Since when the transactions count that the line was checked with. Null when there are none.
  DateTime? get since => switch (start) {
        FirstStart start => start.agreed ? start.time : start.nextDay,
        null => previous?.time ?? entries.firstOrNull?.date,
      };

  // What a row adds on the way from the line before to this one.
  double effectOf(ExternalRowInput x) =>
      released.contains(x.key) ? -(x.sumAmount ?? 0) : x.sumAmount ?? 0;

  // What the line before and the rows add up to. Equals `balance` when the line matches.
  double get addedUp => balance + gap;

  BalanceLine _startingAt(double balance, BalanceLine from) =>
      BalanceLine(row: row, balance: balance, status: status, workedBackFrom: from);

  // The same line after `previous`, as that line is now.
  BalanceLine after(BalanceLine? previous) => BalanceLine(
        row: row,
        balance: balance,
        status: status,
        previous: previous,
        gap: gap,
        rows: rows,
        released: released,
        moved: moved,
        estimated: estimated,
        withoutAmount: withoutAmount,
        workedBackFrom: workedBackFrom,
        notBooked: notBooked,
      );

  // The same line with other transactions between it and the line before, because the bank books some payments later.
  BalanceLine booking({
    required List<ExternalRowInput> rows,
    required List<CashcavalLineEntry> entries,
    required List<CashcavalLineEntry> notBooked,
    required double gap,
    required bool matches,
  }) =>
      BalanceLine(
        row: row,
        balance: balance,
        status: matches ? BalanceLineStatus.matches : BalanceLineStatus.differs,
        previous: previous,
        gap: gap,
        rows: rows,
        released: released,
        moved: moved,
        estimated: estimated,
        withoutAmount: withoutAmount,
        listed: listed,
        start: start,
        cashcaval: cashcaval,
        byCashcaval: byCashcaval,
        entries: entries,
        notBooked: notBooked,
      );

  // The first balance of an account whose source lists everything, checked against `start` with the external transactions
  // since then.
  BalanceLine startingFrom(
    FirstStart? start, {
    required List<ExternalRowInput> rows,
    required double cashcaval,
    required double gap,
    required bool matches,
  }) {
    int withoutAmount = rows.where((x) => x.sumAmount == null).length;
    return BalanceLine(
      row: row,
      balance: balance,
      status: withoutAmount > 0
          ? BalanceLineStatus.unchecked
          : matches
              ? BalanceLineStatus.matches
              : BalanceLineStatus.differs,
      gap: gap,
      rows: rows,
      estimated: rows.any((x) => x.estimated),
      withoutAmount: withoutAmount,
      listed: true,
      start: start,
      cashcaval: cashcaval,
    );
  }

  // The same clean slate with the number of Cashcaval entries that lie before it.
  BalanceLine holding(int? entriesBefore) => BalanceLine(
        row: row,
        balance: balance,
        status: status,
        workedBackFrom: workedBackFrom,
        entriesBefore: entriesBefore,
      );

  // The same balance, checked by Cashcaval's transactions.
  BalanceLine byEntries(
    List<CashcavalLineEntry> entries, {
    required BalanceLine? previous,
    required double gap,
    required bool matches,
  }) =>
      BalanceLine(
        row: row,
        balance: balance,
        status: matches ? BalanceLineStatus.matches : BalanceLineStatus.differs,
        previous: previous,
        gap: gap,
        byCashcaval: true,
        entries: entries,
      );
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
    this.slate,
    this.heldBySlates = const {},
    this.sinceComplete = true,
    this.entriesSince = const {},
    this.showsTransactions = true,
  });

  // The oldest first.
  final List<BalanceLine> lines;
  // The last line's balance, the external transactions it doesn't hold, and `entriesSince`. Null without a balance.
  final double? expected;
  final bool expectedEstimated;
  // How far `expected` may be off because of estimated amounts.
  final double expectedTolerance;
  // The external transactions that the last line doesn't hold, the oldest first.
  final List<ExternalRowInput> since;
  // The balance of the clean slate that applies and the external transactions since. Without one, all
  // external transactions.
  final double transactions;
  final bool transactionsEstimated;
  // How far `transactions` is off because of the lines that don't match. 0 when they cancel out. The first balance and the
  // lines that Cashcaval's transactions check don't count.
  final double offBy;
  // The clean slate that applies: the newest one.
  final BalanceLine? slate;
  // The keys of the external transactions that each clean slate holds, by the clean slate's key.
  final Map<String, Set<String>> heldBySlates;
  // Whether the sources list every transaction of the bank's since the last line.
  final bool sinceComplete;
  // What the Cashcaval entries that `since` doesn't have add since the last line, by the entry's key, when the sources
  // don't list every transaction.
  final Map<String, double> entriesSince;
  // Whether the bank's transactions decide a line, so that `transactions` says something.
  final bool showsTransactions;

  BalanceLines copyWith({
    required List<BalanceLine> lines,
    required BalanceLine? slate,
    required double? expected,
    required double transactions,
    required double offBy,
    required bool sinceComplete,
    required Map<String, double> entriesSince,
    required bool showsTransactions,
  }) =>
      BalanceLines(
        lines: lines,
        expected: expected,
        expectedEstimated: expectedEstimated,
        expectedTolerance: expectedTolerance,
        since: since,
        transactions: transactions,
        transactionsEstimated: transactionsEstimated,
        offBy: offBy,
        slate: slate,
        heldBySlates: heldBySlates,
        sinceComplete: sinceComplete,
        entriesSince: entriesSince,
        showsTransactions: showsTransactions,
      );

  // The external transactions that the clean slate holds. The review and the checks leave them out.
  Set<String> get beforeSlate => heldBySlates[slate?.row.key] ?? const {};

  // The external transactions of the stretch that ends at the clean slate `slateKey`: those that it and every
  // newer clean slate hold, but not the one before it. So each external transaction is in one stretch, or comes
  // after the clean slate that applies.
  Set<String> stretchOf(String slateKey) {
    List<String> slates = [for (BalanceLine line in lines) if (line.row.cleanSlate) line.row.key];
    int at = slates.indexOf(slateKey);
    return {
      for (String row in heldBySlates[slateKey]!)
        if (slates.skip(at + 1).every((newer) => heldBySlates[newer]!.contains(row)) &&
            (at == 0 || !heldBySlates[slates[at - 1]]!.contains(row)))
          row,
    };
  }

  BalanceLine? get last => lines.lastOrNull;

  // The payments that the last line doesn't have yet. With `expected`, they are what the bank has once it booked them.
  List<CashcavalLineEntry> get notBooked => last?.notBooked ?? const [];
  double get notBookedSum => last?.notBookedSum ?? 0;

  // The lines that don't match the bank's transactions, the oldest first. A first balance isn't among them: it differs from
  // what Cashcaval had.
  Iterable<BalanceLine> get differing => allDiffering.where((line) => !line.byCashcaval && !line.listed);

  // The same with those that don't match Cashcaval's transactions or its balance.
  Iterable<BalanceLine> get allDiffering =>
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
  // Cashcaval's own balance, which the clean slate before the line took, was off already.
  slateOff,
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
  // Before its start, a first balance differs from Cashcaval already, and no transaction since then explains that.
  bool offBefore = !(line.start?.agreed ?? true);
  List<(int, ExternalRowInput, bool)> extra = offBefore ? const [] : [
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
  if (shown.isShown(line.row) &&
      shown.mode != ExternalShownBalanceMode.balance &&
      gap % reconciler.minorOf(100) == 0) {
    return const BalanceLineCause(BalanceLineCauseKind.offsetChanged);
  }
  if (!line.byCashcaval && (line.previous?.row.ofCashcaval ?? false)) {
    return const BalanceLineCause(BalanceLineCauseKind.slateOff);
  }
  return null;
}

// Builds the lines from the reconciler's balances and external transactions.
BalanceLines balanceLinesOf(BalanceReconciler reconciler) => _LineBuilder(reconciler).build();

// A line while the builder works: its balance, with what the comparisons ask about it worked out once, and
// which rows were put on the other side of it.
class _Line {
  _Line(this.row, ShownBalance shown, {this.given})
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
  // The keys of the rows it holds, when the check was given them (BalanceCheckInput.held).
  final Set<String>? given;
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
  // The rows that a clean slate of Cashcaval's balance holds although the bank dates them later: their
  // Cashcaval entries are older than the clean slate.
  final Set<int> early = {};
  // The rows that such a clean slate places on another side than their date.
  final Set<int> byEntry = {};

  BalanceCheckInput get input => reconciler.input;

  // The rows that a balance long after them may not hold: pending ones, and those booked late.
  late final List<int> slow = [
    for (int i = 0; i < rows.length; i++)
      if (rows[i].pending ||
          (bookingDays[i] != null && bookingDays[i]! - days[i] > _usualPosting))
        i,
  ];

  int minorOf(ExternalRowInput x) => reconciler.minorOf(x.sumAmount ?? 0);
  int toleranceOf(ExternalRowInput x) => reconciler.toleranceOf(x);

  // Whether the line at `at` holds a row as far as the data says, and whether the data can't tell for sure.
  (bool, bool) _side(int at, int row) {
    _Line line = kept[at];
    ExternalRowInput x = rows[row];
    if (_byEntry(line, x) case bool held) return (held, false);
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
    if (line.row.startOfDay) return (false, false);
    if (line.wholeDay || !x.timeKnown) return (true, true);
    return (!x.eventDate.isAfter(line.time), false);
  }

  // Whether a clean slate of Cashcaval's balance holds a linked row: Cashcaval had its entry by then. A bank can list a
  // payment some days late. What it lists later than that is money that moved later, such as a fee of today that the user
  // entered on the day of its purchase. Null for any other line or row.
  bool? _byEntry(_Line line, ExternalRowInput x) {
    if (!line.row.ofCashcaval || x.linkKey == null) return null;
    DateTime? entered = reconciler.dateOfEntry(x.linkKey!);
    if (entered == null) return null;
    int day = dayNumber(x.eventDate);
    if (day > line.day && day - dayNumber(entered) > input.postingDelay) return false;
    return line.row.includes(entered);
  }

  bool _holds(int line, int row) =>
      kept[line].given?.contains(rows[row].key) ??
      kept[line].moved[row] ??
      ((heldFrom[row] ?? kept.length) <= line || _side(line, row).$1);

  // Whether the line at `at` may hold a row or not, as far as the data can tell.
  bool _unsure(int at, int row) => kept[at].given == null && _side(at, row).$2;

  // Whether the line at `at` may not hold a row that a clean slate took in early, because the bank hadn't
  // listed it by then.
  bool _early(int at, int row) =>
      kept[at].given == null && early.contains(row) && days[row] > kept[at].day;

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
  // index, the oldest first. Every other row is held by both, or by neither. `complete` balances hold every
  // row of the days before `from`.
  List<int> _around(int from, int? to, {required bool complete}) {
    int first = _firstFrom(complete ? from : from - _usualPosting);
    int end = to == null ? rows.length : _firstFrom(to + input.postingDelay + 1);
    Set<int> outside = {
      if (!complete) ...slow.where((i) => i < first),
      ...byEntry.where((i) => i < first || i >= end),
    };
    return [
      ...outside.where((i) => i < first).toList()..sort(),
      for (int i = first; i < end; i++) i,
      ...outside.where((i) => i >= end).toList()..sort(),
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
      _Line line = _Line(b, input.shown, given: input.held[b.key]);
      if (b.enteredByUser) {
        typed.add(line);
        continue;
      }
      _Line? other = reported[line.day];
      if (other == null || reconciler.compareOfDay(b, other.row) < 0) reported[line.day] = line;
    }
    // Balances of one moment make one line: a clean slate, else the user's reading. The balance that ends a
    // past stretch always has its own, the last one.
    int moment(_Line line) => line.time.millisecondsSinceEpoch ~/ 1000;
    Set<int> slatesAt = {for (_Line line in typed) if (line.row.cleanSlate) moment(line)};
    Set<int> typedAt = {for (_Line line in typed) moment(line)};
    return [
      for (_Line line in typed)
        if (line.row.cleanSlate ||
            line.row.key == input.closing ||
            !slatesAt.contains(moment(line)))
          line,
      for (_Line line in reported.values)
        if (!typedAt.contains(moment(line))) line,
    ]..sort((a, b) {
        if (a.row.key == input.closing) return 1;
        if (b.row.key == input.closing) return -1;
        if (a.row.cleanSlate && b.row.cleanSlate) return compareSlates(a.row, b.row);
        int byTime = a.time.compareTo(b.time);
        return byTime != 0 ? byTime : a.row.key.compareTo(b.row.key);
      });
  }

  // Moves unsure rows of the line `at` to the other side when that makes it match: one, then two, then
  // three at a time, the nearest to the line's time first. After a clean slate, also the unsure rows of the
  // clean slate itself, and with `onlyBefore` those alone. Returns the gap left.
  int _move(int at, int gap, int tolerance, {bool onlyBefore = false}) {
    DateTime time = kept[onlyBefore ? at - 1 : at].time;
    bool afterSlate = kept[at - 1].row.cleanSlate;
    // A row and the line whose side of it changes.
    List<(int, int)> movable = [];
    for (int i in _aroundLine(at)) {
      if (rows[i].sumAmount == null) continue;
      bool heldBefore = _holds(at - 1, i);
      if (!onlyBefore && (heldBefore ? _early(at, i) : _unsure(at, i))) {
        movable.add((i, at));
      } else if (afterSlate && _unsure(at - 1, i) && _holds(at, i)) {
        movable.add((i, at - 1));
      }
    }
    movable.sort((a, b) {
      int byDistance = rows[a.$1]
          .eventDate
          .difference(time)
          .abs()
          .compareTo(rows[b.$1].eventDate.difference(time).abs());
      return byDistance != 0 ? byDistance : rows[a.$1].key.compareTo(rows[b.$1].key);
    });
    if (movable.length > balanceLineMovable) movable = movable.sublist(0, balanceLineMovable);
    // What moving each row adds to the gap, and to what estimated amounts may hide. Moving it in the line
    // before has the opposite effect of moving it in this one.
    List<int> effects = [
      for ((int, int) m in movable)
        (_holds(m.$2, m.$1) == (m.$2 == at) ? -1 : 1) * minorOf(rows[m.$1]),
    ];
    List<int> loosens = [
      for ((int, int) m in movable)
        (_holds(at, m.$1) != _holds(at - 1, m.$1) ? -1 : 1) * toleranceOf(rows[m.$1]),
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
        var (row, line) = movable[i];
        bool holds = !_holds(line, row);
        kept[line].moved[row] = holds;
        if (holds) {
          heldFrom[row] = line;
        } else if (_early(line, row)) {
          // The bank listed it after this line, so its date decides from here on.
          for (int l = heldFrom.remove(row)! + 1; l < line; l++) {
            kept[l].moved[row] = true;
          }
          early.remove(row);
        }
        gap += effects[i];
      }
      return gap;
    }
    return gap;
  }

  // The rows that exactly one of a line and the one before it holds, the oldest first.
  List<int> _between(int at) => [
        for (int i in _aroundLine(at))
          if (_holds(at, i) != _holds(at - 1, i)) i,
      ];

  // Keeps a clean slate, and works out which rows it places by their Cashcaval entries, or on another side than
  // their date because the check was given its rows.
  void _keepSlate(_Line line) {
    int at = kept.length;
    kept.add(line);
    if (!line.row.ofCashcaval && line.given == null) return;
    for (int i = 0; i < rows.length; i++) {
      bool? held = line.given?.contains(rows[i].key) ?? _byEntry(line, rows[i]);
      if (line.given != null && !(line.row.ofCashcaval && rows[i].linkKey != null)) {
        if (held == _side(at, i).$1) continue;
        line.moved[i] = held!;
        if (held) heldFrom.putIfAbsent(i, () => at);
        continue;
      }
      if (held == null || held == days[i] <= line.day) continue;
      byEntry.add(i);
      if (held && !heldFrom.containsKey(i)) {
        early.add(i);
        heldFrom[i] = at;
      }
    }
  }

  // Settles which rows a clean slate holds against the next one, for two without a balance in between, which no
  // line compares. Starts with the newest pair, whose newer side the lines after it have settled. Only the older
  // one of a pair changes, so what comes after the clean slate that applies stays.
  void _settleSlates(List<BalanceLine> lines) {
    for (int at = kept.length - 1; at > 0; at--) {
      if (!kept[at].row.cleanSlate || !kept[at - 1].row.cleanSlate || kept[at - 1].given != null) continue;
      // What the newer one lacks came later still.
      for (int i in _aroundLine(at)) {
        if (_holds(at - 1, i) && !_holds(at, i) && _unsure(at - 1, i)) kept[at - 1].moved[i] = false;
      }
      if (kept[at].row.startOnly || kept[at - 1].row.startOnly) continue;
      int gap = reconciler.minorOf(lines[at - 1].balance) - reconciler.minorOf(lines[at].balance);
      int tolerance = 0;
      bool known = true;
      for (int i in _between(at)) {
        gap += _holds(at, i) ? minorOf(rows[i]) : -minorOf(rows[i]);
        tolerance += toleranceOf(rows[i]);
        known = known && rows[i].sumAmount != null;
      }
      if (known && gap.abs() > tolerance) _move(at, gap, tolerance, onlyBefore: true);
    }
  }

  BalanceLines build() {
    List<_Line> candidates = _candidates();
    int newestSlate = candidates.lastIndexWhere((line) => line.row.cleanSlate);
    List<BalanceLine> lines = [];
    // Where each clean slate is among the kept lines.
    Map<int, BalanceRowInput> slates = {};
    for (int c = 0; c < candidates.length; c++) {
      BalanceRowInput b = candidates[c].row;
      int at = kept.length;
      if (b.cleanSlate) {
        slates[at] = b;
        _keepSlate(candidates[c]);
        lines.add(BalanceLine(
          row: b,
          // Without a balance after it, Cashcaval's own stands in for the one it lacks.
          balance: b.startOnly
              ? _cashcavalAtStart(b)
              : reconciler.follows(b)
                  ? _cashcavalAt(at)
                  : input.shown.balanceOf(b),
          status: c == newestSlate ? BalanceLineStatus.start : BalanceLineStatus.before,
        ));
        continue;
      }
      double balance = input.shown.balanceOf(b);
      bool before = c < newestSlate;
      kept.add(candidates[c]);
      BalanceLine? previous = lines.lastOrNull;
      if (previous == null) {
        List<int> held = [for (int i = 0; i < rows.length; i++) if (_holds(at, i)) i];
        lines.add(_line(at, balance, null, 0, held, null, before));
        continue;
      }
      List<int> between = _between(at);
      int sum = 0;
      int tolerance = 0;
      for (int i in between) {
        sum += _holds(at, i) ? minorOf(rows[i]) : -minorOf(rows[i]);
        tolerance += toleranceOf(rows[i]);
      }
      if (previous.row.startOnly) {
        // Nothing checks the balance that a clean slate is worked back from.
        BalanceLine line = _line(at, balance, previous, 0, between, null, before);
        lines.last = previous._startingAt(
            reconciler.ofMinor(reconciler.minorOf(balance) - sum), line);
        lines.add(line);
        continue;
      }
      int gap = sum - (reconciler.minorOf(balance) - reconciler.minorOf(previous.balance));
      if (gap.abs() > tolerance && between.every((i) => rows[i].sumAmount != null)) {
        gap = _move(at, gap, tolerance);
        between = _between(at);
        tolerance = between.fold(0, (t, i) => t + toleranceOf(rows[i]));
      }
      // A reported balance that says nothing new gets no line, unless it is the newest.
      if (gap == 0 && between.isEmpty && !b.enteredByUser && c < candidates.length - 1) {
        kept.removeLast();
        continue;
      }
      lines.add(_line(at, balance, previous, gap, between, gap.abs() <= tolerance, before));
    }
    _settleSlates(lines);
    return _sums(lines, {
      for (MapEntry<int, BalanceRowInput> slate in slates.entries)
        slate.value.key: {
          for (int i = 0; i < rows.length; i++)
            if (_holds(slate.key, i)) rows[i].key,
          // Those that never happened count nowhere, so only their date places them.
          for (ExternalRowInput x in input.externals)
            if (x.voided && slate.value.includes(x.eventDate)) x.key,
        },
    });
  }

  // What Cashcaval's account holds at the clean slate at `at`, which follows it.
  double _cashcavalAt(int at) => reconciler.followedBalance(kept[at].row, {
        for (int i = 0; i < rows.length; i++)
          if (rows[i].linkKey != null && _holds(at, i)) rows[i].key,
      });

  double _cashcavalAtStart(BalanceRowInput b) => reconciler.cashcavalAt(
      b.startOfDay ? b.time.subtract(const Duration(milliseconds: 1)) : b.time);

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
      moved: [
        for (int i in {
          ...kept[at].moved.keys,
          if (previous?.row.cleanSlate ?? false) ...kept[at - 1].moved.keys,
        })
          if (!byEntry.contains(i)) rows[i],
      ],
      estimated: between.any((i) => rows[i].estimated),
      withoutAmount: withoutAmount,
    );
  }

  BalanceLines _sums(List<BalanceLine> lines, Map<String, Set<String>> heldBySlates) {
    BalanceLine? slate = lines.where((line) => line.status == BalanceLineStatus.start).firstOrNull;
    double all() => rows.fold(0, (sum, x) => sum + (x.sumAmount ?? 0));
    if (lines.isEmpty) {
      return BalanceLines(
        since: rows,
        transactions: all(),
        transactionsEstimated: rows.any((x) => x.estimated),
      );
    }
    int last = kept.length - 1;
    // Nothing comes after the balance that ends the check of a past stretch.
    List<ExternalRowInput> since = kept[last].row.key == input.closing ? const [] : [
      for (int i in _around(kept[last].day, null, complete: kept[last].holdsAllBefore))
        if (!_holds(last, i)) rows[i],
    ];
    bool sinceEstimated = since.any((x) => x.estimated);
    double expected = since.fold(lines.last.balance, (sum, x) => sum + (x.sumAmount ?? 0));
    // Transactions ± differs from the expected balance by the gaps of the lines since the clean slate.
    int gaps = 0;
    int off = 0;
    bool estimated = sinceEstimated;
    for (BalanceLine line in lines) {
      if (line.status != BalanceLineStatus.matches && line.status != BalanceLineStatus.differs) continue;
      int gap = reconciler.minorOf(line.gap);
      gaps += gap;
      if (line.status == BalanceLineStatus.differs) off += gap;
      estimated = estimated || line.estimated;
    }
    // Nothing but Cashcaval's own balance stands behind a clean slate without a balance that no line follows.
    bool unknown = lines.last.row.startOnly;
    return BalanceLines(
      lines: lines,
      expected: unknown ? null : expected,
      expectedEstimated: !unknown && sinceEstimated,
      expectedTolerance:
          unknown ? 0 : reconciler.ofMinor(since.fold(0, (sum, x) => sum + toleranceOf(x))),
      since: since,
      transactions: slate == null ? all() : expected + reconciler.ofMinor(gaps),
      transactionsEstimated:
          slate == null ? rows.any((x) => x.estimated) : estimated,
      offBy: reconciler.ofMinor(off),
      slate: slate,
      heldBySlates: heldBySlates,
    );
  }
}
