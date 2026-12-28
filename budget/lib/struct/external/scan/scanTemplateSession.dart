import 'dart:convert';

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
// row, with the dates the app itself recognises, and with the same rows in later months. Disagreeing
// rows go back once, with both results. A template that still disagrees is rejected.
//
// The session never sends anything. The page asks the user before every request and passes each
// answer to `evaluate`.

// How many sample rows a request carries at most.
const int scanSampleLimit = 10;

// Picks the rows of the screen that parsed worst, to ask about: the screen with the most rejected
// rows that may be payments, and from it up to `limit` rows around the first of them, headings and noise
// rows included. Returns an empty list when no screen had such a row.
List<List<String>> pickScanSamples(Iterable<ScreenReading> readings, {int limit = scanSampleLimit}) {
  ScreenReading? worst = pickWorstScanScreen(readings);
  if (worst == null) return [];
  List<ScanRow> rows = worst.rows;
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
String scanStructureOutline(ScanSnapshot snapshot, {required bool mask, required int seed, int limit = scanStructureLineLimit}) {
  List<String> lines = [];
  DigitMask digits = DigitMask(seed: seed, texts: [for (ScanNode node in snapshot.root.walk()) ?node.label]);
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
// `seed`: the sheet shows these texts, the request sends them and the self-check runs on them.
List<List<String>> maskScanSamples(List<List<String>> samples, {required int seed}) {
  DigitMask digits = DigitMask(seed: seed, texts: samples.expand((texts) => texts));
  return [
    for (int i = 0; i < samples.length; i++)
      [
        for (int j = 0; j < samples[i].length; j++) digits.apply(samples[i][j], salt: i * 131 + j),
      ],
  ];
}

// Returns the rows of `samples` whose date `template` misses: a date that the app recognises in a row of
// a list without headings, and a row that the template reads now but not with the date of a later month.
// Gemini's own parse can miss the same date, so comparing the two doesn't show it.
List<ScanDisagreement> missedScanDates(ScanTemplate template, List<List<String>> samples, ScanContext context) {
  PrintedDateOrder order = PrintedDateOrder.of(samples.expand((texts) => texts));
  List<ScanDisagreement> out = [];
  for (int i = 0; i < samples.length; i++) {
    ScanRow now = template.readRow(samples[i], context);
    String? printed;
    for (String text in samples[i]) {
      for (String part in splitScanPayment(text, context.today, dayFirst: context.dayFirst) ?? [text]) {
        if (readScanDate(part, context.today, dayFirst: context.dayFirst, wholeText: true) != null) printed ??= part;
      }
    }
    if (printed == null) continue;
    if (template.headingPattern == null && now.kind == ScanRowKind.transaction && now.fields!.dateText == null) {
      out.add(ScanDisagreement(index: i, field: "date", expected: printed, actual: "none"));
      continue;
    }
    List<List<String>> later = [for (String text in samples[i]) inLaterMonths(text, order)];
    for (int j = 0; j < later.first.length; j++) {
      ScanRow row = template.readRow([for (List<String> texts in later) texts[j]], context);
      if (row.kind == now.kind && (now.date == null || row.date != null)) continue;
      out.add(
        ScanDisagreement(
          index: i,
          field: "date in a later month",
          expected: inLaterMonths(printed, order)[j],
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

// The shape of Gemini's answer, sent as its responseSchema.
Map<String, Object?> scanTemplateResponseSchema() => {
      "type": "OBJECT",
      "properties": {
        "template": {
          "type": "OBJECT",
          "properties": {
            "amount_pattern": {"type": "STRING"},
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
            "amount_pattern",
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

// Corrects slips in a pattern that Gemini wrote for the text of one group. A pattern without named groups
// gets `group` around it. In a date with a month name, the dot after the name becomes optional, because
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
        if (pattern(e.value) case String found)
          e.key: scanTemplateFields[e.key]!.length == 1 ? _correctedPattern(found, e.key) : found,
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
      structure == null ? null : scanStructureOutline(structure!, mask: mask, seed: maskSeed);

  // The sample rows as the request sends them.
  List<List<String>> get samples => mask ? maskScanSamples(_samples, seed: maskSeed) : _samples;

  ScanContext get _checkContext => ScanContext(
        today: context.today,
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
  // `labels` names the data parts in the sheet and the Prompt Preview, in the order: the sample
  // rows, the previous template, what was wrong with it. They are never sent.
  AiRequest buildRequest({
    required String model,
    String? instructions,
    List<String> labels = const ["Sample rows", "Screen structure", "Previous template", "What was wrong"],
  }) {
    List<List<String>> shown = samples;
    List<String> data = [scanSamplesData(shown, accountCurrency: accountCurrency, masked: mask)];
    List<String> names = [labels[0]];
    String? outline = structureOutline;
    if (outline != null) {
      data.add(
        "The screen the sample rows come from, as the tree of its views, one per line, indented by "
        "depth${mask ? ", digits masked on their own (do not compare numbers with the sample rows)" : ""}:\n"
        "$outline",
      );
      names.add(labels[1]);
    }
    if (repairing) {
      data.add("Previous template\n${const JsonEncoder.withIndent("  ").convert(attempts.last.answer)}");
      data.add("What was wrong with it\n${_repairReport(attempts.last)}");
      names.addAll([labels[2], labels[3]]);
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

  // Returns the template of an answer that doesn't follow the schema, or null when it holds no pattern.
  ScanTemplate? _templateIn(Object? answer) {
    if (answer is! Map || answer["template"] is! Map) return null;
    ScanTemplate template = scanTemplateFromAnswer(answer.cast<String, Object?>());
    return template.fields.isEmpty && template.headingPattern == null ? null : template;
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
      decimalSeparator: template.decimalSeparatorIn(samples),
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
You describe how one banking app prints the rows of its transaction list, so that a program can read them. You get sample rows: each row is the texts of one list item, separated by " | ". When the data says "digits masked", the digits of amounts and other numbers have been replaced by other digits, and the days of dates by other days of the same month: how they are printed is real, their values are not. You never parse the user's real data; you describe the format.

Cashcaval runs your template on the sample rows and compares the result with your own parse of every row. Rows where the two disagree are sent back to you once. A template that still disagrees is not used.

Part 1, the template. All patterns are regular expressions in Dart (ECMAScript) syntax, matched anywhere in the row's text joined with " | ", with named groups. The template reads later rows too, so never write a month name, a year or any other text of one payment into a pattern: read a month name with [^\\d\\s]+, which also reads the dot of "dec." and never asks for one, because "mai" has none. In every pattern, use each group name once, even in alternatives, and don't repeat a group that contains +, * or {n,}, as in (\\w+\\s*)+: such a pattern is rejected. Escape backslashes for JSON.
- amount_pattern: required. Named group (?<amount>...) holds the digits and separators of the transaction's own amount: read them with \\d[\\d.,]*, because an amount above a thousand can have a second separator. Add (?<sign>...) for a sign or a word next to it, with [+-] for a printed sign even when the samples show only one of the two, and (?<currency>...) for the currency code or symbol.
- original_amount_pattern: the amount in a foreign currency, when the row prints one next to the account's amount. Same groups. Null when no sample row has one.
- date_pattern: named group (?<date>...) holds the date the row prints, as printed. Null when rows print no date and rely on heading rows.
- heading_pattern: matches a whole heading row, such as "Today" or "12 December", with the date in (?<date>...). Null when the list has no headings.
- merchant_pattern: named group (?<merchant>...) holds the merchant or description. When that is the row's first text, use ^(?<merchant>[^|]+).
- note_pattern, status_pattern, mcc_pattern, balance_after_pattern: optional, with the groups (?<note>...), (?<status>...), (?<mcc>...) and (?<amount>...). Null when absent.
- list_view_id, list_class: only when a "Screen structure" is given and its list is not the node with the most rows: the view id (the part after "#") and the class of the scrollable node whose children are the rows. Null otherwise.
- ignore_patterns: patterns of rows that are labels and not payments, such as a section title.
- decimal_separator: "," when amounts print as 1.234,56, "." when they print as 1,234.56, "auto" when the samples don't show.
- debit_words, credit_words: words in a row that mean money out and money in, such as "Plata" or "Refund". A sign group of "-" or "+" needs no word.
- pending_words, void_words: words in the status text that mean a payment is not final and a payment that did not happen.
- unsigned_is_credit: true when an amount that has no sign and no word is money coming in.
Month names, currency codes, number formats and category codes such as "(MCC=5411 Grocery Stores)" are read by Cashcaval; do not describe them. Cashcaval takes such a category code out of the merchant.

When a "Screen structure" is given, it is the tree of the screen the sample rows come from, one view per line, indented by depth. Each row of the list is one child of the list node. Use it to see which texts belong to one row and where the list is. A view can show a whole row as one text with commas: your patterns still read the row as the samples print it, with " | " between its texts. Masked digits in it are masked separately from the sample rows.

Part 2, rows: your own parse of every sample row, by its number in brackets.
- kind: "heading" for a row that only gives a date, "noise" for a label or any row that is not a payment, "transaction" for a payment.
- date_text: the date exactly as the row prints it, for a heading or a transaction that prints one. Null otherwise.
- amount: the transaction's own amount as a number, negative for money out. currency: its ISO code. merchant: the merchant text as printed. status: "booked", "pending" or "voided".

When a previous template and a description of what was wrong with it are given, write a corrected answer for the same sample rows.
""";
