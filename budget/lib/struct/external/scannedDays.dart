// The days that the scans of a source read in full (docs/features/external-accounts.md §7.2.1): every row of
// such a day was seen and understood, so a payment that the app doesn't list there isn't on that day. The
// source's config keeps them as ranges, which sync with it, so two devices draw the same conclusions. Beside the
// ranges it keeps the moment up to which the latest scan read its own day, which wasn't over then.

const String scannedDaysKey = "readDays";

// The most ranges that are kept, the latest first. Scans that follow each other make one range.
const int _maxRanges = 60;

class ScannedDays {
  const ScannedDays._(this._ranges, [this.until]);

  static const ScannedDays none = ScannedDays._([]);

  // Reads the config's value, a list of "2026-12-01/2026-12-14" and at most one moment in UTC, such as
  // "2026-12-15T11:30:05.000Z", because it syncs to devices in other time zones. Leaves out what is neither.
  factory ScannedDays.fromConfig(Object? value) {
    List<List<String>> entries = [
      for (Object? entry in value is List ? value : const [])
        if (entry is String) entry.split("/"),
    ];
    return ScannedDays._([
      for (List<String> entry in entries)
        if (entry case [String a, String b])
          if ((DateTime.tryParse(a), DateTime.tryParse(b)) case (DateTime from, DateTime to)) (from, to),
    ], [
      for (List<String> entry in entries)
        if (entry case [String moment] when moment.endsWith("Z")) ?DateTime.tryParse(moment)?.toLocal(),
    ].firstOrNull);
  }

  // First and last day of each range, both read in full, in order and without overlaps.
  final List<(DateTime, DateTime)> _ranges;
  // The moment up to which the latest scan that read its own day saw every payment of that day.
  final DateTime? until;

  // The first and the last day of each range that was read in full.
  List<(DateTime, DateTime)> get ranges => _ranges;

  bool get isEmpty => _ranges.isEmpty && until == null;

  // Whether the scans read the day of `time` in full. For a payment that something else had listed at `knownAt`,
  // it is enough that a scan read the day afterwards: the app then showed the payment too.
  bool contains(DateTime time, {DateTime? knownAt}) {
    DateTime day = DateTime(time.year, time.month, time.day);
    if (_ranges.any((r) => !day.isBefore(r.$1) && !day.isAfter(r.$2))) return true;
    return until != null && knownAt != null && knownAt.isBefore(until!) && _dayOf(until!) == day;
  }

  // Whether `contains` holds for every day from `from` to `to`.
  bool containsAll(DateTime from, DateTime to, {DateTime? knownAt}) {
    for (DateTime d = _dayOf(from); !d.isAfter(to); d = _next(d)) {
      if (!contains(d, knownAt: knownAt)) return false;
    }
    return true;
  }

  // Returns these days and `days`, given at midnight, with the later one of the two moments.
  ScannedDays including(Iterable<DateTime> days, {DateTime? until}) {
    DateTime? latest = ([?this.until, ?until]..sort()).lastOrNull;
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
    return ScannedDays._(joined.length <= _maxRanges ? joined : joined.sublist(joined.length - _maxRanges), latest);
  }

  List<String> toConfig() => [
        for ((DateTime, DateTime) r in _ranges) "${_text(r.$1)}/${_text(r.$2)}",
        if (until != null) until!.toUtc().toIso8601String(),
      ];

  static DateTime _dayOf(DateTime d) => DateTime(d.year, d.month, d.day);

  static DateTime _next(DateTime d) => DateTime(d.year, d.month, d.day + 1);

  static String _text(DateTime d) => d.toIso8601String().substring(0, 10);
}
