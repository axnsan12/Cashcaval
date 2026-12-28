import 'dart:math' as math;

import 'package:budget/struct/dateWords.dart';
import 'package:budget/struct/external/printedDates.dart';

// Masks the digits of a text before it goes to Gemini (docs/features/external-accounts.md §7.8). Every
// digit becomes a different digit, chosen by a seeded generator, except in dates: a date becomes
// another day of the same month, and a time another time, so Gemini still sees how they are printed.
// Everything else stays as it is: separators, signs, spaces, letters and the length of the text, so a
// template drafted on the masked text still fits the real text.

// Masks the texts of one request. The same `seed` gives the same result, so the text the sheet shows
// is the text the request sends, and a day has the same replacement in every text. `words` are the month names
// that make a number next to them a day.
class DigitMask {
  DigitMask({required int seed, required Iterable<String> texts, required this.words})
      : _seed = seed,
        _order = PrintedDateOrder.of(texts),
        _dates = _OtherDays(seed);

  final DateWords words;
  final int _seed;
  final PrintedDateOrder _order;
  final _OtherDays _dates;

  // Returns `text` masked. Another `salt` draws other digits, for texts that must not share them.
  String apply(String text, {int salt = 0}) {
    math.Random random = math.Random(_seed + salt);
    _dates.random = random;
    return rewritePrintedDates(
      text,
      words: words,
      order: _order,
      rewriter: _dates,
      other: (part) => part.replaceAllMapped(_digit, (m) => _otherDigit(m[0]!, random)),
    );
  }
}

// Returns `text` masked on its own.
String maskDigits(String text, DateWords words, {int seed = 0}) =>
    DigitMask(seed: seed, texts: [text], words: words).apply(text);

final RegExp _digit = RegExp(r"\d");

// Adds 1 to 9, so the digit always changes.
String _otherDigit(String digit, math.Random random) =>
    ((int.parse(digit) + 1 + random.nextInt(9)) % 10).toString();

// Replaces the day of a date and keeps the month and the year.
class _OtherDays implements PrintedDateRewriter {
  _OtherDays(int seed)
      : _short = _others(1, 9, seed),
        _padded = _others(1, 28, seed),
        _late = _others(13, 28, seed),
        _months = _others(1, 12, seed);

  // Draws the times.
  math.Random random = math.Random(0);
  // The replacement of a day of one digit, of a day with a leading zero, and of a day that no month
  // number can be. Every month has the first 28 days.
  final Map<int, int> _short, _padded, _late;
  final Map<int, int> _months;

  // Maps every number from `first` to `last` to another one of them.
  static Map<int, int> _others(int first, int last, int seed) {
    List<int> circle = [for (int i = first; i <= last; i++) i]..shuffle(math.Random(seed));
    return {for (int i = 0; i < circle.length; i++) circle[i]: circle[(i + 1) % circle.length]};
  }

  @override
  String day(String digits) {
    int day = int.parse(digits);
    if (digits.length == 1) return "${_short[day]}";
    if (day < 10) return _padded[day]!.toString().padLeft(2, "0");
    // A day from 10 to 12 becomes one above 12, which shows the order of day and month.
    return "${_late[day] ?? _late[13 + day % 16]}";
  }

  @override
  String dayOrMonth(String digits) => digits.length == 1
      ? "${_short[int.parse(digits)]}"
      : _months[int.parse(digits)]!.toString().padLeft(2, "0");

  @override
  String month(String digits) => digits;
  @override
  String monthName(String name) => name;
  @override
  String year(String digits) => digits;

  @override
  (String, String, String) time(String hour, String minute, String second) {
    String other(String digits, int from, int to) => digits.isEmpty
        ? ""
        : "${from + (int.parse(digits) - from + 1 + random.nextInt(to - from - 1)) % (to - from)}"
            .padLeft(digits.length, "0");
    return (
      hour.length == 1 ? other(hour, 0, 10) : other(hour, hour.startsWith("0") ? 0 : 10, 24),
      other(minute, 0, 60),
      other(second, 0, 60),
    );
  }
}

// Digit groups with a single space or dash between them, as card numbers, phone numbers and IBANs are
// printed. A group that starts a time such as "14:30" is not part of the number, so a date before a
// time does not join it.
final RegExp _groupedDigits = RegExp(r"\d+(?:[ \-\u2010-\u2015](?!\d{1,2}:\d{2})\d+)*");

final RegExp _nonDigits = RegExp(r"\D");

// Replaces the long numbers in the texts of one request, such as card, phone and invoice numbers, and
// keeps the shorter ones. A number is long with `minRun` digits in a row, or with `minGrouped` digits
// in groups that a single space or dash separates.
//
// A number gets the same replacement in every text, however its digits are grouped, and another number
// gets another one. A reader can then still see which texts share a number. The replacements follow
// from `seed` and the order of the texts. A caller that must keep them secret passes a random seed.
class NumberMask {
  NumberMask({required int seed, required this.minRun, required this.minGrouped})
      : _random = math.Random(seed),
        _longRun = RegExp("\\d{$minRun,}");

  final int minRun;
  final int minGrouped;
  final math.Random _random;
  final RegExp _longRun;
  // The replacement of each number, both as digits alone.
  final Map<String, String> _replacements = {};
  final Set<String> _used = {};

  String apply(String text) => text.replaceAllMapped(_groupedDigits, (m) {
        String group = m[0]!;
        bool long = group.replaceAll(_nonDigits, "").length >= minGrouped;
        // A long run is a number of its own, so "invoice 48210077 12" and "invoice 48210077" agree.
        // The shorter runs between long ones form one number.
        return group.splitMapJoin(
          _longRun,
          onMatch: (run) => _replace(run[0]!),
          onNonMatch: (part) => long ? _replace(part) : part,
        );
      });

  // Returns `printed` with the digits of its number's replacement, and its separators.
  String _replace(String printed) {
    String number = printed.replaceAll(_nonDigits, "");
    if (number.isEmpty) return printed;
    String replacement = _replacements.putIfAbsent(number, () => _draw(number));
    int i = 0;
    return printed.replaceAllMapped(_digit, (_) => replacement[i++]);
  }

  String _draw(String number) {
    String drawn = "";
    // A short number has few replacements, so the search for an unused one ends.
    for (int attempt = 0; attempt < 20; attempt++) {
      drawn = number.replaceAllMapped(_digit, (m) => _otherDigit(m[0]!, _random));
      if (_used.add(drawn)) break;
    }
    return drawn;
  }
}

// Returns whether `text` holds a digit.
bool hasDigits(String text) => _digit.hasMatch(text);
