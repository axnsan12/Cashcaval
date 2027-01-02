import 'dart:async';
import 'dart:collection';
import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/external/backgroundReads.dart';
import 'package:budget/struct/external/recordedReads.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show DateTimeRange;

// A list of transactions of any length. Each transaction with its category and the rest of its row takes a few kilobytes
// and some time on the UI thread, so a list of tens of thousands doesn't hold them all. It knows how many each day has and
// what they add up to (TransactionDays), and reads the transactions of the days around the screen (TransactionPages).

/// One day of a list.
class TransactionDay {
  const TransactionDay({
    required this.date,
    required this.first,
    required this.count,
    required this.total,
    required this.change,
  });

  final DateTime date;

  /// The place of its first transaction in the list.
  final int first;
  final int count;

  /// What its paid transactions add up to, and the same with balance corrections.
  final double total;
  final double change;
}

/// The days of a list, newest first.
class TransactionDays {
  const TransactionDays({required this.days, required this.pks, required this.isWhole});

  /// The days of [entries], which are in the order of the list. [amountOf] converts an amount for the totals.
  factory TransactionDays.of(
    Iterable<TransactionInList> entries,
    double Function(TransactionInList entry) amountOf, {
    bool isWhole = true,
  }) {
    List<TransactionDay> days = [];
    List<String> pks = [];
    DateTime? date;
    int first = 0;
    double total = 0, change = 0;
    void endDay() {
      if (date == null) return;
      days.add(TransactionDay(date: date, first: first, count: pks.length - first, total: total, change: change));
    }

    for (TransactionInList entry in entries) {
      // The newest comes first, so a new day starts before the one at hand.
      if (date == null || entry.date.isBefore(date)) {
        endDay();
        date = entry.date.justDay();
        first = pks.length;
        total = change = 0;
      }
      pks.add(entry.pk);
      if (!entry.paid) continue;
      double amount = amountOf(entry);
      change += amount;
      if (entry.categoryFk != "0") total += amount;
    }
    endDay();
    return TransactionDays(days: days, pks: pks, isWhole: isWhole);
  }

  final List<TransactionDay> days;

  /// The transactions in the order of the list.
  final List<String> pks;

  /// Whether these are all days of the list, and not only the first ones.
  final bool isWhole;

  int get count => pks.length;

  double get total => days.fold(0, (sum, day) => sum + day.change);

  /// Returns the place of [day], or of the next older one, or of the oldest one.
  int placeOf(DateTime day) => min(futureDays(day), max(0, days.length - 1));

  /// Returns how many days come after [today].
  int futureDays(DateTime today) {
    int from = 0, to = days.length;
    while (from < to) {
      int middle = (from + to) ~/ 2;
      days[middle].date.isAfter(today) ? from = middle + 1 : to = middle;
    }
    return from;
  }
}

/// Reads the days of the list [filter] in the background. The totals are in [to].
Future<TransactionDays> Function(ReadSession session) transactionDaysJob(
  TransactionListFilter filter,
  Map<String, String?> currencyByWallet,
  String? to,
  DatedRates rates,
) => (session) async {
  // The web app draws between the queries, and has no other thread for them.
  List<TransactionInList> entries = await session.db.readTransactionsInList(filter, chunk: kIsWeb ? 1000 : null);
  return TransactionDays.of(entries, (entry) => amountOfEntry(entry, currencyByWallet, to, rates));
};

double amountOfEntry(
  TransactionInList entry,
  Map<String, String?> currencyByWallet,
  String? to,
  DatedRates rates,
) => amountOfDayIn(
  entry.amount,
  date: entry.date,
  originalAmount: entry.originalAmount,
  originalCurrency: entry.originalCurrency,
  exchangeRate: entry.exchangeRate,
  exchangeRateCurrency: entry.exchangeRateCurrency,
  accountCurrency: currencyByWallet[entry.walletFk],
  to: to,
  rates: rates,
);

Stream<TransactionDays> watchTransactionDays(
  FinanceDatabase db,
  TransactionListFilter filter,
  Map<String, String?> currencyByWallet,
  String? to,
  DatedRates rates,
) => watchReads(db, tablesOfTransactionQueries(db), transactionDaysJob(filter, currencyByWallet, to, rates));

TransactionInList _inList(TransactionWithCategory entry) => (
  pk: entry.transaction.transactionPk,
  date: entry.transaction.dateCreated,
  amount: entry.transaction.amount,
  walletFk: entry.transaction.walletFk,
  categoryFk: entry.transaction.categoryFk,
  paid: entry.transaction.paid,
  originalAmount: entry.transaction.originalAmount,
  originalCurrency: entry.transaction.originalCurrency,
  exchangeRate: entry.transaction.exchangeRate,
  exchangeRateCurrency: entry.transaction.exchangeRateCurrency,
);

typedef RowsByDay = Map<DateTime, List<TransactionWithCategory>>;

RowsByDay _byDay(List<TransactionWithCategory> entries) {
  RowsByDay days = {};
  for (TransactionWithCategory entry in entries) {
    days.putIfAbsent(entry.transaction.dateCreated.justDay(), () => []).add(entry);
  }
  return days;
}

/// A stretch of days whose transactions were read.
class _Page {
  _Page(this.rows, this.writes);
  final ValueNotifier<RowsByDay?> rows;
  final StreamSubscription<List<TransactionWithCategory>> writes;
  int users = 0;

  /// Completes when the transactions are there, or aren't needed any more.
  final Completer<void> read = Completer();
}

/// The transactions of a list around the places that it shows. Each page follows the writes to its days.
class TransactionPages {
  TransactionPages(this._watch);

  final Stream<List<TransactionWithCategory>> Function(List<DateTimeRange> days) _watch;

  /// A page has about this many transactions, which are several screens.
  static const int _pageSize = 120;

  /// The pages that stay after their rows have left the screen, for the way back.
  static const int _kept = 8;

  /// The pages by the number of their stretch of days, the one that was used last at the end.
  final LinkedHashMap<int, _Page> _pages = LinkedHashMap();
  RowsByDay _first = {};
  TransactionDays? _days;

  /// The first day of each page but the oldest one, oldest first. Null until the days of the list are known.
  List<DateTime>? _starts;

  /// The first transactions of the list, which come before the pages.
  void showFirst(List<TransactionWithCategory> entries) => _first = _byDay(entries);

  void follow(TransactionDays days) {
    _days = days;
    if (days.days.isEmpty || _starts != null) return;
    // The pages keep their days while the list changes, so that a write doesn't load them all anew.
    List<DateTime> starts = [];
    int count = 0;
    for (TransactionDay day in days.days) {
      count += day.count;
      if (count < _pageSize) continue;
      starts.add(day.date);
      count = 0;
    }
    _starts = starts.reversed.toList();
  }

  int _pageOf(DateTime day) {
    int from = 0, to = _starts!.length;
    while (from < to) {
      int middle = (from + to) ~/ 2;
      _starts![middle].isAfter(day) ? to = middle : from = middle + 1;
    }
    return from;
  }

  DateTimeRange _daysOf(int number) => DateTimeRange(
    start: number == 0 ? DateTime(1) : _starts![number - 1],
    end: number == _starts!.length ? DateTime(9999) : _starts![number].justDay(dayOffset: -1),
  );

  _Page _open(int number) {
    _Page? page = _pages.remove(number);
    if (page == null) {
      ValueNotifier<RowsByDay?> rows = ValueNotifier(null);
      DateTimeRange range = _daysOf(number);
      late final _Page opened;
      page = opened = _Page(
        rows,
        _watch([range]).listen((entries) {
          _first.removeWhere((day, _) => !day.isBefore(range.start) && !day.isAfter(range.end));
          rows.value = _byDay(entries);
          if (!opened.read.isCompleted) opened.read.complete();
        }),
      );
    }
    _pages[number] = page;
    _dropOld();
    return page;
  }

  void _dropOld() {
    List<int> unused = [for (MapEntry<int, _Page> page in _pages.entries) if (page.value.users == 0) page.key];
    for (int number in unused.take(max(0, unused.length - _kept))) {
      _close(_pages.remove(number)!);
    }
  }

  void _close(_Page page) {
    page.writes.cancel();
    if (!page.read.isCompleted) page.read.complete();
    page.rows.dispose();
  }

  /// Returns the transactions of [day], or null while they aren't read yet.
  List<TransactionWithCategory>? rowsOf(DateTime day) {
    if (_starts == null) return _first[day];
    RowsByDay? rows = _pages[_pageOf(day)]?.rows.value;
    return rows == null ? _first[day] : rows[day] ?? const [];
  }

  /// Reads the transactions of the day at [index], and those of the pages before and after it.
  void prepare(int index, {bool around = true}) {
    TransactionDays? days = _days;
    if (days == null || _starts == null || index < 0 || index >= days.days.length) return;
    int page = _pageOf(days.days[index].date);
    if (around) {
      for (int step in [-1, 1]) {
        int i = index;
        while (i >= 0 && i < days.days.length && _pageOf(days.days[i].date) == page) i += step;
        if (i >= 0 && i < days.days.length) _open(_pageOf(days.days[i].date));
      }
    }
    _open(page);
  }

  /// Reads the transactions around the day at [index], and returns when they are there.
  Future<void> load(int index) async {
    prepare(index);
    await Future.wait([for (_Page page in _pages.values) page.read.future]);
  }

  /// Keeps the page of [day] while a part of the screen shows it, and calls [onChange] when its transactions change.
  /// Returns what ends that.
  VoidCallback use(DateTime day, VoidCallback onChange) {
    if (_starts == null) return () {};
    int number = _pageOf(day);
    _Page page = _pages[number] ?? _open(number);
    page.users++;
    page.rows.addListener(onChange);
    return () {
      page.users--;
      if (!identical(_pages[number], page)) return;
      page.rows.removeListener(onChange);
    };
  }

  /// Returns the transactions of some days, for one look at them.
  Future<RowsByDay> read(Iterable<DateTime> days) async =>
      _byDay(await _watch([for (DateTime day in days) DateTimeRange(start: day, end: day)]).first);

  /// The transactions that are read at the moment.
  Iterable<TransactionWithCategory> get entries sync* {
    for (RowsByDay? days in [_first, for (_Page page in _pages.values) page.rows.value]) {
      for (List<TransactionWithCategory> entries in days?.values ?? const []) yield* entries;
    }
  }

  void pause(bool paused) {
    for (_Page page in _pages.values) {
      if (page.writes.isPaused != paused) paused ? page.writes.pause() : page.writes.resume();
    }
  }

  void dispose() {
    _pages.values.forEach(_close);
    _pages.clear();
  }
}

/// Returns the first days of a list from its first [entries]. The last day may have more, so it is left out when the list
/// goes on.
TransactionDays firstTransactionDays(
  List<TransactionWithCategory> entries, {
  required bool isWhole,
  required double Function(TransactionInList entry) amountOf,
}) {
  Iterable<TransactionWithCategory> shown = entries;
  if (!isWhole && entries.isNotEmpty) {
    DateTime last = entries.last.transaction.dateCreated.justDay();
    List<TransactionWithCategory> before = [
      for (TransactionWithCategory entry in entries)
        if (entry.transaction.dateCreated.justDay() != last) entry,
    ];
    // A day that fills the screen by itself shows as it is.
    if (before.isNotEmpty) shown = before;
  }
  return TransactionDays.of(shown.map(_inList), amountOf, isWhole: isWhole);
}
