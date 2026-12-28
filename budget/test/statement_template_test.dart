import 'dart:convert';
import 'dart:typed_data';

import 'package:budget/database/externalEnums.dart';
import 'package:budget/pages/promptPreviewPage.dart';
import 'package:budget/struct/diagnostics/diagnosticsBundle.dart';
import 'package:budget/struct/external/issuers/issuers.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/pdfText.dart';
import 'package:budget/struct/external/statementDiagnostics.dart';
import 'package:budget/struct/external/statementImport.dart'
    show StatementFile, readPdfStatement;
import 'package:budget/struct/external/scan/scanTemplateSession.dart' show scanTemplateInstructions;
import 'package:budget/struct/external/statementTemplateChecks.dart';
import 'package:budget/struct/external/statementTemplateSession.dart';
import 'package:budget/struct/external/statementTextTemplate.dart';
import 'package:budget/struct/ai/digitMask.dart';
import 'package:budget/struct/ai/geminiClient.dart';
import 'package:budget/struct/ai/aiPrompts.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/ai/schemaValidator.dart';
import 'package:flutter_test/flutter_test.dart';

import 'ai_ui_test.dart' show bodyTexts, previewTexts, phone;
import 'helpers/app_harness.dart';
import 'helpers/template_statement_fixtures.dart';
import 'helpers/widget_harness.dart';
import 'helpers/scan_fixtures.dart' show testDateWords;

// Statement templates for unknown PDF layouts (EA9a, EA-10): the digit mask, the schema check, the
// request, the template run on the statement and its totals check, and the repair round. The
// statement and the answers are invented.
void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadTestSettings();
  });

  group('digit mask', () {
    test('changes every digit outside dates and keeps everything else', () {
      String text = "ZIPRIDE*TRIP 4417  -1,204.50 RON  +40 721 000 111";
      String masked = maskDigits(text, testDateWords, seed: 7);
      expect(masked.length, text.length);
      for (int i = 0; i < text.length; i++) {
        bool digit = RegExp(r'\d').hasMatch(text[i]);
        if (digit) {
          expect(masked[i], matches(RegExp(r'\d')));
          expect(masked[i], isNot(text[i]), reason: "digit at $i");
        } else {
          expect(masked[i], text[i], reason: "character at $i");
        }
      }
      // The separators and the sign survive.
      expect(
        masked,
        matches(
          RegExp(
            r'^ZIPRIDE\*TRIP \d{4}  -\d,\d{3}\.\d\d RON  \+\d\d \d{3} \d{3} \d{3}$',
          ),
        ),
      );
    });

    test('is the same for the same seed and differs for another', () {
      String text = "Closing balance 2,924.80 on 30.11.2026";
      expect(maskDigits(text, testDateWords, seed: 1), maskDigits(text, testDateWords, seed: 1));
      expect(maskDigits(text, testDateWords, seed: 1), isNot(maskDigits(text, testDateWords, seed: 2)));
      expect(maskDigits("no digits here", testDateWords, seed: 1), "no digits here");
      expect(maskDigits("a1b", testDateWords, seed: 1), isNot("a1b"));
      expect(maskDigits("9,402.50", testDateWords), maskDigits("9,402.50", testDateWords, seed: 0));
      expect(hasDigits("a1"), isTrue);
      expect(hasDigits("abc"), isFalse);
    });
  });

  group('schema check', () {
    Map<String, Object?> schema = statementTemplateResponseSchema();

    test('accepts a complete answer', () {
      expect(validateAgainstSchema(schema, auroraAnswer()), isEmpty);
    });

    test('names missing fields, wrong types and values outside an enum', () {
      Map<String, Object?> answer = auroraAnswer()
        ..remove("row_pattern")
        ..["negate_balances"] = "yes"
        ..["decimal_separator"] = ";"
        ..["recognise"] = ["Aurora", 4];
      List<String> problems = validateAgainstSchema(schema, answer);
      expect(problems, contains(r"$.row_pattern: required"));
      expect(problems, contains(r"$.negate_balances: expected a boolean"));
      expect(
        problems.any((p) => p.startsWith(r"$.decimal_separator: not one of")),
        isTrue,
      );
      expect(problems, contains(r"$.recognise[1]: expected a string"));
      expect(validateAgainstSchema(schema, ["not", "an", "object"]), [
        r"$: expected an object",
      ]);
      expect(validateAgainstSchema(schema, null), [r"$: missing or null"]);
    });
  });

  group('the request', () {
    test('carries the registered prompt, the masked lines and the schema', () {
      StatementTemplateSession session = StatementTemplateSession(
      words: testDateWords,
        auroraStatement(),
        maskSeed: 5,
      );
      AiRequest request = session.buildRequest(
        model: "gemini-flash-lite-latest",
      );
      expect(request.purpose, AiPurpose.statementTemplate);
      expect(request.instructions, statementTemplateInstructions);
      expect(
        request.instructions,
        builtInAiPrompt(AiPurpose.statementTemplate)!.text,
      );
      expect(request.responseSchema, statementTemplateResponseSchema());
      expect(request.data, hasLength(1));
      expect(request.dataLabels, ["Statement lines"]);
      String data = request.data.single;
      expect(data.split("\n").first, "10 lines, digits masked");
      // Words, months and years stay. The amounts and the days changed.
      expect(data, contains("Aurora Bank"));
      expect(data, isNot(contains("45.20")));
      expect(data, isNot(contains("2,000.00")));
      List<String> real = statementLines(auroraStatement());
      List<String> sent = data.split("\n").skip(1).toList();
      expect(sent, hasLength(real.length));
      for (int i = 0; i < real.length; i++) {
        expect(sent[i].length, real[i].length);
        expect(sent[i] == real[i], !hasDigits(real[i]), reason: "${real[i]} became ${sent[i]}");
      }
      expect(sent[4], matches(RegExp(r"^\d\d\.11\.2026  FRESHMART STORE  -\d\d\.\d\d$")));
      expect(sent[4], isNot(startsWith("03")));
    });

    test('with masking off, sends the lines as printed', () {
      StatementTemplateSession session = StatementTemplateSession(
      words: testDateWords,
        auroraStatement(),
        maskSeed: 5,
      );
      AiRequest request = session.buildRequest(model: "m", mask: false);
      expect(request.data.single.split("\n").first, "10 lines");
      expect(request.data.single, contains("-45.20"));
    });

    test('the prompts claim masked digits only when the data says so', () {
      for (String prompt in [statementTemplateInstructions, scanTemplateInstructions]) {
        expect(prompt, contains('says "digits masked", the digits of amounts'));
      }
    });

    test('keeps the start and the end of a long statement', () {
      PdfStatementText long = auroraStatementLike([
        "Aurora Bank  Account statement",
        for (int i = 0; i < 400; i++) "05.11.2026  SHOP $i  1.00",
        "Closing balance  9.00",
      ]);
      List<String> lines = statementLines(long);
      expect(lines.length, statementLinesLimit);
      expect(lines.first, "Aurora Bank  Account statement");
      expect(lines.last, "Closing balance  9.00");
      expect(lines.any((l) => l.contains("lines left out")), isTrue);
    });

    for (bool masked in [true, false]) {
      testWidgets(
        'the preview shows exactly the parts the encoded body holds (masked: $masked)',
        (tester) async {
          phone(tester, height: 4000);
          StatementTemplateSession session = StatementTemplateSession(
      words: testDateWords,
            auroraStatement(),
            maskSeed: 3,
          );
          AiRequest request = session.buildRequest(
            model: "gemini-flash-latest",
            mask: masked,
          );
          await pumpApp(
            tester,
            scrolling(PromptPreviewContent(request: request)),
          );
          expect(
            previewTexts(tester),
            bodyTexts(GeminiClient.encodeBody(request)),
          );
          expect(tester.takeException(), isNull);
        },
      );
    }

    testWidgets(
      'the repair request is previewed the same way and holds no figure of the statement',
      (tester) async {
        phone(tester, height: 4000);
        StatementTemplateSession session = StatementTemplateSession(
      words: testDateWords,
          auroraStatement(debits: "99.99"),
          maskSeed: 3,
        );
        session.evaluate(auroraAnswer());
        expect(session.repairing, isTrue);
        AiRequest request = session.buildRequest(
          model: "gemini-flash-latest",
        );
        expect(request.data, hasLength(3));
        expect(request.dataLabels, [
          "Statement lines",
          "Previous template",
          "What was wrong",
        ]);
        String wrong = request.data[2];
        expect(wrong, contains("do not reproduce the totals"));
        expect(
          wrong,
          contains("- debits: the rows give less than the statement."),
        );
        expect(wrong, isNot(contains("99.99")));
        expect(wrong, isNot(contains("75.20")));
        await pumpApp(
          tester,
          scrolling(PromptPreviewContent(request: request)),
        );
        expect(
          previewTexts(tester),
          bodyTexts(GeminiClient.encodeBody(request)),
        );
      },
    );
  });

  group('running a template on the statement', () {
    test(
      'reads the rows, the printed totals and the period, and the totals agree',
      () {
        StatementTemplateSession session = StatementTemplateSession(
      words: testDateWords,
          auroraStatement(),
          maskSeed: 1,
        );
        StatementTemplateAttempt attempt = session.evaluate(auroraAnswer());
        expect(
          attempt.accepted,
          isTrue,
          reason: "${attempt.rejection?.toJson()}",
        );
        expect(attempt.totalsVerified, isTrue);
        expect(session.accepted, same(attempt));
        List<ParsedRow> rows = attempt.parse!.rows;
        expect(rows.map((r) => r.amount), [-45.20, 2000.00, -30.00]);
        expect(rows.map((r) => r.counterparty), [
          "FRESHMART STORE",
          "SALARY ACME LTD",
          "BOOKNOOK",
        ]);
        expect(rows.first.eventDate, DateTime(2026, 11, 3));
        var parse = attempt.parse!;
        expect(parse.printed.openingBalance, 1000.00);
        expect(parse.printed.closingBalance, 2924.80);
        expect(parse.printed.totalDebits, 75.20);
        expect(parse.printed.totalCredits, 2000.00);
        expect(attempt.parse!.periodStart, DateTime(2026, 11, 1));
        expect(attempt.parse!.periodEnd, DateTime(2026, 11, 30));
        expect(attempt.parse!.issues, isEmpty);
      },
    );

    test('rejects a template that does not reproduce the totals', () {
      StatementTemplateSession session = StatementTemplateSession(
      words: testDateWords,
        auroraStatement(debits: "80.00"),
        maskSeed: 1,
      );
      StatementTemplateAttempt attempt = session.evaluate(auroraAnswer());
      expect(attempt.accepted, isFalse);
      expect(
        attempt.rejection!.kind,
        StatementTemplateRejectionKind.totalsFailed,
      );
      expect(attempt.totals!.check, ExternalTotalsCheck.failed);
      expect(session.accepted, isNull);
    });

    test('allows one repair round, and rejects a second failure for good', () {
      StatementTemplateSession session = StatementTemplateSession(
      words: testDateWords,
        auroraStatement(debits: "80.00"),
        maskSeed: 1,
      );
      expect(session.repairing, isFalse);
      session.evaluate(auroraAnswer());
      expect(session.canRepair, isTrue);
      StatementTemplateAttempt second = session.evaluate(auroraAnswer());
      expect(second.number, 2);
      expect(second.accepted, isFalse);
      expect(session.canRepair, isFalse);
      expect(session.attempts, hasLength(2));
    });

    test('accepts the repaired template', () {
      StatementTemplateSession session = StatementTemplateSession(
      words: testDateWords,
        auroraStatement(),
        maskSeed: 1,
      );
      // The first answer misses a line: its row pattern reads two days only.
      StatementTemplateAttempt first = session.evaluate(
        auroraAnswer(
          rowPattern: r"^(?<date>(?:03|12)\.\d{2}\.\d{4})\s{2}(?<description>.+?)\s{2}(?<amount>[+-][\d.,]+)$",
        ),
      );
      expect(first.accepted, isFalse);
      expect(
        first.rejection!.kind,
        StatementTemplateRejectionKind.totalsFailed,
      );
      String report = session.buildRequest(model: "m").data[2];
      expect(
        report,
        contains("Lines that start with a date but were not read:"),
      );
      expect(report, isNot(contains("+2,000.00")));
      StatementTemplateAttempt second = session.evaluate(auroraAnswer());
      expect(second.accepted, isTrue);
      expect(session.accepted, same(second));
    });

    test('rejects an answer that does not follow the schema', () {
      StatementTemplateSession session = StatementTemplateSession(
      words: testDateWords,
        auroraStatement(),
        maskSeed: 1,
      );
      StatementTemplateAttempt attempt = session.evaluate(
        auroraAnswer()..remove("row_pattern"),
      );
      expect(attempt.rejection!.kind, StatementTemplateRejectionKind.schema);
      expect(attempt.rejection!.detail, contains("row_pattern"));
      expect(
        session.evaluate("a string").rejection!.kind,
        StatementTemplateRejectionKind.schema,
      );
    });

    test('rejects patterns that do not compile, lack groups or have a bad date format', () {
      StatementTemplateRejectionKind? kindOf(Map<String, Object?> answer) =>
          StatementTemplateSession(
      words: testDateWords,
            auroraStatement(),
            maskSeed: 1,
          ).evaluate(answer).rejection?.kind;
      expect(
        kindOf(auroraAnswer(rowPattern: r"(?<date>\d+")),
        StatementTemplateRejectionKind.format,
      );
      expect(
        kindOf(auroraAnswer(rowPattern: r"^(?<description>.+)$")),
        StatementTemplateRejectionKind.format,
      );
      expect(
        kindOf(auroraAnswer()..["date_format"] = "dd.MM"),
        StatementTemplateRejectionKind.format,
      );
      expect(
        kindOf(auroraAnswer(recognise: const [])),
        StatementTemplateRejectionKind.format,
      );
    });

    test('rejects a pattern with a repeat inside a repeated group before running it', () {
      const String nested = r"(\w+\s*)+$";
      for (Map<String, Object?> answer in [
        auroraAnswer(
          rowPattern: r"^(?<date>\S+)\s+(?<amount>[\d.,]+)\s+" + nested,
        ),
      ]) {
        StatementTemplateRejection? rejection = StatementTemplateSession(
      words: testDateWords,
          auroraStatement(),
          maskSeed: 1,
        ).evaluate(answer).rejection;
        expect(rejection?.kind, StatementTemplateRejectionKind.format);
        expect(rejection?.detail, contains("another unbounded repeat"));
      }
    });

    test('leaves out a pattern for a total or the period that it cannot use', () {
      for (String bad in [r"(\w+\s*)+$", r"(?<value>[\d", r"(?<value>\d+)-(?<value>\w+)", "x" * 700]) {
        StatementTemplateAttempt attempt = StatementTemplateSession(
      words: testDateWords,
          auroraStatement(),
          maskSeed: 1,
        ).evaluate(auroraAnswer(debitsPattern: bad)..["period_pattern"] = bad);
        expect(attempt.accepted, isTrue, reason: bad);
        expect(attempt.template!.periodPattern, isNull);
        expect(attempt.totalsVerified, isTrue, reason: "the device finds the line itself");
      }
    });

    test('rejects a template whose words are not in the statement, or that reads no line', () {
      StatementTemplateRejectionKind? kindOf(Map<String, Object?> answer) =>
          StatementTemplateSession(
      words: testDateWords,
            auroraStatement(),
            maskSeed: 1,
          ).evaluate(answer).rejection?.kind;
      expect(
        kindOf(auroraAnswer(recognise: const ["Zenith Bank"])),
        StatementTemplateRejectionKind.notRecognised,
      );
      expect(
        kindOf(
          auroraAnswer(
            rowPattern: r"^(?<date>\d{2}/\d{2}/\d{4})\s+(?<amount>\d+)$",
          ),
        ),
        StatementTemplateRejectionKind.noRows,
      );
    });

    Map<String, Object?> withoutTotals(Map<String, Object?> answer) => answer
      ..["opening_pattern"] = null
      ..["closing_pattern"] = null
      ..["debits_pattern"] = null
      ..["credits_pattern"] = null;

    test('finds the printed totals that Gemini left out, and stores patterns for them', () {
      StatementTemplateAttempt attempt = StatementTemplateSession(
      words: testDateWords,
        auroraStatement(),
        maskSeed: 1,
      ).evaluate(withoutTotals(auroraAnswer()));
      expect(attempt.accepted, isTrue);
      expect(attempt.totalsVerified, isTrue);
      expect(attempt.totals!.lines.map((line) => line.passed), everyElement(isTrue));
      expect(attempt.totals!.lines, hasLength(4));
      // The patterns read the totals of a later statement, and catch a row it misses.
      StatementTextTemplate later = StatementTextTemplate.fromJson(
        (jsonDecode(jsonEncode(attempt.template!.toJson())) as Map).cast<String, Object?>(),
      );
      var printed = later.parse(auroraStatement(debits: "80.00", closing: "9.99")).printed;
      expect(printed.totalDebits, 80.00);
      expect(printed.totalCredits, 2000.00);
      expect(printed.openingBalance, 1000.00);
      expect(printed.closingBalance, 9.99);
    });

    test('reads unsigned amounts the other way when only that reproduces the totals', () {
      PdfStatementText text = auroraStatementLike([
        "Aurora Bank  Account statement",
        "Date  Description  Amount",
        "03.11.2026  FRESHMART STORE  -\$45.20",
        "07.11.2026  SALARY ACME LTD  \$2,000.00",
        "12.11.2026  BOOKNOOK  -\$30.00",
        "Total withdrawals  \$75.20",
        "Total deposits  \$2,000.00",
      ]);
      // The sign group holds the currency symbol too, and unsigned amounts are said to be payments.
      StatementTemplateAttempt attempt = StatementTemplateSession(words: testDateWords, text, maskSeed: 1).evaluate(
        withoutTotals(
          auroraAnswer(
            rowPattern: r"^(?<date>\d{2}\.\d{2}\.\d{4})\s{2}(?<description>.+?)\s{2}(?<sign>[-$]+)(?<amount>[\d.,]+)$",
          ),
        ),
      );
      expect(attempt.parse!.rows.map((r) => r.amount), [-45.20, 2000.00, -30.00]);
      expect(attempt.template!.unsignedAre, "credit");
      expect(attempt.totalsVerified, isTrue);
    });

    test('widens a row pattern that is too narrow when the totals confirm it', () {
      PdfStatementText text = auroraStatementLike([
        "Aurora Bank  Account statement",
        "03.11.2026  FRESHMART STORE 24  -\$45.20",
        "07.11.2026  SALARY ACME LTD  \$2,000.00",
        "12.11.2026  BOOKNOOK  -\$30.00",
        "Total withdrawals  \$75.20",
        "Total deposits  \$2,000.00",
      ]);
      String row(String description, String sign, String amount) =>
          "^(?<date>\\d{2}\\.\\d{2}\\.\\d{4})\\s{2}$description\\s{2}$sign\\\$$amount";
      for (String pattern in [
        // A group that repeats a repeated group, which may not run.
        row(r"(?<description>[^\s]+(?:\s+[^\s]+)*?)", r"(?<sign>[-+])", r"(?<amount>[\d,]+\.\d{2})"),
        // Letters alone, and an amount without its thousands separator.
        row(r"(?<description>[A-Z\s)]+)", r"(?<sign>-)", r"(?<amount>[\d.]+)"),
      ]) {
        StatementTemplateAttempt attempt = StatementTemplateSession(words: testDateWords, text, maskSeed: 1).evaluate(
          withoutTotals(auroraAnswer(rowPattern: pattern)),
        );
        expect(attempt.accepted, isTrue, reason: "$pattern: ${attempt.rejection?.toJson()}");
        expect(attempt.totalsVerified, isTrue);
        expect(attempt.parse!.rows.map((r) => r.amount), [-45.20, 2000.00, -30.00]);
        expect(attempt.parse!.rows.first.counterparty, "FRESHMART STORE 24");
        expect(attempt.template!.rowPattern, contains("(?<description>.+?)"));
      }
      expect(widerRowPatterns(r"(?<date>\d+) (?<description>.+?) (?<amount>[-+\u2212]?\d[\d.,']*)"), isEmpty);
    });

    test('takes the order of day and month from the dates of the statement', () {
      StatementTemplateAttempt read(List<String> dates) => StatementTemplateSession(
      words: testDateWords,
        auroraStatementLike([
          "Aurora Bank  Account statement",
          for (var (i, date) in dates.indexed) "$date  SHOP $i  -${i + 1}.00",
          "Total debits  ${dates.length * (dates.length + 1) ~/ 2}.00",
          "Total credits  0.00",
        ]),
        maskSeed: 1,
      ).evaluate(
        withoutTotals(
          auroraAnswer(rowPattern: r"^(?<date>\d{1,2}/\d{1,2}/\d{4})\s{2}(?<description>.+?)\s{2}(?<amount>[+-]?[\d.,]+)$"),
        )
          ..["date_format"] = "dd/MM/yyyy"
          // The amounts show the decimal separator too.
          ..["decimal_separator"] = ",",
      );
      StatementTemplateAttempt american = read(["11/03/2026", "11/09/2026", "11/28/2026"]);
      expect(american.template!.dateFormat, "MM/dd/yyyy");
      expect(american.parse!.rows.map((r) => r.eventDate.month), everyElement(11));
      // Days and months of one digit are read too.
      expect(read(["11/3/2026", "11/9/2026", "11/28/2026"]).parse!.rows, hasLength(3));
      // Without a number above 12, Gemini's format stays.
      expect(read(["11/03/2026", "11/09/2026", "11/12/2026"]).template!.dateFormat, "dd/MM/yyyy");
    });

    test('matches a name copied from the masked text back to the printed one', () {
      PdfStatementText text = auroraStatementLike([
        "Bank365  Account statement",
        "03.11.2026  FRESHMART STORE  -45.20",
        "Total debits  45.20",
        "Total credits  0.00",
      ]);
      StatementTemplateSession session = StatementTemplateSession(words: testDateWords, text, maskSeed: 1);
      String shown = session.buildRequest(model: "m").data.single.split("\n")[1].split("  ").first;
      expect(shown, isNot("Bank365"));
      StatementTemplateAttempt attempt = session.evaluate(
        withoutTotals(auroraAnswer(recognise: [shown, "Account statement", "03.11.2026", "Not printed"])),
      );
      expect(attempt.accepted, isTrue, reason: "${attempt.rejection?.toJson()}");
      expect(attempt.template!.recognise, ["Bank365", "Account statement"]);
    });

    test('rejects a row pattern that names the month', () {
      PdfStatementText text = auroraStatementLike([
        "Aurora Bank  Account statement",
        "03 noiembrie 2026  FRESHMART STORE  -45.20",
        "Total debits  45.20",
        "Total credits  0.00",
      ]);
      StatementTemplateAttempt read(String date) => StatementTemplateSession(words: testDateWords, text, maskSeed: 1).evaluate(
        withoutTotals(
          auroraAnswer(rowPattern: "^(?<date>$date)\\s{2}(?<description>.+?)\\s{2}(?<amount>-?[\\d.,]+)\$"),
        )..["date_format"] = "dd MMM yyyy",
      );
      StatementTemplateAttempt named = read(r"\d{2} noiembrie \d{4}");
      expect(named.rejection?.kind, StatementTemplateRejectionKind.format);
      expect(named.rejection?.detail, contains("names a month or a year"));
      expect(named.rejection?.detail, isNot(contains("45.20")));
      expect(read(r"\d{2} [^\d\s]+ \d{4}").accepted, isTrue);
    });

    test('asks once more about rows that no total checks, then leaves it to the user', () {
      PdfStatementText text = auroraStatementLike([
        "Aurora Bank  Account statement",
        "03.11.2026  FRESHMART STORE  -45.20",
        "07.11.2026  SALARY ACME LTD  +2,000.00",
        "Credit limit  5,000.00",
        "Available credit  4,100.00",
      ]);
      Map<String, Object?> answer() => withoutTotals(
        auroraAnswer(
          rowPattern: r"^(?<date>\d{2}\.\d{2}\.\d{4})\s{2}(?<description>.+?)\s{2}(?<amount>-[\d.,]+)$",
        ),
      );
      StatementTemplateSession session = StatementTemplateSession(words: testDateWords, text, maskSeed: 1);
      StatementTemplateAttempt first = session.evaluate(answer());
      expect(first.rejection?.kind, StatementTemplateRejectionKind.unchecked);
      expect(first.totalsVerified, isFalse);
      expect(session.accepted, isNull);
      expect(session.usable, same(first));
      String report = session.buildRequest(model: "m").data[2];
      expect(report, contains("No total that the statement prints checks the rows"));
      expect(report, contains("SALARY ACME LTD"));
      expect(report, contains("Credit limit"));
      for (String figure in ["45.20", "2,000.00", "5,000.00", "4,100.00"]) {
        expect(report, isNot(contains(figure)));
      }
      // A second template that fails leaves the first one to the user.
      StatementTemplateAttempt broken = session.evaluate("not a template");
      expect(broken.accepted, isFalse);
      expect(session.usable, same(first));

      StatementTemplateSession other = StatementTemplateSession(words: testDateWords, text, maskSeed: 1)..evaluate(answer());
      StatementTemplateAttempt second = other.evaluate(answer());
      expect(second.accepted, isTrue);
      expect(second.totalsVerified, isFalse);
      expect(second.totals!.check, ExternalTotalsCheck.notApplicable);
    });

    test('accepts an answer that leaves out a figure instead of setting it to null', () {
      Map<String, Object?> answer = auroraAnswer()
        ..remove("period_pattern")
        ..remove("credit_signs");
      expect(StatementTemplateSession(words: testDateWords, auroraStatement(), maskSeed: 1).evaluate(answer).accepted, isTrue);
    });

    test('reads separate debit and credit columns, and a sign column', () {
      PdfStatementText text = auroraStatement();
      StatementTextTemplate columns = StatementTextTemplate(
        issuer: "Aurora Bank",
        recognise: const ["Aurora Bank"],
        rowPattern: r"^(?<date>\d{2}\.\d{2}\.\d{4})\s{2}(?<description>.+?)\s{2}(?<amount>[+-]?[\d.,]+)$",
        dateFormat: "dd.MM.yyyy",
        unsignedAre: "credit",
      );
      // Amounts without a sign are credits for this template; the signed ones keep their sign.
      expect(columns.parse(text).rows.map((r) => r.amount), [
        -45.20,
        2000.00,
        -30.00,
      ]);
      StatementTextTemplate split = StatementTextTemplate(
        issuer: "Split",
        recognise: const ["x"],
        rowPattern: r"^(?<date>\d{2}/\d{2}/\d{2})\s+(?<description>.+?)\s+(?<debit>[\d,]+\.\d\d)?\s*(?<credit>[\d,]+\.\d\d)?$",
        dateFormat: "dd/MM/yy",
      );
      PdfStatementText other = auroraStatementLike([
        "05/11/26  SHOP ONE  12.50",
        "09/11/26  REFUND  3,000.00",
      ]);
      List<ParsedRow> rows = split.parse(other).rows;
      expect(rows.length, 2);
      StatementTextTemplate sign = StatementTextTemplate(
        issuer: "Sign",
        recognise: const ["x"],
        rowPattern: r"^(?<date>\d{2}/\d{2}/\d{2})\s+(?<description>.+?)\s+(?<amount>[\d,]+\.\d\d)\s+(?<sign>CR|DR)$",
        dateFormat: "dd/MM/yy",
        creditSigns: const ["CR"],
        debitSigns: const ["DR"],
      );
      List<ParsedRow> signed = sign
          .parse(
            auroraStatementLike([
              "05/11/26  SHOP ONE  12.50 DR",
              "09/11/26  REFUND  3,000.00 CR",
            ]),
          )
          .rows;
      expect(signed.map((r) => r.amount), [-12.50, 3000.00]);
    });

    test('reads month-name dates and a comma as the decimal separator', () {
      expect(
        parseTemplateDate("05 Nov 2026", "dd MMM yyyy", testDateWords),
        DateTime(2026, 11, 5),
      );
      expect(
        parseTemplateDate("05 noi 2026", "dd MMM yyyy", testDateWords),
        DateTime(2026, 11, 5),
      );
      expect(parseTemplateDate("31.02.2026", "dd.MM.yyyy", testDateWords), isNull);
      expect(parseTemplateDate("05/11/26", "dd/MM/yy", testDateWords), DateTime(2026, 11, 5));
      expect(
        parseTemplateDate("2026-11-05", "yyyy-MM-dd", testDateWords),
        DateTime(2026, 11, 5),
      );
    });
  });

  group('as a parser', () {
    test(
      'recognises the statement it was drafted for and not another layout',
      () {
        StatementTemplateSession session = StatementTemplateSession(
      words: testDateWords,
          auroraStatement(),
          maskSeed: 1,
        );
        StatementTextTemplate template = session
            .evaluate(auroraAnswer())
            .template!;
        TemplateStatementParser parser = TemplateStatementParser(
          template,
          templatePk: "pk1",
        );
        expect(parser.recognises(auroraStatement()), isTrue);
        expect(parser.parserVersion, "statementText:pk1");
        expect(parser.name, "Aurora Bank");
        expect(
          parser.recognises(
            auroraStatementLike([
              "Aurora Bank Account statement",
              "nothing else",
            ]),
          ),
          isFalse,
        );
        expect(
          parser.recognises(
            auroraStatementLike(["Lumen Bank monthly statement"]),
          ),
          isFalse,
        );
        PdfStatementParse read = readPdfStatement(
          auroraStatement(),
          saved: [parser],
        );
        expect(read.rows, hasLength(3));
        expect(read.parser, same(parser));
      },
    );

    test('a saved layout that misses the totals reports the template and the figures', () {
      PdfStatementText text = auroraStatement(debits: "80.00");
      StatementTemplateAttempt failed = StatementTemplateSession(
      words: testDateWords,
        text,
        maskSeed: 1,
      ).evaluate(auroraAnswer());
      StatementReadAttempt attempt = StatementReadAttempt.savedLayoutFailed(
        file: StatementFile(
          name: "aurora-nov.pdf",
          bytes: Uint8List.fromList(const [1, 2, 3]),
        ),
        text: text,
        builtInParsers: const ["btDirect"],
        template: failed.template!,
        parse: failed.parse!,
        totals: failed.totals!,
        environment: const DiagnosticsEnvironment(
          appVersion: "7.0.1",
          buildNumber: "70001",
          platform: "test",
        ),
      );
      expect(attempt.text, text);
      DiagnosticsStage stage = attempt.report.stages.last;
      expect(stage.name, "saved-templates");
      expect(stage.ok, isFalse);
      expect(stage.data!["template"], failed.template!.toJson());
      expect(stage.data!["rows"], 3);
      expect(jsonEncode(stage.data!["totals"]), contains('"check":"failed"'));
    });

    test('a template survives its JSON', () {
      StatementTemplateSession session = StatementTemplateSession(
      words: testDateWords,
        auroraStatement(),
        maskSeed: 1,
      );
      StatementTextTemplate template = session
          .evaluate(auroraAnswer())
          .template!;
      StatementTextTemplate back = StatementTextTemplate.fromJson(
        (jsonDecode(jsonEncode(template.toJson())) as Map)
            .cast<String, Object?>(),
      );
      expect(back.toJson(), template.toJson());
      expect(back.parse(auroraStatement()).rows, hasLength(3));
    });
  });
}
