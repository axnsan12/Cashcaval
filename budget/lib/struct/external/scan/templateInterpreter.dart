import 'package:budget/database/externalEnums.dart';
import 'package:budget/struct/external/patternSafety.dart';
import 'package:budget/struct/external/scan/classifier.dart';
import 'package:budget/struct/external/scan/scanFields.dart';
import 'package:budget/struct/external/scan/scanRows.dart';
import 'package:budget/struct/external/statementTableParser.dart';

// Scan templates (docs/features/external-accounts.md §5.4 and §7.8): a regex per field with named
// groups, the number separator, sign words, status words and the heading shape of one app. Month
// names, currency codes and number formats stay in Cashcaval's code. A template reads the texts of
// a row joined with `scanRowSeparator`.

const String scanRowSeparator = " | ";

// The version of the template format.
const int scanTemplateVersion = 1;

// The fields a template can read, each with the named groups its pattern may hold.
const Map<String, List<String>> scanTemplateFields = {
  // `amount` is required in the pattern; `sign` and `currency` are optional.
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
    if (!fields.containsKey("amount")) out.add("The template has no amount pattern.");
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

  // Returns the decimal separator that the amounts in `rows` show, or null when they don't show one.
  String? decimalSeparatorIn(Iterable<List<String>> rows) => detectDecimalSeparator([
        for (List<String> texts in rows)
          if (_amountMatch("amount", texts.join(scanRowSeparator)) case RegExpMatch m) ?_group(m, "amount"),
      ]);

  // Returns the place in `text` where a field pattern finds an amount. A shop's number in front of capital
  // letters, such as "Shop 0031 NORTH", can fit the pattern too. So the first match with a known currency
  // and outside the merchant comes before one with a known currency, and that before any other.
  RegExpMatch? _amountMatch(String field, String text) {
    List<RegExpMatch> found = [
      for (RegExpMatch m in _fields[field]?.allMatches(text) ?? const <RegExpMatch>[])
        if (_group(m, "amount") != null) m,
    ];
    if (found.length < 2) return found.firstOrNull;
    RegExpMatch? named = _fields["merchant"]?.firstMatch(text);
    String? merchant = named == null ? null : _group(named, "merchant");
    int start = merchant == null ? -1 : text.indexOf(merchant, named!.start);
    int end = merchant == null ? -1 : start + merchant.length;
    bool known(RegExpMatch m) => switch (_group(m, "currency")) {
          String currency => scanCurrencyOf(currency) != null,
          null => true,
        };
    return found.where((m) => known(m) && (m.end <= start || m.start >= end)).firstOrNull ??
        found.where(known).firstOrNull ??
        found.first;
  }

  // Returns the amount a field pattern found: its value, sign text and currency text. A sign right in
  // front of the amount counts when the pattern leaves it out, as one does that was written from rows
  // with a minus only.
  (double, String?, String?)? _amountOf(String field, String text) {
    RegExpMatch? m = _amountMatch(field, text);
    if (m == null) return null;
    double? value = parseStatementAmount(_group(m, "amount")!, decimalSeparator: decimalSeparator);
    if (value == null) return null;
    String? sign = _group(m, "sign") ?? _signBefore.firstMatch(text.substring(0, m.start))?[1];
    return (value, sign, _group(m, "currency"));
  }

  @override
  ScanRow readRow(List<String> texts, ScanContext context, {int? top}) {
    if (texts.isEmpty) return ScanRow(texts: texts, kind: ScanRowKind.noise, top: top);
    String joined = texts.join(scanRowSeparator);

    RegExp? headingRegex = _heading;
    if (headingRegex != null) {
      RegExpMatch? h = headingRegex.firstMatch(joined);
      if (h != null && h.start == 0 && h.end == joined.length) {
        String? dateText = _group(h, "date");
        ScanDate? date = dateText == null
            ? null
            : readScanDate(dateText, context.today, dayFirst: context.dayFirst);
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

    (double, String?, String?)? amount = _amountOf("amount", joined);
    if (amount == null) {
      return ScanRow(
        texts: texts,
        kind: ScanRowKind.rejected,
        reason: ScanRejectReason.templateMismatch,
        top: top,
      );
    }
    String? currencyText = amount.$3;
    if (currencyText == null && _fields["currency"] != null) {
      RegExpMatch? m = _fields["currency"]!.firstMatch(joined);
      if (m != null) currencyText = _group(m, "currency");
    }
    String? currency = currencyText == null ? context.accountCurrency : scanCurrencyOf(currencyText);
    if (currency == null) {
      return ScanRow(
        texts: texts,
        kind: ScanRowKind.rejected,
        reason: currencyText == null ? ScanRejectReason.noCurrency : ScanRejectReason.unknownCurrency,
        top: top,
      );
    }

    String? signText = amount.$2;
    bool? negative;
    if (signText != null) {
      if (RegExp(r'^[-\u2212\u2013\u2014]').hasMatch(signText) || _hasWord(signText, debitWords)) {
        negative = true;
      } else if (signText.startsWith("+") || _hasWord(signText, creditWords)) {
        negative = false;
      }
    }
    negative ??= _hasWord(joined, creditWords)
        ? false
        : _hasWord(joined, debitWords)
            ? true
            : null;
    bool assumed = negative == null;
    negative ??= !unsignedIsCredit;

    ScanDate? date;
    String? dateText;
    RegExpMatch? dm = _fields["date"]?.firstMatch(joined);
    if (dm != null) {
      dateText = _group(dm, "date");
      if (dateText != null) {
        date = readScanDate(dateText, context.today, dayFirst: context.dayFirst);
      }
    }
    String? merchant;
    RegExpMatch? mm = _fields["merchant"]?.firstMatch(joined);
    if (mm != null) merchant = _group(mm, "merchant");
    String? note;
    RegExpMatch? nm = _fields["note"]?.firstMatch(joined);
    if (nm != null) note = _group(nm, "note");
    int? mcc;
    RegExpMatch? cm = _fields["mcc"]?.firstMatch(joined);
    if (cm != null) mcc = int.tryParse(_group(cm, "mcc") ?? "");
    // The tag is the same in every app, so a pattern that takes it for a part of the merchant does no harm.
    mcc ??= readScanMcc(joined);
    if (merchant != null && readScanMcc(merchant) != null) {
      merchant = withoutScanMcc(merchant);
      if (merchant.isEmpty) merchant = null;
    }

    ExternalRowStatus status = ExternalRowStatus.booked;
    RegExpMatch? sm = _fields["status"]?.firstMatch(joined);
    String statusText = sm == null ? "" : _group(sm, "status") ?? "";
    if (statusText.isNotEmpty) {
      if (_hasWord(statusText, voidWords)) {
        status = ExternalRowStatus.voided;
      } else if (_hasWord(statusText, pendingWords)) {
        status = ExternalRowStatus.pending;
      }
    }
    if (status == ExternalRowStatus.booked && _hasWord(joined, voidWords)) {
      status = ExternalRowStatus.voided;
    }

    double? originalAmount;
    String? originalCurrency;
    (double, String?, String?)? original = _amountOf("originalAmount", joined);
    if (original != null) {
      originalCurrency = original.$3 == null ? null : scanCurrencyOf(original.$3!);
      if (originalCurrency != null) originalAmount = negative ? -original.$1 : original.$1;
    }
    double? balanceAfter;
    (double, String?, String?)? after = _amountOf("balanceAfter", joined);
    if (after != null) balanceAfter = after.$1;

    return ScanRow(
      texts: texts,
      kind: ScanRowKind.transaction,
      fields: ScanFields(
        date: date == null
            ? null
            : (date.timeKnown
                ? date.date
                : DateTime(date.date.year, date.date.month, date.date.day)),
        dateText: dateText,
        timeKnown: date?.timeKnown ?? false,
        amount: negative ? -amount.$1 : amount.$1,
        currency: currency,
        originalAmount: originalAmount,
        originalCurrency: originalCurrency,
        merchant: merchant,
        note: note,
        mcc: mcc,
        status: status,
        signAssumed: assumed,
        balanceAfter: balanceAfter,
      ),
      top: top,
    );
  }
}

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

  @override
  String toString() => "Row ${index + 1}: $field should be $expected, the template gave $actual.";
}

// Runs `template` on the sample rows and compares each with what Gemini said it is. Returns every
// field that disagrees: the row's kind, then its date, amount, currency, merchant and status. A
// date is compared by its text, an amount to half a minor unit, and a merchant without its category code.
// Two slips in Gemini's own parse don't count: a currency given by its symbol or word, and an amount
// without its decimal separator.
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
