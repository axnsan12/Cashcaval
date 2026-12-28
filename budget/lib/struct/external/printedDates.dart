import 'dart:math' as math;

import 'package:budget/struct/dateWords.dart';

// Dates as banks print them (docs/features/external-accounts.md §7.8): how a numeric date orders its
// day and month, and how to rewrite the dates of a text while the rest of it stays. The digit mask
// rewrites them into other real dates, and the template checks move them to another month.

// Each pattern captures the whole date in consecutive groups, so a date can be rebuilt from them.
final RegExp _yearFirst = RegExp(
  r"(?<![\d./-])((?:19|20)\d{2})([./-])(\d{1,2})(\2)(\d{1,2})(?![./-]?\d)",
);
final RegExp _yearLast = RegExp(
  r"(?<![\d./-])(\d{1,2})([./-])(\d{1,2})(\2)(\d{4}|\d{2})(?![./-]?\d)",
);
const String _letters = r"[A-Za-z\u00C0-\u024F]";

// The patterns of dates with a month name, for the languages of one text. They read it as printed, with its
// diacritics.
class _NamedDates {
  _NamedDates._(DateWords words)
      : this._names((({for (List<String> list in words.monthForms) ...list}).map(RegExp.escape).toList()
              ..sort((a, b) => b.length.compareTo(a.length)))
            .join("|"));

  _NamedDates._names(String names)
      // A month in another language counts when a year follows it.
      : dayMonth = RegExp(
          "(?<!\\d)(\\d{1,2})((?:st|nd|rd|th)?[ .-]{1,2}(?:de )?)"
          "((?:${names.isEmpty ? "(?!)" : names})(?![\\p{L}\\p{M}])|$_letters{3,12}(?=[ .,-]{1,2}(?:19|20)\\d{2}(?!\\d)))"
          "([ .,-]{1,2}(?:de )?)?((?:19|20)\\d{2}(?!\\d))?",
          caseSensitive: false,
          unicode: true,
        ),
        monthDay = RegExp(
          "(?<![\\p{L}\\p{M}\\d])(${names.isEmpty ? "(?!)" : names})([ .]{0,2})(\\d{1,2})(?![\\d:.,]\\d|\\d)(,? )?((?:19|20)\\d{2}(?!\\d))?",
          caseSensitive: false,
          unicode: true,
        );

  factory _NamedDates.of(DateWords words) => _made[words] ??= _NamedDates._(words);
  static final Map<DateWords, _NamedDates> _made = {};

  final RegExp dayMonth;
  final RegExp monthDay;
}

final RegExp _time = RegExp(r"(?<![\d:])(\d{1,2})(:)(\d{2})(?:(:)(\d{2}))?(?![:\d])");
final RegExp _dayAndMonth = RegExp(r"(?<![\d./-])(\d{1,2})(/)(\d{1,2})(?![./-]?\d)");

bool _isDay(String text) => int.parse(text) >= 1 && int.parse(text) <= 31;
bool _isMonth(String text) => int.parse(text) >= 1 && int.parse(text) <= 12;

// How the numeric dates of one document order day, month and year. Every date with the same separator
// and the same length of year has the same order.
class PrintedDateOrder {
  PrintedDateOrder._(this._certain, this._likely);

  // The format of each kind of date, such as "MM/dd/yyyy", by its separator and length of year.
  final Map<String, String> _certain;
  final Map<String, String> _likely;

  static String _kind(RegExpMatch m) => "${m[2]}${m[5]!.length}";

  // The most days between the first and the last date of one document.
  static const int _longestSpan = 800;

  // Reads the order from every date in `texts`. A format is certain when it is the only one that makes
  // all of them real dates: a number above 12 is no month. It is likely when it puts them much closer
  // together than the others do, because a document covers a short time.
  factory PrintedDateOrder.of(Iterable<String> texts) {
    Map<String, Set<String>> found = {};
    for (String text in texts) {
      for (RegExpMatch m in _yearLast.allMatches(text)) {
        (found[_kind(m)] ??= {}).add(m[0]!);
      }
    }
    Map<String, String> certain = {}, likely = {};
    for (MapEntry<String, Set<String>> kind in found.entries) {
      String s = kind.key[0];
      bool longYear = kind.key.endsWith("4");
      List<(String, int)> spans = [];
      for (String format in longYear
          ? ["dd${s}MM${s}yyyy", "MM${s}dd${s}yyyy"]
          : ["dd${s}MM${s}yy", "MM${s}dd${s}yy", "yy${s}MM${s}dd"]) {
        List<DateTime?> dates = [for (String date in kind.value) _read(date, s, format)];
        if (dates.contains(null)) continue;
        List<int> days = [for (DateTime? d in dates) DateTime.utc(d!.year, d.month, d.day).millisecondsSinceEpoch ~/ 86400000];
        spans.add((format, days.reduce(math.max) - days.reduce(math.min)));
      }
      if (spans.isEmpty) continue;
      spans.sort((a, b) => a.$2.compareTo(b.$2));
      // A two-digit year read as a day spreads the dates over decades.
      if (spans.first.$2 <= _longestSpan) spans.removeWhere((span) => span.$2 > _longestSpan);
      if (spans.length == 1) certain[kind.key] = spans.single.$1;
      if (spans.length == 1 || (spans[1].$2 >= 28 && spans[1].$2 >= 3 * spans[0].$2)) {
        likely[kind.key] = spans.first.$1;
      }
    }
    return PrintedDateOrder._(certain, likely);
  }

  static DateTime? _read(String date, String separator, String format) {
    List<String> parts = date.split(separator), letters = format.split(separator);
    int part(String letter) => int.parse(parts[letters.indexWhere((l) => l.startsWith(letter))]);
    int year = part("y"), month = part("M"), day = part("d");
    if (year < 100) year += 2000;
    DateTime value = DateTime.utc(year, month, day);
    return month >= 1 && month <= 12 && value.month == month && value.day == day ? value : null;
  }

  // Returns the format of the numeric date in `text`, when the other dates leave no doubt.
  String? certainFormat(String text) => _of(_certain, text);
  // Returns the format of the numeric date in `text`, when one is more likely than the others.
  String? likelyFormat(String text) => _of(_likely, text);

  static String? _of(Map<String, String> formats, String text) {
    RegExpMatch? m = _yearLast.firstMatch(text);
    return m == null ? null : formats[_kind(m)];
  }
}

// What becomes of each part of a date. Every method gets the part as printed.
abstract class PrintedDateRewriter {
  String day(String digits);
  String month(String digits);
  String monthName(String name);
  String year(String digits);
  // A number of 12 or less that can be the day or the month.
  String dayOrMonth(String digits);
  // The hour, the minute and the second, which is empty when the text prints none.
  (String, String, String) time(String hour, String minute, String second);
}

// Returns `text` with every date and time in it rewritten by `rewriter`, and each stretch between them
// by `other`. A text such as "4417.12.2026" or "31/2026" is no date and goes to `other`.
String rewritePrintedDates(
  String text, {
  required DateWords words,
  required PrintedDateOrder order,
  required PrintedDateRewriter rewriter,
  required String Function(String text) other,
}) {
  _NamedDates named = _NamedDates.of(words);
  List<(int, int, String)> dates = [];
  void add(RegExp pattern, String? Function(RegExpMatch m) rewrite) {
    for (RegExpMatch m in pattern.allMatches(text)) {
      if (dates.any((d) => m.start < d.$2 && d.$1 < m.end)) continue;
      String? value = rewrite(m);
      if (value != null) dates.add((m.start, m.end, value));
    }
  }

  // Rewrites two numbers of which one is the day. A number above 12 is the day.
  (String, String)? pair(String a, String b) {
    if (!_isDay(a) || !_isDay(b)) return null;
    if (!_isMonth(a)) return _isMonth(b) ? (rewriter.day(a), rewriter.month(b)) : null;
    if (!_isMonth(b)) return (rewriter.month(a), rewriter.day(b));
    return (rewriter.dayOrMonth(a), rewriter.dayOrMonth(b));
  }

  add(_yearFirst, (m) => _isMonth(m[3]!) && _isDay(m[5]!)
      ? "${rewriter.year(m[1]!)}${m[2]}${rewriter.month(m[3]!)}${m[4]}${rewriter.day(m[5]!)}"
      : null);
  add(_yearLast, (m) {
    String? format = order.likelyFormat(m[0]!);
    if (format == null) {
      (String, String)? parts = pair(m[1]!, m[3]!);
      return parts == null ? null : "${parts.$1}${m[2]}${parts.$2}${m[4]}${rewriter.year(m[5]!)}";
    }
    List<String> letters = format.split(m[2]!);
    List<String> values = [m[1]!, m[3]!, m[5]!];
    return [
      for (int i = 0; i < 3; i++)
        switch (letters[i][0]) {
          "d" => rewriter.day(values[i]),
          "M" => rewriter.month(values[i]),
          _ => rewriter.year(values[i]),
        },
    ].join(m[2]!);
  });
  add(named.dayMonth, (m) => _isDay(m[1]!)
      ? "${rewriter.day(m[1]!)}${m[2]}${rewriter.monthName(m[3]!)}${m[4] ?? ""}${m[5] == null ? "" : rewriter.year(m[5]!)}"
      : null);
  add(named.monthDay, (m) => _isDay(m[3]!)
      ? "${rewriter.monthName(m[1]!)}${m[2]}${rewriter.day(m[3]!)}${m[4] ?? ""}${m[5] == null ? "" : rewriter.year(m[5]!)}"
      : null);
  add(_time, (m) {
    if (int.parse(m[1]!) > 23 || int.parse(m[3]!) > 59 || int.parse(m[5] ?? "0") > 59) return null;
    (String, String, String) time = rewriter.time(m[1]!, m[3]!, m[5] ?? "");
    return "${time.$1}${m[2]}${time.$2}${m[4] ?? ""}${time.$3}";
  });
  add(_dayAndMonth, (m) {
    (String, String)? parts = pair(m[1]!, m[3]!);
    return parts == null ? null : "${parts.$1}${m[2]}${parts.$2}";
  });

  dates.sort((a, b) => a.$1.compareTo(b.$1));
  StringBuffer out = StringBuffer();
  int from = 0;
  for ((int, int, String) date in dates) {
    out
      ..write(other(text.substring(from, date.$1)))
      ..write(date.$3);
    from = date.$2;
  }
  out.write(other(text.substring(from)));
  return out.toString();
}

// Returns whether `text` holds a date or a year, which change from one document to the next.
bool holdsPrintedDate(String text, DateWords words) =>
    RegExp(r"(?<!\d)(?:19|20)\d{2}(?!\d)").hasMatch(text) ||
    [_yearFirst, _yearLast, _NamedDates.of(words).dayMonth, _NamedDates.of(words).monthDay]
        .any((pattern) => pattern.hasMatch(text));

// Returns `text` with every date moved to the next month of the next year, as a later document of the
// same layout would print it. A template that names the month or the year no longer reads it.
String withLaterDates(String text, PrintedDateOrder order, DateWords words) =>
    rewritePrintedDates(text, words: words, order: order, rewriter: _LaterDates(words), other: (text) => text);

final RegExp _mayWithDot = RegExp(r"(?<=\b(?:may|mai))\.(?= )", caseSensitive: false);

// Returns `text` as the same list can print it in each of the next twelve months. A month name that several
// languages or forms share, such as "dec", continues in each of them. "May" and "mai" are whole names, so the
// dot of an abbreviation goes.
List<String> inLaterMonths(String text, PrintedDateOrder order, DateWords words) => [
      for (int months = 1; months <= 12; months++)
        for (List<String> names in words.monthForms.isEmpty ? const [<String>[]] : words.monthForms)
          rewritePrintedDates(
            text,
            words: words,
            order: order,
            rewriter: _LaterDates(words, months: months, first: names),
            other: (text) => text,
          ).replaceAll(_mayWithDot, ""),
    ];

class _LaterDates implements PrintedDateRewriter {
  const _LaterDates(this.words, {this.months = 1, this.first = const []});

  final DateWords words;
  final int months;
  // The month names to go on in when they hold the one that the text prints.
  final List<String> first;

  static String _padded(int value, String like) => value.toString().padLeft(like.length, "0");

  // Every month has a 28th.
  @override
  String day(String digits) => _padded(math.min(int.parse(digits), 28), digits);
  @override
  String month(String digits) => _padded((int.parse(digits) - 1 + months) % 12 + 1, digits);
  @override
  String dayOrMonth(String digits) => month(digits);
  @override
  String year(String digits) =>
      digits.length == 2 ? _padded((int.parse(digits) + 1) % 100, digits) : "${int.parse(digits) + 1}";
  @override
  (String, String, String) time(String hour, String minute, String second) => (hour, minute, second);

  @override
  String monthName(String name) {
    String lower = name.toLowerCase();
    // The other names of the text's language are not known here, so a name that two languages share
    // continues in the first of them.
    for (List<String> names in [first, ...words.monthForms]) {
      int i = names.indexOf(lower);
      if (i < 0) continue;
      String next = names[(i + months) % 12];
      if (name == name.toUpperCase()) return next.toUpperCase();
      return name[0] == lower[0] ? next : next[0].toUpperCase() + next.substring(1);
    }
    return name;
  }
}
