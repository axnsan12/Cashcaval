import 'dart:convert';

import 'package:budget/database/externalEnums.dart';
import 'package:budget/struct/external/issuers/issuerParser.dart';
import 'package:budget/struct/external/pdfText.dart';
import 'package:budget/struct/external/statementTextTemplate.dart';
import 'package:budget/struct/external/statementTotals.dart';
import 'package:budget/struct/gemini/digitMask.dart';
import 'package:budget/struct/gemini/geminiPrompts.dart';
import 'package:budget/struct/gemini/geminiRequest.dart';
import 'package:budget/struct/gemini/schemaValidator.dart';

// Asking Gemini for a statement template, and deciding whether to trust its answer
// (docs/features/external-accounts.md §7.8, "Statement templates"). The session holds one
// statement. It builds the request, checks each answer against the schema, runs the template on the
// real statement and compares the result with the totals the statement prints. An answer that
// doesn't reproduce them is rejected. One repair round is allowed, in which the request carries the
// first template and what was wrong with it, never a number from the statement.
//
// The session never sends anything. The page asks the user before every request and passes each
// answer to `evaluate`.

// How many lines of the statement a request carries at most, and how they split between its start,
// where the header and the first rows are, and its end, where the totals are.
const int statementLinesLimit = 260;
const int _headLines = 170;

// Returns the statement's lines as the request shows them: the text of each row, its cells joined by
// two spaces, with a marker line at each page break. A long statement keeps its start and its end.
List<String> statementLines(PdfStatementText text) {
  List<String> lines = [];
  for (PdfTextPage page in text.pages) {
    if (text.pages.length > 1) lines.add("--- page ${page.index + 1} ---");
    for (PdfTextRow row in page.rows) {
      lines.add(row.text);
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

// The first line of the statement data part: how many lines it holds. The Ask Gemini sheet shows it.
String statementLinesSummary(int count, {required bool masked}) =>
    "$count lines${masked ? ", digits masked" : ""}";

// The shape of Gemini's answer, sent as its responseSchema.
Map<String, Object?> statementTemplateResponseSchema() => {
  "type": "OBJECT",
  "properties": {
    "issuer": {"type": "STRING"},
    "recognise": {
      "type": "ARRAY",
      "items": {"type": "STRING"},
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
    },
    "debit_signs": {
      "type": "ARRAY",
      "nullable": true,
      "items": {"type": "STRING"},
    },
    "opening_pattern": {"type": "STRING", "nullable": true},
    "closing_pattern": {"type": "STRING", "nullable": true},
    "debits_pattern": {"type": "STRING", "nullable": true},
    "credits_pattern": {"type": "STRING", "nullable": true},
    "negate_balances": {"type": "BOOLEAN"},
    "period_pattern": {"type": "STRING", "nullable": true},
  },
  "required": [
    "issuer",
    "recognise",
    "row_pattern",
    "date_format",
    "decimal_separator",
    "unsigned_are",
    "negate_balances",
  ],
};

// Builds a template from a schema-valid answer. Throws StatementTemplateFormatException.
StatementTextTemplate statementTemplateFromAnswer(Map<String, Object?> answer) {
  List<String>? strings(Object? value) => value is List
      ? [
          for (Object? item in value)
            if (item is String) item,
        ]
      : null;
  String? pattern(Object? value) =>
      value is String && value.trim().isNotEmpty ? value : null;
  return StatementTextTemplate(
    issuer: (answer["issuer"] as String).trim(),
    recognise: strings(answer["recognise"]) ?? const [],
    rowPattern: answer["row_pattern"] as String,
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
  });

  // 1 for the first request, 2 for the repair.
  final int number;
  // The answer as Gemini returned it.
  final Object? answer;
  final StatementTemplateRejection? rejection;
  final StatementTextTemplate? template;
  final PdfStatementParse? parse;
  final StatementTotalsResult? totals;

  bool get accepted => rejection == null;
  // Whether the statement's own totals were compared and agreed. False when the statement prints
  // none that the template reads, so nothing could be compared.
  bool get totalsVerified => totals?.check == ExternalTotalsCheck.passed;

  Map<String, Object?> toJson() => {
    "attempt": number,
    "accepted": accepted,
    "rejection": rejection?.toJson(),
    "answer": answer,
    "rows": parse?.rows.length,
    "unreadLines": parse?.issues.length,
    "totals": totals == null
        ? null
        : {
            "check": totals!.check.name,
            "lines": [
              for (StatementTotalLine line in totals!.lines)
                {
                  "kind": line.kind.name,
                  "statement": line.statement,
                  "rows": line.rows,
                  "passed": line.passed,
                },
            ],
          },
  };
}

class StatementTemplateSession {
  StatementTemplateSession(
    this.text, {
    this.decimals = 2,
    required this.maskSeed,
  });

  final PdfStatementText text;
  // The account's minor units, for comparing totals.
  final int decimals;
  // Seeds the digit mask, so the text the sheet shows is the text sent, and the repair shows the
  // same masked lines.
  final int maskSeed;
  final List<StatementTemplateAttempt> attempts = [];

  // Whether a request is a repair: the last answer was rejected.
  bool get repairing => attempts.isNotEmpty && !attempts.last.accepted;
  // Whether one more round is allowed. The first request and one repair are.
  bool get canRepair => repairing && attempts.length < 2;
  StatementTemplateAttempt? get accepted =>
      attempts.isNotEmpty && attempts.last.accepted ? attempts.last : null;

  // Returns the request for the next round, with the built-in or the user's prompt. With
  // `mask`, every digit of the statement's lines is changed.
  GeminiRequest buildRequest({
    required String model,
    bool mask = true,
    String? instructions,
  }) {
    List<String> lines = statementLines(text);
    String body = lines.join("\n");
    if (mask) body = maskDigits(body, seed: maskSeed);
    List<String> data = [
      "${statementLinesSummary(lines.length, masked: mask)}\n$body",
    ];
    List<String> labels = ["Statement lines"];
    if (repairing) {
      data.add(
        "Previous template\n${const JsonEncoder.withIndent("  ").convert(attempts.last.answer)}",
      );
      data.add("What was wrong with it\n${_repairReport(attempts.last, mask)}");
      labels.addAll(["Previous template", "What was wrong"]);
    }
    return GeminiRequest(
      purpose: GeminiPurpose.statementTemplate,
      instructions:
          instructions ?? geminiPrompt(GeminiPurpose.statementTemplate),
      data: data,
      dataLabels: labels,
      responseSchema: statementTemplateResponseSchema(),
      model: model,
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
    }
    PdfStatementParse? parse = attempt.parse;
    if (parse != null) {
      report.add("Lines read as transactions: ${parse.rows.length}.");
      if (parse.issues.isNotEmpty) {
        report.add("Lines that start with a date but were not read:");
        for (String line in parse.issues.take(5)) {
          report.add(mask ? maskDigits(line, seed: maskSeed) : line);
        }
      }
    }
    return report.join("\n");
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
    }) => StatementTemplateAttempt(
      number: number,
      answer: answer,
      rejection: StatementTemplateRejection(kind, detail),
      template: template,
      parse: parse,
      totals: totals,
    );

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
    if (!template.recognises(text.text)) {
      return reject(
        StatementTemplateRejectionKind.notRecognised,
        template: template,
      );
    }
    PdfStatementParse parse = template.parse(text);
    if (parse.rows.isEmpty) {
      return reject(
        StatementTemplateRejectionKind.noRows,
        template: template,
        parse: parse,
      );
    }
    StatementPeriod? period = statementPeriod(
      parse.rows,
      start: parse.periodStart,
      end: parse.periodEnd,
    );
    StatementTotalsResult totals = checkStatementTotals(
      parse.rows,
      printed: parse.printed,
      periodStart: period?.start,
      periodEnd: period?.end,
      decimals: decimals,
    );
    if (totals.check == ExternalTotalsCheck.failed) {
      return reject(
        StatementTemplateRejectionKind.totalsFailed,
        template: template,
        parse: parse,
        totals: totals,
      );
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
