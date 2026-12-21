import 'package:budget/database/externalEnums.dart';
import 'package:budget/struct/external/issuers/btDirect.dart';
import 'package:budget/struct/external/issuers/issuers.dart';
import 'package:budget/struct/external/issuers/uniCredit.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/pdfText.dart';
import 'package:budget/struct/external/statementImport.dart';
import 'package:budget/struct/external/statementTotals.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/pdf_fixture.dart';
import 'helpers/pdf_statement_fixtures.dart';

// The PDF text layer and the built-in issuer parsers, on invented statements given as positioned
// words: rows by vertical overlap, cells by x, each issuer's rows and printed totals, and the
// totals check catching a row the parser missed.
void main() {
  StatementTotalsResult check(PdfStatementParse parse) => checkStatementTotals(
    parse.rows,
    printed: parse.printed,
    periodStart: parse.periodStart,
    periodEnd: parse.periodEnd,
  );

  group('text layer', () {
    test('characters become words, split at spaces, line breaks and wide gaps', () {
      // "03.11.2026 FRESHMART" with a generated space, then "-" far to the right and "84.00".
      String text = "03.11.2026 FRESH\r\n-84.00";
      List<PdfCharBox> boxes = [];
      double x = 40;
      for (int i = 0; i < 10; i++) {
        boxes.add(PdfCharBox(x, 100, x + 4.5, 106.5));
        x += 5;
      }
      boxes.add(PdfCharBox(x, 106.5, x, 106.5));
      x = 150;
      for (int i = 0; i < 5; i++) {
        boxes.add(PdfCharBox(x, 100, x + 5.5, 106.5));
        x += 6;
      }
      boxes.add(PdfCharBox(x, 106.5, x, 106.5));
      boxes.add(PdfCharBox(x, 106.5, x, 106.5));
      boxes.add(const PdfCharBox(440, 103.4, 442.4, 104.2));
      x = 470;
      for (int i = 0; i < 5; i++) {
        boxes.add(PdfCharBox(x, 100, x + 4.5, 106.5));
        x += 5;
      }
      List<PdfTextFragment> words = pdfWordsFromChars(text, boxes);
      expect(words.map((w) => w.text), ["03.11.2026", "FRESH", "-", "84.00"]);
      expect(words[2].height, lessThan(1));

      List<PdfTextRow> rows = pdfTextRows(words);
      expect(rows, hasLength(1));
      expect(rows.single.cells.map((c) => c.text), ["03.11.2026", "FRESH", "-", "84.00"]);
    });

    test('rows group by vertical overlap and cells by the gap between words', () {
      List<PdfTextFragment> words = fragmentsOf([
        [
          const PdfFixtureText(40, 100, "Valoare extras anterior"),
          const PdfFixtureText(300, 100, "398.40"),
          const PdfFixtureText(40, 112, "Next line"),
          const PdfFixtureText(300, 112.5, "- 12.00"),
        ],
      ]).pages.single.words;
      List<PdfTextRow> rows = pdfTextRows(words);
      expect(rows.map((r) => r.text), [
        "Valoare extras anterior  398.40",
        "Next line  - 12.00",
      ]);
      PdfTextMatch? match = rows.first.find(statementLabel("extras anterior"));
      expect(match, isNotNull);
      expect(match!.left, greaterThan(rows.first.left));
      expect(match.right, lessThan(300));
    });

    test('copies of a word drawn over itself count once', () {
      // "Total" drawn four times, a fraction of a point apart, then "Total" again a line below.
      List<PdfTextFragment> words = [
        for (double shift in const [0, 0.2, 0.4, 0.6])
          PdfTextFragment("Total", page: 0, left: 40 + shift, top: 100 + shift, right: 62 + shift,
              bottom: 106 + shift),
        const PdfTextFragment("12.00", page: 0, left: 80, top: 100, right: 101, bottom: 106),
        const PdfTextFragment("Total", page: 0, left: 40, top: 112, right: 62, bottom: 118),
      ];
      expect(dropOverprintedWords(words).map((w) => (w.text, w.top)), [
        ("Total", 100),
        ("12.00", 100),
        ("Total", 112),
      ]);
      expect(pdfTextRows(words).map((r) => r.text), ["Total  12.00", "Total"]);
    });

    test('a glyph as tall as two lines joins one of them without merging them', () {
      List<PdfTextFragment> words = fragmentsOf([
        [
          const PdfFixtureText(40, 40, "EXTRAS DE CONT", size: 24),
          const PdfFixtureText(40, 82, "Suma rambursata"),
          const PdfFixtureText(300, 82, "400.00"),
          const PdfFixtureText(40, 94, "Suma utilizata"),
          const PdfFixtureText(300, 94, "1262.30"),
          // From just above the first line's top to the second line's baseline.
          const PdfFixtureText(360, 95, "|", size: 24),
        ],
      ]).pages.single.words;
      expect(pdfTextRows(words).map((r) => r.text), [
        "EXTRAS DE CONT",
        "Suma rambursata  400.00",
        "Suma utilizata  1262.30  |",
      ]);
    });

    test('labels match with or without their diacritics', () {
      RegExp label = statementLabel("Suma rambursată extras curent");
      expect(label.hasMatch("Suma rambursată extras curent"), isTrue);
      expect(label.hasMatch("Suma rambursat extras curent"), isTrue);
      expect(label.hasMatch("SUMA RAMBURSATA  EXTRAS CURENT"), isTrue);
      expect(label.hasMatch("Suma utilizată extras curent"), isFalse);
      expect(statementLabel("Data tranzacției").hasMatch("Data tranzaciei"), isTrue);
    });

    test('amounts need two decimals; dates read numbers and Romanian months', () {
      expect(pdfStatementAmount("1,204.50"), 1204.5);
      expect(pdfStatementAmount("1.204,50"), 1204.5);
      expect(pdfStatementAmount("1262.30"), 1262.3);
      expect(pdfStatementAmount("-84.00"), -84);
      expect(pdfStatementAmount("2026"), isNull);
      expect(pdfStatementAmount("00512345678"), isNull);
      expect(pdfStatementAmount("03.11.2026"), isNull);
      expect(pdfStatementDate("05.11.2026"), DateTime(2026, 11, 5));
      expect(pdfStatementDate("21 octombrie 2026"), DateTime(2026, 10, 21));
      expect(pdfStatementDate("2026.10.04"), DateTime(2026, 10, 4));
      expect(pdfStatementDate("31.02.2026"), isNull);
    });
  });

  group('BT Direct', () {
    test('reads every line, the summary box and the statement date', () {
      PdfStatementText text = fragmentsOf(btNovember());
      expect(issuerParserFor(text), isA<BtDirectStatementParser>());
      PdfStatementParse parse = readPdfStatement(text);

      expect(parse.issues, isEmpty);
      expect(parse.rows, hasLength(13));
      expect(parse.periodEnd, DateTime(2026, 11, 5));
      expect(parse.periodStart, isNull);
      expect(parse.printed.openingBalance, -398.40);
      expect(parse.printed.closingBalance, -1260.70);
      expect(parse.printed.totalDebits, 1262.30);
      expect(parse.printed.totalCredits, 400.00);

      ParsedRow first = parse.rows.first;
      expect(first.eventDate, DateTime(2026, 10, 7));
      expect(first.bookingDate, isNull);
      expect(first.counterparty, "ZIPRIDE* TRIP");
      expect(first.amount, -23.40);
      expect(first.kindHint, "card");
      expect(first.parserVersion, "btDirect@1");
      // The sign drawn next to the number, the barcode glyphs and the page marker.
      expect(parse.rows[1].amount, -84.00);
      expect(parse.rows[2].counterparty, "CAFE LUNA");
      expect(parse.rows[2].amount, -18.50);
      expect(parse.rows[5].amount, 400.00);
      expect(parse.rows[5].kindHint, "transfer");
      expect(parse.rows[6].amount, -210.00);
      expect(parse.rows.last.kindHint, "fee");

      StatementTotalsResult totals = check(parse);
      expect(totals.check, ExternalTotalsCheck.passed);
      expect(totals.closing?.passed, isTrue);
    });

    test('a summary box drawn several times over itself reads the same', () {
      PdfStatementParse parse = readPdfStatement(fragmentsOf(btNovember(overprint: true)));
      expect(parse.rows, hasLength(13));
      expect(parse.printed.openingBalance, -398.40);
      expect(parse.printed.totalDebits, 1262.30);
      expect(parse.printed.totalCredits, 400.00);
      expect(check(parse).check, ExternalTotalsCheck.passed);
    });

    test('labels printed without their diacritics read the same', () {
      PdfStatementParse parse = readPdfStatement(fragmentsOf(btNovember(diacritics: false)));
      expect(parse.rows, hasLength(13));
      expect(parse.printed.totalCredits, 400.00);
      expect(check(parse).check, ExternalTotalsCheck.passed);
    });

    test('a line whose amount was not read fails the totals check', () {
      List<List<BtLine>> lines = [
        [
          ...btNovemberLines[0].take(2),
          // The amount of this line is lost: only the barcode run follows the description.
          const BtLine("12.10.2026", "CAFE LUNA", "-18.50", trailing: "IlI|lIl"),
          ...btNovemberLines[0].skip(3),
        ],
        btNovemberLines[1],
      ];
      List<List<PdfFixtureText>> pages = btNovember(lines: lines);
      pages[0].removeWhere((t) => t.text == "18.50");
      PdfStatementParse parse = readPdfStatement(fragmentsOf(pages));

      expect(parse.rows, hasLength(12));
      expect(parse.issues, hasLength(1));
      expect(parse.issues.single, contains("CAFE LUNA"));
      StatementTotalsResult totals = check(parse);
      expect(totals.check, ExternalTotalsCheck.failed);
      expect(totals.firstFailure?.kind, StatementTotalKind.debits);
      expect(totals.missing, 18.50);
    });

    test('a line missing from the text altogether fails the totals check', () {
      List<List<BtLine>> lines = [
        btNovemberLines[0],
        [...btNovemberLines[1].where((l) => l.description != "HOMEWARE HUB")],
      ];
      PdfStatementParse parse = readPdfStatement(fragmentsOf(btNovember(lines: lines)));
      expect(parse.rows, hasLength(12));
      expect(parse.issues, isEmpty);
      StatementTotalsResult totals = check(parse);
      expect(totals.check, ExternalTotalsCheck.failed);
      expect(totals.missing, 181.50);
      expect(totals.closing?.passed, isFalse);
    });
  });

  group('UniCredit', () {
    test('reads multi-line transactions, fee lines and a page break', () {
      PdfStatementText text = fragmentsOf(uniNovember());
      expect(issuerParserFor(text), isA<UniCreditStatementParser>());
      PdfStatementParse parse = readPdfStatement(text);

      expect(parse.issues, isEmpty);
      expect(parse.rows, hasLength(7));
      expect(parse.periodStart, DateTime(2026, 11, 1));
      expect(parse.periodEnd, DateTime(2026, 11, 30));
      expect(parse.printed.openingBalance, 1500.00);
      expect(parse.printed.totalDebits, 6362.35);
      expect(parse.printed.totalCredits, 5400.00);
      expect(parse.printed.closingBalance, 537.65);

      expect(parse.rows.map((r) => r.amount), [-312.35, -61.20, 5400.00, -12.00, -3750.00, -2.00, -2224.80]);
      expect(parse.rows.map((r) => r.balanceAfter), [1187.65, 1126.45, 6526.45, 6514.45, 2764.45, 2762.45, 537.65]);

      ParsedRow bill = parse.rows[0];
      expect(bill.counterparty, "LUMEN ENERGY SA");
      expect(bill.note, "Plata electronica Instant interbancara in RON");
      expect(bill.kindHint, "transfer");
      expect(bill.bookingDate, DateTime(2026, 11, 2));
      expect(bill.eventDateFromBooking, isTrue);

      ParsedRow card = parse.rows[1];
      expect(card.counterparty, "BookNook");
      expect(card.eventDate, DateTime(2026, 11, 4));
      expect(card.bookingDate, DateTime(2026, 11, 6));
      expect(card.eventDateFromBooking, isFalse);
      expect(card.kindHint, "card");

      expect(parse.rows[2].counterparty, "ACME SOFTWARE SRL");
      // The fee line above its date belongs to it, and so do the lines below.
      expect(parse.rows[3].lineText, "PL:F/TST/17NOV26 AGENTIA TEST 001");
      expect(parse.rows[5].lineText, "PL:P/TST/22NOV26 AGENTIA TEST 001");
      expect(parse.rows[5].bookingDate, DateTime(2026, 11, 22));

      StatementTotalsResult totals = check(parse);
      expect(totals.check, ExternalTotalsCheck.passed);
      expect(totals.opening?.passed, isTrue);
      expect(totals.closing?.passed, isTrue);
    });

    test('amounts drawn a line away from their transaction are placed by the balances', () {
      List<List<PdfFixtureText>> pages = uniNovember();
      // Move the card payment's debit up into the bill above it, onto that bill's last line.
      int index = pages[0].indexWhere((t) => t.text == "61.20");
      PdfFixtureText moved = pages[0][index];
      double billLastLine = pages[0].firstWhere((t) => t.text == "factura noiembrie").y;
      pages[0][index] = PdfFixtureText(moved.x, billLastLine, moved.text);

      PdfStatementParse parse = readPdfStatement(fragmentsOf(pages));
      expect(parse.issues, isEmpty);
      expect(parse.rows.map((r) => r.amount), [-312.35, -61.20, 5400.00, -12.00, -3750.00, -2.00, -2224.80]);
      expect(check(parse).check, ExternalTotalsCheck.passed);
    });

    test('a transaction missing from the text fails the totals check', () {
      List<List<UniLine>> lines = [
        [...uniNovemberLines[0].where((t) => t.debit != "3,750.00")],
        uniNovemberLines[1],
      ];
      PdfStatementParse parse = readPdfStatement(fragmentsOf(uniNovember(lines: lines)));
      expect(parse.rows, hasLength(6));
      StatementTotalsResult totals = check(parse);
      expect(totals.check, ExternalTotalsCheck.failed);
      expect(totals.missing, 3750.00);
    });

    test('labels printed without their diacritics read the same', () {
      PdfStatementParse parse = readPdfStatement(fragmentsOf(uniNovember(diacritics: false)));
      expect(parse.rows, hasLength(7));
      expect(check(parse).check, ExternalTotalsCheck.passed);
    });
  });

  test('a layout no built-in parser knows is refused with its message', () {
    PdfStatementText text = fragmentsOf([
      [
        const PdfFixtureText(40, 60, "Lumen Bank monthly statement"),
        const PdfFixtureText(40, 80, "03.11.2026"),
        const PdfFixtureText(150, 80, "FRESHMART 0423"),
        const PdfFixtureText(400, 80, "-84.00"),
      ],
    ]);
    expect(issuerParserFor(text), isNull);
    expect(
      () => readPdfStatement(text),
      throwsA(
        isA<StatementFileException>().having(
          (e) => e.problem,
          "problem",
          StatementFileProblem.pdfNotSupported,
        ),
      ),
    );
  });
}
