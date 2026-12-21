import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show md5;

// Writes small PDF files for tests: pages of Helvetica text at given positions, optionally
// protected with a user password by the standard security handler (RC4, 128-bit key, revision 3).
// Statements built with it are invented.

// One piece of text: its left edge and baseline in points from the page's top-left corner.
class PdfFixtureText {
  const PdfFixtureText(this.x, this.y, this.text, {this.size = 9});

  final double x;
  final double y;
  final String text;
  final double size;
}

const List<int> _passwordPadding = [
  0x28, 0xBF, 0x4E, 0x5E, 0x4E, 0x75, 0x8A, 0x41, 0x64, 0x00, 0x4E, 0x56, 0xFF, 0xFA, 0x01, 0x08, //
  0x2E, 0x2E, 0x00, 0xB6, 0xD0, 0x68, 0x3E, 0x80, 0x2F, 0x0C, 0xA9, 0xFE, 0x64, 0x53, 0x69, 0x7A,
];

List<int> _padded(String password) {
  List<int> bytes = latin1.encode(password);
  if (bytes.length > 32) bytes = bytes.sublist(0, 32);
  return [...bytes, ..._passwordPadding.take(32 - bytes.length)];
}

List<int> _rc4(List<int> key, List<int> data) {
  List<int> s = List<int>.generate(256, (i) => i);
  int j = 0;
  for (int i = 0; i < 256; i++) {
    j = (j + s[i] + key[i % key.length]) & 0xFF;
    int t = s[i];
    s[i] = s[j];
    s[j] = t;
  }
  int i = 0;
  j = 0;
  List<int> out = List<int>.filled(data.length, 0);
  for (int k = 0; k < data.length; k++) {
    i = (i + 1) & 0xFF;
    j = (j + s[i]) & 0xFF;
    int t = s[i];
    s[i] = s[j];
    s[j] = t;
    out[k] = data[k] ^ s[(s[i] + s[j]) & 0xFF];
  }
  return out;
}

List<int> _md5(List<int> data) => md5.convert(data).bytes;

// Encrypts with the key, then 19 more times with the key's bytes XORed with 1 to 19.
List<int> _rc4Twenty(List<int> key, List<int> data) {
  List<int> out = _rc4(key, data);
  for (int i = 1; i <= 19; i++) {
    out = _rc4([for (int b in key) b ^ i], out);
  }
  return out;
}

class _Security {
  _Security(String userPassword, String ownerPassword, this.fileId) {
    List<int> ownerHash = _md5(_padded(ownerPassword));
    for (int i = 0; i < 50; i++) {
      ownerHash = _md5(ownerHash);
    }
    owner = _rc4Twenty(ownerHash.sublist(0, 16), _padded(userPassword));
    List<int> hash = _md5([
      ..._padded(userPassword),
      ...owner,
      ...[permissions & 0xFF, (permissions >> 8) & 0xFF, (permissions >> 16) & 0xFF, (permissions >> 24) & 0xFF],
      ...fileId,
    ]);
    for (int i = 0; i < 50; i++) {
      hash = _md5(hash.sublist(0, 16));
    }
    key = hash.sublist(0, 16);
    user = [..._rc4Twenty(key, _md5([..._passwordPadding, ...fileId])), ...List<int>.filled(16, 0)];
  }

  // Every permission.
  static const int permissions = -4;
  final List<int> fileId;
  late final List<int> owner;
  late final List<int> user;
  late final List<int> key;

  List<int> encrypt(int objectNumber, List<int> data) {
    List<int> objectKey = _md5([
      ...key,
      objectNumber & 0xFF,
      (objectNumber >> 8) & 0xFF,
      (objectNumber >> 16) & 0xFF,
      0,
      0,
    ]).sublist(0, 16);
    return _rc4(objectKey, data);
  }
}

String _hex(List<int> bytes) => bytes.map((b) => b.toRadixString(16).padLeft(2, "0")).join();

String _pdfString(String text) =>
    "(" + text.replaceAll(r"\", r"\\").replaceAll("(", r"\(").replaceAll(")", r"\)") + ")";

String _number(double value) => value.toStringAsFixed(2);

// Builds a PDF with one page per list of `pages`. With `userPassword`, the file opens only with
// that password.
Uint8List buildFixturePdf(
  List<List<PdfFixtureText>> pages, {
  String? userPassword,
  String ownerPassword = "owner-of-fixture",
  double width = 595,
  double height = 842,
}) {
  List<int> fileId = _md5(utf8.encode("cashcaval-fixture-${pages.length}-${userPassword ?? ""}"));
  _Security? security = userPassword == null ? null : _Security(userPassword, ownerPassword, fileId);

  // Objects 1 to 3 are the catalog, the page tree and the font; each page then has its page
  // object and its content stream; the encryption dictionary comes last.
  int pageObject(int page) => 4 + page * 2;
  int contentObject(int page) => 5 + page * 2;
  int encryptObject = 4 + pages.length * 2;
  int objectCount = security == null ? encryptObject - 1 : encryptObject;

  BytesBuilder out = BytesBuilder();
  List<int> offsets = List<int>.filled(objectCount + 1, 0);
  void write(String text) => out.add(latin1.encode(text));
  void object(int number, List<int> body) {
    offsets[number] = out.length;
    write("$number 0 obj\n");
    out.add(body);
    write("\nendobj\n");
  }

  write("%PDF-1.4\n");
  out.add([0x25, 0xE2, 0xE3, 0xCF, 0xD3, 0x0A]);
  object(1, latin1.encode("<< /Type /Catalog /Pages 2 0 R >>"));
  String kids = [for (int p = 0; p < pages.length; p++) "${pageObject(p)} 0 R"].join(" ");
  object(2, latin1.encode("<< /Type /Pages /Kids [$kids] /Count ${pages.length} >>"));
  object(
    3,
    latin1.encode("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>"),
  );
  for (int p = 0; p < pages.length; p++) {
    object(
      pageObject(p),
      latin1.encode(
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 ${_number(width)} ${_number(height)}] "
        "/Resources << /Font << /F1 3 0 R >> >> /Contents ${contentObject(p)} 0 R >>",
      ),
    );
    StringBuffer content = StringBuffer();
    for (PdfFixtureText text in pages[p]) {
      content.write(
        "BT /F1 ${_number(text.size)} Tf 1 0 0 1 ${_number(text.x)} ${_number(height - text.y)} Tm "
        "${_pdfString(text.text)} Tj ET\n",
      );
    }
    List<int> stream = latin1.encode(content.toString());
    if (security != null) stream = security.encrypt(contentObject(p), stream);
    object(contentObject(p), [
      ...latin1.encode("<< /Length ${stream.length} >>\nstream\n"),
      ...stream,
      ...latin1.encode("\nendstream"),
    ]);
  }
  if (security != null) {
    object(
      encryptObject,
      latin1.encode(
        "<< /Filter /Standard /V 2 /R 3 /Length 128 /P ${_Security.permissions} "
        "/O <${_hex(security.owner)}> /U <${_hex(security.user)}> >>",
      ),
    );
  }

  int xref = out.length;
  write("xref\n0 ${objectCount + 1}\n0000000000 65535 f \n");
  for (int i = 1; i <= objectCount; i++) {
    write("${offsets[i].toString().padLeft(10, "0")} 00000 n \n");
  }
  write(
    "trailer\n<< /Size ${objectCount + 1} /Root 1 0 R "
    "${security == null ? "" : "/Encrypt $encryptObject 0 R "}"
    "/ID [<${_hex(fileId)}> <${_hex(fileId)}>] >>\nstartxref\n$xref\n%%EOF\n",
  );
  return out.toBytes();
}
