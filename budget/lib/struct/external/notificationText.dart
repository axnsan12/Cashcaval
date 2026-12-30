import 'package:budget/struct/external/scan/scanFields.dart' show scanKnownCurrencies;

// The words of a notification's text, as the template page shows them and as templates read them
// (docs/features/notification-templates.md §2): amounts with their currency and sign, dates, times and currencies
// that stand apart.

// The currencies whose amounts have three decimals.
const Set<String> _threeDecimals = {"bhd", "jod", "kwd", "lyd", "omr", "tnd"};

// Reads an amount as notifications print it: "1.234,56", "1,234.56", "1234,56", "1 234,56", "1'234.56", "32.5", with
// an optional sign and a currency on either side, also without a space: "RON1.234,56", "-RON12.50", "RON-12.50". A
// stop after the amount or after the currency, as in "Rs.450", is no separator.
//
// With `decimalSeparator` "auto", the last "." or "," is the decimal separator when one or two digits follow it. Before
// three digits, it groups thousands, except after a lone zero ("0.500") and in a `currency` with three decimals
// ("KWD 4.500"). Returns null when `text` holds no digits, or when it can't be told what a separator means, as in
// "1.234,567" or "KWD 4,500".
double? parseNotificationAmount(String text, {String decimalSeparator = "auto", String? currency}) {
  String core = text
      .trim()
      .replaceAll("\u2212", "-")
      .replaceAll(RegExp("[\\s$_amountSpaces'’]"), "");
  bool negative = RegExp(r'^[^\d]*-').hasMatch(core);
  core = core
      .replaceAll(RegExp(r'\p{L}[.,]', unicode: true), "")
      .replaceAll(RegExp(r'[^\d.,]'), "")
      .replaceAll(RegExp(r'[.,]+$'), "");
  if (!RegExp(r'\d').hasMatch(core)) return null;
  String? separator;
  if (decimalSeparator == "." || decimalSeparator == ",") {
    separator = decimalSeparator;
    int at = core.lastIndexOf(separator);
    if (at == -1) separator = null;
  } else {
    int last = core.lastIndexOf(RegExp(r'[.,]'));
    int decimals = last == -1 ? 0 : core.length - last - 1;
    if (last > 0 && decimals > 2) {
      String before = core.substring(0, last);
      bool grouped = decimals == 3 && RegExp("^\\d{1,3}(?:[${core[last]}]\\d{3})*\$").hasMatch(before);
      bool several = before.contains(RegExp(r'[.,]'));
      if (before == "0") {
        separator = core[last];
      } else if (decimals == 3 && _threeDecimals.contains(currency) && !(grouped && several)) {
        // "KWD 4,500" is four and a half in one country and thousands in another.
        if (grouped && core[last] == ",") return null;
        separator = core[last];
      } else if (!grouped) {
        return null;
      }
    } else if (decimals > 0 && decimals <= 2) {
      separator = core[last];
    }
  }
  String whole = core;
  String fraction = "";
  if (separator != null) {
    int at = core.lastIndexOf(separator);
    whole = core.substring(0, at);
    fraction = core.substring(at + 1).replaceAll(RegExp(r'[.,]'), "");
  }
  whole = whole.replaceAll(RegExp(r'[.,]'), "");
  double? value = double.tryParse("${whole.isEmpty ? "0" : whole}.${fraction.isEmpty ? "0" : fraction}");
  if (value == null) return null;
  return negative ? -value : value;
}

// The currency codes that a sample's words are compared with, in lower case: the ones a scan knows and the
// rest of ISO 4217. TOP and SOS are left out, because they are words in more names than amounts.
const Set<String> _currencyCodes = {
  ...scanKnownCurrencies,
  "afn", "all", "amd", "ang", "aoa", "awg", "azn", "bam", "bbd", "bdt", "bhd", "bif", "bmd", "bnd",
  "bob", "bsd", "btn", "bwp", "byn", "bzd", "cdf", "cop", "crc", "cup", "cve", "djf", "dop", "dzd",
  "ern", "etb", "fjd", "fkp", "gel", "ghs", "gip", "gmd", "gnf", "gtq", "gyd", "hnl", "htg", "iqd",
  "irr", "jmd", "jod", "kes", "kgs", "khr", "kmf", "kpw", "kwd", "kyd", "kzt", "lak", "lbp", "lkr",
  "lrd", "lsl", "lyd", "mga", "mkd", "mmk", "mnt", "mop", "mru", "mur", "mvr", "mwk", "mzn", "nad",
  "ngn", "nio", "npr", "omr", "pab", "pen", "pgk", "pkr", "pyg", "qar", "rwf", "sbd", "scr", "sdg",
  "shp", "sle", "srd", "ssp", "stn", "svc", "syp", "szl", "tjs", "tmt", "tnd", "ttd", "twd", "tzs",
  "ugx", "uyu", "uzs", "ves", "vuv", "wst", "xaf", "xcd", "xof", "xpf", "yer", "zmw", "zwg",
};

// The symbols and short names that notifications print for a currency, in lower case.
const Map<String, String> _currencySymbols = {
  "€": "eur",
  "\$": "usd",
  "us\$": "usd",
  "£": "gbp",
  "¥": "jpy",
  "₽": "rub",
  "₺": "try",
  "₴": "uah",
  "₹": "inr",
  "₪": "ils",
  "₩": "krw",
  "₫": "vnd",
  "฿": "thb",
  "₱": "php",
  "₦": "ngn",
  "₸": "kzt",
  "₾": "gel",
  "₼": "azn",
  "a\$": "aud",
  "au\$": "aud",
  "c\$": "cad",
  "ca\$": "cad",
  "hk\$": "hkd",
  "mx\$": "mxn",
  "nt\$": "twd",
  "nz\$": "nzd",
  "r\$": "brl",
  "s\$": "sgd",
  "lei": "ron",
  "zł": "pln",
  "kč": "czk",
  "ft": "huf",
  "лв": "bgn",
  "ksh": "kes",
  "rm": "myr",
  "rp": "idr",
  "tl": "try",
};

// The signs and short names that several currencies share. For an account in one of them, a sign means the account's own
// currency. For any other account, it means the one in `_currencySymbols`.
const Map<String, Set<String>> _sharedSigns = {
  "\$": {
    "usd", "ars", "aud", "bbd", "bmd", "bnd", "bsd", "bzd", "cad", "clp", "cop", "dop", "fjd", "gyd", "hkd",
    "jmd", "kyd", "lrd", "mxn", "nad", "nzd", "sbd", "sgd", "srd", "ttd", "twd", "uyu", "xcd",
  },
  "c\$": {"cad", "nio"},
  "£": {"gbp", "egp", "fkp", "gip", "lbp", "sdg", "shp", "ssp", "syp"},
  "¥": {"jpy", "cny"},
  "₩": {"krw", "kpw"},
  "lei": {"ron", "mdl"},
  "kr": {"sek", "dkk", "isk", "nok"},
  "rs": {"inr", "lkr", "mur", "npr", "pkr", "scr"},
};

// The ones among them that say nothing to an account in another currency.
const Set<String> _unclearNames = {"kr", "rs"};

// Matches the name of any currency above, in a Unicode pattern that ignores case. A name in letters has to stand apart
// from other letters, so that the end of a merchant's name isn't taken for one.
final String currencyNamePattern = () {
  bool isSign(String symbol) => RegExp(r'^\p{Sc}$', unicode: true).hasMatch(symbol);
  List<String> words = [
    ..._currencyCodes,
    ..._unclearNames,
    for (String symbol in _currencySymbols.keys)
      if (!isSign(symbol)) RegExp.escape(symbol),
  ]..sort((a, b) => b.length.compareTo(a.length));
  return r'(?:(?<!\p{L})(?:' + words.join("|") + r')(?!\p{L})|[' + _currencySymbols.keys.where(isSign).join() + '])';
}();

String _bareCurrency(String text) => text.trim().replaceAll(RegExp(r'[.:,;]+$'), "").toLowerCase();

// Returns the lower-case currency code a notification prints: a three-letter code or a symbol such as "€" or "lei". A
// symbol that several currencies share, such as "$", is the one of `account`, the currency of the account that gets the
// payment, when it uses the symbol. Null for anything else.
String? notificationCurrency(String? text, {String? account}) {
  if (text == null) return null;
  String t = _bareCurrency(text);
  if (account != null && (_sharedSigns[t]?.contains(account.toLowerCase()) ?? false)) return account.toLowerCase();
  if (_currencySymbols[t] case String symbol) return symbol;
  return RegExp(r'^[a-z]{3}$').hasMatch(t) ? t : null;
}

// Returns whether a printed name, such as "kr", can't tell its currency to an account in `account`.
bool isUnclearCurrency(String? text, {String? account}) =>
    text != null && _unclearNames.contains(_bareCurrency(text)) && notificationCurrency(text, account: account) == null;

final RegExp _wholeCurrency = RegExp("^$currencyNamePattern\$", unicode: true, caseSensitive: false);

// Returns whether a word that stands apart from any number names a currency. A code counts in capitals only:
// "RON 12.50" is an amount, "Ron 12.50" a person and a number.
bool namesCurrency(String word) =>
    _wholeCurrency.hasMatch(word) &&
    (!_currencyCodes.contains(word.toLowerCase()) || word == word.toUpperCase());

// What a word of a sample is.
enum NotificationTokenKind {
  // A number with its sign and its currency, when it has them: "RON 12.50", "12,50 lei", "-€5", "4821".
  amount,
  // A currency away from any number.
  currency,
  date,
  time,
  word,
  // A run of punctuation or other characters.
  sign,
}

// One word of a sample, as the template page shows it, with its place in the text.
class NotificationToken {
  const NotificationToken(this.text, this.start, this.end, this.kind, {this.currency, this.line = 0});
  final String text;
  final int start;
  final int end;
  final NotificationTokenKind kind;
  // The currency of an amount, as printed.
  final String? currency;
  // The line of the text that it stands on.
  final int line;

  bool get isAmount => kind == NotificationTokenKind.amount;
  bool get isWord => kind == NotificationTokenKind.word;
  bool get isSign => kind == NotificationTokenKind.sign;
  // Whether it is digits alone, as a card's last ones are.
  bool get isDigits => RegExp(r'^\d+$').hasMatch(text);
}

const String signPattern = r'[+\-−]';
const String datePattern = r'(?:\d{4}-\d{2}-\d{2}|\d{1,2}[./\-]\d{1,2}[./\-](?:\d{4}|\d{2}))(?!\d)';
const String timePattern = r'\d{1,2}:\d{2}(?::\d{2})?(?!\d)';
// The spaces that group digits and are never the space between two words.
const String _amountSpaces = r'\u00A0\u202F\u2009';
// What stands between the digits of one number. An apostrophe does only before three digits.
const String _inNumber = "(?:[\\d.,$_amountSpaces]|['’](?=\\d{3}(?!\\d)))";
const String _number = "\\d$_inNumber*";
const String _alphanumeric = r'[\p{L}\p{N}]';

// A piece of a text before amounts are put together: a number, its currency and its sign are three.
class _Piece {
  const _Piece(this.match, this.kind);
  final RegExpMatch match;
  final String? kind;
  String get text => match[0]!;
  int get start => match.start;
  int get end => match.end;
}

final RegExp _pieces = () {
  String amountAhead = "(?=$signPattern?$_number(?!$_alphanumeric))";
  String signedAhead = "(?=$signPattern(?:$currencyNamePattern\\.?[^\\S\\n]?)?\\d)";
  String spacedDigits = r'\d{1,3}(?: \d{3})+';
  return RegExp(
    [
      // The currency attached to a number: "RON" in "RON12.50", "-RON12.50" and "12.50RON". The number has to
      // end the word, so a name such as "ALL4YOU" stays whole.
      "(?<currency>(?<!$_alphanumeric)$currencyNamePattern\\.?$amountAhead|(?<=\\d)$currencyNamePattern(?!$_alphanumeric))",
      // The sign of an amount. A hyphen between two digits is none.
      "(?<sign>$signedAhead(?:(?<!$_alphanumeric)|(?<=$currencyNamePattern\\.?))$signPattern)",
      "(?<date>(?<![\\p{L}\\d.,])$datePattern)",
      "(?<time>(?<![\\p{L}\\d:])$timePattern)",
      // A number with its separators. Spaces group its digits only where decimals or a currency show that it is an
      // amount.
      "(?<number>(?<![\\d.,])$spacedDigits(?:[.,]\\d{1,2}(?!\\d)|(?=[^\\S\\n]?$currencyNamePattern))"
          "|(?<=$currencyNamePattern\\.?[^\\S\\n]?)$spacedDigits(?![\\d.,]\\d|\\d)"
          "|\\d$_inNumber*\\d|\\d)",
      // A dollar with the letters of its country, such as "US$".
      r"\p{L}{1,3}\$(?!\p{L})",
      // A word with the joiners merchants use.
      "$_alphanumeric[\\p{L}\\p{N}*&_\\-/.'’]*$_alphanumeric|$_alphanumeric",
      // A currency symbol, or a run of punctuation up to the sign of an amount.
      "\\p{Sc}|(?:(?!$signedAhead)[^\\s\\p{L}\\p{N}\\p{Sc}])+|$signPattern",
    ].join("|"),
    unicode: true,
    caseSensitive: false,
  );
}();

// Splits a sample into the words that the template page shows. A number, its currency and its sign are one word, with
// or without a space between them.
List<NotificationToken> notificationTokens(String text) {
  List<_Piece> pieces = [
    for (RegExpMatch m in _pieces.allMatches(text))
      _Piece(
        m,
        ["currency", "sign", "date", "time", "number"].where((k) => m.namedGroup(k) != null).firstOrNull,
      ),
  ];
  bool isNumber(int i) => i >= 0 && i < pieces.length && pieces[i].kind == "number";
  bool sameLine(int i, int j) => !text.substring(pieces[i].end, pieces[j].start).contains("\n");
  bool isCurrency(int i) =>
      i >= 0 && i < pieces.length && (pieces[i].kind == "currency" || namesCurrency(pieces[i].text));

  bool hasDecimals(int i) => RegExp(r'[.,]\d{1,2}$').hasMatch(pieces[i].text);
  bool joined(int i) => pieces[i].end == pieces[i + 1].start;

  // Finds the number of each currency. Between two numbers, a currency belongs to the one it is joined to, then to the
  // one that has no other, then to the first when only that has decimals: "5.00 RON 3 items". Otherwise nobody can tell,
  // as in "4821 EUR 41.50", and the currency is a word of its own, which a tap on either number takes along. A number
  // between two currencies has the one after it, as in "account RON 24.50 EUR", unless it is joined to the first.
  Map<int, int> numberOf = {};
  Map<int, int> currencyOf = {};
  for (int c = 0; c < pieces.length; c++) {
    if (!isCurrency(c)) continue;
    int? left = isNumber(c - 1) && sameLine(c - 1, c) && !currencyOf.containsKey(c - 1) ? c - 1 : null;
    // The last digits of a card, as in "••4821", are no amount.
    if (left != null && left > 0 && joined(left - 1) && RegExp(r'[*•●·#]$').hasMatch(pieces[left - 1].text)) left = null;
    int after = c + 1 < pieces.length && pieces[c + 1].kind == "sign" ? c + 2 : c + 1;
    int? right = isNumber(after) && sameLine(c, after) ? after : null;
    int? number = left ?? right;
    bool rightHasOwn = right != null &&
        isCurrency(right + 1) &&
        sameLine(right, right + 1) &&
        (joined(right) || !isNumber(right + 2) || !sameLine(right + 1, right + 2));
    if (left == null && rightHasOwn && !joined(c)) number = null;
    if (left != null && right != null) {
      if (joined(left) != joined(c)) {
        number = joined(left) ? left : right;
      } else if (!rightHasOwn && !(hasDecimals(left) && !hasDecimals(right))) {
        number = null;
      }
    }
    if (number == null) continue;
    numberOf[c] = number;
    currencyOf[number] = c;
  }

  List<NotificationToken> tokens = [];
  int line = 0;
  int from = 0;
  void add(int first, int last, NotificationTokenKind kind, {int? currency}) {
    line += "\n".allMatches(text.substring(from, pieces[first].start)).length;
    from = pieces[first].start;
    tokens.add(NotificationToken(
      text.substring(pieces[first].start, pieces[last].end),
      pieces[first].start,
      pieces[last].end,
      kind,
      currency: currency == null ? null : pieces[currency].text,
      line: line,
    ));
  }

  int i = 0;
  while (i < pieces.length) {
    // An amount starts at its sign, its currency or its number.
    int at = pieces[i].kind == "sign" && i + 1 < pieces.length ? i + 1 : i;
    int number = numberOf[at] ?? at;
    if (number >= at && isNumber(number)) {
      int? currency = currencyOf[number];
      int last = currency != null && currency > number ? currency : number;
      add(i, last, NotificationTokenKind.amount, currency: currency);
      i = last + 1;
      continue;
    }
    _Piece piece = pieces[i];
    add(
      i,
      i,
      switch (piece.kind) {
        "date" => NotificationTokenKind.date,
        "time" => NotificationTokenKind.time,
        "sign" => NotificationTokenKind.sign,
        _ when namesCurrency(piece.text) => NotificationTokenKind.currency,
        _ when RegExp("^$_alphanumeric|\\p{Sc}", unicode: true).hasMatch(piece.text) => NotificationTokenKind.word,
        _ => NotificationTokenKind.sign,
      },
    );
    i++;
  }
  return tokens;
}

// Digits with their decimals, as an amount prints them. Which of three digits are decimals is for
// `parseNotificationAmount` to say.
const String _plainAmount = "\\d{1,3}(?:[$_amountSpaces.,'’]\\d{3})+(?:[.,]\\d{1,3})?|\\d+(?:[.,]\\d{1,3})?";
const String _spacedAmount = "\\d{1,3}(?:[ $_amountSpaces.,'’]\\d{3})+(?:[.,]\\d{1,3})?|\\d+(?:[.,]\\d{1,3})?";
// An amount doesn't start or end inside another number, a date, a time or a word.
const String _amountStart = r"(?<![\p{L}\d]|\d[.,:/\-'’])";
const String _amountEnd = r"(?!\d|[.,:/\-'’]\d)";
// Where a currency after its number ends the amount. A currency with a number after it, as in "BAR 24 RON 5.00", belongs
// to that number. A date or a time is none.
const String _noNumberAfter = "(?![^\\S\\n]*(?!$datePattern|$timePattern)$signPattern?\\d)";

// The amount in the patterns of versions up to 7.4.0, and the same with the separators and the end of an amount here.
const String _earlierAmount =
    r'(?<amount>[+\-−]?(?:\d{1,3}(?:[ \u00A0\u202F.,]\d{3})+(?:[.,]\d{1,2})?|\d+(?:[.,]\d{1,2})?))';
String withWholeAmounts(String pattern) =>
    pattern.replaceFirst(_earlierAmount, "(?<amount>$signPattern?(?:$_spacedAmount))$_amountEnd");

// Returns the pattern of an amount with its currency on either side, with or without a space, because one app can print
// "RON 24.50" one day and "24,50 RON" the next. A currency before its number can end in a stop, as in "Rs.450".
//
// - With `needsCurrency`, a number alone is none.
// - `beforeNumber` says that the sample has a number right after the amount, so one may follow its currency.
// - Without `spaces`, a space doesn't group digits. It then can't join the end of a name to the amount after it.
// - With `groups`, the parts are in named groups. A pattern can use a group's name once, so an amount that comes before its
//   currency is in "amountFirst" and "currencyAfter". When a currency stands on both sides, the one after the number is in
//   "currencyBeside", and "gap" is what stands before the number (`currencyRead`).
// - Without `groups`, the currency after the number is only taken when nothing else needs it.
String amountPattern({
  required bool needsCurrency,
  bool beforeNumber = false,
  bool spaces = true,
  bool groups = false,
}) {
  String part(String name, String pattern) => groups ? "(?<$name>$pattern)" : "(?:$pattern)";
  String digits = "$signPattern?(?:${spaces ? _spacedAmount : _plainAmount})";
  String after = "\\s*${part("currencyAfter", currencyNamePattern)}${beforeNumber ? "" : _noNumberAfter}";
  String beside = "(?=(?:[^\\S\\n]*(?<currencyBeside>(?<=\\d)$currencyNamePattern|(?<=\\s)$currencyNamePattern$_noNumberAfter))?)";
  return "(?:${part("sign", signPattern)}?${part("currency", "$currencyNamePattern\\.?")}${part("gap", "\\s*")}"
      "${part("amount", digits)}$_amountEnd${groups ? beside : ""}"
      "|$_amountStart${part("amountFirst", digits)}"
      "${needsCurrency ? after : "(?:$after)?${groups ? "" : "?"}(?!\\p{L})"}$_amountEnd)";
}

// Returns the currency of an amount that an `amountPattern` with groups found, as printed.
String? currencyRead(String? Function(String group) group) {
  String? beside = group("currencyBeside");
  if (beside != null && group("gap") != "" && namesCurrency(beside)) return beside;
  return (group("currency") ?? group("currencyAfter") ?? group("currencyApart"))?.trim();
}

// Reads an amount before its account is known. One that only an account with three decimals can tell, such as
// "1,234.500", is read as such an account would.
double? amountBeforeAccount(String text, {String decimalSeparator = "auto", String? currency}) =>
    parseNotificationAmount(text, decimalSeparator: decimalSeparator, currency: currency) ??
    (currency == null ? parseNotificationAmount(text, decimalSeparator: decimalSeparator, currency: "kwd") : null);

// Returns the pattern of an amount as the sample prints it, with the groups that versions up to 7.4.0 know: "amount" and
// "currency". `currencyFirst` is null for one without a currency.
String amountPatternOfEarlierVersions({required bool? currencyFirst, required bool beforeNumber}) {
  String amount = "(?<amount>$signPattern?(?:$_spacedAmount))$_amountEnd";
  return switch (currencyFirst) {
    null => "$_amountStart$amount",
    true => "$signPattern?(?<currency>$currencyNamePattern)\\.?\\s*$amount",
    false => "$_amountStart(?<amount>$signPattern?(?:$_spacedAmount))\\s*(?<currency>$currencyNamePattern)"
        "${beforeNumber ? "" : _noNumberAfter}$_amountEnd",
  };
}
