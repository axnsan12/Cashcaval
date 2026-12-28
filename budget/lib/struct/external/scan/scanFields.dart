import 'package:budget/database/externalEnums.dart';
import 'package:budget/struct/dateWords.dart';
import 'package:budget/struct/external/statementTableParser.dart';
import 'package:budget/struct/merchantNames.dart';

// The shapes a scan recognises in the texts of a row (docs/features/external-accounts.md §5.4):
// amounts with a sign and a currency, dates in digits and in the words of the scan's languages
// (dateWords.dart), MCC tags and status words. The same code serves every app; a template (§7.8) only says
// where these appear in one app's rows.

// ISO 4217 codes the scan accepts next to an amount, in lower case. A price in anything else is
// not a transaction.
const Set<String> scanKnownCurrencies = {
  "aed", "ars", "aud", "bgn", "brl", "cad", "chf", "clp", "cny", "czk", "dkk", "egp", "eur", "gbp",
  "hkd", "huf", "idr", "ils", "inr", "isk", "jpy", "krw", "mad", "mdl", "mxn", "myr", "nok", "nzd",
  "php", "pln", "ron", "rsd", "rub", "sar", "sek", "sgd", "thb", "try", "uah", "usd", "vnd", "zar",
  "btc", "eth", "usdt", "usdc",
};

// Symbols and words that stand for a currency, folded to lower case.
const Map<String, String> scanCurrencySymbols = {
  "€": "eur",
  "\$": "usd",
  "£": "gbp",
  "¥": "jpy",
  "₽": "rub",
  "₺": "try",
  "₴": "uah",
  "lei": "ron",
  "zł": "pln",
  "kč": "czk",
  "лв": "bgn",
};

// Returns the lower-case currency code that `text` names alone: a known three-letter code or a
// symbol. Returns null for anything else.
String? scanCurrencyOf(String text) {
  String t = text.trim().replaceAll(RegExp(r'[.:,;]+$'), "").toLowerCase();
  String? symbol = scanCurrencySymbols[t];
  if (symbol != null) return symbol;
  return scanKnownCurrencies.contains(t) ? t : null;
}

final DateWords _commonWords = DateWords.of(const ["en", "ro"]);

final RegExp _timePattern = RegExp(r'(?<!\d)(\d{1,2}):(\d{2})(?::\d{2})?(?!\d)(?:\s*(?:am|pm))?');
final RegExp _isoPattern = RegExp(r'(?<!\d)(\d{4})-(\d{1,2})-(\d{1,2})(?!\d)');
final RegExp _numericYearPattern =
    RegExp(r'(?<![\d.,/-])(\d{1,2})[./-](\d{1,2})[./-](\d{4}|\d{2})(?![\d])');
final RegExp _shortNumericPattern = RegExp(r'(?<![\d.,/-])(\d{1,2})(?:/(\d{1,2})(?![\d/.])|\.(\d{1,2})\.(?![\d]))');

// A date a row printed.
class ScanDate {
  const ScanDate(this.date, {this.timeKnown = false, this.relative = false});

  // The day, with the time when the row printed one.
  final DateTime date;
  final bool timeKnown;
  // True for "Today", "Yesterday" and weekday names, which mean a different day tomorrow.
  final bool relative;
}

DateTime? _validDate(int year, int month, int day) {
  if (month < 1 || month > 12 || day < 1 || day > 31) return null;
  DateTime date = DateTime(year, month, day);
  return date.month == month && date.day == day ? date : null;
}

// Returns the latest date at or before `today` with this month and day.
DateTime? _yearless(int month, int day, DateTime today) {
  DateTime? thisYear = _validDate(today.year, month, day);
  if (thisYear != null && !thisYear.isAfter(today.add(const Duration(days: 1)))) return thisYear;
  return _validDate(today.year - 1, month, day);
}

// Reads the date in `text`, with the month names, weekdays and relative words of `words`. `today` resolves
// relative words and dates without a year (the latest such day not after today). A numeric date reads day first
// unless its second number is above 12 or `dayFirst` is false. With `wholeText`, the text must hold nothing but
// the date, a time and a weekday name: that is how a heading is told from a merchant.
ScanDate? readScanDate(
  String text,
  DateTime today,
  DateWords words, {
  bool dayFirst = true,
  bool wholeText = false,
}) {
  String t = foldDateText(text).trim();
  if (t.isEmpty || t.length > 48) return null;
  bool timeKnown = false;
  int hour = 0, minute = 0;
  RegExpMatch? time = _timePattern.firstMatch(t);
  if (time != null) {
    hour = int.parse(time[1]!);
    minute = int.parse(time[2]!);
    if (hour > 23 || minute > 59) return null;
    timeKnown = true;
    t = t.replaceRange(time.start, time.end, " ");
  }
  ScanDate at(DateTime day, {bool relative = false}) => ScanDate(
        timeKnown ? DateTime(day.year, day.month, day.day, hour, minute) : day,
        timeKnown: timeKnown,
        relative: relative,
      );

  // The short name of a weekday can be a month too, such as "mar", so the text is read as it is first and then
  // without each weekday.
  for (String source in [
    t,
    for (RegExpMatch weekday in words.weekdays.allMatches(t)) t.replaceRange(weekday.start, weekday.end, " "),
  ]) {
    if (_dayIn(source, today, words, dayFirst: dayFirst, wholeText: wholeText) case (DateTime day, bool relative)) {
      return at(day, relative: relative);
    }
  }
  // A weekday alone is the last one before today. One or two letters can be anything.
  String alone = t.replaceAll(RegExp(r"^[\s.,]+|[\s.,]+$"), "");
  int? weekday = alone.length < 3 ? null : words.weekday(alone);
  if (weekday == null) return null;
  int back = (today.weekday - weekday) % 7;
  return at(DateTime(today.year, today.month, today.day - (back == 0 ? 7 : back)), relative: true);
}

final RegExp _anyLetterOrDigit = RegExp(r"[\p{L}\d]", unicode: true);

// Returns the day that `text` prints, and whether it is a relative word.
(DateTime, bool)? _dayIn(
  String text,
  DateTime today,
  DateWords words, {
  required bool dayFirst,
  required bool wholeText,
}) {
  // Returns the first day that `read` makes of a match, which has to cover the text when `wholeText`.
  DateTime? find(RegExp pattern, DateTime? Function(RegExpMatch m) read) {
    for (RegExpMatch m in pattern.allMatches(text)) {
      if (wholeText &&
          text.replaceRange(m.start, m.end, " ").replaceAll(DateWords.fillers, "").contains(_anyLetterOrDigit)) {
        continue;
      }
      if (read(m) case DateTime day) return day;
    }
    return null;
  }

  DateTime? named(int? month, String day, String? year) => month == null
      ? null
      : year == null
          ? _yearless(month, int.parse(day), today)
          : _validDate(int.parse(year), month, int.parse(day));

  DateTime? day = find(
    words.relative,
    (m) => DateTime(today.year, today.month, today.day - words.daysAgo(m[1]!)),
  );
  if (day != null) return (day, true);
  day = find(_isoPattern, (m) => _validDate(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!))) ??
      find(_numericYearPattern, (m) {
        int a = int.parse(m[1]!), b = int.parse(m[2]!), year = int.parse(m[3]!);
        if (m[3]!.length == 2) year += 2000;
        bool first = a > 12 || (b <= 12 && dayFirst);
        return first ? _validDate(year, b, a) : _validDate(year, a, b);
      }) ??
      find(words.dayMonth, (m) => named(words.month(m[2]!), m[1]!, m[3])) ??
      find(words.monthDay, (m) => named(words.month(m[2]!), m[3]!, m[1] ?? m[4])) ??
      find(_shortNumericPattern, (m) {
        int a = int.parse(m[1]!), b = int.parse((m[2] ?? m[3])!);
        bool first = a > 12 || (b <= 12 && dayFirst);
        return first ? _yearless(b, a, today) : _yearless(a, b, today);
      });
  return day == null ? null : (day, false);
}

final RegExp _loneDay = RegExp(r'^\d{1,2}$');
final RegExp _loneYear = RegExp(r'^(?:19|20)\d{2}$');

// Returns how many texts from `at` on print one date between them, such as "28" and "DEC" in a column of
// their own, with or without a year. Returns 0 when they don't.
int scanDateTexts(List<String> texts, int at, DateWords words) {
  if (at + 1 >= texts.length) return 0;
  String first = foldDateText(texts[at]).trim(), second = foldDateText(texts[at + 1]).trim();
  bool dayFirst = _loneDay.hasMatch(first) && words.loneMonth.hasMatch(second);
  if (!dayFirst && !(words.loneMonth.hasMatch(first) && _loneDay.hasMatch(second))) return 0;
  return at + 2 < texts.length && _loneYear.hasMatch(texts[at + 2].trim()) ? 3 : 2;
}

// Returns `texts` with a date that several of them print joined into one text. A row that also prints a
// whole date in one text stays as it is.
List<String> joinScanDate(List<String> texts, DateTime today, DateWords words, {bool dayFirst = true}) {
  bool isDate(String text) => readScanDate(text, today, words, dayFirst: dayFirst, wholeText: true) != null;
  for (int i = 0; i + 1 < texts.length; i++) {
    int count = scanDateTexts(texts, i, words);
    if (count == 0) continue;
    // The month alone can read as a weekday, such as "mar", so only the other texts count.
    List<String> before = texts.sublist(0, i), after = texts.sublist(i + count);
    String date = texts.sublist(i, i + count).join(" ");
    return before.any(isDate) || after.any(isDate) || !isDate(date) ? texts : [...before, date, ...after];
  }
  return texts;
}

// Returns whether `text` names a month of a year, such as "December 2026", which heads the total of a month.
bool isScanMonth(String text, DateWords words) => words.monthOfYear.hasMatch(foldDateText(text).trim());

// An amount printed in a row.
class ScanAmount {
  const ScanAmount({
    required this.value,
    required this.negative,
    required this.explicitSign,
    this.currency,
    this.currencyText,
    required this.textIndex,
  });

  // Absolute value.
  final double value;
  // The sign the row printed: a minus or brackets.
  final bool negative;
  // Whether the row printed a sign at all.
  final bool explicitSign;
  // The lower-case code, null when the row printed none or an unknown one.
  final String? currency;
  // What the row printed as the currency, when it printed anything.
  final String? currencyText;
  final int textIndex;

  double get signed => negative ? -value : value;
}

const String _currencyToken = r'[A-Za-z]{3}|€|\$|£|¥|₽|₺|₴|zł|kč|лв';
final RegExp _amountPattern = RegExp(
  "^(?<s1>[-+\u2212\u2013\u2014])?\\s*(?<c1>$_currencyToken)?\\s*(?<s2>[-+\u2212\u2013\u2014])?\\s*"
  "(?<num>\\d[\\d .,'\u00A0\u202F]*\\d|\\d)\\s*(?<c2>$_currencyToken)?\$",
  caseSensitive: false,
);

// Find a currency right after or right before a number in the text of a row. After it, the currency can also be
// the next text on its own.
final RegExp scanCurrencyAfter =
    RegExp("^\\s*(?:\\|\\s*(?=(?:$_currencyToken)\\s*(?:\\||\$)))?($_currencyToken)(?![\\p{L}\\d])", unicode: true);
final RegExp scanCurrencyBefore = RegExp("(?<![\\p{L}\\d])($_currencyToken)\\s*\$", unicode: true);

// Reads `text` as a whole amount: a number with an optional sign and an optional currency code or
// symbol on either side. Returns null for anything else, a date included.
ScanAmount? readScanAmount(
  String text, {
  int textIndex = 0,
  String decimalSeparator = statementDecimalAuto,
  DateWords? words,
}) {
  String t = text.replaceAll(RegExp(r'[\u00A0\u202F]'), " ").trim();
  bool brackets = false;
  RegExpMatch? bracketed = RegExp(r'^([^()]*)\(([^()]+)\)([^()]*)$').firstMatch(t);
  if (bracketed != null) {
    brackets = true;
    t = "${bracketed[1]} ${bracketed[2]} ${bracketed[3]}".trim();
  }
  RegExpMatch? m = _amountPattern.firstMatch(t);
  if (m == null) return null;
  String? currencyText = m.namedGroup("c1") ?? m.namedGroup("c2");
  // "28 dec" is a date. English and Romanian names count in every scan, because no currency has one.
  if (currencyText != null && (words ?? _commonWords).month(foldDateText(currencyText)) != null) return null;
  String? sign = m.namedGroup("s1") ?? m.namedGroup("s2");
  double? value = parseStatementAmount(m.namedGroup("num")!, decimalSeparator: decimalSeparator);
  if (value == null) return null;
  return ScanAmount(
    value: value.abs(),
    negative: brackets || (sign != null && sign != "+"),
    explicitSign: brackets || sign != null,
    currency: currencyText == null ? null : scanCurrencyOf(currencyText),
    currencyText: currencyText,
    textIndex: textIndex,
  );
}

final RegExp _pieceSeparator = RegExp(r'\n|,\s+|;\s*| · | • | \| ');

// Splits a text that names a whole payment, such as "Corner Shop, -12.34 RON, 23 dec. 2026", into its
// amount, its date and the words around them. Returns null unless the text holds both an amount with a
// currency and a date, because either one alone also appears in a merchant's name or a message. With
// `hasAmount` or `hasDate`, a pattern took that one out of the text already, and the other one is enough.
List<String>? splitScanPayment(
  String text,
  DateTime today,
  DateWords names, {
  bool dayFirst = true,
  bool hasAmount = false,
  bool hasDate = false,
}) {
  List<(int, int)> pieces = [];
  int start = 0;
  for (RegExpMatch cut in _pieceSeparator.allMatches(text)) {
    pieces.add((start, cut.start));
    start = cut.end;
  }
  pieces.add((start, text.length));

  List<String> out = [];
  // Where the words that are neither the amount nor the date begin.
  int? words;
  int wordsEnd = 0;
  void closeWords() {
    if (words != null && wordsEnd > words!) out.add(text.substring(words!, wordsEnd));
    words = null;
  }

  bool amount = hasAmount;
  bool date = hasDate;
  for (int i = 0; i < pieces.length;) {
    int taken = 0;
    if (!amount && readScanAmount(text.substring(pieces[i].$1, pieces[i].$2), words: names)?.currency != null) {
      amount = true;
      taken = 1;
    }
    // A date can hold commas of its own, as in "Wed, Dec 23, 2026, 18:42".
    for (int n = 4; n > 0 && taken == 0 && !date; n--) {
      if (i + n > pieces.length) continue;
      String run = text.substring(pieces[i].$1, pieces[i + n - 1].$2);
      if (readScanDate(run, today, names, dayFirst: dayFirst, wholeText: true) != null) taken = n;
    }
    if (taken == 0) {
      words ??= pieces[i].$1;
      wordsEnd = pieces[i].$2;
      i++;
      continue;
    }
    closeWords();
    String found = text.substring(pieces[i].$1, pieces[i + taken - 1].$2);
    if (readScanAmount(found, words: names) == null) date = true;
    out.add(found);
    i += taken;
  }
  closeWords();
  return amount && date ? out : null;
}

final RegExp _balanceLabel =
    RegExp(r'^(sold(?:ul)?(?: disponibil| curent)?|balance|available(?: balance| credit)?|disponibil|credit disponibil)\s*[:\-]?\s*', caseSensitive: false);

// Returns the text without a leading balance label, with the label. Returns null when the text
// has no such label.
(String label, String rest)? splitBalanceLabel(String text) {
  String folded = foldDiacritics(text.trim());
  RegExpMatch? m = _balanceLabel.firstMatch(folded);
  if (m == null) return null;
  return (text.trim().substring(0, m.end).replaceAll(RegExp(r'[:\-\s]+$'), ""), text.trim().substring(m.end));
}

final RegExp _categoryLabel = RegExp(r'^categor(?:ia|ie|y)\b\s*[:\-]?\s*\S', caseSensitive: false);

// Returns whether a text names the category that the app gave the payment, such as "Category: Transport".
// Apps describe the icon of a category this way.
bool isScanCategoryLabel(String text) => _categoryLabel.hasMatch(text.trim());

// Status words that mark a payment as not final, folded to lower case.
const List<String> scanPendingWords = [
  "pending", "in procesare", "in asteptare", "autorizat", "authorised", "authorized", "rezervat",
  "reserved", "on hold", "processing",
];

// Status words that mark a payment as one that did not happen.
const List<String> scanVoidWords = [
  "declined", "respins", "refuzat", "refused", "anulat", "cancelled", "canceled", "failed",
  "esuat", "reversed", "stornat", "rejected",
];

// Returns the status a text states when it is one of the status words, else null.
ExternalRowStatus? scanStatusOf(String text) {
  String t = foldDiacritics(text).toLowerCase().replaceAll(RegExp(r'[^a-z ]'), " ").replaceAll(RegExp(r' +'), " ").trim();
  if (t.isEmpty) return null;
  for (String word in scanVoidWords) {
    if (t == word) return ExternalRowStatus.voided;
  }
  for (String word in scanPendingWords) {
    if (t == word) return ExternalRowStatus.pending;
  }
  return null;
}

final RegExp _mccPattern = RegExp(r'\bMCC\s*[=:]?\s*(\d{4})\b', caseSensitive: false);

// Returns the merchant category code in `text`, else null.
int? readScanMcc(String text) {
  RegExpMatch? m = _mccPattern.firstMatch(text);
  return m == null ? null : int.parse(m[1]!);
}

final RegExp _bracketedMcc =
    RegExp(r'\s*\(\s*MCC\s*[=:]?\s*\d{4}\b(?:[^()]|\([^()]*\))*\)\s*', caseSensitive: false);

// Returns `text` without its merchant category code: without the brackets that hold the code and its
// description, or else without everything from the code on. "Corner Shop (MCC=5411 Grocery Stores)" gives
// "Corner Shop", and a text that only names the code gives an empty one.
String withoutScanMcc(String text) {
  String rest = text.replaceFirst(_bracketedMcc, " ");
  RegExpMatch? open = _mccPattern.firstMatch(rest);
  if (open != null) rest = rest.substring(0, open.start);
  return rest.replaceAll(RegExp(r'[\s(\[,;:·|-]+$'), "").trim();
}

// Returns whether a text is only a card number's tail, such as "•• 1234" or "**** 1234".
bool isCardTail(String text) =>
    RegExp(r'^[•*·xX.\s]{2,}\d{4}$|^(card|cardul)\s*[•*·xX.\s]*\d{4}$', caseSensitive: false)
        .hasMatch(text.trim());

// Words that say money came in, folded to lower case.
const List<String> scanCreditWords = [
  "received", "primit", "incasare", "refund", "rambursare", "salary", "salariu", "deposit",
  "cashback", "incoming",
];

// Returns whether a text holds one of the credit words as a word.
bool hasCreditWord(String text) {
  String t = foldDiacritics(text).toLowerCase();
  return scanCreditWords.any((w) => RegExp("(?<![a-z])$w(?![a-z])").hasMatch(t));
}
