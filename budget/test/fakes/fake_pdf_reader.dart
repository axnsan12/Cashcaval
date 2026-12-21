import 'dart:convert';
import 'dart:typed_data';

import 'package:budget/struct/external/pdfText.dart';

// A PDF reader that returns a fixed text, behind an optional user password, and records the
// passwords it was given.
class FakePdfReader extends PdfStatementReader {
  FakePdfReader(this.text, {this.password, this.unreadable = false});

  final PdfStatementText text;
  // The password the file needs. Null: it opens without one.
  String? password;
  bool unreadable;
  final List<String?> tried = [];
  int decryptedCopies = 0;

  static final Uint8List decryptedBytes = Uint8List.fromList(utf8.encode("%PDF-1.4 decrypted copy"));

  @override
  Future<PdfStatementText> read(Uint8List bytes, {String? password}) async {
    tried.add(password);
    if (unreadable) throw const PdfOpenException(PdfOpenProblem.unreadable);
    String? needed = this.password;
    if (needed != null) {
      if (password == null || password.isEmpty) {
        throw const PdfOpenException(PdfOpenProblem.needsPassword);
      }
      if (password != needed) throw const PdfOpenException(PdfOpenProblem.wrongPassword);
    }
    return text;
  }

  @override
  Future<Uint8List> decryptedCopy(Uint8List bytes, {String? password}) async {
    await read(bytes, password: password);
    decryptedCopies++;
    return decryptedBytes;
  }
}
