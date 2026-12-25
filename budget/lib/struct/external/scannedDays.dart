// The days that the scans of a source read in full (docs/features/external-accounts.md §7.2.1): every row of
// such a day was seen and understood, so a payment that the app doesn't list there isn't on that day. The
// source's config keeps them as ranges, which sync with it, so two devices draw the same conclusions.

const String scannedDaysKey = "readDays";

// The most ranges that are kept, the latest first. Scans that follow each other make one range.
const int _maxRanges = 60;

class ScannedDays {
  const ScannedDays._(this._ranges);

  static const ScannedDays none = ScannedDays._([]);

  // Reads the config's value, a list of "2026-12-01/2026-12-14". Leaves out what is no range.
  factory ScannedDays.fromConfig(Object? value) => ScannedDays._([
        for (Object? range in value is List ? value : const [])
          if (range is String)
            if (range.split("/") case [String a, String b])
              if ((DateTime.tryParse(a), DateTime.tryParse(b)) case (DateTime from, DateTime to)) (from, to),
      ]);

  // First and last day of each range, both read in full, in order and without overlaps.
  final List<(DateTime, DateTime)> _ranges;

  bool get isEmpty => _ranges.isEmpty;

  bool contains(DateTime time) {
    DateTime day = DateTime(time.year, time.month, time.day);
    return _ranges.any((r) => !day.isBefore(r.$1) && !day.isAfter(r.$2));
  }

  // Whether every day from `from` to `to` was read in full.
  bool containsAll(DateTime from, DateTime to) {
    for (DateTime d = DateTime(from.year, from.month, from.day); !d.isAfter(to); d = _next(d)) {
      if (!contains(d)) return false;
    }
    return true;
  }

  // Returns these days and `days`, given at midnight.
  ScannedDays including(Iterable<DateTime> days) {
    List<(DateTime, DateTime)> all = [..._ranges, for (DateTime d in days) (d, d)]
      ..sort((a, b) => a.$1.compareTo(b.$1));
    List<(DateTime, DateTime)> joined = [];
    for ((DateTime, DateTime) range in all) {
      if (joined.isNotEmpty && !range.$1.isAfter(_next(joined.last.$2))) {
        if (range.$2.isAfter(joined.last.$2)) joined.last = (joined.last.$1, range.$2);
      } else {
        joined.add(range);
      }
    }
    return ScannedDays._(joined.length <= _maxRanges ? joined : joined.sublist(joined.length - _maxRanges));
  }

  List<String> toConfig() => [for ((DateTime, DateTime) r in _ranges) "${_text(r.$1)}/${_text(r.$2)}"];

  static DateTime _next(DateTime d) => DateTime(d.year, d.month, d.day + 1);

  static String _text(DateTime d) => d.toIso8601String().substring(0, 10);
}
