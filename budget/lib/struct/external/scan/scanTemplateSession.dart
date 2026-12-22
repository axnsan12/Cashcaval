import 'dart:convert';

import 'package:budget/struct/external/scan/classifier.dart';
import 'package:budget/struct/external/scan/scanRows.dart';
import 'package:budget/struct/external/scan/scanSnapshot.dart';
import 'package:budget/struct/external/scan/templateInterpreter.dart';
import 'package:budget/struct/gemini/digitMask.dart';
import 'package:budget/struct/gemini/geminiPrompts.dart';
import 'package:budget/struct/gemini/geminiRequest.dart';
import 'package:budget/struct/gemini/schemaValidator.dart';

// Asking Gemini for a scan template, and deciding whether to trust its answer
// (docs/features/external-accounts.md §5.4 and §7.8, "Scan templates"). Gemini never parses the
// user's data: it describes the app's row format. The session holds up to ten sample rows of the
// screen that failed, builds the request with their digits masked, checks each answer against the
// schema, runs the template on the samples and compares the result with Gemini's own parse of every
// row. Disagreeing rows go back once, with both results. A template that still disagrees is
// rejected.
//
// The session never sends anything. The page asks the user before every request and passes each
// answer to `evaluate`.

// How many sample rows a request carries at most.
const int scanSampleLimit = 10;

// Picks the rows of the screen that parsed worst, to ask about: the screen with the most rejected
// rows that hold a digit, and from it up to `limit` rows around the first of them, headings and noise
// rows included. Returns an empty list when no screen had a rejected row.
List<List<String>> pickScanSamples(Iterable<ScreenReading> readings, {int limit = scanSampleLimit}) {
  ScreenReading? worst = pickWorstScanScreen(readings);
  if (worst == null) return [];
  List<ScanRow> rows = worst.rows;
  int first = rows.indexWhere((r) => r.kind == ScanRowKind.rejected);
  int start = (first - 3).clamp(0, rows.length);
  int end = (start + limit).clamp(0, rows.length);
  if (end - start < limit) start = (end - limit).clamp(0, rows.length);
  return [for (ScanRow row in rows.sublist(start, end)) row.texts];
}

// Returns the screen with the most rejected rows that hold a digit, or null when no screen had one.
ScreenReading? pickWorstScanScreen(Iterable<ScreenReading> readings) {
  ScreenReading? worst;
  int worstScore = 0;
  for (ScreenReading reading in readings) {
    int score = reading.rejected.where((r) => r.texts.any((t) => t.contains(RegExp(r'\d')))).length;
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
        if (mask) shown = maskDigits(shown, seed: seed * 104729 + total);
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

// Returns the samples with every digit of every text changed, the same way every time for one
// `seed`: the sheet shows these texts, the request sends them and the self-check runs on them.
List<List<String>> maskScanSamples(List<List<String>> samples, {required int seed}) => [
      for (int i = 0; i < samples.length; i++)
        [
          for (int j = 0; j < samples[i].length; j++)
            maskDigits(samples[i][j], seed: seed * 7919 + i * 131 + j),
        ],
    ];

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

// Builds a template from a schema-valid answer's `template` object.
ScanTemplate scanTemplateFromAnswer(Map<String, Object?> answer) {
  Map template = (answer["template"] as Map);
  String? pattern(String key) {
    Object? value = template[key];
    return value is String && value.trim().isNotEmpty ? value : null;
  }

  List<String> strings(String key) =>
      [for (Object? v in (template[key] as List?) ?? const []) if (v is String && v.isNotEmpty) v];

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
        if (pattern(e.value) != null) e.key: pattern(e.value)!,
    },
    headingPattern: pattern("heading_pattern"),
    ignorePatterns: strings("ignore_patterns"),
    decimalSeparator: template["decimal_separator"] as String? ?? "auto",
    debitWords: strings("debit_words"),
    creditWords: strings("credit_words"),
    pendingWords: strings("pending_words"),
    voidWords: strings("void_words"),
    unsignedIsCredit: template["unsigned_is_credit"] == true,
    listViewId: pattern("list_view_id"),
    listClass: pattern("list_class"),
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

  // Returns the request for the next round, with the built-in or the user's prompt.
  //
  // `labels` names the data parts in the sheet and the Prompt Preview, in the order: the sample
  // rows, the previous template, what was wrong with it. They are never sent.
  GeminiRequest buildRequest({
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
    return GeminiRequest(
      purpose: GeminiPurpose.scanTemplate,
      instructions: instructions ?? geminiPrompt(GeminiPurpose.scanTemplate),
      data: data,
      dataLabels: names,
      responseSchema: scanTemplateResponseSchema(),
      model: model,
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
      return reject(ScanTemplateRejection(ScanTemplateRejectionKind.schema, detail: problems.take(3).join("; ")));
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
    ScanListHint? hint = template.listHint;
    ScanSnapshot? screen = structure;
    if (hint != null && screen != null && !screen.root.walk().any((n) => hint.matches(n) && n.children.isNotEmpty)) {
      return reject(
        ScanTemplateRejection(
          ScanTemplateRejectionKind.format,
          detail: "The list_view_id and list_class match no list on the screen structure.",
        ),
        template: template,
      );
    }
    List<ScanDisagreement> disagreements =
        checkScanTemplate(template, samples, expectedScanRows(map), _checkContext);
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
You describe how one banking app prints the rows of its transaction list, so that a program can read them. You get sample rows: each row is the texts of one list item, separated by " | ". Every digit in the samples has been replaced by another digit: the shape of dates and amounts is real, their values are not. You never parse the user's real data; you describe the format.

Cashcaval runs your template on the sample rows and compares the result with your own parse of every row. Rows where the two disagree are sent back to you once. A template that still disagrees is not used.

Part 1, the template. All patterns are regular expressions in Dart (ECMAScript) syntax, matched anywhere in the row's text joined with " | ", with named groups. In every pattern, don't repeat a group that contains +, * or {n,}, as in (\\w+\\s*)+: such a pattern is rejected. Escape backslashes for JSON.
- amount_pattern: required. Named group (?<amount>...) holds the digits and separators of the transaction's own amount. Add (?<sign>...) for a sign or a word next to it and (?<currency>...) for the currency code or symbol.
- original_amount_pattern: the amount in a foreign currency, when the row prints one next to the account's amount. Same groups. Null when no sample row has one.
- date_pattern: named group (?<date>...) holds the date the row prints, as printed. Null when rows print no date and rely on heading rows.
- heading_pattern: matches a whole heading row, such as "Today" or "12 December", with the date in (?<date>...). Null when the list has no headings.
- merchant_pattern: named group (?<merchant>...) holds the merchant or description.
- note_pattern, status_pattern, mcc_pattern, balance_after_pattern: optional, with the groups (?<note>...), (?<status>...), (?<mcc>...) and (?<amount>...). Null when absent.
- list_view_id, list_class: only when a "Screen structure" is given and its list is not the node with the most rows: the view id (the part after "#") and the class of the scrollable node whose children are the rows. Null otherwise.
- ignore_patterns: patterns of rows that are labels and not payments, such as a section title.
- decimal_separator: "," when amounts print as 1.234,56, "." when they print as 1,234.56, "auto" when the samples don't show.
- debit_words, credit_words: words in a row that mean money out and money in, such as "Plata" or "Refund". A sign group of "-" or "+" needs no word.
- pending_words, void_words: words in the status text that mean a payment is not final and a payment that did not happen.
- unsigned_is_credit: true when an amount that has no sign and no word is money coming in.
Month names, currency codes and number formats are read by Cashcaval; do not describe them.

When a "Screen structure" is given, it is the tree of the screen the sample rows come from, one view per line, indented by depth. Each row of the list is one child of the list node. Use it to see which texts belong to one row and where the list is. Its digits are masked separately from the sample rows.

Part 2, rows: your own parse of every sample row, by its number in brackets.
- kind: "heading" for a row that only gives a date, "noise" for a label or any row that is not a payment, "transaction" for a payment.
- date_text: the date exactly as the row prints it, for a heading or a transaction that prints one. Null otherwise.
- amount: the transaction's own amount as a number, negative for money out. currency: its ISO code. merchant: the merchant text as printed. status: "booked", "pending" or "voided".

When a previous template and a description of what was wrong with it are given, write a corrected answer for the same sample rows.
""";
