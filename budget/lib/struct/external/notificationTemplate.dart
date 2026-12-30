import 'dart:convert';

import 'package:budget/database/externalEnums.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:crypto/crypto.dart';

// Notification templates (docs/features/external-accounts.md §7.1.3, EA-16): what a bank app's
// notification says, read into a ParsedRow. Two kinds exist:
//
// - "marked": a pattern that the template builder writes from the words the user tapped in a
//   sample, with the fixed words around them as anchors;
// - "delimiters": a configuration converted from Cashew, which cuts the title and the amount out of
//   Cashew's message format by the text before and after each.
//
// A template's "contains" filter tells transactions from other notifications (login codes, offers).
// A notification that passes the filter but yields no amount or merchant is a parse failure, which
// the source keeps as a sample (EA-35).

// A notification as the listener stored it.
class CapturedNotification {
  const CapturedNotification({
    required this.id,
    required this.package,
    required this.postTime,
    this.key = "",
    this.title = "",
    this.text = "",
  });

  factory CapturedNotification.fromMap(Map<Object?, Object?> map) => CapturedNotification(
        id: (map["id"] ?? "${map["key"]}@${map["postTime"]}").toString(),
        key: (map["key"] ?? "").toString(),
        package: (map["package"] ?? "").toString(),
        postTime: DateTime.fromMillisecondsSinceEpoch((map["postTime"] as num?)?.toInt() ?? 0),
        title: (map["title"] ?? "").toString(),
        text: (map["text"] ?? "").toString(),
      );

  final String id;
  final String key;
  final String package;
  final DateTime postTime;
  final String title;
  final String text;

  Map<String, Object?> toMap() => {
        "id": id,
        "key": key,
        "package": package,
        "postTime": postTime.millisecondsSinceEpoch,
        "title": title,
        "text": text,
      };

  // The text that marked templates read: the title on the first line when there is one, then the
  // text.
  String get message => title.trim().isEmpty ? text : "${title.trim()}\n$text";

  // The message as Cashew built it, which converted Cashew configurations cut their fields from.
  String get cashewMessage =>
      "Package name: $package\nNotification removed: false\n\n----\n\n"
      "Notification Title: $title\n\nNotification Content: $text";

  // The row's source reference (§7.1.2): a hash of the app, title and text, and the post time
  // rounded down to 10 minutes, so a notification that Android posts again makes no second row.
  String get sourceRef {
    String hash = sha256.convert(utf8.encode(jsonEncode([package, title, text]))).toString();
    int slot = postTime.millisecondsSinceEpoch ~/ const Duration(minutes: 10).inMilliseconds;
    return "n:$hash@${slot * 10}";
  }
}

// The currencies whose amounts have three decimals.
const Set<String> _threeDecimals = {"bhd", "jod", "kwd", "lyd", "omr", "tnd"};

// Reads an amount as notifications print it: "1.234,56", "1,234.56", "1234,56", "1 234,56", "32.5", with
// an optional sign. With `decimalSeparator` "auto", the last "." or "," is the decimal separator when one or two digits
// follow it. Before three digits, it groups thousands, except after a lone zero ("0.500") and in a `currency` with
// three decimals ("KWD 4.500"). Returns null when `text` holds no digits, or when it can't be told what a separator
// means, as in "1.234,567" or "KWD 4,500".
double? parseNotificationAmount(String text, {String decimalSeparator = "auto", String? currency}) {
  String core = text
      .trim()
      .replaceAll("\u2212", "-")
      .replaceAll(RegExp(r'[\s\u00A0\u202F]'), "");
  bool negative = core.startsWith("-");
  core = core.replaceAll(RegExp(r'[^\d.,]'), "");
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

const Map<String, String> _currencySymbols = {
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
  "ft": "huf",
  "лв": "bgn",
};

// Returns the lower-case currency code a notification prints: a three-letter code or a symbol such
// as "€" or "lei". Null for anything else.
String? notificationCurrency(String? text) {
  if (text == null) return null;
  String t = text.trim().replaceAll(RegExp(r'[.:,;]+$'), "");
  String? symbol = _currencySymbols[t.toLowerCase()];
  if (symbol != null) return symbol;
  if (RegExp(r'^[A-Za-z]{3}$').hasMatch(t)) return t.toLowerCase();
  return null;
}

// What a template read from one notification.
class NotificationParse {
  const NotificationParse({
    this.amount,
    this.currency,
    this.merchant,
    this.number,
    this.credit = false,
    this.problem,
  });

  // The unsigned amount, as printed.
  final double? amount;
  final String? currency;
  final String? merchant;
  // The card or account number, as printed (usually the last digits).
  final String? number;
  // Whether money came in: a credit word appeared, or the amount carried a "+".
  final bool credit;
  // Why the notification couldn't be read. Null when it was read.
  final NotificationParseProblem? problem;

  bool get ok => problem == null;
  bool get isTransaction => problem != NotificationParseProblem.filtered;

  // The amount with its sign: money out is negative.
  double? get signedAmount => amount == null ? null : (credit ? amount!.abs() : -amount!.abs());
}

enum NotificationParseProblem {
  // The "contains" filter left it out: not a transaction.
  filtered,
  // It passed the filter, but the pattern didn't match it.
  noMatch,
  noAmount,
  noMerchant,
}

// The fields the template builder can mark in a sample.
enum NotificationField { amount, merchant, currency, number }

abstract class NotificationTemplate {
  const NotificationTemplate({
    this.contains = const [],
    this.creditWords = const [],
    this.defaultCategoryFk,
  });

  // Reads a template's stored definition. Returns null for a definition of an unknown type.
  static NotificationTemplate? fromDefinition(Map<String, Object?> definition) {
    switch (definition["type"]) {
      case "marked":
        return MarkedNotificationTemplate.fromDefinition(definition);
      case "delimiters":
        return DelimiterNotificationTemplate.fromDefinition(definition);
    }
    return null;
  }

  // Every entry must appear in the notification, case ignored.
  final List<String> contains;
  // Words that mean money came in, such as "received" or "refund".
  final List<String> creditWords;
  final String? defaultCategoryFk;

  Map<String, Object?> toDefinition();

  // The text this template reads from a notification.
  String textOf(CapturedNotification n);

  bool passesFilter(CapturedNotification n) {
    String text = textOf(n).toLowerCase();
    return contains.every((c) => c.trim().isEmpty || text.contains(c.toLowerCase()));
  }

  NotificationParse parse(CapturedNotification n);

  bool _hasCreditWord(String text) {
    String lower = text.toLowerCase();
    return creditWords.any((w) =>
        w.trim().isNotEmpty &&
        RegExp(r'(^|[^\p{L}])' + RegExp.escape(w.toLowerCase()) + r'($|[^\p{L}])', unicode: true)
            .hasMatch(lower));
  }
}

// A template that the builder wrote from marked words: a pattern with named groups "amount",
// "merchant" and optionally "currency" and "number".
class MarkedNotificationTemplate extends NotificationTemplate {
  const MarkedNotificationTemplate({
    required this.pattern,
    super.contains,
    super.creditWords,
    super.defaultCategoryFk,
    this.decimalSeparator = "auto",
  });

  factory MarkedNotificationTemplate.fromDefinition(Map<String, Object?> d) =>
      MarkedNotificationTemplate(
        pattern: (d["pattern"] ?? "").toString(),
        contains: _strings(d["contains"]),
        creditWords: _strings(d["creditWords"]),
        defaultCategoryFk: d["defaultCategoryFk"]?.toString(),
        decimalSeparator: (d["decimalSeparator"] ?? "auto").toString(),
      );

  final String pattern;
  final String decimalSeparator;

  @override
  Map<String, Object?> toDefinition() => {
        "type": "marked",
        "contains": contains,
        "pattern": pattern,
        "creditWords": creditWords,
        "decimalSeparator": decimalSeparator,
        "defaultCategoryFk": defaultCategoryFk,
      };

  @override
  String textOf(CapturedNotification n) => n.message;

  RegExp get _regExp => RegExp(pattern, caseSensitive: false, unicode: true);

  @override
  NotificationParse parse(CapturedNotification n) {
    if (!passesFilter(n)) return const NotificationParse(problem: NotificationParseProblem.filtered);
    String text = textOf(n);
    RegExpMatch? match;
    try {
      match = _regExp.firstMatch(text);
    } on FormatException {
      match = null;
    }
    if (match == null) return const NotificationParse(problem: NotificationParseProblem.noMatch);
    String? group(String name) =>
        match!.groupNames.contains(name) ? match.namedGroup(name)?.trim() : null;
    String? amountText = group("amount");
    String? currency = notificationCurrency(group("currency"));
    double? amount = amountText == null
        ? null
        : parseNotificationAmount(amountText, decimalSeparator: decimalSeparator, currency: currency);
    String? merchant = _cleanMerchant(group("merchant"));
    NotificationParseProblem? problem = amount == null
        ? NotificationParseProblem.noAmount
        : (merchant == null ? NotificationParseProblem.noMerchant : null);
    return NotificationParse(
      amount: amount?.abs(),
      currency: currency,
      merchant: merchant,
      number: group("number"),
      credit: (amount ?? 0) > 0 && (amountText ?? "").trim().startsWith("+") || _hasCreditWord(text),
      problem: problem,
    );
  }
}

// A configuration converted from Cashew (§6.7): the title and the amount are the text between two
// delimiters in Cashew's message format.
class DelimiterNotificationTemplate extends NotificationTemplate {
  const DelimiterNotificationTemplate({
    required this.titleBefore,
    required this.titleAfter,
    required this.amountBefore,
    required this.amountAfter,
    super.contains,
    super.creditWords,
    super.defaultCategoryFk,
    this.defaultTitle,
    this.walletFk,
  });

  factory DelimiterNotificationTemplate.fromDefinition(Map<String, Object?> d) {
    Object? contains = d["contains"];
    return DelimiterNotificationTemplate(
      contains: contains is List ? _strings(contains) : [if (contains != null) contains.toString()],
      titleBefore: (d["titleBefore"] ?? "").toString(),
      titleAfter: (d["titleAfter"] ?? "").toString(),
      amountBefore: (d["amountBefore"] ?? "").toString(),
      amountAfter: (d["amountAfter"] ?? "").toString(),
      defaultTitle: d["defaultTitle"]?.toString(),
      defaultCategoryFk: d["defaultCategoryFk"]?.toString(),
      walletFk: d["walletFk"]?.toString(),
      creditWords: _strings(d["creditWords"]),
    );
  }

  final String titleBefore;
  final String titleAfter;
  final String amountBefore;
  final String amountAfter;
  final String? defaultTitle;
  // The Cashew account the configuration added to: its external account receives the rows.
  final String? walletFk;

  @override
  Map<String, Object?> toDefinition() => {
        "type": "delimiters",
        "contains": contains.length == 1 ? contains.single : contains,
        "titleBefore": titleBefore,
        "titleAfter": titleAfter,
        "amountBefore": amountBefore,
        "amountAfter": amountAfter,
        "defaultTitle": defaultTitle,
        "defaultCategoryFk": defaultCategoryFk,
        "walletFk": walletFk,
        if (creditWords.isNotEmpty) "creditWords": creditWords,
      };

  @override
  String textOf(CapturedNotification n) => n.cashewMessage;

  // Returns the text between `before` and the next `after`, or null when either is missing.
  static String? _between(String text, String before, String after) {
    int start = text.indexOf(before);
    if (start == -1) return null;
    start += before.length;
    int end = after.isEmpty ? text.length : text.indexOf(after, start);
    if (end == -1) return null;
    return text.substring(start, end).replaceAll("\n", " ").trim();
  }

  @override
  NotificationParse parse(CapturedNotification n) {
    if (!passesFilter(n)) return const NotificationParse(problem: NotificationParseProblem.filtered);
    String text = textOf(n);
    String? amountText = _between(text, amountBefore, amountAfter);
    double? amount = amountText == null ? null : parseNotificationAmount(amountText);
    String? merchant = _cleanMerchant(_between(text, titleBefore, titleAfter)) ??
        _cleanMerchant(defaultTitle);
    return NotificationParse(
      amount: amount?.abs(),
      merchant: merchant,
      credit: _hasCreditWord(text),
      problem: amount == null
          ? NotificationParseProblem.noAmount
          : (merchant == null ? NotificationParseProblem.noMerchant : null),
    );
  }
}

List<String> _strings(Object? value) =>
    value is List ? [for (Object? v in value) if (v != null) v.toString()] : const [];

// Trims a merchant and the punctuation a sentence puts after it. Null when nothing is left.
String? _cleanMerchant(String? text) {
  if (text == null) return null;
  String t = text.replaceAll(RegExp(r'\s+'), " ").trim().replaceAll(RegExp(r'[.,;:]+$'), "").trim();
  return t.isEmpty ? null : t;
}

// One token of a sample, as the template builder shows it: a word, a number or a run of
// punctuation, with its place in the text.
class NotificationToken {
  const NotificationToken(this.text, this.start, this.end);
  final String text;
  final int start;
  final int end;

  bool get isNumber => RegExp(r'^[+\-−]?\d[\d.,\u00A0\u202F]*$').hasMatch(text);
  bool get isWord => RegExp(r'^[\p{L}\p{N}]', unicode: true).hasMatch(text) && !isNumber;
}

final RegExp _tokenPattern = RegExp(
  // A number with its separators, a word with the joiners merchants use, or a run of punctuation.
  r'\d[\d.,\u00A0\u202F]*\d|\d|[\p{L}\p{N}][\p{L}\p{N}*&_\-/.'
  "'"
  r'’]*[\p{L}\p{N}]|[\p{L}\p{N}]|[^\s\p{L}\p{N}]+',
  unicode: true,
);

// Splits a sample into the tokens the template builder shows.
List<NotificationToken> notificationTokens(String text) => [
      for (RegExpMatch m in _tokenPattern.allMatches(text))
        NotificationToken(text.substring(m.start, m.end), m.start, m.end),
    ];

const String _amountGroup =
    r'(?<amount>[+\-−]?(?:\d{1,3}(?:[ \u00A0\u202F.,]\d{3})+(?:[.,]\d{1,2})?|\d+(?:[.,]\d{1,2})?))';
const String _currencyGroup = r'(?<currency>[^\s\d.,:;()]{1,4})';
const String _numberGroup = r'(?<number>\d+)';

// Builds a marked template from a sample and the token ranges the user marked: `marks` maps each
// field to its first and last token, inclusive. Amount and merchant are required. The pattern keeps
// the sample's other tokens as anchors: everything before the last field, and after it the tokens
// up to the next number, which end a merchant that the sentence continues after. Numbers among the
// anchors match any number, and whitespace matches any whitespace. `contains` defaults to the words
// right before the amount.
MarkedNotificationTemplate buildMarkedTemplate(
  String sample,
  Map<NotificationField, (int, int)> marks, {
  List<String> creditWords = const [],
  List<String>? contains,
  String? defaultCategoryFk,
}) {
  if (!marks.containsKey(NotificationField.amount) || !marks.containsKey(NotificationField.merchant)) {
    throw ArgumentError("A template needs the amount and the merchant marked");
  }
  List<NotificationToken> tokens = notificationTokens(sample);
  Map<int, (NotificationField, int)> fieldAt = {
    for (MapEntry<NotificationField, (int, int)> e in marks.entries) e.value.$1: (e.key, e.value.$2),
  };
  bool marked(int i) => marks.values.any((r) => i >= r.$1 && i <= r.$2);
  int lastFieldEnd = marks.values.map((r) => r.$2).reduce((a, b) => a > b ? a : b);
  int limit = lastFieldEnd + 1;
  while (limit < tokens.length && !tokens[limit].isNumber) {
    limit++;
  }

  StringBuffer pattern = StringBuffer();
  int i = 0;
  while (i < limit) {
    if (i > 0 && tokens[i].start > tokens[i - 1].end) pattern.write(r'\s*');
    (NotificationField, int)? field = fieldAt[i];
    if (field == null) {
      pattern.write(tokens[i].isNumber ? r'[\d.,]+' : RegExp.escape(tokens[i].text));
      i++;
      continue;
    }
    var (kind, last) = field;
    switch (kind) {
      case NotificationField.amount:
        pattern.write(_amountGroup);
      case NotificationField.currency:
        pattern.write(_currencyGroup);
      case NotificationField.number:
        pattern.write(_numberGroup);
      case NotificationField.merchant:
        // A merchant that ends the pattern runs to the end of its line.
        pattern.write(last + 1 >= limit ? r'(?<merchant>[^\n]+)' : r'(?<merchant>.+?)');
    }
    i = last + 1;
  }

  List<String> filter = contains ??
      () {
        List<String> wordsBefore(int start) {
          List<String> words = [];
          for (int j = start - 1; j >= 0 && words.length < 2; j--) {
            if (marked(j) || tokens[j].isNumber) break;
            if (tokens[j].isWord) words.insert(0, tokens[j].text);
          }
          return words;
        }

        List<String> words = wordsBefore(marks[NotificationField.amount]!.$1);
        if (words.isEmpty) words = wordsBefore(marks[NotificationField.merchant]!.$1);
        return words.isEmpty ? const <String>[] : [words.join(" ")];
      }();
  return MarkedNotificationTemplate(
    pattern: pattern.toString(),
    contains: filter,
    creditWords: creditWords,
    defaultCategoryFk: defaultCategoryFk,
  );
}

// Returns the row a parsed notification makes for an account in `accountCurrency`: the post time is
// the event time; an amount in another currency is kept as the original amount only.
ParsedRow notificationRow(
  CapturedNotification n,
  NotificationParse parse, {
  required String accountCurrency,
  required String parserVersion,
}) {
  double? signed = parse.signedAmount;
  bool foreign = parse.currency != null && parse.currency != accountCurrency.toLowerCase();
  return ParsedRow(
    eventDate: n.postTime,
    eventTimeKnown: true,
    status: ExternalRowStatus.pending,
    amount: foreign ? null : signed,
    originalAmount: foreign ? signed : null,
    originalCurrency: foreign ? parse.currency : null,
    counterparty: parse.merchant,
    sourceId: n.sourceRef,
    raw: {"notification": n.toMap(), if (parse.number != null) "number": parse.number},
    parserVersion: parserVersion,
  );
}
