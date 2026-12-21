import 'dart:typed_data';

import 'package:budget/struct/external/pdfText.dart';
import 'package:pdfrx/pdfrx.dart';

// Reads PDF statements with PDFium through pdfrx: native libraries on Android and iOS, WebAssembly
// in the browser. Only this file touches PDFium; the parsers read the PdfStatementText it returns.

Future<void>? _initialized;

// Initializes pdfrx once. Tests set Pdfrx.cacheDirectoryPath before the first call, because
// path_provider has no platform side under `flutter test`.
Future<void> _initialize() => _initialized ??= pdfrxFlutterInitialize().catchError((Object e) {
  _initialized = null;
  throw e;
});

class PdfiumStatementReader extends PdfStatementReader {
  const PdfiumStatementReader();

  // Opens `bytes`. With a password, only that password is tried; without one, only the empty
  // password.
  Future<PdfDocument> _open(Uint8List bytes, String? password) async {
    String? given = password == null || password.isEmpty ? null : password;
    try {
      await _initialize();
      return await PdfDocument.openData(
        bytes,
        passwordProvider: createSimplePasswordProvider(given),
        firstAttemptByEmptyPassword: given == null,
      );
    } on PdfPasswordException {
      throw PdfOpenException(
        given == null ? PdfOpenProblem.needsPassword : PdfOpenProblem.wrongPassword,
      );
    } catch (e) {
      throw PdfOpenException(PdfOpenProblem.unreadable, e);
    }
  }

  @override
  Future<PdfStatementText> read(Uint8List bytes, {String? password}) async {
    PdfDocument document = await _open(bytes, password);
    try {
      List<PdfTextPage> pages = [];
      for (PdfPage page in document.pages) {
        PdfPageRawText? raw = await page.loadText();
        double height = page.height;
        List<PdfCharBox> boxes = [
          for (PdfRect rect in raw?.charRects ?? const <PdfRect>[])
            PdfCharBox(rect.left, height - rect.top, rect.right, height - rect.bottom),
        ];
        pages.add(
          PdfTextPage(
            index: pages.length,
            width: page.width,
            height: height,
            words: pdfWordsFromChars(raw?.fullText ?? "", boxes, page: pages.length),
          ),
        );
      }
      return PdfStatementText(pages, protected: document.isEncrypted);
    } catch (e) {
      if (e is PdfOpenException) rethrow;
      throw PdfOpenException(PdfOpenProblem.unreadable, e);
    } finally {
      await document.dispose();
    }
  }

  // Saves with FPDF_SaveAsCopy and FPDF_REMOVE_SECURITY, which pdfrx calls for removeSecurity.
  @override
  Future<Uint8List> decryptedCopy(Uint8List bytes, {String? password}) async {
    PdfDocument document = await _open(bytes, password);
    try {
      return await document.encodePdf(removeSecurity: true);
    } finally {
      await document.dispose();
    }
  }
}

// The reader the statement upload uses. Tests replace it with a fake.
PdfStatementReader statementPdfReader = const PdfiumStatementReader();
