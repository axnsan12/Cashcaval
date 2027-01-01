import 'dart:collection';

// Whether two rates are the same one. Storing a rate as its inverse moves its last digits.
bool sameRate(double a, double b) => (a - b).abs() <= 1e-9 * a.abs();

// A custom rate in force from `from`, a YYYY-MM-DD day, on. A null value removes the custom rate: the
// days from `from` on use dated rates again.
class CustomRateChange {
  const CustomRateChange(this.from, this.unitsPerUsd);
  final String from;
  final double? unitsPerUsd;
}

// An in-memory copy of the exchange rate cache and the custom rate history. It is plain data, so it
// passes to isolates. Rates are units of a currency per US dollar.
class DatedRates {
  DatedRates({
    required Map<String, SplayTreeMap<String, double>> snapshots,
    required Map<String, List<CustomRateChange>> customChanges,
    required Map<String, double> todaysRates,
  })  : _snapshots = snapshots,
        _todaysRates = todaysRates,
        _customChanges = {
          for (MapEntry<String, List<CustomRateChange>> entry in customChanges.entries)
            entry.key: [...entry.value]..sort((a, b) => b.from.compareTo(a.from)),
        };

  DatedRates.empty()
      : _snapshots = {},
        _customChanges = {},
        _todaysRates = {};

  // Builds the rates from rows: (currency, day, units per US dollar) for the cache, and (currency, day,
  // units or null) for the custom history.
  factory DatedRates.fromRows({
    required Iterable<(String, String, double)> snapshotRows,
    required Iterable<(String, String, double?)> customRows,
    Map<dynamic, dynamic>? todaysRates,
  }) {
    Map<String, SplayTreeMap<String, double>> snapshots = {};
    for ((String, String, double) row in snapshotRows) {
      (snapshots[row.$1] ??= SplayTreeMap())[row.$2] = row.$3;
    }
    Map<String, List<CustomRateChange>> custom = {};
    for ((String, String, double?) row in customRows) {
      (custom[row.$1] ??= []).add(CustomRateChange(row.$2, row.$3));
    }
    return DatedRates(
      snapshots: snapshots,
      customChanges: custom,
      todaysRates: {
        for (MapEntry<dynamic, dynamic> entry in (todaysRates ?? {}).entries)
          if (entry.value is num) entry.key.toString(): (entry.value as num).toDouble(),
      },
    );
  }

  final Map<String, SplayTreeMap<String, double>> _snapshots;
  // Newest first.
  final Map<String, List<CustomRateChange>> _customChanges;
  final Map<String, double> _todaysRates;

  bool get isEmpty => _snapshots.isEmpty && _customChanges.isEmpty;

  bool hasSnapshots(String currency) => _snapshots[currency]?.isNotEmpty == true;

  // Returns whether any rate of a currency is known. Without one, conversions fall back to 1.
  bool knows(String currency) =>
      currency == "usd" ||
      hasSnapshots(currency) ||
      _todaysRates.containsKey(currency) ||
      customChangesOf(currency).any((change) => change.unitsPerUsd != null);

  // The custom changes of a currency, newest first.
  List<CustomRateChange> customChangesOf(String currency) =>
      _customChanges[currency] ?? const [];

  // Returns the dated rate of a currency on a day: that day's snapshot, else the nearest earlier
  // day's, else the nearest later day's, else today's rate, else 1.
  double datedUnitsPerUsd(String currency, String day) {
    SplayTreeMap<String, double>? days = _snapshots[currency];
    if (days != null && days.isNotEmpty) {
      double? exact = days[day];
      if (exact != null) return exact;
      String? earlier = days.lastKeyBefore(day);
      if (earlier != null) return days[earlier]!;
      String? later = days.firstKeyAfter(day);
      if (later != null) return days[later]!;
    }
    return _todaysRates[currency] ?? 1;
  }

  // Returns units of `currency` per US dollar on `day`. A custom value in force on that day wins.
  // A currency with custom values and no snapshots uses its earliest custom value before that
  // value's day.
  double unitsPerUsdOn(String currency, String day) {
    List<CustomRateChange> changes = customChangesOf(currency);
    for (CustomRateChange change in changes) {
      if (day.compareTo(change.from) >= 0) {
        return change.unitsPerUsd ?? datedUnitsPerUsd(currency, day);
      }
    }
    if (changes.isNotEmpty && !hasSnapshots(currency)) {
      return changes.last.unitsPerUsd ?? datedUnitsPerUsd(currency, day);
    }
    return datedUnitsPerUsd(currency, day);
  }

  // Returns how many units of `to` one unit of `from` was worth on `day`.
  double rateOn(String day, String from, String to) =>
      from == to ? 1 : unitsPerUsdOn(to, day) / unitsPerUsdOn(from, day);

  // Returns whether a currency's rate on a day is the rate of that very day: a custom value in force,
  // or that day's snapshot.
  bool isExact(String currency, String day) {
    for (CustomRateChange change in customChangesOf(currency)) {
      if (day.compareTo(change.from) >= 0) {
        if (change.unitsPerUsd != null) return true;
        break;
      }
    }
    if (!hasSnapshots(currency) && customChangesOf(currency).isNotEmpty) {
      return customChangesOf(currency).last.unitsPerUsd != null;
    }
    return _snapshots[currency]?.containsKey(day) == true;
  }

  // Returns whether converting from `from` to `to` on `day` used a rate of another day.
  bool isApproximate(String day, String from, String to) =>
      from != to && (!isExact(from, day) || !isExact(to, day));

  // Returns whether `rate` is what one unit of `from` was worth in `to` on a day before `day` that has a snapshot, as
  // when that day stood in for it. Leaves out the days before the last change of a custom rate, because a change of
  // rate by the user is no missing rate.
  bool isRateOfEarlierDay(double rate, String day, String from, String to) {
    String start = "";
    for (String currency in [from, to]) {
      for (CustomRateChange change in customChangesOf(currency)) {
        if (change.from.compareTo(day) > 0) continue;
        if (change.from.compareTo(start) > 0) start = change.from;
        break;
      }
    }
    for (String currency in [from, to]) {
      SplayTreeMap<String, double>? days = _snapshots[currency];
      if (days == null) continue;
      for (String? d = days.lastKeyBefore(day); d != null && d.compareTo(start) >= 0; d = days.lastKeyBefore(d)) {
        if (sameRate(rateOn(d, from, to), rate)) return true;
      }
    }
    return false;
  }

  // Returns the day whose snapshot `datedUnitsPerUsd` uses, or null when it falls back to today's
  // rate.
  String? snapshotDayUsed(String currency, String day) {
    SplayTreeMap<String, double>? days = _snapshots[currency];
    if (days == null || days.isEmpty) return null;
    if (days.containsKey(day)) return day;
    return days.lastKeyBefore(day) ?? days.firstKeyAfter(day);
  }
}

// The rates the app converts with. The rates stream replaces it whenever the cache or the custom rate
// history changes.
DatedRates currentDatedRates = DatedRates.empty();
