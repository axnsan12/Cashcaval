import 'dart:convert';

import 'package:budget/struct/dateWords.dart';
import 'package:budget/database/externalEnums.dart';
import 'package:budget/struct/external/issuers/issuerParser.dart';
import 'package:budget/struct/external/pdfText.dart';
import 'package:budget/struct/external/statementTemplateChecks.dart';
import 'package:budget/struct/external/statementTextTemplate.dart';
import 'package:budget/struct/external/statementTotals.dart';
import 'package:budget/struct/ai/digitMask.dart';
import 'package:budget/struct/ai/aiPrompts.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/ai/schemaValidator.dart';

// Asking Gemini for a statement template, and deciding whether to trust its answer
// (docs/features/external-accounts.md §7.8, "Statement templates"). The session holds one
// statement. It builds the request, checks each answer against the schema, runs the template on the
// real statement and compares the result with the totals the statement prints. What the device can
// tell by itself, it corrects (statementTemplateChecks.dart). An answer that doesn't reproduce the
// totals is rejected. One repair round is allowed, in which the request carries the first template and
// what was wrong with it, never a number from the statement.
//
// The session never sends anything. The page asks the user before every request and passes each
// answer to `evaluate`.

// How many lines of the statement a request carries at most, and how they split between its start,
// where the header and the first rows are, and its end, where the totals are.
const int statementLinesLimit = 260;
const int _headLines = 170;

// Returns the statement's lines as the request shows them: the text of each row, its cells joined by
// two spaces, with a marker line at each page break. A long statement keeps its start and its end.
// `shown` changes the text of each row, by its position among the rows.
List<String> statementLines(PdfStatementText text, {String Function(int index, String line)? shown}) {
  List<String> lines = [];
  int index = 0;
  for (PdfTextPage page in text.pages) {
    if (text.pages.length > 1) lines.add("--- page ${page.index + 1} ---");
    for (PdfTextRow row in page.rows) {
      lines.add(shown == null ? row.text : shown(index, row.text));
      index++;
    }
  }
  if (lines.length <= statementLinesLimit) return lines;
  int tail = statementLinesLimit - _headLines - 1;
  return [
    ...lines.take(_headLines),
    "--- ${lines.length - _headLines - tail} lines left out ---",
    ...lines.skip(lines.length - tail),
  ];
}

// The first line of the statement data part: how many lines it holds. The Ask AI sheet shows it.
String statementLinesSummary(int count, {required bool masked}) =>
    "$count lines${masked ? ", digits masked" : ""}";

// The shape of Gemini's answer, sent as its responseSchema. Every field is required, because Gemini
// skips an optional one even when the statement prints it. A figure that isn't printed is null.
Map<String, Object?> statementTemplateResponseSchema() => {
  "type": "OBJECT",
  "properties": {
    "issuer": {"type": "STRING"},
    "recognise": {
      "type": "ARRAY",
      "items": {"type": "STRING"},
      "maxItems": 5,
    },
    "row_pattern": {"type": "STRING"},
    "date_format": {"type": "STRING"},
    "decimal_separator": {
      "type": "STRING",
      "enum": [".", ","],
    },
    "unsigned_are": {
      "type": "STRING",
      "enum": ["debit", "credit"],
    },
    "credit_signs": {
      "type": "ARRAY",
      "nullable": true,
      "items": {"type": "STRING"},
      "maxItems": 6,
    },
    "debit_signs": {
      "type": "ARRAY",
      "nullable": true,
      "items": {"type": "STRING"},
      "maxItems": 6,
    },
    "opening_pattern": {"type": "STRING", "nullable": true},
    "closing_pattern": {"type": "STRING", "nullable": true},
    "debits_pattern": {"type": "STRING", "nullable": true},
    "credits_pattern": {"type": "STRING", "nullable": true},
    "negate_balances": {"type": "BOOLEAN"},
    "period_pattern": {"type": "STRING", "nullable": true},
  },
  "required": _answerFields,
  "propertyOrdering": _answerFields,
};

const List<String> _nullableFields = [
  "credit_signs",
  "debit_signs",
  "opening_pattern",
  "closing_pattern",
  "debits_pattern",
  "credits_pattern",
  "period_pattern",
];

const List<String> _answerFields = [
  "issuer",
  "recognise",
  "row_pattern",
  "date_format",
  "decimal_separator",
  "unsigned_are",
  "credit_signs",
  "debit_signs",
  "opening_pattern",
  "closing_pattern",
  "debits_pattern",
  "credits_pattern",
  "negate_balances",
  "period_pattern",
];

// Builds a template from a schema-valid answer. Throws StatementTemplateFormatException. The template
// works without its patterns for the totals and the period, so one that can't be used is left out.
StatementTextTemplate statementTemplateFromAnswer(Map<String, Object?> answer) {
  List<String>? strings(Object? value) => value is List
      ? [
          for (Object? item in value)
            if (item is String) item,
        ]
      : null;
  String? pattern(Object? value) =>
      value is String && value.trim().isNotEmpty && statementPatternProblem(value) == null ? value : null;
  String rowPattern = answer["row_pattern"] as String;
  // A description that repeats a repeated group is only a long way to say any text.
  if (statementPatternProblem(rowPattern) != null) {
    if (widerRowPatterns(rowPattern) case [String anyText, ...]) rowPattern = anyText;
  }
  return StatementTextTemplate(
    issuer: (answer["issuer"] as String).trim(),
    recognise: strings(answer["recognise"]) ?? const [],
    rowPattern: rowPattern,
    dateFormat: answer["date_format"] as String,
    decimalSeparator: answer["decimal_separator"] as String,
    unsignedAre: answer["unsigned_are"] as String,
    creditSigns: strings(answer["credit_signs"]) ?? const ["+", "CR", "C"],
    debitSigns: strings(answer["debit_signs"]) ?? const ["-", "DR", "D"],
    totals: StatementTemplateTotals(
      opening: pattern(answer["opening_pattern"]),
      closing: pattern(answer["closing_pattern"]),
      debits: pattern(answer["debits_pattern"]),
      credits: pattern(answer["credits_pattern"]),
    ),
    negateBalances: answer["negate_balances"] == true,
    periodPattern: pattern(answer["period_pattern"]),
  );
}

enum StatementTemplateRejectionKind {
  // The answer doesn't follow the response schema.
  schema,
  // The answer follows it but is not a usable template: a pattern that doesn't compile, a date
  // format that isn't one.
  format,
  // The statement doesn't hold the template's recognise words.
  notRecognised,
  // The template reads no line of the statement.
  noRows,
  // The rows don't reproduce a total the statement prints.
  totalsFailed,
  // The template reads rows, but no total checks them, and the statement holds lines that look like
  // rows or totals it missed. The user can still use it.
  unchecked,
}

class StatementTemplateRejection {
  const StatementTemplateRejection(this.kind, [this.detail]);

  final StatementTemplateRejectionKind kind;
  final String? detail;

  Map<String, Object?> toJson() => {"kind": kind.name, "detail": ?detail};
}

// One answer and what became of it.
class StatementTemplateAttempt {
  StatementTemplateAttempt({
    required this.number,
    this.answer,
    this.rejection,
    this.template,
    this.parse,
    this.totals,
    this.unreadAmounts = const [],
  });

  // 1 for the first request, 2 for the repair.
  final int number;
  // The answer as Gemini returned it.
  final Object? answer;
  final StatementTemplateRejection? rejection;
  final StatementTextTemplate? template;
  final PdfStatementParse? parse;
  final StatementTotalsResult? totals;
  // The lines with an amount that the template read as nothing, when the attempt is unchecked.
  final List<String> unreadAmounts;

  bool get accepted => rejection == null;
  // Whether the statement's own totals were compared and agreed. False when the statement prints
  // none that the template reads, so nothing could be compared.
  bool get totalsVerified => totals?.check == ExternalTotalsCheck.passed;
  // Whether the user can go on with the template although it was rejected.
  bool get usable => accepted || rejection!.kind == StatementTemplateRejectionKind.unchecked;

  Map<String, Object?> toJson() => {
    "attempt": number,
    "accepted": accepted,
    "rejection": rejection?.toJson(),
    "answer": answer,
    "rows": parse?.rows.length,
    "unreadLines": parse?.issues.length,
    "totals": totals?.toJson(),
  };
}

class StatementTemplateSession {
  StatementTemplateSession(
    this.text, {
    this.decimals = 2,
    required this.maskSeed,
    required this.words,
  });

  final PdfStatementText text;
  // The account's minor units, for comparing totals.
  final int decimals;
  // Seeds the digit mask, so the text the sheet shows is the text sent, and the repair shows the
  // same masked lines.
  final int maskSeed;
  // The month names that the statement's dates can have. The template keeps their languages.
  final DateWords words;
  final List<StatementTemplateAttempt> attempts = [];
  // The model of the last request, which the next one for this statement starts from.
  String? lastModel;

  // Whether a request is a repair: the last answer was rejected.
  bool get repairing => attempts.isNotEmpty && !attempts.last.accepted;
  // Whether one more round is allowed. The first request and one repair are.
  bool get canRepair => repairing && attempts.length < 2;
  StatementTemplateAttempt? get accepted =>
      attempts.isNotEmpty && attempts.last.accepted ? attempts.last : null;
  // The latest attempt the user can go on with, or null when no template reads the statement.
  StatementTemplateAttempt? get usable {
    for (StatementTemplateAttempt attempt in attempts.reversed) {
      if (attempt.usable) return attempt;
    }
    return null;
  }

  late final DigitMask _mask = DigitMask(
    seed: maskSeed,
    texts: [for (PdfTextRow row in text.rows) row.text],
    words: words,
  );

  // A row as a masked request shows it.
  String _masked(int index, String line) => _mask.apply(line, salt: index);

  // Returns the request for the next round, with the built-in or the user's prompt. With
  // `mask`, the digits of the statement's lines are masked.
  AiRequest buildRequest({
    required String model,
    bool mask = true,
    String? instructions,
  }) {
    List<String> lines = statementLines(text, shown: mask ? _masked : null);
    List<String> data = [
      [
        statementLinesSummary(lines.length, masked: mask),
        ...lines,
      ].join("\n"),
    ];
    List<String> labels = ["Statement lines"];
    if (repairing) {
      data.add(
        "Previous template\n${const JsonEncoder.withIndent("  ").convert(attempts.last.answer)}",
      );
      data.add("What was wrong with it\n${_repairReport(attempts.last, mask)}");
      labels.addAll(["Previous template", "What was wrong"]);
    }
    return AiRequest(
      purpose: AiPurpose.statementTemplate,
      instructions:
          instructions ?? aiPrompt(AiPurpose.statementTemplate),
      data: data,
      dataLabels: labels,
      responseSchema: statementTemplateResponseSchema(),
      model: model,
      temperature: geminiDefaultTemperature,
    );
  }

  // Describes what was wrong with `attempt`, in words. It holds counts and directions, and the
  // lines that were not read (masked as the request masks them), but no figure from the statement.
  String _repairReport(StatementTemplateAttempt attempt, bool mask) {
    List<String> report = [];
    StatementTemplateRejection rejection = attempt.rejection!;
    switch (rejection.kind) {
      case StatementTemplateRejectionKind.schema:
        report.add(
          "The answer did not follow the response schema: ${rejection.detail}",
        );
      case StatementTemplateRejectionKind.format:
        report.add("The template could not be used: ${rejection.detail}");
      case StatementTemplateRejectionKind.notRecognised:
        report.add(
          "The statement does not contain all of the recognise words.",
        );
      case StatementTemplateRejectionKind.noRows:
        report.add("row_pattern read no line of the statement.");
      case StatementTemplateRejectionKind.totalsFailed:
        report.add(
          "The rows read with the template do not reproduce the totals the statement prints.",
        );
        for (StatementTotalLine line in attempt.totals?.lines ?? const []) {
          if (line.passed != false) continue;
          String direction = line.difference! > 0 ? "less than" : "more than";
          report.add(
            "- ${line.kind.name}: the rows give $direction the statement.",
          );
        }
      case StatementTemplateRejectionKind.unchecked:
        report.add(
          "No total that the statement prints checks the rows read with the template.",
        );
    }
    PdfStatementParse? parse = attempt.parse;
    if (parse != null) {
      report.add("Lines read as transactions: ${parse.rows.length}.");
      if (parse.issues.isNotEmpty) {
        report.add("Lines that start with a date but were not read:");
        report.addAll(_shown(parse.issues.take(5), mask));
      }
      if (rejection.kind == StatementTemplateRejectionKind.unchecked) {
        report.add("Other lines with an amount, which hold the totals when the statement prints them:");
        report.addAll(
          _shown(
            attempt.unreadAmounts.where((line) => !parse.issues.contains(line)).take(8),
            mask,
          ),
        );
      }
    }
    return report.join("\n");
  }

  // Returns the statement's `lines` as the request shows them.
  List<String> _shown(Iterable<String> lines, bool mask) {
    if (!mask) return lines.toList();
    List<String> rows = [for (PdfTextRow row in text.rows) row.text];
    return [for (String line in lines) _masked(rows.indexOf(line), line)];
  }

  // Checks an answer, runs the template on the statement and records the attempt. The attempt
  // says whether the answer is accepted and, when it is not, why.
  StatementTemplateAttempt evaluate(Object? answer) {
    int number = attempts.length + 1;
    StatementTemplateAttempt attempt = _evaluate(number, answer);
    attempts.add(attempt);
    return attempt;
  }

  StatementTemplateAttempt _evaluate(int number, Object? answer) {
    StatementTemplateAttempt reject(
      StatementTemplateRejectionKind kind, {
      String? detail,
      StatementTextTemplate? template,
      PdfStatementParse? parse,
      StatementTotalsResult? totals,
      List<String> unreadAmounts = const [],
    }) => StatementTemplateAttempt(
      number: number,
      answer: answer,
      rejection: StatementTemplateRejection(kind, detail),
      template: template,
      parse: parse,
      totals: totals,
      unreadAmounts: unreadAmounts,
    );

    // An answer that leaves out a field it could have set to null says the same.
    if (answer is Map) {
      answer = {
        for (String field in _nullableFields)
          if (!answer.containsKey(field)) field: null,
        ...answer,
      };
    }
    List<String> problems = validateAgainstSchema(
      statementTemplateResponseSchema(),
      answer,
    );
    if (problems.isNotEmpty) {
      return reject(
        StatementTemplateRejectionKind.schema,
        detail: problems.take(3).join("; "),
      );
    }
    StatementTextTemplate template;
    try {
      template = statementTemplateFromAnswer(
        (answer as Map).cast<String, Object?>(),
      );
    } on StatementTemplateFormatException catch (e) {
      return reject(
        StatementTemplateRejectionKind.format,
        detail: e.toString(),
      );
    }
    template = template.copyWith(
      languages: words.languages,
      recognise: usableRecogniseWords(
        template.recognise,
        dates: words,
        text: text.text,
        masked: [for (var (i, row) in text.rows.indexed) _masked(i, row.text)].join("\n"),
      ),
    );
    if (!template.recognises(text.text)) {
      return reject(
        StatementTemplateRejectionKind.notRecognised,
        template: template,
      );
    }
    template = withProvenFormats(template, text);
    StatementTemplateResult result = checkedAgainstPrintedTotals(template, text, decimals: decimals);
    template = result.template;
    PdfStatementParse parse = result.parse;
    StatementTotalsResult totals = result.totals;
    if (parse.rows.isEmpty) {
      return reject(
        StatementTemplateRejectionKind.noRows,
        template: template,
        parse: parse,
      );
    }
    if (totals.check == ExternalTotalsCheck.failed) {
      return reject(
        StatementTemplateRejectionKind.totalsFailed,
        template: template,
        parse: parse,
        totals: totals,
      );
    }
    String? missed = lineMissedNextMonth(result, text);
    if (missed != null) {
      return reject(
        StatementTemplateRejectionKind.format,
        detail: "row_pattern names a month or a year, so it doesn't read the same line next month: "
            "${_mask.apply(missed)}",
        template: template,
        parse: parse,
        totals: totals,
      );
    }
    // Gemini gets one more try at a template that nothing checks. When its second one is no better,
    // the statement may print no totals, and the preview says that they are not verified.
    if (number == 1 && !result.fullyChecked) {
      List<String> unread = unreadAmountLines(result, text);
      if (parse.issues.isNotEmpty || unread.length > 1) {
        return reject(
          StatementTemplateRejectionKind.unchecked,
          template: template,
          parse: parse,
          totals: totals,
          unreadAmounts: unread,
        );
      }
    }
    return StatementTemplateAttempt(
      number: number,
      answer: answer,
      template: template,
      parse: parse,
      totals: totals,
    );
  }

  List<Map<String, Object?>> toJson() => [
    for (StatementTemplateAttempt attempt in attempts) attempt.toJson(),
  ];
}
