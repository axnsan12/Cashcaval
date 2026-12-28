import 'package:budget/struct/dateWords.dart';
import 'package:budget/struct/external/issuers/issuerParser.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/patternSafety.dart';
import 'package:budget/struct/external/pdfText.dart';
import 'package:budget/struct/external/statementTableParser.dart'
    show parseStatementAmount;
import 'package:budget/struct/external/statementTotals.dart';

// Statement text templates (docs/features/external-accounts.md §7.1.3): how a PDF statement in a
// layout no built-in parser knows is read on the device. Gemini drafts the template once from the
// statement's masked text (statementTemplateSession.dart); later statements of the same layout parse
// with it, without Gemini.
//
// A template is a regular expression that reads one printed line, and the labels of the totals the
// statement prints. A line is the text of a row of the page: its cells joined by two spaces, which
// is what the Gemini request shows. Lines are read in the statement's order.

const String statementTextParserId = "statementText";
const int statementTextTemplateVersion = 1;

// The longest pattern a template may hold, so a bad answer can't hang the parse.
const int _maxPatternLength = 600;

// What a template needs before it can read a statement.
enum StatementTemplateProblem {
  noRecogniseWords,
  badPattern,
  noDateGroup,
  noAmountGroup,
  badDateFormat,
  badDecimalSeparator,
}

class StatementTemplateFormatException implements Exception {
  const StatementTemplateFormatException(this.problem, [this.detail]);
  final StatementTemplateProblem problem;
  final String? detail;

  @override
  String toString() =>
      "StatementTemplateFormatException(${problem.name}${detail == null ? "" : ": $detail"})";
}

// The pattern for each printed total. Each holds a named group `value` around the amount.
class StatementTemplateTotals {
  const StatementTemplateTotals({
    this.opening,
    this.closing,
    this.debits,
    this.credits,
  });

  final String? opening;
  final String? closing;
  final String? debits;
  final String? credits;

  Map<String, Object?> toJson() => {
    "opening": opening,
    "closing": closing,
    "debits": debits,
    "credits": credits,
  };

  factory StatementTemplateTotals.fromJson(Object? json) {
    if (json is! Map) return const StatementTemplateTotals();
    String? text(String key) {
      Object? value = json[key];
      return value is String && value.trim().isNotEmpty ? value : null;
    }

    return StatementTemplateTotals(
      opening: text("opening"),
      closing: text("closing"),
      debits: text("debits"),
      credits: text("credits"),
    );
  }

  Iterable<String> get patterns => [?opening, ?closing, ?debits, ?credits];
}

// Returns why `pattern` can't be used in a template, or null when it can.
String? statementPatternProblem(String pattern) {
  if (pattern.length > _maxPatternLength) return "too long";
  try {
    RegExp(pattern);
  } catch (e) {
    return "$e";
  }
  return hasNestedUnboundedRepeat(pattern)
      ? "a repeated group contains another unbounded repeat: $pattern"
      : null;
}

class StatementTextTemplate {
  StatementTextTemplate({
    required this.issuer,
    required this.recognise,
    required this.rowPattern,
    required this.dateFormat,
    this.decimalSeparator = ".",
    this.unsignedAre = "debit",
    this.creditSigns = const ["+", "CR", "C"],
    this.debitSigns = const ["-", "DR", "D"],
    this.totals = const StatementTemplateTotals(),
    this.negateBalances = false,
    this.periodPattern,
    this.languages = const ["en", "ro"],
  }) {
    validate();
  }

  // The issuer's name as printed, such as "Meridian Bank". It names the template.
  final String issuer;
  // Words that every statement of this layout prints, matched ignoring case. A statement is read
  // with this template only when it holds all of them and the pattern reads a line of it.
  final List<String> recognise;
  // Reads one transaction line. Named groups: `date` and either `amount` or `debit` and `credit`;
  // optional `description`, `sign` (text next to the amount that gives its direction) and `balance`.
  final String rowPattern;
  // The date's shape, with dd, MM, yyyy, yy and MMM (a month name or its first three letters). A day or
  // a month with one digit fits dd and MM too.
  final String dateFormat;
  // "." or ",": the character that starts the decimals.
  final String decimalSeparator;
  // The direction of an amount that has no sign and no `sign` text: "debit" or "credit".
  final String unsignedAre;
  final List<String> creditSigns;
  final List<String> debitSigns;
  final StatementTemplateTotals totals;
  // Whether the printed opening and closing balances are what the account owes, so they are the
  // negative of the balance. Card statements often print them so.
  final bool negateBalances;
  // Reads the period. Named groups `start` and `end`, in `dateFormat`; both are optional.
  final String? periodPattern;
  // The languages whose month names the dates can have.
  final List<String> languages;

  late final DateWords words = DateWords.of(languages);
  late final RegExp _row = RegExp(rowPattern, caseSensitive: false);
  late final RegExp _dateShape = _dateRegex(dateFormat, anchored: false);

  // Throws StatementTemplateFormatException when the template cannot read a statement.
  void validate() {
    if (recognise.isEmpty || recognise.any((word) => word.trim().isEmpty)) {
      throw const StatementTemplateFormatException(
        StatementTemplateProblem.noRecogniseWords,
      );
    }
    for (String pattern in [rowPattern, ...totals.patterns, ?periodPattern]) {
      String? problem = statementPatternProblem(pattern);
      if (problem != null) {
        throw StatementTemplateFormatException(
          StatementTemplateProblem.badPattern,
          problem,
        );
      }
    }
    RegExp row = RegExp(rowPattern);
    List<String> groups = _groupNames(rowPattern);
    if (!groups.contains("date") || row.pattern.isEmpty) {
      throw const StatementTemplateFormatException(
        StatementTemplateProblem.noDateGroup,
      );
    }
    if (!groups.contains("amount") &&
        !(groups.contains("debit") && groups.contains("credit"))) {
      throw const StatementTemplateFormatException(
        StatementTemplateProblem.noAmountGroup,
      );
    }
    try {
      _dateRegex(dateFormat, anchored: true);
    } on FormatException catch (e) {
      throw StatementTemplateFormatException(
        StatementTemplateProblem.badDateFormat,
        e.message,
      );
    }
    if (decimalSeparator != "." && decimalSeparator != ",") {
      throw const StatementTemplateFormatException(
        StatementTemplateProblem.badDecimalSeparator,
      );
    }
    if (unsignedAre != "debit" && unsignedAre != "credit") {
      throw const StatementTemplateFormatException(
        StatementTemplateProblem.badDecimalSeparator,
        "unsignedAre",
      );
    }
  }

  StatementTextTemplate copyWith({
    List<String>? recognise,
    String? rowPattern,
    String? dateFormat,
    String? decimalSeparator,
    String? unsignedAre,
    StatementTemplateTotals? totals,
    bool? negateBalances,
    List<String>? languages,
  }) => StatementTextTemplate(
    issuer: issuer,
    recognise: recognise ?? this.recognise,
    rowPattern: rowPattern ?? this.rowPattern,
    dateFormat: dateFormat ?? this.dateFormat,
    decimalSeparator: decimalSeparator ?? this.decimalSeparator,
    unsignedAre: unsignedAre ?? this.unsignedAre,
    creditSigns: creditSigns,
    debitSigns: debitSigns,
    totals: totals ?? this.totals,
    negateBalances: negateBalances ?? this.negateBalances,
    periodPattern: periodPattern,
    languages: languages ?? this.languages,
  );

  // Returns the text of the date group in `line`, or null when the pattern doesn't read the line.
  String? dateTextOf(String line) =>
      _row.firstMatch(line)?.namedGroup("date")?.trim();

  // Returns the texts of the amount groups in `line`: one amount, or a debit and a credit.
  List<String> amountTextsOf(String line) {
    RegExpMatch? match = _row.firstMatch(line);
    if (match == null) return const [];
    return [
      for (String group in match.groupNames)
        if (group == "amount" || group == "debit" || group == "credit") ?match.namedGroup(group)?.trim(),
    ];
  }

  // Returns whether every recognise word is in `text`.
  bool recognises(String text) {
    String lower = text.toLowerCase();
    return recognise.every((word) => lower.contains(word.toLowerCase()));
  }

  Map<String, Object?> toJson() => {
    "type": statementTextParserId,
    "version": statementTextTemplateVersion,
    "issuer": issuer,
    "recognise": recognise,
    "rowPattern": rowPattern,
    "dateFormat": dateFormat,
    "decimalSeparator": decimalSeparator,
    "unsignedAre": unsignedAre,
    "creditSigns": creditSigns,
    "debitSigns": debitSigns,
    "totals": totals.toJson(),
    "negateBalances": negateBalances,
    "periodPattern": periodPattern,
    "languages": languages,
  };

  // Reads what `toJson` wrote. Throws StatementTemplateFormatException or a FormatException for
  // JSON that isn't a template.
  factory StatementTextTemplate.fromJson(Map<String, Object?> json) {
    List<String> strings(Object? value, List<String> fallback) => value is List
        ? [
            for (Object? item in value)
              if (item is String) item,
          ]
        : fallback;
    Object? period = json["periodPattern"];
    return StatementTextTemplate(
      issuer: json["issuer"] as String? ?? "",
      recognise: strings(json["recognise"], const []),
      rowPattern: json["rowPattern"] as String? ?? "",
      dateFormat: json["dateFormat"] as String? ?? "",
      decimalSeparator: json["decimalSeparator"] as String? ?? ".",
      unsignedAre: json["unsignedAre"] as String? ?? "debit",
      creditSigns: strings(json["creditSigns"], const ["+", "CR", "C"]),
      debitSigns: strings(json["debitSigns"], const ["-", "DR", "D"]),
      totals: StatementTemplateTotals.fromJson(json["totals"]),
      negateBalances: json["negateBalances"] == true,
      periodPattern: period is String && period.trim().isNotEmpty
          ? period
          : null,
      languages: strings(json["languages"], const ["en", "ro"]),
    );
  }

  // Reads the statement's lines with the template. The result's `parser` is a TemplateStatementParser
  // for this template.
  PdfStatementParse parse(
    PdfStatementText text, {
    StatementIssuerParser? parser,
  }) {
    List<ParsedRow> rows = [];
    List<String> issues = [];
    StatementPrintedTotals printed = _printedTotals(text);
    for (PdfTextRow textRow in text.rows) {
      String line = textRow.text;
      RegExpMatch? match = _row.firstMatch(line);
      ParsedRow? parsed = match == null
          ? null
          : _readRow(match, line, textRow.page, parser?.parserVersion);
      if (parsed != null) {
        rows.add(parsed);
      } else if (_dateShape.matchAsPrefix(line.trimLeft()) != null) {
        // Starts like a transaction line but the pattern did not read it.
        issues.add(line);
      }
    }
    (DateTime?, DateTime?) period = _period(text);
    return PdfStatementParse(
      parser: parser ?? TemplateStatementParser(this),
      rows: rows,
      issues: issues,
      printed: printed,
      periodStart: period.$1,
      periodEnd: period.$2,
    );
  }

  ParsedRow? _readRow(
    RegExpMatch match,
    String line,
    int page,
    String? parserVersion,
  ) {
    String? group(String name) {
      try {
        String? value = match.namedGroup(name);
        return value == null || value.trim().isEmpty ? null : value.trim();
      } on ArgumentError {
        return null;
      }
    }

    DateTime? date = parseTemplateDate(group("date") ?? "", dateFormat, words);
    if (date == null) return null;
    double? amount;
    String? debit = group("debit");
    String? credit = group("credit");
    if (debit != null || credit != null) {
      double? out = debit == null
          ? null
          : parseStatementAmount(debit, decimalSeparator: decimalSeparator);
      double? into = credit == null
          ? null
          : parseStatementAmount(credit, decimalSeparator: decimalSeparator);
      if (debit != null && out == null) return null;
      if (credit != null && into == null) return null;
      amount = (into?.abs() ?? 0) - (out?.abs() ?? 0);
    } else {
      String? amountText = group("amount");
      if (amountText == null) return null;
      double? value = parseStatementAmount(
        amountText,
        decimalSeparator: decimalSeparator,
      );
      if (value == null) return null;
      amount = _directed(value, amountText, group("sign"));
    }
    double? balance;
    String? balanceText = group("balance");
    if (balanceText != null) {
      balance = parseStatementAmount(
        balanceText,
        decimalSeparator: decimalSeparator,
      );
    }
    String? description = group("description");
    return ParsedRow(
      eventDate: date,
      amount: amount,
      balanceAfter: balance,
      counterparty: description,
      lineText: description ?? line,
      raw: {"page": page + 1, "line": line},
      parserVersion:
          parserVersion ??
          "$statementTextParserId@$statementTextTemplateVersion",
    );
  }

  // Returns `value` signed by what the line says: a sign or marker in the amount's own text, else
  // the `sign` text, else `unsignedAre`.
  double _directed(double value, String amountText, String? signText) {
    bool explicit = RegExp(
      r'[-\u2212+()]|\b(DR|CR)\b',
      caseSensitive: false,
    ).hasMatch(amountText);
    if (explicit) return value;
    if (signText != null) {
      String sign = signText.trim().toUpperCase();
      if (creditSigns.any((word) => word.toUpperCase() == sign))
        return value.abs();
      if (debitSigns.any((word) => word.toUpperCase() == sign))
        return -value.abs();
      // The sign can stand next to a currency symbol, as in "-\$".
      if (sign.contains(RegExp(r'[-\u2212]'))) return -value.abs();
      if (sign.contains("+")) return value.abs();
    }
    return unsignedAre == "credit" ? value.abs() : -value.abs();
  }

  StatementPrintedTotals _printedTotals(PdfStatementText text) {
    double? read(String? pattern) {
      if (pattern == null) return null;
      RegExp regex = RegExp(pattern, caseSensitive: false);
      for (PdfTextRow row in text.rows) {
        RegExpMatch? match = regex.firstMatch(row.text);
        if (match == null) continue;
        String? value;
        try {
          value = match.namedGroup("value");
        } on ArgumentError {
          value = null;
        }
        if (value == null) continue;
        double? amount = parseStatementAmount(
          value,
          decimalSeparator: decimalSeparator,
        );
        if (amount != null) return amount;
      }
      return null;
    }

    double? opening = read(totals.opening);
    double? closing = read(totals.closing);
    double sign = negateBalances ? -1 : 1;
    return StatementPrintedTotals(
      openingBalance: opening == null ? null : sign * opening,
      closingBalance: closing == null ? null : sign * closing,
      totalDebits: read(totals.debits)?.abs(),
      totalCredits: read(totals.credits)?.abs(),
    );
  }

  (DateTime?, DateTime?) _period(PdfStatementText text) {
    String? pattern = periodPattern;
    if (pattern == null) return (null, null);
    RegExp regex = RegExp(pattern, caseSensitive: false);
    for (PdfTextRow row in text.rows) {
      RegExpMatch? match = regex.firstMatch(row.text);
      if (match == null) continue;
      DateTime? read(String name) {
        try {
          String? value = match.namedGroup(name);
          return value == null
              ? null
              : parseTemplateDate(value.trim(), dateFormat, words);
        } on ArgumentError {
          return null;
        }
      }

      DateTime? start = read("start");
      DateTime? end = read("end");
      if (start != null || end != null) return (start, end);
    }
    return (null, null);
  }
}

// The built-in parser interface for a text template, so a template reads a statement like an issuer
// parser does. The preview shows `name`.
class TemplateStatementParser extends StatementIssuerParser {
  const TemplateStatementParser(this.template, {this.templatePk});

  final StatementTextTemplate template;
  // The key of the stored template, when there is one.
  final String? templatePk;

  @override
  String get id => statementTextParserId;
  @override
  String get name => template.issuer;
  @override
  int get version => statementTextTemplateVersion;
  @override
  String get parserVersion =>
      templatePk == null ? "$id@$version" : "$id:$templatePk";

  @override
  bool recognises(PdfStatementText text) {
    if (!template.recognises(text.text)) return false;
    // The layout must still read at least one line, so a changed layout falls through to Gemini.
    return template.parse(text, parser: this).rows.isNotEmpty;
  }

  @override
  PdfStatementParse parse(PdfStatementText text) =>
      template.parse(text, parser: this);
}

List<String> _groupNames(String pattern) => [
  for (RegExpMatch match in RegExp(
    r'\(\?<([A-Za-z][A-Za-z0-9_]*)>',
  ).allMatches(pattern))
    match[1]!,
];

// Returns a pattern for dates in `format`, with a capture group for each of d, M and y in the order
// they appear. Throws a FormatException for a format without a day, a month and a year.
RegExp _dateRegex(String format, {required bool anchored}) {
  StringBuffer pattern = StringBuffer(anchored ? "^" : "");
  bool day = false, month = false, year = false;
  int i = 0;
  while (i < format.length) {
    String rest = format.substring(i);
    if (rest.startsWith("yyyy")) {
      pattern.write(r"(\d{4})");
      year = true;
      i += 4;
    } else if (rest.startsWith("yy")) {
      pattern.write(r"(\d{2})");
      year = true;
      i += 2;
    } else if (rest.startsWith("MMM")) {
      pattern.write(r"([\p{L}\p{M}]{2,15}(?:[ .]\p{L}{1,2})?)");
      month = true;
      i += rest.startsWith("MMMM") ? 4 : 3;
    } else if (rest.startsWith("M") || rest.startsWith("d")) {
      int length = rest.startsWith(RegExp("MM|dd")) ? 2 : 1;
      // A day or a month below 10 can print one digit, unless the next part follows without a separator.
      bool joined = rest.length > length && RegExp("[dMy]").hasMatch(rest[length]);
      pattern.write(joined ? r"(\d{2})" : r"(\d{1,2})");
      if (rest.startsWith("M")) {
        month = true;
      } else {
        day = true;
      }
      i += length;
    } else if (RegExp(r'[A-Za-z]').hasMatch(format[i])) {
      throw FormatException("Unknown letter ${format[i]} in the date format");
    } else {
      pattern.write(RegExp.escape(format[i]));
      i++;
    }
  }
  if (!day || !month || !year)
    throw const FormatException("A date format needs dd, MM and yyyy");
  if (anchored) pattern.write(r"$");
  return RegExp(pattern.toString(), unicode: true);
}

// Returns the date in `text` read with `format`, or null when it doesn't fit or isn't a real date. A month's
// name is one of `words`, or any name that starts with the same three letters as one. A two-digit year is in
// the 2000s.
DateTime? parseTemplateDate(String text, String format, DateWords words) {
  RegExp regex;
  try {
    regex = _dateRegex(format, anchored: true);
  } on FormatException {
    return null;
  }
  RegExpMatch? match = regex.firstMatch(text.trim());
  if (match == null) return null;
  // The groups come in the order the letters appear in the format.
  List<String> order = [
    for (RegExpMatch token in RegExp(r'yyyy|yy|M{3,4}|MM?|dd?').allMatches(format))
      token[0]!,
  ];
  int? day, month, year;
  for (int i = 0; i < order.length; i++) {
    String value = match[i + 1]!;
    switch (order[i]) {
      case "dd" || "d":
        day = int.parse(value);
      case "MM" || "M":
        month = int.parse(value);
      case "MMM" || "MMMM":
        String name = foldDateText(value.replaceAll(".", ""));
        month = words.month(name) ?? words.month(name.substring(0, name.length < 3 ? name.length : 3));
      case "yyyy":
        year = int.parse(value);
      case "yy":
        year = 2000 + int.parse(value);
    }
  }
  if (day == null || month == null || year == null) return null;
  if (month < 1 || month > 12 || day < 1 || day > 31) return null;
  DateTime date = DateTime(year, month, day);
  return date.month == month && date.day == day ? date : null;
}
