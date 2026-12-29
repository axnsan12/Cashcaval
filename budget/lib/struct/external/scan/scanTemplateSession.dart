import 'dart:convert';

import 'package:budget/struct/dateWords.dart';
import 'package:budget/struct/external/printedDates.dart';
import 'package:budget/struct/external/scan/classifier.dart';
import 'package:budget/struct/external/scan/scanFields.dart';
import 'package:budget/struct/external/scan/scanRows.dart';
import 'package:budget/struct/external/scan/scanSnapshot.dart';
import 'package:budget/struct/external/scan/templateInterpreter.dart';
import 'package:budget/struct/ai/digitMask.dart';
import 'package:budget/struct/ai/aiPrompts.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/ai/schemaValidator.dart';

// Asking Gemini for a scan template, and deciding whether to trust its answer
// (docs/features/external-accounts.md §5.4 and §7.8, "Scan templates"). Gemini never parses the
// user's data: it describes the app's row format. The session holds up to ten sample rows of the
// screen that failed, builds the request with their digits masked, checks each answer against the
// schema, runs the template on the samples and compares the result with Gemini's own parse of every
// row, and with the same rows in later months. Disagreeing rows go back once, with both results. A template
// that still disagrees is rejected.
//
// A template needs a pattern only for what the built-in rules read wrong, so the request also carries what they
// read from each sample row.
//
// The session never sends anything. The page asks the user before every request and passes each
// answer to `evaluate`.

// How many sample rows a request carries at most.
const int scanSampleLimit = 10;

// Picks the rows of the screen that parsed worst, to ask about: the screen with the most rejected
// rows that may be payments, and from it up to `limit` rows around the first of them, headings and noise
// rows included. A row that changed while it was read can mix two payments and is left out. Returns an empty
// list when no screen had such a row.
List<List<String>> pickScanSamples(Iterable<ScreenReading> readings, {int limit = scanSampleLimit}) {
  ScreenReading? worst = pickWorstScanScreen(readings);
  if (worst == null) return [];
  List<ScanRow> rows = [for (ScanRow row in worst.rows) if (!row.unsteady) row];
  int first = rows.indexWhere((r) => r.isUnreadPayment);
  int start = (first - 3).clamp(0, rows.length);
  int end = (start + limit).clamp(0, rows.length);
  if (end - start < limit) start = (end - limit).clamp(0, rows.length);
  return [for (ScanRow row in rows.sublist(start, end)) row.texts];
}

// Returns the screen with the most rejected rows that may be payments, or null when no screen had one.
ScreenReading? pickWorstScanScreen(Iterable<ScreenReading> readings) {
  ScreenReading? worst;
  int worstScore = 0;
  for (ScreenReading reading in readings) {
    int score = reading.unreadPayments.length;
    if (score > worstScore) {
      worst = reading;
      worstScore = score;
    }
  }
  return worst;
}

// How many lines of a screen's structure a request carries at most.
const int scanStructureLineLimit = 150;

// Returns the tree of one screen as indented lines for the request: each visible node with its short
// class name, view id, whether it scrolls or is tapped, and its text with the digits masked when
// `mask` is true. Nodes without text or id still appear, so the nesting stays readable, up to
// `scanStructureLineLimit` lines. Bounds are left out.
String scanStructureOutline(
  ScanSnapshot snapshot,
  DateWords words, {
  required bool mask,
  required int seed,
  int limit = scanStructureLineLimit,
}) {
  List<String> lines = [];
  DigitMask digits = DigitMask(
    seed: seed,
    texts: [for (ScanNode node in snapshot.root.walk()) ?node.label],
    words: words,
  );
  int total = 0;
  void visit(ScanNode node, int depth) {
    if (!node.visible) return;
    total++;
    if (lines.length < limit) {
      String cls = (node.cls ?? "View").split(".").last;
      StringBuffer line = StringBuffer("  " * depth)..write(cls);
      if (node.viewId != null) line.write(" #${node.viewId!.split("/").last}");
      if (node.scrollable) line.write(" [scrollable]");
      if (node.clickable) line.write(" [clickable]");
      String? label = node.label;
      if (label != null) {
        String shown = label.length > 80 ? label.substring(0, 80) + "…" : label;
        if (mask) shown = digits.apply(shown, salt: 104729 + total);
        line.write(' "${shown.replaceAll("\n", " ")}"');
      }
      lines.add(line.toString());
    }
    for (ScanNode child in node.children) {
      visit(child, depth + 1);
    }
  }

  visit(snapshot.root, 0);
  if (total > lines.length) lines.add("... ${total - lines.length} more nodes");
  return lines.join("\n");
}

// Returns the samples with the digits of every text masked, the same way every time for one
// `seed`: the sheet shows these texts, the request sends them and the self-check runs on them. A date
// that several texts print, such as "28" and "DEC", stays a real date.
List<List<String>> maskScanSamples(List<List<String>> samples, DateWords words, {required int seed}) {
  DigitMask digits = DigitMask(seed: seed, texts: samples.expand((texts) => texts), words: words);
  List<String> masked(List<String> texts, int row) {
    List<String> out = [for (int j = 0; j < texts.length; j++) digits.apply(texts[j], salt: row * 131 + j)];
    for (int j = 0; j < texts.length; j++) {
      int count = scanDateTexts(texts, j, words);
      if (count == 0) continue;
      List<String> date = digits.apply(texts.sublist(j, j + count).join(" "), salt: row * 131 + j).split(" ");
      if (date.length == count) out.setRange(j, j + count, date);
      break;
    }
    return out;
  }

  return [for (int i = 0; i < samples.length; i++) masked(samples[i], i)];
}

// Returns the rows of `samples` whose date `template` misses. Gemini's own parse can miss the same date, so
// comparing the two doesn't show it. In a list without headings, that is a payment that prints a date which
// nothing reads, as inside a sentence. In any list, it is a row that the template reads now but not with the
// date of a later month, whose name can be longer or have no dot.
List<ScanDisagreement> missedScanDates(ScanTemplate template, List<List<String>> samples, ScanContext context) {
  PrintedDateOrder order = PrintedDateOrder.of(samples.expand((texts) => texts));
  List<ScanDisagreement> out = [];
  List<ScanRow> read = [for (List<String> texts in samples) template.readRow(texts, context)];
  bool hasHeading = read.any((row) => row.kind == ScanRowKind.heading);
  for (int i = 0; i < samples.length; i++) {
    ScanRow now = read[i];
    if (!hasHeading && now.kind == ScanRowKind.transaction && now.fields!.dateText == null) {
      String? dated = samples[i].where((text) => withLaterDates(text, order, context.words) != text).firstOrNull;
      if (dated != null) {
        out.add(ScanDisagreement(index: i, field: "date", expected: 'the date in "$dated"', actual: "none"));
      }
      continue;
    }
    String? printed = now.kind == ScanRowKind.heading ? now.headingText : now.fields?.dateText;
    if (printed == null) continue;
    List<List<String>> later = [for (String text in samples[i]) inLaterMonths(text, order, context.words)];
    for (int j = 0; j < later.first.length; j++) {
      ScanRow row = template.readRow([for (List<String> texts in later) texts[j]], context);
      if (row.kind == now.kind && (now.date == null || row.date != null)) continue;
      out.add(
        ScanDisagreement(
          index: i,
          field: "date in a later month",
          expected: inLaterMonths(printed, order, context.words)[j],
          actual: "none",
        ),
      );
      break;
    }
  }
  return out;
}

// Returns the data part of the request: the account's currency and the rows, one per line, with the
// texts of a row separated by `scanRowSeparator`.
String scanSamplesData(List<List<String>> samples, {required String accountCurrency, required bool masked}) {
  StringBuffer out = StringBuffer()
    ..writeln("Account currency: ${accountCurrency.toUpperCase()}")
    ..writeln(
      "${samples.length} rows of the app's list, the texts of each row separated by"
      ' "$scanRowSeparator"${masked ? ", digits masked" : ""}:',
    );
  for (int i = 0; i < samples.length; i++) {
    out.writeln("[${i + 1}] ${samples[i].join(scanRowSeparator)}");
  }
  return out.toString().trimRight();
}

const List<String> _statuses = ["booked", "pending", "voided"];

// Returns the part of the request that says what the built-in rules read from each sample row, so that Gemini
// writes a pattern only for what they get wrong.
String scanRulesReading(List<List<String>> samples, ScanContext context) {
  String read(List<String> texts) {
    ScanRow row = const GenericScanRowReader().readRow(texts, context);
    ScanFields? f = row.fields;
    return switch (row.kind) {
      ScanRowKind.heading => "heading, date ${row.headingText}",
      ScanRowKind.noise => "noise",
      ScanRowKind.rejected => "not read: ${scanRejectReasonSummary(row.reason!)}",
      ScanRowKind.transaction => [
          "transaction",
          "date ${f!.dateText ?? "none"}",
          "amount ${f.amount?.toStringAsFixed(2)} ${f.currency?.toUpperCase()}",
          if (f.originalAmount != null) "original ${f.originalAmount!.toStringAsFixed(2)} ${f.originalCurrency?.toUpperCase()}",
          "merchant ${f.merchant ?? "none"}",
          if (f.note != null) "note ${f.note}",
          "status ${f.status.name}",
        ].join(", "),
    };
  }

  return [
    "What Cashcaval's built-in rules read from each sample row, without a template:",
    for (int i = 0; i < samples.length; i++) "[${i + 1}] ${read(samples[i])}",
  ].join("\n");
}

// The shape of Gemini's answer, sent as its responseSchema.
Map<String, Object?> scanTemplateResponseSchema() => {
      "type": "OBJECT",
      "properties": {
        "template": {
          "type": "OBJECT",
          "properties": {
            "amount_pattern": {"type": "STRING", "nullable": true},
            "original_amount_pattern": {"type": "STRING", "nullable": true},
            "date_pattern": {"type": "STRING", "nullable": true},
            "merchant_pattern": {"type": "STRING", "nullable": true},
            "note_pattern": {"type": "STRING", "nullable": true},
            "status_pattern": {"type": "STRING", "nullable": true},
            "mcc_pattern": {"type": "STRING", "nullable": true},
            "balance_after_pattern": {"type": "STRING", "nullable": true},
            "heading_pattern": {"type": "STRING", "nullable": true},
            "list_view_id": {"type": "STRING", "nullable": true},
            "list_class": {"type": "STRING", "nullable": true},
            "ignore_patterns": {
              "type": "ARRAY",
              "items": {"type": "STRING"},
            },
            "decimal_separator": {
              "type": "STRING",
              "enum": [".", ",", "auto"],
            },
            "debit_words": {
              "type": "ARRAY",
              "items": {"type": "STRING"},
            },
            "credit_words": {
              "type": "ARRAY",
              "items": {"type": "STRING"},
            },
            "pending_words": {
              "type": "ARRAY",
              "items": {"type": "STRING"},
            },
            "void_words": {
              "type": "ARRAY",
              "items": {"type": "STRING"},
            },
            "unsigned_is_credit": {"type": "BOOLEAN"},
          },
          "required": [
            "ignore_patterns",
            "decimal_separator",
            "debit_words",
            "credit_words",
            "pending_words",
            "void_words",
            "unsigned_is_credit",
          ],
        },
        "rows": {
          "type": "ARRAY",
          "items": {
            "type": "OBJECT",
            "properties": {
              "row": {"type": "INTEGER"},
              "kind": {
                "type": "STRING",
                "enum": ["transaction", "heading", "noise"],
              },
              "date_text": {"type": "STRING", "nullable": true},
              "amount": {"type": "NUMBER", "nullable": true},
              "currency": {"type": "STRING", "nullable": true},
              "merchant": {"type": "STRING", "nullable": true},
              "status": {"type": "STRING", "enum": _statuses, "nullable": true},
            },
            "required": ["row", "kind"],
          },
        },
      },
      "required": ["template", "rows"],
    };

// Matches a repeated letter, as a pattern reads a month name, and the dot that it asks for after it.
final RegExp _nameWithDot = RegExp(
  r"((?:\[\^\\d[^\]]*\]|\[(?:[^\]\\0-9]|\\p\{L\w?\}|\\\.)+\]|\\[wD]|\\p\{L\w?\})(?:[+*]|\{[\d,]+\}))\\\.(?![?*+{])",
);

// Matches a day of two digits in front of a month name.
final RegExp _twoDigitDay = RegExp(r"\\d(?:\{2\}|\\d)(?=(?:\\s| )[+*]?(?:\[|\\[wDp]))");

// Corrects slips in a pattern that Gemini wrote. A pattern without named groups gets `group` around it. In a date with a month name, the dot after the name becomes optional, because
// "mai" has none, and the day can have one digit, which samples from late in a month don't show.
String _correctedPattern(String pattern, String group) {
  String named = pattern.contains(RegExp(r"\(\?P?<\w")) ? pattern : "(?<$group>$pattern)";
  if (group != "date") return named;
  return named.replaceAllMapped(_nameWithDot, (m) => "${m[1]}\\.?").replaceAll(_twoDigitDay, r"\d{1,2}");
}

// Builds a template from a schema-valid answer's `template` object, with `decimalSeparator` in place of
// the answer's when it is given, and without the answer's list when `keepList` is false. A value of another
// type than the schema's is left out.
ScanTemplate scanTemplateFromAnswer(Map<String, Object?> answer, {String? decimalSeparator, bool keepList = true}) {
  Map template = (answer["template"] as Map);
  String? pattern(String key) {
    Object? value = template[key];
    return value is String && value.trim().isNotEmpty ? value : null;
  }

  List<String> strings(String key) =>
      [if (template[key] case List values) for (Object? v in values) if (v is String && v.isNotEmpty) v];

  return ScanTemplate(
    fields: {
      for (MapEntry<String, String> e in {
        "amount": "amount_pattern",
        "originalAmount": "original_amount_pattern",
        "date": "date_pattern",
        "merchant": "merchant_pattern",
        "note": "note_pattern",
        "status": "status_pattern",
        "mcc": "mcc_pattern",
        "balanceAfter": "balance_after_pattern",
      }.entries)
        if (pattern(e.value) case String found) e.key: _correctedPattern(found, scanTemplateFields[e.key]!.first),
    },
    headingPattern: switch (pattern("heading_pattern")) {
      String found => _correctedPattern(found, "date"),
      null => null,
    },
    ignorePatterns: strings("ignore_patterns"),
    decimalSeparator: decimalSeparator ?? pattern("decimal_separator") ?? "auto",
    debitWords: strings("debit_words"),
    creditWords: strings("credit_words"),
    pendingWords: strings("pending_words"),
    voidWords: strings("void_words"),
    unsignedIsCredit: template["unsigned_is_credit"] == true,
    listViewId: keepList ? pattern("list_view_id") : null,
    listClass: keepList ? pattern("list_class") : null,
  );
}

// Returns the template of an attempt that a recording holds, also of one that failed the check. An attempt that
// was recorded without its template has the one of its answer. Returns null when the attempt has none, as after a
// failed request.
ScanTemplate? scanTemplateOfAttempt(Map attempt) {
  ScanTemplate? template = ScanTemplate.fromJson(attempt["template"]);
  Object? answer = attempt["answer"];
  if (template == null && answer is Map && answer["template"] is Map) {
    template = scanTemplateFromAnswer(answer.cast<String, Object?>());
  }
  return template == null || template.isEmpty ? null : template;
}

// Returns the attempts at a template that a recording holds, the oldest first.
List<Map> scanTemplateAttempts(Map<String, Object?> recording) => [
      for (Object? event in (recording["events"] as List?) ?? const [])
        if (event is Map && event["type"] == "gemini" && event["data"] is Map) event["data"] as Map,
    ];

// Reads Gemini's own parse of the sample rows from a schema-valid answer.
List<ExpectedScanRow> expectedScanRows(Map<String, Object?> answer) => [
      for (Object? row in (answer["rows"] as List))
        if (row is Map)
          ExpectedScanRow(
            index: ((row["row"] as num).toInt() - 1),
            kind: row["kind"] as String,
            dateText: row["date_text"] as String?,
            amount: (row["amount"] as num?)?.toDouble(),
            currency: row["currency"] as String?,
            merchant: row["merchant"] as String?,
            status: row["status"] as String?,
          ),
    ];

enum ScanTemplateRejectionKind {
  // The answer doesn't follow the response schema.
  schema,
  // The answer follows it but is not a usable template: a pattern that doesn't compile.
  format,
  // The template read the samples differently from Gemini's own parse.
  disagrees,
}

class ScanTemplateRejection {
  const ScanTemplateRejection(this.kind, {this.detail, this.disagreements = const []});

  final ScanTemplateRejectionKind kind;
  final String? detail;
  final List<ScanDisagreement> disagreements;

  Map<String, Object?> toJson() => {
        "kind": kind.name,
        if (detail != null) "detail": detail,
        if (disagreements.isNotEmpty) "disagreements": [for (ScanDisagreement d in disagreements) d.toJson()],
      };
}

// One answer and what became of it.
class ScanTemplateAttempt {
  ScanTemplateAttempt({required this.number, this.answer, this.rejection, this.template});

  // 1 for the first request, 2 for the repair.
  final int number;
  // The answer as Gemini returned it.
  final Object? answer;
  final ScanTemplateRejection? rejection;
  // The template of the answer, also of a rejected one. Null when the answer holds none.
  final ScanTemplate? template;

  bool get accepted => rejection == null;

  Map<String, Object?> toJson() => {
        "attempt": number,
        "accepted": accepted,
        if (rejection != null) "rejection": rejection!.toJson(),
        "answer": answer,
      };
}

class ScanTemplateSession {
  ScanTemplateSession({
    required List<List<String>> samples,
    required this.context,
    required this.accountCurrency,
    required this.maskSeed,
    this.mask = true,
    this.structure,
  }) : _samples = samples;

  final List<List<String>> _samples;
  // The scan's context, with masked samples when the digits are masked.
  final ScanContext context;
  final String accountCurrency;
  // Seeds the digit mask, so the text the sheet shows is the text sent, and the repair carries the
  // same masked rows.
  final int maskSeed;
  // Whether the digits of the samples are masked. The user can turn masking off in the sheet.
  final bool mask;
  // The screen the samples came from, sent as an indented outline when the user allows it. Null
  // sends the rows alone.
  final ScanSnapshot? structure;
  final List<ScanTemplateAttempt> attempts = [];

  // The outline of the screen as the request sends it, or null without a screen.
  String? get structureOutline =>
      structure == null ? null : scanStructureOutline(structure!, context.words, mask: mask, seed: maskSeed);

  // The sample rows as the request sends them.
  List<List<String>> get samples => mask ? maskScanSamples(_samples, context.words, seed: maskSeed) : _samples;

  ScanContext get _checkContext => ScanContext(
        today: context.today,
        words: context.words,
        dayFirst: context.dayFirst,
        accountCurrency: context.accountCurrency,
        maskedSamples: mask,
      );

  // Whether a request is a repair: the last answer was rejected for disagreeing.
  bool get repairing => attempts.isNotEmpty && !attempts.last.accepted;
  // Whether one more round is allowed. The first request and one repair are.
  bool get canRepair => repairing && attempts.length < 2;
  ScanTemplateAttempt? get accepted =>
      attempts.isNotEmpty && attempts.last.accepted ? attempts.last : null;
  // The latest template that the model wrote, whether the check accepted it or not.
  ScanTemplate? get drafted => attempts.reversed.map((a) => a.template).nonNulls.firstOrNull;

  // Returns the request for the next round, with the built-in or the user's prompt.
  //
  // `labels` names the data parts in the sheet and the Prompt Preview, in the order: the sample rows, what
  // the built-in rules read from them, the screen's structure, the previous template, what was wrong with it.
  // They are never sent.
  AiRequest buildRequest({
    required String model,
    String? instructions,
    List<String> labels = const [
      "Sample rows",
      "Built-in reading",
      "Screen structure",
      "Previous template",
      "What was wrong",
    ],
  }) {
    List<List<String>> shown = samples;
    List<String> data = [
      scanSamplesData(shown, accountCurrency: accountCurrency, masked: mask),
      scanRulesReading(shown, _checkContext),
    ];
    List<String> names = [labels[0], labels[1]];
    String? outline = structureOutline;
    if (outline != null) {
      data.add(
        "The screen the sample rows come from, as the tree of its views, one per line, indented by "
        "depth${mask ? ", digits masked on their own (do not compare numbers with the sample rows)" : ""}:\n"
        "$outline",
      );
      names.add(labels[2]);
    }
    if (repairing) {
      data.add("Previous template\n${const JsonEncoder.withIndent("  ").convert(attempts.last.answer)}");
      data.add("What was wrong with it\n${_repairReport(attempts.last)}");
      names.addAll([labels[3], labels[4]]);
    }
    return AiRequest(
      purpose: AiPurpose.scanTemplate,
      instructions: instructions ?? aiPrompt(AiPurpose.scanTemplate),
      data: data,
      dataLabels: names,
      responseSchema: scanTemplateResponseSchema(),
      model: model,
      temperature: geminiDefaultTemperature,
    );
  }

  // Describes what was wrong with `attempt`: the schema problem, the pattern that did not compile or
  // each field where the template and Gemini's own parse disagree.
  String _repairReport(ScanTemplateAttempt attempt) {
    ScanTemplateRejection rejection = attempt.rejection!;
    switch (rejection.kind) {
      case ScanTemplateRejectionKind.schema:
        return "The answer did not follow the response schema: ${rejection.detail}";
      case ScanTemplateRejectionKind.format:
        return "The template could not be used: ${rejection.detail}";
      case ScanTemplateRejectionKind.disagrees:
        return [
          "Running the template on the sample rows gave a different result from your own parse of them:",
          for (ScanDisagreement d in rejection.disagreements.take(12)) "- $d",
        ].join("\n");
    }
  }

  // Returns the template of an answer that doesn't follow the schema, or null when it sets nothing.
  ScanTemplate? _templateIn(Object? answer) {
    if (answer is! Map || answer["template"] is! Map) return null;
    ScanTemplate template = scanTemplateFromAnswer(answer.cast<String, Object?>());
    return template.isEmpty ? null : template;
  }

  // Checks an answer, runs the template on the samples and records the attempt.
  ScanTemplateAttempt evaluate(Object? answer) {
    ScanTemplateAttempt attempt = _evaluate(attempts.length + 1, answer);
    attempts.add(attempt);
    return attempt;
  }

  ScanTemplateAttempt _evaluate(int number, Object? answer) {
    ScanTemplateAttempt reject(ScanTemplateRejection rejection, {ScanTemplate? template}) =>
        ScanTemplateAttempt(number: number, answer: answer, rejection: rejection, template: template);

    List<String> problems = validateAgainstSchema(scanTemplateResponseSchema(), answer);
    if (problems.isNotEmpty) {
      return reject(
        ScanTemplateRejection(ScanTemplateRejectionKind.schema, detail: problems.take(3).join("; ")),
        template: _templateIn(answer),
      );
    }
    Map<String, Object?> map = (answer as Map).cast<String, Object?>();
    ScanTemplate template = scanTemplateFromAnswer(map);
    List<String> formatProblems = template.problems();
    if (formatProblems.isNotEmpty) {
      return reject(
        ScanTemplateRejection(ScanTemplateRejectionKind.format, detail: formatProblems.take(3).join(" ")),
        template: template,
      );
    }
    // The amounts show the separator more surely than Gemini does. A list that the search finds without
    // Gemini, or that isn't on the screen, needs no name.
    ScanSnapshot? screen = structure;
    template = scanTemplateFromAnswer(
      map,
      decimalSeparator: template.decimalSeparatorIn(samples, accountCurrency: context.accountCurrency),
      keepList: screen != null &&
          !identical(findScanList(screen.root, hint: template.listHint), findScanList(screen.root)),
    );
    List<ScanDisagreement> disagreements =
        checkScanTemplate(template, samples, expectedScanRows(map), _checkContext);
    if (disagreements.isEmpty) disagreements = missedScanDates(template, samples, _checkContext);
    if (disagreements.isNotEmpty) {
      return reject(
        ScanTemplateRejection(ScanTemplateRejectionKind.disagrees, disagreements: disagreements),
        template: template,
      );
    }
    return ScanTemplateAttempt(number: number, answer: answer, template: template);
  }

  List<Map<String, Object?>> toJson() => [for (ScanTemplateAttempt a in attempts) a.toJson()];
}

// The scan template's prompt. It names the fields of scanTemplateResponseSchema, which
// scanTemplateFromAnswer reads. Each paragraph and bullet is one line, so the prompt editor wraps it
// to the field's width.
const String scanTemplateInstructions = """
You describe how one banking app prints the rows of its transaction list, so that a program can read them. Cashcaval's built-in rules already read most rows by the shape of their texts, and your template corrects what they get wrong. You get sample rows: each row is the texts of one list item, separated by " | ". When the data says "digits masked", the digits of amounts and other numbers have been replaced by other digits, and the days of dates by other days of the same month: how they are printed is real, their values are not. You never parse the user's real data; you describe the format.

You also get what the built-in rules read from each sample row. Write a pattern only for a field that they read wrong or miss, and set every other pattern to null: the rules then keep reading that field. Your patterns take their texts out of the row, and the rules read the texts that are left. When the rules read everything right, set all patterns to null.

Cashcaval runs your template on the sample rows, together with the built-in rules, and compares the result with your own parse of every row. Rows where the two disagree are sent back to you once. A template that still disagrees is not used.

Part 1, the template. All patterns are regular expressions in Dart (ECMAScript) syntax, matched anywhere in the row's text joined with " | ", with named groups. The template reads later rows too, so never write a month name, a year or any other text of one payment into a pattern: read a month name with [^\\d\\s]+, which also reads the dot of "dec." and never asks for one, because "mai" has none. In every pattern, use each group name once, even in alternatives, and don't repeat a group that contains +, * or {n,}, as in (\\w+\\s*)+: such a pattern is rejected. Escape backslashes for JSON.
- amount_pattern: named group (?<amount>...) holds the transaction's own amount. Read its digits and separators with \\d[\\d.,]*, because an amount above a thousand can have a second separator. A sign and a currency right next to them are found without a group. Add (?<sign>...) for a word that gives the direction, and (?<currency>...) for a currency that stands apart. A row that the pattern doesn't match is left out, so write one only when the rules read the amount wrong.
- original_amount_pattern: the amount in a foreign currency, when the row prints one next to the account's amount. Same groups. Null when no sample row has one.
- date_pattern: named group (?<date>...) holds the date the row prints, as printed. When several texts print it, such as "28 | DEC", the group includes the " | " between them, as in (?<date>\\d{1,2} \\| [^\\d\\s|]+). When the rules read no date from a row that prints one, as inside a sentence, write a pattern for it: a payment without a date can't be used. Null when rows print no date and rely on heading rows.
- heading_pattern: matches a whole heading row, from the start of its first text to the end of its last one, with the date in (?<date>...). Headings such as "Today" or "12 December" need none. A row with a month and its total is no heading, and needs no pattern either.
- merchant_pattern: named group (?<merchant>...) holds the merchant or description. The rules take the first text that is nothing else, which can be a category or a payment type. A pattern can name such a text to find the one after it, as in Category[^|]* \\| (?<merchant>[^|]+).
- note_pattern, status_pattern, mcc_pattern, balance_after_pattern: optional, with the groups (?<note>...), (?<status>...), (?<mcc>...) and (?<amount>...). Null when absent.
- list_view_id, list_class: only when a "Screen structure" is given and its list is not the node with the most rows: the view id (the part after "#") and the class of the scrollable node whose children are the rows. Null otherwise.
- ignore_patterns: patterns of rows that are not payments, such as labels, buttons and totals, when the rules read them as a payment or as "not read". Rows that the rules read as noise need none. A pattern must never match a payment.
- decimal_separator: "," when amounts print as 1.234,56, "." when they print as 1,234.56, "auto" when the samples don't show.
- debit_words, credit_words: words in a row that mean money out and money in, such as "Plata" or "Refund". A sign group of "-" or "+" needs no word.
- pending_words, void_words: words in the status text that mean a payment is not final and a payment that did not happen.
- unsigned_is_credit: true when an amount that has no sign and no word is money coming in.
Month names, currency codes, number formats and category codes such as "(MCC=5411 Grocery Stores)" are read by Cashcaval; do not describe them. Cashcaval takes such a category code out of the merchant.

When a "Screen structure" is given, it is the tree of the screen the sample rows come from, one view per line, indented by depth. Each row of the list is one child of the list node. Use it to see which texts belong to one row and where the list is. A view can show a whole row as one text with commas: your patterns still read the row as the samples print it, with " | " between its texts. Masked digits in it are masked separately from the sample rows.

Part 2, rows: your own parse of every sample row, by its number in brackets.
- kind: "heading" for a row that only gives a date, "noise" for a label or any row that is not a payment, "transaction" for a payment.
- date_text: the date exactly as the row prints it, for a heading or a transaction that prints one, also when several texts print it. Null otherwise.
- amount: the transaction's own amount as a number, negative for money out. currency: its ISO code. merchant: the merchant text as printed. status: "booked", "pending" or "voided".

When a previous template and a description of what was wrong with it are given, write a corrected answer for the same sample rows.
""";
