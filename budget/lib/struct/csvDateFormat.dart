import 'package:budget/struct/commonDateFormats.dart';
import 'package:budget/struct/dateWords.dart';
import 'package:intl/intl.dart';

// Reads the dates of a CSV import: works out the pattern a column uses and
// parses each value with the user's pattern, the worked-out one or the common
// formats.

/// How the Date Format card reads. [guessed]: Cashcaval worked the pattern out
/// from the file. [valid]: the user's pattern parses the first date, or the
/// dates are ISO 8601. [invalid]: no pattern parses the first date.
enum CsvDateFormatState { guessed, valid, invalid }

/// A date pattern worked out from a column of CSV dates.
class CsvDateFormatGuess {
  const CsvDateFormatGuess({
    required this.pattern,
    this.locale,
    this.ambiguous = false,
  });

  /// An intl pattern. Null when every value is ISO 8601, which
  /// [DateTime.parse] reads without a pattern.
  final String? pattern;

  /// The locale whose month names the pattern matched, when it has any.
  final String? locale;

  /// True when no value tells the day and the month apart, so the swapped
  /// pattern parses the column as well.
  final bool ambiguous;

  bool get isIso => pattern == null;
}

/// Collapses runs of whitespace and trims [value].
String cleanCsvDate(String value) =>
    value.replaceAll(RegExp(r'\s+'), ' ').trim();

final Map<String, DateFormat?> _formatCache = {};

DateFormat? _format(String pattern, String? locale) {
  String key = (locale ?? "") + "\u0000" + pattern;
  if (_formatCache.containsKey(key)) return _formatCache[key];
  DateFormat? format;
  try {
    format = DateFormat(pattern, locale);
  } catch (e) {
    format = null;
  }
  _formatCache[key] = format;
  return format;
}

List<String?> _locales(String? locale) => [locale, if (locale != "en") "en"];

/// Parses [value] with the intl [pattern], in [locale] and then, with
/// [englishFallback], in English. With [words], a value with a month name in one
/// of their languages also counts, however it is written. Parsing is strict: a value with an
/// out-of-range field (month 13, day 31 in February) or extra characters
/// returns null instead of rolling over.
DateTime? parseCsvDateWithPattern(
  String pattern,
  String value, {
  String? locale,
  bool englishFallback = true,
  DateWords? words,
}) {
  if (pattern.trim().isEmpty) return null;
  String cleaned = cleanCsvDate(value);
  if (cleaned.isEmpty) return null;
  // intl reads only upper-case AM and PM.
  if (pattern.contains("a")) {
    cleaned = cleaned.replaceAllMapped(
      RegExp(r'(?<![a-z])(am|pm)\b', caseSensitive: false),
      (match) => match[0]!.toUpperCase(),
    );
  }
  String english = words?.toEnglish(cleaned) ?? cleaned;
  for (var (String text, String shape, String? candidateLocale) in [
    for (String? candidate in englishFallback ? _locales(locale) : [locale]) (cleaned, pattern, candidate),
    if (english != cleaned)
      for (String month in ["MMM", "MMMM"])
        (english, pattern.replaceAll(RegExp(r"E+[,.]?\s*"), "").replaceAll(RegExp("M{3,}"), month), "en"),
  ]) {
    DateFormat? format = _format(shape, candidateLocale);
    if (format == null) continue;
    try {
      // Parsing as UTC keeps times inside a daylight saving gap valid.
      DateTime parsed = format.parseStrict(text, true);
      if (parsed.year < 1500) continue;
      return DateTime(
        parsed.year,
        parsed.month,
        parsed.day,
        parsed.hour,
        parsed.minute,
        parsed.second,
      );
    } catch (e) {
      continue;
    }
  }
  return null;
}

/// Parses an ISO 8601 [value] and keeps its wall-clock time, dropping any
/// time zone. Returns null for other values.
DateTime? parseIsoCsvDate(String value) {
  DateTime? parsed = DateTime.tryParse(cleanCsvDate(value));
  if (parsed == null) return null;
  return DateTime(
    parsed.year,
    parsed.month,
    parsed.day,
    parsed.hour,
    parsed.minute,
    parsed.second,
  );
}

/// Parses one CSV date. The user's pattern wins: when [userPattern] is set,
/// it is the only pattern tried. Otherwise ISO 8601, the [guess] and the
/// common formats are tried in turn.
DateTime? parseCsvDate(
  String value, {
  String userPattern = "",
  CsvDateFormatGuess? guess,
  String? locale,
  DateWords? words,
}) {
  if (userPattern.trim().isNotEmpty) {
    return parseCsvDateWithPattern(userPattern.trim(), value, locale: locale, words: words);
  }
  DateTime? iso = parseIsoCsvDate(value);
  if (iso != null) return iso;
  if (guess?.pattern != null) {
    // A value without the guessed time part keeps the guessed date order.
    String datePart = _datePart(guess!.pattern!);
    for (String pattern in [
      guess.pattern!,
      for (String time in _timeSuffixes) datePart + time,
    ]) {
      DateTime? guessed = parseCsvDateWithPattern(
        pattern,
        value,
        locale: guess.locale ?? locale,
        words: words,
      );
      if (guessed != null) return guessed;
    }
  }
  for (String commonFormat in getCommonDateFormats()) {
    DateTime? common = parseCsvDateWithPattern(
      commonFormat,
      value,
      locale: locale,
      words: words,
    );
    if (common != null) return common;
  }
  return null;
}

const List<String> _timeSuffixes = [
  "",
  " HH:mm",
  " HH:mm:ss",
  " h:mm a",
  " h:mm:ss a",
  " HH:mm:ss.SSS",
];

const List<String> _monthNameDates = [
  "d MMM yyyy",
  "d MMMM yyyy",
  "MMM d, yyyy",
  "MMMM d, yyyy",
  "MMM d yyyy",
  "d-MMM-yyyy",
  "d-MMM-yy",
  "EEE, d MMM yyyy",
  "EEEE, d MMMM yyyy",
];

/// Returns [pattern] without its time part.
String _datePart(String pattern) {
  for (String time in _timeSuffixes.reversed) {
    if (time.isNotEmpty && pattern.endsWith(time)) {
      return pattern.substring(0, pattern.length - time.length);
    }
  }
  return pattern;
}

/// Returns the candidate patterns in the order a tie is settled: the day
/// first when [preferDayFirst], otherwise the month first; four-digit years
/// before two-digit ones; dates with numbers before month names. Dates with
/// dots always try the day first, since month-first dates use slashes.
List<String> csvDateCandidatePatterns({bool preferDayFirst = false}) {
  List<String> dates = [];
  for (String separator in ["/", "-", "."]) {
    bool dayFirstHere = preferDayFirst || separator == ".";
    for (String year in ["yyyy", "yy"]) {
      String dayFirst = "dd${separator}MM$separator$year";
      String monthFirst = "MM${separator}dd$separator$year";
      dates.addAll(
        dayFirstHere ? [dayFirst, monthFirst] : [monthFirst, dayFirst],
      );
    }
    dates.add("yyyy${separator}MM${separator}dd");
  }
  dates.addAll(_monthNameDates);
  return [
    for (String date in dates)
      for (String time in _timeSuffixes) date + time,
  ];
}

/// Swaps the day and month fields of [pattern].
String _swapDayAndMonth(String pattern) => pattern
    .replaceAll("dd", "\u0000")
    .replaceAll("MM", "dd")
    .replaceAll("\u0000", "MM");

bool _startsWithDayOrMonth(String pattern) =>
    RegExp(r'^(dd|MM)[/.\-]').hasMatch(pattern);

/// Works out the pattern of a date column. Returns a guess whose pattern
/// parses every value when one exists, and otherwise the one that parses the
/// most values. Returns null when no candidate parses any value.
///
/// Day and month are told apart by checking every value: a field over 12 can
/// only be the day. When no value decides, [preferDayFirst] picks the order
/// and the guess is marked ambiguous. Up to [maxValues] non-empty values are
/// checked.
CsvDateFormatGuess? guessCsvDateFormat(
  List<String> values, {
  bool preferDayFirst = false,
  String? locale,
  int maxValues = 2000,
  DateWords? words,
}) {
  List<String> cleaned = values
      .map(cleanCsvDate)
      .where((value) => value.isNotEmpty)
      .take(maxValues)
      .toList();
  if (cleaned.isEmpty) return null;
  if (cleaned.every((value) => parseIsoCsvDate(value) != null)) {
    return CsvDateFormatGuess(pattern: null);
  }

  // Candidates that read none of the first values are skipped early.
  List<String> sample = cleaned.take(20).toList();
  String? bestPattern;
  String? bestLocale;
  int bestCount = 0;
  for (var (String? candidateLocale, DateWords? names) in [
    for (String? candidate in _locales(locale)) (candidate, null),
    if (words != null && sample.any((value) => words.toEnglish(value) != value)) ("en", words),
  ]) {
    for (String pattern in csvDateCandidatePatterns(
      preferDayFirst: preferDayFirst,
    )) {
      bool reads(String value) =>
          parseCsvDateWithPattern(
            pattern,
            value,
            locale: candidateLocale,
            englishFallback: false,
            words: names,
          ) !=
          null;
      if (sample.any(reads) == false) continue;
      int count = cleaned.where(reads).length;
      if (count > bestCount) {
        bestPattern = pattern;
        bestLocale = candidateLocale;
        bestCount = count;
      }
      if (count == cleaned.length) break;
    }
    if (bestCount == cleaned.length) break;
  }
  if (bestPattern == null) return null;

  bool ambiguous = false;
  if (_startsWithDayOrMonth(bestPattern)) {
    String swapped = _swapDayAndMonth(bestPattern);
    bool reads(String pattern, String value) =>
        parseCsvDateWithPattern(
          pattern,
          value,
          locale: bestLocale,
          englishFallback: false,
        ) !=
        null;
    ambiguous = cleaned.every(
      (value) => reads(bestPattern!, value) == false || reads(swapped, value),
    );
  }
  return CsvDateFormatGuess(
    pattern: bestPattern,
    locale: bestLocale,
    ambiguous: ambiguous,
  );
}

/// Returns the state of the Date Format card for [firstValue].
CsvDateFormatState csvDateFormatState({
  required String firstValue,
  required String userPattern,
  required CsvDateFormatGuess? guess,
  String? locale,
  DateWords? words,
}) {
  if (userPattern.trim().isNotEmpty) {
    return parseCsvDateWithPattern(
              userPattern.trim(),
              firstValue,
              locale: locale,
              words: words,
            ) ==
            null
        ? CsvDateFormatState.invalid
        : CsvDateFormatState.valid;
  }
  if (parseIsoCsvDate(firstValue) != null) return CsvDateFormatState.valid;
  if (parseCsvDate(firstValue, guess: guess, locale: locale, words: words) == null) {
    return CsvDateFormatState.invalid;
  }
  return CsvDateFormatState.guessed;
}
