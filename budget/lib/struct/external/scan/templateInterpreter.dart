import 'package:budget/database/externalEnums.dart';
import 'package:budget/struct/external/patternSafety.dart';
import 'package:budget/struct/external/scan/classifier.dart';
import 'package:budget/struct/external/scan/scanFields.dart';
import 'package:budget/struct/external/scan/scanRows.dart';
import 'package:budget/struct/external/statementTableParser.dart';

// Scan templates (docs/features/external-accounts.md §5.4 and §7.8): a regex per field with named
// groups, the number separator, sign words, status words and the heading shape of one app. A pattern says
// where a field stands in the texts of a row, joined with `scanRowSeparator`. What stands there is read by
// Cashcaval's code: month names, currency codes and number formats.
//
// Every pattern is optional. A field without one is automatic: the patterns take their texts out of the row,
// and the built-in rules (classifier.dart) read the texts that are left. They also read a field whose pattern
// doesn't match a row, except the amount: such a row is left out. A template with nothing set reads like the
// built-in rules alone.

const String scanRowSeparator = " | ";

// The version of the template format.
const int scanTemplateVersion = 1;

// The fields a template can read, each with the named groups its pattern may hold.
const Map<String, List<String>> scanTemplateFields = {
  // `amount` is required in the pattern. It can hold the sign and the currency too, on either side of the
  // number, and `sign` and `currency` can hold them on their own.
  "amount": ["amount", "sign", "currency"],
  "originalAmount": ["amount", "sign", "currency"],
  "date": ["date"],
  "merchant": ["merchant"],
  "note": ["note"],
  "status": ["status"],
  "mcc": ["mcc"],
  "balanceAfter": ["amount", "currency"],
};

// Returns the pattern with Python and PCRE group syntax turned into Dart's.
String _dartPattern(String pattern) =>
    pattern.replaceAll("(?P<", "(?<").replaceAllMapped(RegExp(r'\(\?P=(\w+)\)'), (m) => "\\k<${m[1]}>");

// Finds a sign at the end of the text in front of an amount. A dash after a letter or a digit joins words.
final RegExp _signBefore = RegExp(r"(?:^|[^\p{L}\d])([-+\u2212\u2013\u2014])$", unicode: true);

// Matches a class of Unicode characters, such as `\p{L}`, which only a Unicode pattern understands.
final RegExp _unicodeClass = RegExp(r"\\[pP]\{");

RegExp? _compile(String pattern) {
  String dart = _dartPattern(pattern);
  // Unicode patterns refuse some harmless escapes, so a pattern is one only when it needs to be.
  for (bool unicode in [if (dart.contains(_unicodeClass)) true, false]) {
    try {
      return RegExp(dart, unicode: unicode);
    } on FormatException {
      continue;
    }
  }
  return null;
}

// The patterns of `_groupStart`, by the pattern and the group.
final Map<(String, String), RegExp?> _placingPatterns = {};

// Returns `pattern` with a group named "rest" at the end of the group `name`, which holds the text after it.
RegExp? _withRestAfter(RegExp pattern, String name) {
  String source = pattern.pattern;
  String opening = "(?<$name>";
  int start = source.indexOf(opening);
  if (start < 0) return null;
  start += opening.length;
  int depth = 1;
  bool inClass = false;
  int end = start;
  for (; end < source.length; end++) {
    String c = source[end];
    if (c == r"\") {
      end++;
    } else if (inClass) {
      inClass = c != "]";
    } else if (c == "[") {
      inClass = true;
    } else if (c == "(") {
      depth++;
    } else if (c == ")" && --depth == 0) {
      break;
    }
  }
  if (depth != 0) return null;
  try {
    return RegExp(
      "${source.substring(0, start)}(?:${source.substring(start, end)})(?=(?<rest>[^]*))${source.substring(end)}",
      unicode: pattern.isUnicode,
    );
  } on FormatException {
    return null;
  }
}

// Returns where `found`, the trimmed text of the group `name` in the match `m`, starts in `text`. A match gives no
// places of its groups, and an equal text can stand before the group, such as the day in "9 | DEC | Shop | 9 RON"
// before the amount.
int _groupStart(RegExpMatch m, String name, String found, String text) {
  int first = text.indexOf(found, m.start);
  int second = text.indexOf(found, first + 1);
  if (second < 0 || second >= m.end) return first;
  RegExp pattern = m.pattern as RegExp;
  RegExp? placing = _placingPatterns.putIfAbsent((pattern.pattern, name), () => _withRestAfter(pattern, name));
  if (placing?.matchAsPrefix(text, m.start) case RegExpMatch placed) {
    String group = placed.namedGroup(name) ?? "";
    String? rest = placed.namedGroup("rest");
    if (rest != null && group.trim() == found) {
      return text.length - rest.length - group.length + group.indexOf(found);
    }
  }
  return first;
}

// A template as Gemini drafted it or the user's device stored it.
class ScanTemplate implements ScanRowReader {
  ScanTemplate({
    required this.fields,
    this.headingPattern,
    this.ignorePatterns = const [],
    this.decimalSeparator = "auto",
    this.debitWords = const [],
    this.creditWords = const [],
    this.pendingWords = const [],
    this.voidWords = const [],
    this.unsignedIsCredit = false,
    this.listViewId,
    this.listClass,
  });

  // Field name to its pattern.
  final Map<String, String> fields;
  // Matches the joined text of a heading row; its `date` group holds the date.
  final String? headingPattern;
  // Rows that match one of these are labels, not payments.
  final List<String> ignorePatterns;
  // "." or "," or "auto".
  final String decimalSeparator;
  final List<String> debitWords;
  final List<String> creditWords;
  final List<String> pendingWords;
  final List<String> voidWords;
  // Whether an amount with no sign and no sign word is money coming in.
  final bool unsignedIsCredit;
  // Where the transaction list is, for an app whose list the generic search does not find: the view
  // id and the class of the scrollable node that holds the rows.
  final String? listViewId;
  final String? listClass;

  @override
  ScanListHint? get listHint {
    ScanListHint hint = ScanListHint(viewId: listViewId, cls: listClass);
    return hint.isEmpty ? null : hint;
  }

  late final Map<String, RegExp?> _fields = {
    for (MapEntry<String, String> e in fields.entries) e.key: _compile(e.value),
  };
  late final RegExp? _heading = headingPattern == null ? null : _compile(headingPattern!);
  late final List<RegExp?> _ignore = [for (String p in ignorePatterns) _compile(p)];

  // Says that a pattern repeats a group that holds another unbounded repeat, which can take
  // exponential time on a row that almost matches. Null when `regex` does not.
  static String? _slow(String name, RegExp regex) => hasNestedUnboundedRepeat(regex.pattern)
      ? "$name repeats a group that contains another unbounded repeat, which can freeze the app."
      : null;

  // Returns what is wrong with the template, in words. An empty list means it can be used.
  List<String> problems() {
    List<String> out = [];
    for (MapEntry<String, String> e in fields.entries) {
      List<String>? groups = scanTemplateFields[e.key];
      if (groups == null) {
        out.add("Unknown field ${e.key}.");
        continue;
      }
      RegExp? regex = _fields[e.key];
      if (regex == null) {
        out.add("The ${e.key} pattern is not a valid regular expression.");
        continue;
      }
      String? slow = _slow("The ${e.key} pattern", regex);
      if (slow != null) out.add(slow);
      String main = e.key == "originalAmount" || e.key == "balanceAfter" ? "amount" : e.key;
      if (!e.value.contains("(?<$main>") && !e.value.contains("(?P<$main>")) {
        out.add("The ${e.key} pattern has no group named $main.");
      }
    }
    if (headingPattern != null) {
      RegExp? regex = _heading;
      if (regex == null) {
        out.add("The heading pattern is not a valid regular expression.");
      } else {
        if (!headingPattern!.contains("(?<date>") && !headingPattern!.contains("(?P<date>")) {
          out.add("The heading pattern has no group named date.");
        }
        String? slow = _slow("The heading pattern", regex);
        if (slow != null) out.add(slow);
      }
    }
    for (int i = 0; i < _ignore.length; i++) {
      RegExp? regex = _ignore[i];
      String? problem = regex == null
          ? "Ignore pattern ${i + 1} is not a valid regular expression."
          : _slow("Ignore pattern ${i + 1}", regex);
      if (problem != null) out.add(problem);
    }
    if (!["auto", ".", ","].contains(decimalSeparator)) {
      out.add("The decimal separator is not '.', ',' or 'auto'.");
    }
    return out;
  }

  bool get isValid => problems().isEmpty;

  // Whether nothing is set, so that the built-in rules read everything.
  bool get isEmpty =>
      fields.isEmpty &&
      headingPattern == null &&
      ignorePatterns.isEmpty &&
      decimalSeparator == "auto" &&
      [debitWords, creditWords, pendingWords, voidWords].every((words) => words.isEmpty) &&
      !unsignedIsCredit &&
      listHint == null;

  Map<String, Object?> toJson() => {
        "type": "scan",
        "version": scanTemplateVersion,
        "fields": fields,
        if (headingPattern != null) "headingPattern": headingPattern,
        if (ignorePatterns.isNotEmpty) "ignorePatterns": ignorePatterns,
        "decimalSeparator": decimalSeparator,
        "debitWords": debitWords,
        "creditWords": creditWords,
        "pendingWords": pendingWords,
        "voidWords": voidWords,
        "unsignedIsCredit": unsignedIsCredit,
        if (listViewId != null) "listViewId": listViewId,
        if (listClass != null) "listClass": listClass,
      };

  static List<String> _strings(Object? value) =>
      [for (Object? v in (value as List?) ?? const []) if (v is String) v];

  // Reads a template from its JSON. Returns null when `json` is not a scan template.
  static ScanTemplate? fromJson(Object? json) {
    if (json is! Map) return null;
    Object? fields = json["fields"];
    if (fields is! Map) return null;
    return ScanTemplate(
      fields: {
        for (MapEntry e in fields.entries)
          if (e.value is String && (e.value as String).isNotEmpty) e.key.toString(): e.value as String,
      },
      headingPattern: json["headingPattern"] is String && (json["headingPattern"] as String).isNotEmpty
          ? json["headingPattern"] as String
          : null,
      ignorePatterns: _strings(json["ignorePatterns"]),
      decimalSeparator: json["decimalSeparator"] is String ? json["decimalSeparator"] as String : "auto",
      debitWords: _strings(json["debitWords"]),
      creditWords: _strings(json["creditWords"]),
      pendingWords: _strings(json["pendingWords"]),
      voidWords: _strings(json["voidWords"]),
      unsignedIsCredit: json["unsignedIsCredit"] == true,
      listViewId: _nonEmpty(json["listViewId"]),
      listClass: _nonEmpty(json["listClass"]),
    );
  }

  static String? _nonEmpty(Object? value) => value is String && value.trim().isNotEmpty ? value.trim() : null;

  bool _hasWord(String text, List<String> words) {
    String t = text.toLowerCase();
    return words.any((w) => w.isNotEmpty && t.contains(w.toLowerCase()));
  }

  String? _group(RegExpMatch m, String name) {
    try {
      String? value = m.namedGroup(name)?.trim();
      return value == null || value.isEmpty ? null : value;
    } on ArgumentError {
      return null;
    }
  }

  // Returns the decimal separator that the amounts in `rows` show, or null when they don't show one or the
  // template has no amount pattern.
  String? decimalSeparatorIn(Iterable<List<String>> rows, {String? accountCurrency}) => detectDecimalSeparator([
        for (List<String> texts in rows)
          if (_amountMatch("amount", texts.join(scanRowSeparator), accountCurrency) case RegExpMatch m) ?_group(m, "amount"),
      ]);

  // Returns the currency of a match: in its own group, in the amount's, or right next to the amount in `text`.
  String? _currencyOf(RegExpMatch m, String text) {
    if (_group(m, "currency") case String currency) return currency;
    String amount = _group(m, "amount")!;
    if (amount.contains(_moreThanNumber)) {
      if (readScanAmount(amount)?.currencyText case String currency) return currency;
    }
    int start = _groupStart(m, "amount", amount, text);
    return _currencyNextTo(text, start, start + amount.length)?.$1;
  }

  // Returns the known currency right after or right before a stretch of `text`, and the stretch with it.
  static (String, _Span)? _currencyNextTo(String text, int start, int end) {
    RegExpMatch? after = scanCurrencyAfter.firstMatch(text.substring(end));
    if (after != null && scanCurrencyOf(after[1]!) != null) return (after[1]!, (start, end + after.end));
    RegExpMatch? before = scanCurrencyBefore.firstMatch(text.substring(0, start));
    if (before != null && scanCurrencyOf(before[1]!) != null) return (before[1]!, (before.start, end));
    return null;
  }

  // Returns the place in `text` where a field pattern finds an amount. A shop's number in front of capital
  // letters, such as "Shop 0031 NORTH", can fit the pattern too, and so can the original amount. So the first
  // match in the account's currency and outside the merchant comes first, then one with a known currency
  // outside the merchant, one with a known currency, and any other. An original amount is never in the
  // account's currency.
  RegExpMatch? _amountMatch(String field, String text, String? accountCurrency) {
    List<RegExpMatch> found = [
      for (RegExpMatch m in _fields[field]?.allMatches(text) ?? const <RegExpMatch>[])
        if (_group(m, "amount") != null) m,
    ];
    String? currency(RegExpMatch m) => switch (_currencyOf(m, text)) {
          String text => scanCurrencyOf(text),
          null => null,
        };
    if (field == "originalAmount") {
      found.removeWhere((m) => currency(m) == null || currency(m) == accountCurrency);
    }
    if (found.length < 2) return found.firstOrNull;
    RegExpMatch? named = _fields["merchant"]?.firstMatch(text);
    String? merchant = named == null ? null : _group(named, "merchant");
    int start = merchant == null ? -1 : _groupStart(named!, "merchant", merchant, text);
    int end = merchant == null ? -1 : start + merchant.length;
    bool apart(RegExpMatch m) => m.end <= start || m.start >= end;
    bool known(RegExpMatch m) => _currencyOf(m, text) == null || currency(m) != null;
    bool ofAccount(RegExpMatch m) => accountCurrency != null && currency(m) == accountCurrency;
    return found.where((m) => ofAccount(m) && apart(m)).firstOrNull ??
        found.where((m) => known(m) && apart(m)).firstOrNull ??
        found.where(known).firstOrNull ??
        found.first;
  }

  // Returns the amount a field pattern found, and its place in `text` with the sign and the currency. The
  // group can hold the number alone or the whole amount. A sign or a currency right next to it counts when the
  // pattern leaves it out, as one does that was written from rows with a minus only.
  (ScanAmount, _Span)? _amountOf(String field, String text, String? accountCurrency) {
    RegExpMatch? m = _amountMatch(field, text, accountCurrency);
    if (m == null) return null;
    String found = _group(m, "amount")!;
    String? sign = _group(m, "sign");
    String? currency = _group(m, "currency");
    double? value;
    if (found.contains(_moreThanNumber)) {
      ScanAmount? whole = readScanAmount(found, decimalSeparator: decimalSeparator);
      if (whole != null) {
        value = whole.value;
        if (whole.explicitSign) sign ??= whole.negative ? "-" : "+";
        currency ??= whole.currencyText;
      }
    }
    value ??= parseStatementAmount(found, decimalSeparator: decimalSeparator);
    if (value == null) return null;
    if (value < 0) sign ??= "-";

    int start = _groupStart(m, "amount", found, text);
    int end = start + found.length;
    // Takes the text of a group next to the amount, also across texts.
    void takeGroup(String? group) {
      if (group == null) return;
      String token = RegExp.escape(group);
      if (RegExp("$token[\\s|]*\$").firstMatch(text.substring(0, start)) case RegExpMatch before) {
        start = before.start;
      } else if (RegExp("^[\\s|]*$token").firstMatch(text.substring(end)) case RegExpMatch after) {
        end += after.end;
      }
    }

    // The sign can stand on either side of the currency.
    for (int i = 0; i < 2; i++) {
      if (sign == null) {
        String before = text.substring(0, start);
        sign = _signBefore.firstMatch(before)?[1];
        if (sign != null) start = before.length - sign.length;
      }
      if (currency == null) {
        if (_currencyNextTo(text, start, end) case (String found, (int from, int to))) {
          currency = found;
          (start, end) = (from, to);
        }
      }
    }
    takeGroup(_group(m, "currency"));
    takeGroup(_group(m, "sign"));
    takeGroup(_group(m, "currency"));

    bool? negative = sign == null
        ? null
        : RegExp(r'^[-\u2212\u2013\u2014]').hasMatch(sign) || _hasWord(sign, debitWords)
            ? true
            : sign.startsWith("+") || _hasWord(sign, creditWords)
                ? false
                : null;
    return (
      ScanAmount(
        value: value.abs(),
        negative: negative ?? false,
        explicitSign: negative != null,
        currency: currency == null ? accountCurrency : scanCurrencyOf(currency),
        currencyText: currency,
        textIndex: -1,
      ),
      (start, end),
    );
  }

  @override
  ScanRow readRow(List<String> texts, ScanContext context, {int? top}) {
    if (texts.isEmpty) return ScanRow(texts: texts, kind: ScanRowKind.noise, top: top);
    String joined = texts.join(scanRowSeparator);

    ScanDate? dateIn(String text, {bool wholeText = false}) => readScanDate(
          text.replaceAll(scanRowSeparator, " "),
          context.today,
          context.words,
          dayFirst: context.dayFirst,
          wholeText: wholeText,
        );
    RegExp? headingRegex = _heading;
    if (headingRegex != null) {
      RegExpMatch? h = headingRegex.firstMatch(joined);
      if (h != null && h.start == 0 && h.end == joined.length) {
        String? dateText = _group(h, "date");
        ScanDate? date = dateText == null ? null : dateIn(dateText);
        if (date != null || (context.maskedSamples && dateText != null)) {
          return ScanRow(
            texts: texts,
            kind: ScanRowKind.heading,
            headingDate: date == null ? null : DateTime(date.date.year, date.date.month, date.date.day),
            headingText: dateText,
            top: top,
          );
        }
      }
    }
    for (RegExp? ignore in _ignore) {
      if (ignore != null && ignore.hasMatch(joined)) {
        return ScanRow(texts: texts, kind: ScanRowKind.noise, top: top);
      }
    }
    const GenericScanRowReader rules = GenericScanRowReader();
    (ScanAmount, _Span)? amount = _amountOf("amount", joined, context.accountCurrency);
    // A heading, a label, a balance and the total of a month need no pattern. A payment can hold a word for a
    // balance, such as "Sold 45.00 RON" in English. It also names something else, and the amount pattern fits it.
    ScanRow plain = rules.readRow(texts, context, top: top);
    bool isPayment = amount != null &&
        !texts.any((t) => isScanMonth(t, context.words)) &&
        texts.any((t) =>
            t.contains(_letter) &&
            splitBalanceLabel(t) == null &&
            readScanAmount(t, words: context.words) == null &&
            dateIn(t, wholeText: true) == null);
    if (plain.kind == ScanRowKind.heading || (plain.kind == ScanRowKind.noise && !isPayment)) return plain;

    ScanRow rejected(ScanRejectReason reason) =>
        ScanRow(texts: texts, kind: ScanRowKind.rejected, reason: reason, top: top);
    List<_Span> taken = [];
    // Returns the first text that a pattern of one group finds and that `read` accepts, and takes it out of
    // the row.
    String? take(String field, {String? Function(String text)? read}) {
      for (RegExpMatch m in _fields[field]?.allMatches(joined) ?? const <RegExpMatch>[]) {
        String? found = _group(m, field);
        String? value = found == null || read == null ? found : read(found);
        if (value == null) continue;
        int start = _groupStart(m, field, found!, joined);
        taken.add((start, start + found.length));
        return value;
      }
      return null;
    }

    (ScanAmount, _Span)? after = _amountOf("balanceAfter", joined, context.accountCurrency);
    (ScanAmount, _Span)? original = _amountOf("originalAmount", joined, context.accountCurrency);
    if (_fields["amount"] != null) {
      if (amount == null) return rejected(ScanRejectReason.templateMismatch);
      if (amount.$1.currency == null) {
        return rejected(
          amount.$1.currencyText == null ? ScanRejectReason.noCurrency : ScanRejectReason.unknownCurrency,
        );
      }
    }
    taken.addAll([?after?.$2, ?original?.$2, ?amount?.$2]);

    // A loose pattern also fits "00 RON" in an amount, so a text counts only when it reads as a date. The
    // date of a masked row can be impossible.
    String? dateText = take("date", read: (text) => dateIn(text) == null ? null : text.replaceAll(scanRowSeparator, " "));
    if (context.maskedSamples) dateText ??= take("date", read: (text) => text.replaceAll(scanRowSeparator, " "));
    // A text that only names the category code is no merchant, and neither is a date.
    String? merchant = take("merchant", read: (text) {
      if (dateIn(text, wholeText: true) != null) return null;
      String name = readScanMcc(text) == null ? text : withoutScanMcc(text);
      return name.isEmpty ? null : name;
    });
    String? note = take("note");
    int? mcc = int.tryParse(take("mcc") ?? "") ?? readScanMcc(joined);
    String? statusText = take("status");
    ExternalRowStatus? status = switch (statusText) {
      null => null,
      String text when _hasWord(text, voidWords) => ExternalRowStatus.voided,
      String text when _hasWord(text, pendingWords) => ExternalRowStatus.pending,
      String text => scanStatusOf(text),
    };
    int at = 0;
    for (String text in texts) {
      bool isOneOf(List<String> words) => words.any((w) => w.trim().toLowerCase() == text.trim().toLowerCase());
      if (isOneOf(pendingWords)) status ??= ExternalRowStatus.pending;
      if (isOneOf(pendingWords) || isOneOf(voidWords)) taken.add((at, at + text.length));
      at += text.length + scanRowSeparator.length;
    }
    if (status != ExternalRowStatus.pending && _hasWord(joined, voidWords)) status = ExternalRowStatus.voided;

    return rules.readRest(
      texts,
      _rest(texts, taken, context, hasAmount: amount != null, hasDate: dateText != null),
      context,
      top: top,
      taken: ScanTakenFields(
        amount: amount?.$1,
        originalAmount: original?.$1,
        balanceAfter: after?.$1.signed,
        dateText: dateText,
        date: dateText == null ? null : dateIn(dateText),
        merchant: merchant,
        note: note,
        mcc: mcc,
        status: status,
        credit: _hasWord(joined, creditWords)
            ? true
            : _hasWord(joined, debitWords)
                ? false
                : null,
        unsignedIsCredit: unsignedIsCredit,
        decimalSeparator: decimalSeparator,
      ),
    );
  }

  // Returns the texts of a row without the stretches that the patterns took. What is left of a text that lost
  // one is split at the separators that joined its parts, so the rules still find an amount or a date in it.
  List<String> _rest(
    List<String> texts,
    List<_Span> taken,
    ScanContext context, {
    required bool hasAmount,
    required bool hasDate,
  }) {
    List<String> out = [];
    int offset = 0;
    for (String text in texts) {
      int from = offset, to = offset + text.length;
      offset = to + scanRowSeparator.length;
      List<_Span> cuts = [for (_Span s in taken) if (s.$1 < to && s.$2 > from) s]..sort((a, b) => a.$1.compareTo(b.$1));
      if (cuts.isEmpty) {
        out.add(text);
        continue;
      }
      List<String> pieces = [];
      int at = from;
      for (_Span cut in cuts) {
        if (cut.$1 > at) pieces.add(text.substring(at - from, cut.$1 - from));
        if (cut.$2 > at) at = cut.$2;
      }
      if (at < to) pieces.add(text.substring(at - from));
      for (String piece in pieces) {
        String left = piece.replaceAll(_danglingSeparators, "");
        if (!left.contains(_letterOrDigit)) continue;
        out.addAll(
          splitScanPayment(left, context.today, context.words,
                  dayFirst: context.dayFirst, hasAmount: hasAmount, hasDate: hasDate) ??
              [left],
        );
      }
    }
    return out;
  }
}

// The start and the end of a stretch of a row's joined texts.
typedef _Span = (int, int);

// Matches what an amount's group holds beyond the number itself: a sign, a currency or brackets.
final RegExp _moreThanNumber = RegExp(r"[^\d\s.,'\u2019\u00A0\u202F]");
// Matches the separators that a taken stretch leaves at the ends of a text, with a bracket that lost its other half.
final RegExp _danglingSeparators = RegExp(r'^[\s,;·•|:)]+|[\s,;·•|:(]+$');
final RegExp _letterOrDigit = RegExp(r'[\p{L}\d]', unicode: true);
final RegExp _letter = RegExp(r'\p{L}', unicode: true);

// What Gemini says one sample row is.
class ExpectedScanRow {
  const ExpectedScanRow({
    required this.index,
    required this.kind,
    this.dateText,
    this.amount,
    this.currency,
    this.merchant,
    this.status,
  });

  // The index of the row among the samples, from 0.
  final int index;
  // "transaction", "heading" or "noise".
  final String kind;
  // The date as the row prints it. With masked digits a date is no real date, so the check compares
  // the text the template captured, not a parsed day.
  final String? dateText;
  final double? amount;
  final String? currency;
  final String? merchant;
  // "booked", "pending" or "voided".
  final String? status;

  Map<String, Object?> toJson() => {
        "row": index,
        "kind": kind,
        if (dateText != null) "date_text": dateText,
        if (amount != null) "amount": amount,
        if (currency != null) "currency": currency,
        if (merchant != null) "merchant": merchant,
        if (status != null) "status": status,
      };
}

// One sample row where the template and Gemini's own parse disagree.
class ScanDisagreement {
  const ScanDisagreement({required this.index, required this.field, required this.expected, required this.actual});

  final int index;
  final String field;
  final String expected;
  final String actual;

  Map<String, Object?> toJson() => {"row": index, "field": field, "expected": expected, "actual": actual};

  // Says what is wrong in the words of the prompt, and which pattern corrects a wrong kind.
  @override
  String toString() {
    String row = "Row ${index + 1}: ";
    if (field != "kind") return "$row$field should be $expected, the template gave $actual.";
    if (actual == "rejected") {
      return "${row}kind should be $expected, but the row could not be read and was left out. "
          "Check that amount_pattern, when set, matches this row.";
    }
    return "${row}kind should be $expected, the template gave $actual."
        "${expected == "noise" ? " Add a pattern for such rows to ignore_patterns." : ""}";
  }
}

// Runs `template` on the sample rows and compares each with what Gemini said it is. Returns every
// field that disagrees: the row's kind, then its date, amount, currency, merchant and status. A
// date is compared by its text, an amount to half a minor unit, and a merchant without its category code.
// Two slips in Gemini's own parse don't count: a currency given by its symbol or word, and an amount
// without its decimal separator. A row that Gemini calls noise and that the template leaves out as unread agrees
// too, because neither is imported.
List<ScanDisagreement> checkScanTemplate(
  ScanTemplate template,
  List<List<String>> samples,
  List<ExpectedScanRow> expected,
  ScanContext context,
) {
  List<ScanDisagreement> out = [];
  Map<int, ExpectedScanRow> byIndex = {for (ExpectedScanRow e in expected) e.index: e};
  for (int i = 0; i < samples.length; i++) {
    ExpectedScanRow? want = byIndex[i];
    if (want == null) {
      out.add(ScanDisagreement(index: i, field: "row", expected: "a parse", actual: "no parse from Gemini"));
      continue;
    }
    ScanRow got = template.readRow(samples[i], context);
    String gotKind = switch (got.kind) {
      ScanRowKind.transaction => "transaction",
      ScanRowKind.heading => "heading",
      ScanRowKind.noise => "noise",
      ScanRowKind.rejected => "rejected",
    };
    if (want.kind == "noise" && got.kind == ScanRowKind.rejected) continue;
    if (gotKind != want.kind) {
      out.add(ScanDisagreement(index: i, field: "kind", expected: want.kind, actual: gotKind));
      continue;
    }
    if (want.kind == "heading") {
      if (want.dateText != null && foldScanText(got.headingText ?? "") != foldScanText(want.dateText!)) {
        out.add(ScanDisagreement(
            index: i, field: "date", expected: want.dateText!, actual: got.headingText ?? "none"));
      }
      continue;
    }
    if (want.kind != "transaction") continue;
    ScanFields f = got.fields!;
    if (want.dateText != null &&
        foldScanText(f.dateText ?? got.headingText ?? "") != foldScanText(want.dateText!)) {
      out.add(ScanDisagreement(
          index: i, field: "date", expected: want.dateText!, actual: f.dateText ?? "none"));
    }
    bool sameAmount(double amount) =>
        (amount - want.amount!).abs() <= 0.005 || (amount * 100 - want.amount!).abs() <= 0.5;
    if (want.amount != null && (f.amount == null || !sameAmount(f.amount!))) {
      out.add(ScanDisagreement(
          index: i,
          field: "amount",
          expected: want.amount!.toStringAsFixed(2),
          actual: f.amount?.toStringAsFixed(2) ?? "none"));
    }
    if (want.currency != null &&
        f.currency != (scanCurrencyOf(want.currency!) ?? want.currency!.toLowerCase())) {
      out.add(ScanDisagreement(
          index: i, field: "currency", expected: want.currency!, actual: f.currency ?? "none"));
    }
    if (want.merchant != null &&
        foldScanText(withoutScanMcc(f.merchant ?? "")) != foldScanText(withoutScanMcc(want.merchant!))) {
      out.add(ScanDisagreement(
          index: i, field: "merchant", expected: want.merchant!, actual: f.merchant ?? "none"));
    }
    if (want.status != null && f.status.name != want.status) {
      out.add(ScanDisagreement(
          index: i, field: "status", expected: want.status!, actual: f.status.name));
    }
  }
  return out;
}
