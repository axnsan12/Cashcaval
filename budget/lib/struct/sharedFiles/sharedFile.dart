import 'dart:convert';
import 'dart:typed_data';

import 'package:budget/struct/external/statementFiles.dart'
    show fileExtensionOf;
import 'package:budget/struct/external/statementImport.dart' show StatementFile;
import 'package:budget/struct/external/xlsxRows.dart' show isCompoundFile;
import 'package:budget/struct/platformPhotoDecoder.dart'
    show needsPlatformDecoder;
import 'package:budget/struct/receiptPhotos.dart' show PickedReceiptFile;

// The files another app shared with Cashcaval (docs/features/share-target.md), in memory.

enum SharedFileKind {
  // A CSV or Excel file, which can only be a statement.
  table,
  // A statement, a receipt, or something to attach.
  pdf,
  image,
  // Anything else. Cashcaval has no use for it.
  other,
}

const List<String> _tableExtensions = [".csv", ".tsv", ".xlsx", ".xls"];
const List<String> _imageExtensions = [
  ".jpg",
  ".jpeg",
  ".png",
  ".webp",
  ".heic",
  ".heif",
  ".avif",
  ".gif",
  ".bmp",
];
const List<String> _tableTypes = [
  "text/csv",
  "text/comma-separated-values",
  "text/tab-separated-values",
  "application/csv",
  "application/vnd.ms-excel",
  "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
];

bool _startsWith(Uint8List bytes, List<int> prefix) {
  if (bytes.length < prefix.length) return false;
  for (int i = 0; i < prefix.length; i++) {
    if (bytes[i] != prefix[i]) return false;
  }
  return true;
}

bool _isImage(Uint8List bytes) =>
    _startsWith(bytes, const [0xFF, 0xD8, 0xFF]) ||
    _startsWith(bytes, const [0x89, 0x50, 0x4E, 0x47]) ||
    _startsWith(bytes, ascii.encode("GIF8")) ||
    (_startsWith(bytes, ascii.encode("RIFF")) &&
        bytes.length > 12 &&
        ascii.decode(bytes.sublist(8, 12), allowInvalid: true) == "WEBP") ||
    needsPlatformDecoder(bytes);

// Returns what a shared file is. The content decides before the name, and the name before the type that
// the other app declared, because apps declare wrong types and leave the extension out.
SharedFileKind sharedFileKindOf(String name, String? type, Uint8List bytes) {
  if (StatementFile(name: name, bytes: bytes).isPdf) return SharedFileKind.pdf;
  if (_isImage(bytes)) return SharedFileKind.image;
  String extension = fileExtensionOf(name);
  if (_tableExtensions.contains(extension)) return SharedFileKind.table;
  if (_imageExtensions.contains(extension)) return SharedFileKind.image;
  String declared = (type ?? "").toLowerCase();
  if (_tableTypes.contains(declared)) return SharedFileKind.table;
  if (declared.startsWith("image/")) return SharedFileKind.image;
  return SharedFileKind.other;
}

// The longest file name that is kept. File systems allow 255 bytes.
const int _nameLimit = 120;

// Returns the name of a shared file as the app uses it: without folders and control characters, and with
// an extension, which the statement import and Drive go by. The other app chose the name.
String _cleanName(String? name, String? type, Uint8List bytes) {
  String cleaned = (name ?? "")
      .replaceAll(RegExp(r'[\x00-\x1f\x7f]'), "")
      .split(RegExp(r'[/\\]'))
      .last
      .trim();
  if (cleaned.isEmpty) cleaned = "shared";
  String extension = fileExtensionOf(cleaned);
  String base = extension.isEmpty
      ? cleaned
      : cleaned.substring(0, cleaned.length - extension.length);
  if (base.length > _nameLimit) base = base.substring(0, _nameLimit);
  if (extension.isEmpty) {
    extension = switch (sharedFileKindOf(cleaned, type, bytes)) {
      SharedFileKind.pdf => ".pdf",
      SharedFileKind.table =>
        isCompoundFile(bytes)
            ? ".xls"
            : _startsWith(bytes, const [0x50, 0x4B, 0x03, 0x04])
            ? ".xlsx"
            : ".csv",
      SharedFileKind.image =>
        _startsWith(bytes, const [0x89, 0x50, 0x4E, 0x47])
            ? ".png"
            : _startsWith(bytes, const [0xFF, 0xD8, 0xFF])
            ? ".jpg"
            : "",
      SharedFileKind.other => "",
    };
  }
  return base + extension;
}

class SharedFile {
  SharedFile({String? name, String? type, required this.bytes})
    : name = _cleanName(name, type, bytes),
      _type = type;

  final String name;
  final Uint8List bytes;
  final String? _type;

  late final SharedFileKind kind = sharedFileKindOf(name, _type, bytes);

  StatementFile toStatement() => StatementFile(name: name, bytes: bytes);

  PickedReceiptFile toReceipt() => PickedReceiptFile(name: name, bytes: bytes);
}

// The files that one tap on Share sent.
class Share {
  const Share({required this.files, this.unreadable = 0, this.tooLarge = 0, this.left = 0});

  final List<SharedFile> files;
  // Files that the other app no longer gives, or that couldn't be copied.
  final int unreadable;
  final int tooLarge;
  // Files past the most that one share may have.
  final int left;

  int get missing => unreadable + tooLarge + left;
}
