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
import 'package:budget/struct/external/statementTemplateSession.dart';
import 'package:budget/struct/external/statementTextTemplate.dart';
import 'package:budget/struct/gemini/digitMask.dart';
import 'package:budget/struct/gemini/geminiClient.dart';
import 'package:budget/struct/gemini/geminiPrompts.dart';
import 'package:budget/struct/gemini/geminiRequest.dart';
import 'package:budget/struct/gemini/schemaValidator.dart';
import 'package:flutter_test/flutter_test.dart';

import 'gemini_ui_test.dart'
    show bodyTexts, previewTexts, pumpApp, scrolling, phone;
import 'helpers/template_statement_fixtures.dart';
import 'helpers/widget_harness.dart';

// Statement templates for unknown PDF layouts (EA9a, EA-10): the digit mask, the schema check, the
// request, the template run on the statement and its totals check, and the repair round. The
// statement and the answers are invented.
void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadTestSettings();
  });

  group('digit mask', () {
    test('changes every digit and keeps everything else', () {
      String text =
          "03.11.2026  ZIPRIDE*TRIP 4417  -1,204.50 RON  +40 721 000 111";
      String masked = maskDigits(text, seed: 7);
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
      // The shape of the date, the separators and the sign survive.
      expect(
        masked,
        matches(
          RegExp(
            r'^\d\d\.\d\d\.\d{4}  ZIPRIDE\*TRIP \d{4}  -\d,\d{3}\.\d\d RON  \+\d\d \d{3} \d{3} \d{3}$',
          ),
        ),
      );
    });

    test('is the same for the same seed and differs for another', () {
      String text = "Closing balance 2,924.80 on 30.11.2026";
      expect(maskDigits(text, seed: 1), maskDigits(text, seed: 1));
      expect(maskDigits(text, seed: 1), isNot(maskDigits(text, seed: 2)));
      expect(maskDigits("no digits here", seed: 1), "no digits here");
      expect(maskDigits("12 345", seed: 1, minRun: 3).substring(0, 2), "12");
      expect(maskDigits("12 345", seed: 1, minRun: 3).substring(3), isNot("345"));
      expect(maskDigits("a1b", seed: 1), isNot("a1b"));
      expect(maskDigits("9,402.50"), maskDigits("9,402.50", seed: 0));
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
        auroraStatement(),
        maskSeed: 5,
      );
      GeminiRequest request = session.buildRequest(
        model: "gemini-flash-lite-latest",
      );
      expect(request.purpose, GeminiPurpose.statementTemplate);
      expect(request.instructions, statementTemplateInstructions);
      expect(
        request.instructions,
        builtInGeminiPrompt(GeminiPurpose.statementTemplate)!.text,
      );
      expect(request.responseSchema, statementTemplateResponseSchema());
      expect(request.data, hasLength(1));
      expect(request.dataLabels, ["Statement lines"]);
      String data = request.data.single;
      expect(data.split("\n").first, "10 lines, digits masked");
      // Words stay; every digit changed.
      expect(data, contains("Aurora Bank"));
      expect(data, isNot(contains("45.20")));
      expect(data, isNot(contains("2,000.00")));
      expect(data, isNot(contains("2026")));
      List<String> real = statementLines(auroraStatement());
      List<String> sent = data.split("\n").skip(1).toList();
      expect(sent, hasLength(real.length));
      expect(sent.join("\n"), maskDigits(real.join("\n"), seed: 5));
    });

    test('with masking off, sends the lines as printed', () {
      StatementTemplateSession session = StatementTemplateSession(
        auroraStatement(),
        maskSeed: 5,
      );
      GeminiRequest request = session.buildRequest(model: "m", mask: false);
      expect(request.data.single.split("\n").first, "10 lines");
      expect(request.data.single, contains("-45.20"));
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
            auroraStatement(),
            maskSeed: 3,
          );
          GeminiRequest request = session.buildRequest(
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
          auroraStatement(debits: "99.99"),
          maskSeed: 3,
        );
        session.evaluate(auroraAnswer());
        expect(session.repairing, isTrue);
        GeminiRequest request = session.buildRequest(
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
        auroraStatement(),
        maskSeed: 1,
      );
      // The first answer misses the credit line: its row pattern needs a sign.
      StatementTemplateAttempt first = session.evaluate(
        auroraAnswer(
          rowPattern: r"^(?<date>\d{2}\.\d{2}\.\d{4})\s{2}(?<description>.+?)\s{2}(?<amount>-[\d.,]+)$",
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
        auroraAnswer(debitsPattern: r"(?<value>[\d.,]+)\s+" + nested),
        auroraAnswer()..["period_pattern"] = nested,
      ]) {
        StatementTemplateRejection? rejection = StatementTemplateSession(
          auroraStatement(),
          maskSeed: 1,
        ).evaluate(answer).rejection;
        expect(rejection?.kind, StatementTemplateRejectionKind.format);
        expect(rejection?.detail, contains("another unbounded repeat"));
      }
    });

    test('rejects a template whose words are not in the statement, or that reads no line', () {
      StatementTemplateRejectionKind? kindOf(Map<String, Object?> answer) =>
          StatementTemplateSession(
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

    test('accepts a template without totals but does not call it verified', () {
      StatementTemplateSession session = StatementTemplateSession(
        auroraStatement(),
        maskSeed: 1,
      );
      Map<String, Object?> answer = auroraAnswer(debitsPattern: null)
        ..["opening_pattern"] = null
        ..["closing_pattern"] = null
        ..["credits_pattern"] = null;
      StatementTemplateAttempt attempt = session.evaluate(answer);
      expect(attempt.accepted, isTrue);
      expect(attempt.totalsVerified, isFalse);
      expect(attempt.totals!.check, ExternalTotalsCheck.notApplicable);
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
        parseTemplateDate("05 Nov 2026", "dd MMM yyyy"),
        DateTime(2026, 11, 5),
      );
      expect(
        parseTemplateDate("05 noi 2026", "dd MMM yyyy"),
        DateTime(2026, 11, 5),
      );
      expect(parseTemplateDate("31.02.2026", "dd.MM.yyyy"), isNull);
      expect(parseTemplateDate("05/11/26", "dd/MM/yy"), DateTime(2026, 11, 5));
      expect(
        parseTemplateDate("2026-11-05", "yyyy-MM-dd"),
        DateTime(2026, 11, 5),
      );
    });
  });

  group('as a parser', () {
    test(
      'recognises the statement it was drafted for and not another layout',
      () {
        StatementTemplateSession session = StatementTemplateSession(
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
