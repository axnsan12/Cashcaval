import 'dart:io';
import 'dart:typed_data';

import 'package:budget/database/externalEnums.dart';
import 'package:budget/struct/external/issuers/issuers.dart';
import 'package:budget/struct/external/pdfText.dart';
import 'package:budget/struct/external/pdfiumText.dart';
import 'package:budget/struct/external/statementImport.dart';
import 'package:budget/struct/external/statementTotals.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx/pdfrx.dart' show Pdfrx;

import 'helpers/pdf_fixture.dart';
import 'helpers/pdf_statement_fixtures.dart';

// PDFium itself, through pdfrx (EA4): an invented password-protected statement asks for its
// password, refuses a wrong one, opens with the right one and parses like its fragment fixture,
// and its decrypted copy opens without a password and holds the same text. `flutter test` loads
// the PDFium library that pdfium_dart's build hook places in build/native_assets.
void main() {
  const PdfiumStatementReader reader = PdfiumStatementReader();
  late Directory cache;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    cache = Directory.systemTemp.createTempSync("cashcaval-pdfrx-");
    Pdfrx.cacheDirectoryPath = cache.path;
    // Another `flutter test` run in this checkout reinstalls build/native_assets, which removes
    // the PDFium library for a moment. Waits up to 30 seconds for it to load; once loaded, it stays
    // mapped for the rest of the run.
    Uint8List probe = buildFixturePdf(const [
      [PdfFixtureText(40, 40, "probe")],
    ]);
    for (int attempt = 0; ; attempt++) {
      try {
        await reader.read(probe);
        break;
      } on PdfOpenException catch (e) {
        if (attempt >= 30 || !"${e.cause}".contains("Failed to load PDFium module")) rethrow;
        await Future<void>.delayed(const Duration(seconds: 1));
      }
    }
  });
  tearDownAll(() {
    if (cache.existsSync()) cache.deleteSync(recursive: true);
  });

  Matcher problem(PdfOpenProblem expected) => throwsA(
    isA<PdfOpenException>().having((e) => e.problem, "problem", expected),
  );

  // The rows of every page, as text, to compare two readings of one statement.
  List<String> rowsOf(PdfStatementText text) => [for (PdfTextRow row in text.rows) row.text];

  test('a protected statement needs its password and parses like its fixture', () async {
    Uint8List bytes = buildFixturePdf(btNovember(diacritics: false), userPassword: "nov-2026");

    await expectLater(reader.read(bytes), problem(PdfOpenProblem.needsPassword));
    await expectLater(reader.read(bytes, password: "oct-2026"), problem(PdfOpenProblem.wrongPassword));

    PdfStatementText text = await reader.read(bytes, password: "nov-2026");
    expect(text.protected, isTrue);
    expect(text.pages, hasLength(2));
    PdfStatementParse parse = readPdfStatement(text);
    PdfStatementParse expected = readPdfStatement(fragmentsOf(btNovember(diacritics: false)));
    expect(parse.parser.id, "btDirect");
    expect(parse.issues, isEmpty);
    expect(parse.rows.map((r) => (r.eventDate, r.counterparty, r.amount)).toList(),
        expected.rows.map((r) => (r.eventDate, r.counterparty, r.amount)).toList());
    expect(parse.periodEnd, DateTime(2026, 11, 5));
    StatementTotalsResult totals = checkStatementTotals(parse.rows,
        printed: parse.printed, periodEnd: parse.periodEnd);
    expect(totals.check, ExternalTotalsCheck.passed);
  });

  test('the decrypted copy opens without a password and has the same text', () async {
    Uint8List bytes = buildFixturePdf(uniNovember(diacritics: false), userPassword: "nov-2026");
    PdfStatementText original = await reader.read(bytes, password: "nov-2026");

    await expectLater(reader.decryptedCopy(bytes, password: "wrong"), problem(PdfOpenProblem.wrongPassword));
    Uint8List copy = await reader.decryptedCopy(bytes, password: "nov-2026");
    PdfStatementText decrypted = await reader.read(copy);
    expect(decrypted.protected, isFalse);
    expect(rowsOf(decrypted), rowsOf(original));
    PdfStatementParse parse = readPdfStatement(decrypted);
    expect(parse.parser.id, "uniCredit");
    expect(parse.rows, hasLength(7));
    expect(
      checkStatementTotals(parse.rows, printed: parse.printed).check,
      ExternalTotalsCheck.passed,
    );
  });

  test('a file that is not a PDF is unreadable; one without a password opens at once', () async {
    await expectLater(
      reader.read(Uint8List.fromList("%PDF-1.7".codeUnits)),
      problem(PdfOpenProblem.unreadable),
    );
    PdfStatementText open = await reader.read(buildFixturePdf(btNovember(diacritics: false)));
    expect(open.protected, isFalse);
    expect(readPdfStatement(open).rows, hasLength(13));
  });
}
